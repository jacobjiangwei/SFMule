import Foundation

actor ClaudeCodeAdapter: AgentRuntimeAdapter {
    nonisolated let provider: CLIProviderKind = .claude
    private var runningProcesses: [String: Set<Process>] = [:]
    private var turns: [String: [UUID: Task<AgentTurnResult, Error>]] = [:]
    private let cliPath: String?

    init(cliPath: String? = nil) {
        self.cliPath = cliPath
    }

    func cancel(agentID: String) async {
        for task in turns[agentID]?.values ?? [:].values { task.cancel() }
        for proc in runningProcesses.removeValue(forKey: agentID) ?? [] where proc.isRunning {
            proc.terminate()
        }
    }

    func runTurn(
        _ request: AgentTurnRequest,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        let id = UUID()
        let task = Task { try await self.runWithRetries(request, onActivity: onActivity, onLog: onLog) }
        turns[request.agent.id, default: [:]][id] = task
        defer { turns[request.agent.id]?.removeValue(forKey: id) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func runWithRetries(
        _ request: AgentTurnRequest,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        guard let cliPath = cliPath ?? ShellRunner.findBinary("claude") else {
            throw StoreError.invalid("未找到本机 claude CLI，请先在「设置 → CLI 与登录」中检查安装。")
        }
        let secrets = Self.collectSecrets(from: request.customProvider)
        let sessionBox = ClaudeSessionIDBox(request.existingSessionID)
        for attempt in 0...2 {
            try Task.checkCancellation()
            let promptText = attempt == 0 || sessionBox.get() == nil ? request.prompt : StreamRecoveryPolicy.resumePrompt
            let saveSession: @Sendable (String) async throws -> Void = { sessionID in
                guard sessionBox.get() != sessionID else { return }
                try await request.onSessionID?(sessionID)
                sessionBox.set(sessionID)
            }
            do {
                return try await invokeOnce(
                    cliPath: cliPath,
                    request: request,
                    prompt: promptText,
                    resumeSessionID: sessionBox.get(),
                    secrets: secrets,
                    onSessionID: saveSession,
                    onActivity: onActivity,
                    onLog: onLog
                )
            } catch {
                try Task.checkCancellation()
                let msg = Self.redactSecrets(error.localizedDescription, secrets: secrets)
                guard attempt < 2, StreamRecoveryPolicy.isStreamInterruption(msg) else {
                    if msg != error.localizedDescription {
                        throw StoreError.invalid(msg)
                    }
                    throw error
                }
                let waitSec = 2 * (1 << attempt)
                let action = sessionBox.get() == nil ? "重连并重试原请求" : "在原会话续跑"
                onActivity("模型连接中断，\(waitSec) 秒后\(action)（\(attempt + 1)/2）…")
                try await onLog(AgentLogRecord(
                    id: UUID().uuidString, timestamp: Date(), level: "warn", category: "error",
                    eventType: "turn.stream_eof_retry", threadID: request.threadID,
                    summary: "模型连接中断，\(waitSec) 秒后\(action)（\(attempt + 1)/2）", detail: msg
                ))
                try await Task.sleep(for: .seconds(waitSec))
            }
        }
        throw StoreError.invalid("自动续跑次数耗尽")
    }

    private func invokeOnce(
        cliPath: String,
        request: AgentTurnRequest,
        prompt: String,
        resumeSessionID: String?,
        secrets: [String],
        onSessionID: @escaping @Sendable (String) async throws -> Void,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        var extraEnv = try Self.providerEnvironment(for: request.customProvider)
        if ProcessInfo.processInfo.environment["SLASH_COMMAND_TOOL_CHAR_BUDGET"] == nil {
            extraEnv["SLASH_COMMAND_TOOL_CHAR_BUDGET"] = "200000"
        }
        let mcpConfigURL = try Self.writeTemporaryMCPConfig(for: request)
        defer { try? FileManager.default.removeItem(at: mcpConfigURL) }

        let effectivePrompt = Self.buildPrompt(prompt, attachmentPaths: request.attachmentPaths)
        let effectiveModel = Self.resolvedModel(for: request)
        let trimmedSystemPrompt = request.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = [
            "-p",
            "--output-format", "stream-json",
            "--verbose",
            "--mcp-config", mcpConfigURL.path,
            "--add-dir", request.agentHomeDirectory.path,
        ]
        if !trimmedSystemPrompt.isEmpty {
            args += ["--append-system-prompt", trimmedSystemPrompt]
        }
        if let model = effectiveModel {
            args += ["--model", model]
        }
        if let resumeSessionID, !resumeSessionID.isEmpty {
            args += ["--resume", resumeSessionID]
        }
        args += Self.permissionArguments(for: request.permissionMode)
        if !request.config.disabledTools.isEmpty {
            args += ["--disallowedTools", request.config.disabledTools.joined(separator: ",")]
        }
        args += ["--", effectivePrompt]

        let state = ClaudeTurnAccumulator(fallbackModel: effectiveModel ?? "")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.arguments = args
        proc.currentDirectoryURL = request.workingDirectory
        proc.environment = ShellRunner.enrichedEnvironment(extra: extraEnv)

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        runningProcesses[request.agent.id, default: []].insert(proc)
        defer {
            runningProcesses[request.agent.id]?.remove(proc)
            if proc.isRunning { proc.terminate() }
        }

        let output = ProcessLineOutput(output: outPipe.fileHandleForReading, errors: errPipe.fileHandleForReading)
        proc.terminationHandler = { output.finish(exitCode: $0.terminationStatus) }
        let startedAt = Date()
        try Task.checkCancellation()
        try proc.run()

        let safeActivity: @Sendable (String) -> Void = { text in
            onActivity(Self.redactSecrets(text, secrets: secrets))
        }
        for await line in output.lines {
            try Task.checkCancellation()
            try await Self.processJSONLine(
                line,
                threadID: request.threadID,
                secrets: secrets,
                state: state,
                onSessionID: onSessionID,
                onActivity: safeActivity,
                onLog: onLog
            )
        }

        try Task.checkCancellation()
        let processResult = output.result()
        guard let exitCode = processResult.exitCode else {
            throw StoreError.invalid("Claude Code CLI 未返回退出状态")
        }
        let elapsedMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
        let snap = state.snapshot(fallbackDurationMs: elapsedMs)

        if let err = snap.lastError, !err.isEmpty {
            throw StoreError.invalid(Self.redactSecrets(err, secrets: secrets))
        }
        if exitCode != 0 {
            let rawErr = processResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = rawErr.isEmpty ? "claude CLI 退出码 \(exitCode)" : String(rawErr.suffix(4_000))
            throw StoreError.invalid(Self.redactSecrets(message, secrets: secrets))
        }
        return AgentTurnResult(
            replyText: snap.replyText,
            sessionID: snap.sessionID ?? resumeSessionID,
            repliedThreadIDs: snap.repliedThreadIDs,
            usages: snap.usages
        )
    }

    // MARK: - Argument & Environment Builders

    nonisolated static func permissionArguments(for mode: PermissionMode) -> [String] {
        switch mode {
        case .allowAll:
            return ["--dangerously-skip-permissions"]
        case .confirm:
            return [
                "--permission-mode", "dontAsk",
                "--allowedTools", "mcp__sfmule__*",
            ]
        }
    }

    nonisolated static func resolvedModel(for request: AgentTurnRequest) -> String? {
        if let wireModel = request.customProviderConfig?.trimmedWireModel, !wireModel.isEmpty {
            return wireModel
        }
        let configured = request.config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if configured.isEmpty || configured == "auto" || configured == AgentModelCatalog.customSentinel {
            return nil
        }
        return configured
    }

    nonisolated static func buildPrompt(_ prompt: String, attachmentPaths: [String]) -> String {
        let trimmed = attachmentPaths.prefix(6).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !trimmed.isEmpty else { return prompt }
        let list = trimmed.map { "- \($0)" }.joined(separator: "\n")
        return "\(prompt)\n\n本轮附带的本地文件：\n\(list)"
    }

    nonisolated static func writeTemporaryMCPConfig(for request: AgentTurnRequest) throws -> URL {
        var headers: [String: String] = [
            "X-SFMule-Agent-Id": request.agent.id,
            "X-SFMule-Workspace-Id": request.workspaceID,
        ]
        if !request.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            headers["X-SFMule-Skip-Instructions"] = "1"
        }
        let mcpConfig: [String: Any] = [
            "mcpServers": [
                "sfmule": [
                    "type": "http",
                    "url": request.mcpEndpointURL,
                    "headers": headers,
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: mcpConfig, options: [.sortedKeys])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sfmule-claude-mcp-\(UUID().uuidString).json")
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    nonisolated static func providerEnvironment(for customProvider: ResolvedCustomLLMProvider?) throws -> [String: String] {
        guard let customProvider else { return [:] }
        let cfg = customProvider.config
        guard cfg.hasValidEndpoint() else {
            throw StoreError.invalid("自定义 Provider「\(cfg.name)」的 Base URL 无效，请检查设置。")
        }
        let trimmedKey = customProvider.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cfg.preset.requiresAPIKey && !cfg.offline && trimmedKey.isEmpty {
            throw StoreError.invalid("自定义 Provider「\(cfg.name)」尚未配置 API Key，请先在设置中填写。")
        }

        var env: [String: String] = [
            "ANTHROPIC_BASE_URL": cfg.trimmedBaseURL,
        ]
        if !trimmedKey.isEmpty {
            env["ANTHROPIC_API_KEY"] = trimmedKey
        } else if cfg.offline {
            env["ANTHROPIC_API_KEY"] = "ollama"
        }

        if !cfg.trimmedWireModel.isEmpty {
            env["ANTHROPIC_MODEL"] = cfg.trimmedWireModel
            env["ANTHROPIC_SMALL_FAST_MODEL"] = cfg.trimmedWireModel
        }

        let headerLines = cfg.headers.keys.sorted().compactMap { rawKey -> String? in
            let k = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            let v = (cfg.headers[rawKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            guard !k.isEmpty, !v.isEmpty else { return nil }
            return "\(k): \(v)"
        }
        if !headerLines.isEmpty {
            env["ANTHROPIC_CUSTOM_HEADERS"] = headerLines.joined(separator: "\n")
        }
        return env
    }

    nonisolated static func collectSecrets(from customProvider: ResolvedCustomLLMProvider?) -> [String] {
        guard let customProvider else { return [] }
        var values: [String] = []
        if let key = customProvider.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            values.append(key)
        }
        let sensitiveKeyMarkers = ["authorization", "api-key", "apikey", "token", "secret"]
        for (k, v) in customProvider.config.headers {
            let lower = k.lowercased()
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, sensitiveKeyMarkers.contains(where: { lower.contains($0) }) {
                values.append(trimmed)
            }
        }
        return Array(Set(values)).sorted { $0.count > $1.count }
    }

    nonisolated static func redactSecrets(_ text: String, secrets: [String]) -> String {
        guard !text.isEmpty, !secrets.isEmpty else { return text }
        var output = text
        for secret in secrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<redacted>")
        }
        return output
    }

    // MARK: - Stream-JSON Parsing

    private static func processJSONLine(
        _ line: String,
        threadID: Int64,
        secrets: [String],
        state: ClaudeTurnAccumulator,
        onSessionID: @Sendable (String) async throws -> Void,
        onActivity: @Sendable (String) -> Void,
        onLog: @Sendable (AgentLogRecord) async throws -> Void
    ) async throws {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        if let sid = (obj["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty {
            let isFirst = state.setSessionID(sid)
            try await onSessionID(sid)
            if isFirst {
                try await onLog(AgentLogRecord(
                    id: UUID().uuidString, timestamp: Date(), level: "info", category: "lifecycle",
                    eventType: "session.start", threadID: threadID,
                    summary: "会话启动 (\(sid.prefix(8)))", detail: nil
                ))
            }
        }

        switch type {
        case "system":
            if let model = obj["model"] as? String, !model.isEmpty {
                state.setObservedModel(model)
            }

        case "assistant":
            let message = (obj["message"] as? [String: Any]) ?? obj
            let model = (message["model"] as? String) ?? ""
            if !model.isEmpty { state.setObservedModel(model) }

            if let usageObj = message["usage"] as? [String: Any] {
                let usage = parseUsageDict(usageObj, model: model.isEmpty ? state.observedModel : model, durationMs: 0, credits: nil, calls: 1)
                if usage.hasReportedValues { state.addFallbackUsage(usage) }
            }

            if let blocks = message["content"] as? [[String: Any]] {
                var textParts: [String] = []
                for block in blocks {
                    let blockType = (block["type"] as? String) ?? ""
                    switch blockType {
                    case "thinking":
                        let raw = (block["thinking"] as? String) ?? (block["text"] as? String) ?? ""
                        let cleaned = redactSecrets(raw, secrets: secrets).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty {
                            onActivity("正在思考…")
                            try await onLog(AgentLogRecord(
                                id: UUID().uuidString, timestamp: Date(), level: "debug", category: "sdk",
                                eventType: "assistant.reasoning", threadID: threadID,
                                summary: "思考：\(cleaned.prefix(160))", detail: cleaned
                            ))
                        }
                    case "text":
                        if let raw = block["text"] as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            textParts.append(raw)
                        }
                    case "tool_use":
                        let callID = (block["id"] as? String) ?? UUID().uuidString
                        let name = (block["name"] as? String) ?? "tool"
                        let args = (block["input"] as? [String: Any]) ?? [:]
                        if name.contains("chat_reply_thread"),
                           let targetThreadID = (args["threadId"] as? NSNumber)?.int64Value {
                            state.beginThreadReply(callID: callID, threadID: targetThreadID)
                        }
                        let fileTarget = ((args["file_path"] as? String) ?? (args["path"] as? String))
                            .flatMap { $0.split(separator: "/").last.map(String.init) }
                        let target: String? = fileTarget
                            ?? (args["description"] as? String)
                            ?? (args["pattern"] as? String)
                            ?? (args["command"] as? String)
                        onActivity(target.map { "正在执行 \(name) (\($0.prefix(32)))…" } ?? "正在执行 \(name)…")
                        let detailObj: [String: Any] = [
                            "toolCallId": callID,
                            "toolName": name,
                            "arguments": args,
                        ]
                        let rawDetail = (try? String(data: JSONSerialization.data(withJSONObject: detailObj), encoding: .utf8)) ?? "{}"
                        let safeDetail = redactSecrets(rawDetail, secrets: secrets)
                        try await onLog(AgentLogRecord(
                            id: UUID().uuidString, timestamp: Date(), level: "info", category: "tool",
                            eventType: "tool.execution_start", threadID: threadID,
                            summary: "调用工具：\(name)", detail: safeDetail
                        ))
                    default:
                        break
                    }
                }
                let combined = redactSecrets(textParts.joined(separator: "\n"), secrets: secrets)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !combined.isEmpty {
                    state.setReplyText(combined)
                    try await onLog(AgentLogRecord(
                        id: UUID().uuidString, timestamp: Date(), level: "info", category: "message",
                        eventType: "assistant.message", threadID: threadID,
                        summary: "助手输出（\(combined.count) 字）：\(combined.prefix(140))", detail: combined
                    ))
                }
            }

        case "user":
            let message = (obj["message"] as? [String: Any]) ?? obj
            guard let blocks = message["content"] as? [[String: Any]] else { return }
            for block in blocks where (block["type"] as? String) == "tool_result" {
                let callID = (block["tool_use_id"] as? String) ?? ""
                let isError = block["is_error"] as? Bool == true
                let succeeded = !isError
                let rawContent = block["content"]
                state.completeThreadReply(callID: callID, succeeded: succeeded, result: rawContent)
                let textContent = redactSecrets(extractToolResultText(rawContent), secrets: secrets)
                let compact: [String: Any] = [
                    "toolCallId": callID,
                    "success": succeeded,
                    "content": String(textContent.prefix(6_000)),
                ]
                let detailJSON = (try? String(data: JSONSerialization.data(withJSONObject: compact), encoding: .utf8)) ?? "{}"
                try await onLog(AgentLogRecord(
                    id: UUID().uuidString, timestamp: Date(), level: succeeded ? "info" : "error", category: "tool",
                    eventType: "tool.execution_complete", threadID: threadID,
                    summary: succeeded ? "工具完成" : "工具失败", detail: detailJSON
                ))
            }

        case "result":
            let durationMs = (obj["duration_api_ms"] as? NSNumber)?.intValue
                ?? (obj["duration_ms"] as? NSNumber)?.intValue ?? 0
            let totalCost = (obj["total_cost_usd"] as? NSNumber)?.doubleValue
            let numTurns = (obj["num_turns"] as? NSNumber)?.intValue ?? 1
            let resultUsages = parseResultUsages(
                obj,
                fallbackModel: state.observedModel,
                durationMs: durationMs,
                totalCost: totalCost,
                calls: max(1, numTurns)
            )
            if !resultUsages.isEmpty {
                state.setAuthoritativeUsages(resultUsages)
                for usage in resultUsages {
                    let payload: [String: Any] = [
                        "model": usage.model,
                        "inputTokens": usage.inputTokens,
                        "outputTokens": usage.outputTokens,
                        "cacheReadTokens": usage.cacheReadTokens,
                        "cacheWriteTokens": usage.cacheWriteTokens,
                        "aiCredits": usage.credits,
                        "duration": usage.durationMs,
                    ]
                    let detail = (try? String(data: JSONSerialization.data(withJSONObject: payload), encoding: .utf8)) ?? "{}"
                    try await onLog(AgentLogRecord(
                        id: UUID().uuidString, timestamp: Date(), level: "debug", category: "sdk",
                        eventType: "assistant.usage", threadID: threadID,
                        summary: "模型用量统计", detail: detail
                    ))
                }
            }

            let isError = (obj["is_error"] as? Bool == true)
                || ((obj["subtype"] as? String)?.hasPrefix("error") == true)
            if isError {
                let errText = extractErrorMessage(from: obj) ?? "Claude Code 执行失败"
                let safeErr = redactSecrets(errText, secrets: secrets)
                state.setError(safeErr)
                try await onLog(AgentLogRecord(
                    id: UUID().uuidString, timestamp: Date(), level: "error", category: "error",
                    eventType: "session.error", threadID: threadID,
                    summary: "错误：\(safeErr)", detail: redactSecrets(line, secrets: secrets)
                ))
            } else if let resultText = (obj["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !resultText.isEmpty,
                      state.currentReplyText.isEmpty {
                let safeText = redactSecrets(resultText, secrets: secrets)
                state.setReplyText(safeText)
                try await onLog(AgentLogRecord(
                    id: UUID().uuidString, timestamp: Date(), level: "info", category: "message",
                    eventType: "assistant.message", threadID: threadID,
                    summary: "助手输出（\(safeText.count) 字）：\(safeText.prefix(140))", detail: safeText
                ))
            }

        case "error":
            let errText = extractErrorMessage(from: obj) ?? "Claude Code 未知错误"
            let safeErr = redactSecrets(errText, secrets: secrets)
            state.setError(safeErr)
            try await onLog(AgentLogRecord(
                id: UUID().uuidString, timestamp: Date(), level: "error", category: "error",
                eventType: "session.error", threadID: threadID,
                summary: "错误：\(safeErr)", detail: redactSecrets(line, secrets: secrets)
            ))

        default:
            break
        }
    }

    private static func parseResultUsages(
        _ obj: [String: Any],
        fallbackModel: String,
        durationMs: Int,
        totalCost: Double?,
        calls: Int
    ) -> [AgentTurnUsage] {
        if let modelUsage = obj["modelUsage"] as? [String: Any], !modelUsage.isEmpty {
            var out: [AgentTurnUsage] = []
            for modelName in modelUsage.keys.sorted() {
                guard let dict = modelUsage[modelName] as? [String: Any] else { continue }
                let cost = (dict["costUSD"] as? NSNumber)?.doubleValue
                let u = parseUsageDict(dict, model: modelName, durationMs: durationMs, credits: cost, calls: calls)
                if u.hasReportedValues { out.append(u) }
            }
            if !out.isEmpty { return out }
        }
        if let usageObj = obj["usage"] as? [String: Any] {
            let u = parseUsageDict(usageObj, model: fallbackModel, durationMs: durationMs, credits: totalCost, calls: calls)
            if u.hasReportedValues { return [u] }
        }
        return []
    }

    private static func parseUsageDict(
        _ d: [String: Any],
        model: String,
        durationMs: Int,
        credits: Double?,
        calls: Int
    ) -> AgentTurnUsage {
        func intVal(_ keys: [String]) -> Int {
            for k in keys { if let n = d[k] as? NSNumber { return n.intValue } }
            return 0
        }
        return AgentTurnUsage(
            model: model,
            inputTokens: intVal(["input_tokens", "inputTokens"]),
            outputTokens: intVal(["output_tokens", "outputTokens"]),
            cacheReadTokens: intVal(["cache_read_input_tokens", "cacheReadInputTokens", "cacheReadTokens"]),
            cacheWriteTokens: intVal(["cache_creation_input_tokens", "cacheCreationInputTokens", "cacheWriteTokens"]),
            reasoningTokens: intVal(["reasoning_tokens", "reasoningTokens"]),
            credits: credits ?? 0,
            durationMs: durationMs,
            creditsReported: credits != nil,
            calls: calls
        )
    }

    private static func extractToolResultText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        if let blocks = content as? [[String: Any]] {
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        if let content, JSONSerialization.isValidJSONObject(content),
           let data = try? JSONSerialization.data(withJSONObject: content),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return ""
    }

    private static func extractErrorMessage(from obj: [String: Any]) -> String? {
        if let result = obj["result"] as? String, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return result
        }
        if let errors = obj["errors"] as? [String], !errors.isEmpty {
            return errors.joined(separator: "; ")
        }
        if let errDict = obj["error"] as? [String: Any],
           let msg = errDict["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let msg = obj["error"] as? String, !msg.isEmpty {
            return msg
        }
        if let msg = obj["message"] as? String, !msg.isEmpty {
            return msg
        }
        return nil
    }
}

private nonisolated final class ClaudeSessionIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    init(_ initial: String?) { self.value = initial }

    func get() -> String? {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set(_ next: String) {
        lock.lock(); defer { lock.unlock() }
        value = next
    }
}

private nonisolated final class ClaudeTurnAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var sessionID: String?
    private var model: String
    private var replyText = ""
    private var lastError: String?
    private var pendingThreadReplies: [String: Int64] = [:]
    private var repliedThreadIDs = Set<Int64>()
    private var authoritativeUsages: [AgentTurnUsage] = []
    private var fallbackUsages: [AgentTurnUsage] = []

    init(fallbackModel: String) {
        self.model = fallbackModel
    }

    var observedModel: String {
        lock.lock(); defer { lock.unlock() }
        return model
    }

    var currentReplyText: String {
        lock.lock(); defer { lock.unlock() }
        return replyText
    }

    func setSessionID(_ sid: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let isFirst = (sessionID == nil)
        sessionID = sid
        return isFirst
    }

    func setObservedModel(_ next: String) {
        lock.lock(); defer { lock.unlock() }
        model = next
    }

    func setReplyText(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        replyText = text
    }

    func setError(_ msg: String) {
        lock.lock(); defer { lock.unlock() }
        lastError = msg
    }

    func beginThreadReply(callID: String, threadID: Int64) {
        lock.lock(); defer { lock.unlock() }
        pendingThreadReplies[callID] = threadID
    }

    func completeThreadReply(callID: String, succeeded: Bool, result: Any?) {
        lock.lock(); defer { lock.unlock() }
        guard let requestedThreadID = pendingThreadReplies.removeValue(forKey: callID),
              succeeded, AgentThreadReplyResult.confirmedThreadID(result) == requestedThreadID else { return }
        repliedThreadIDs.insert(requestedThreadID)
    }

    func setAuthoritativeUsages(_ usages: [AgentTurnUsage]) {
        lock.lock(); defer { lock.unlock() }
        authoritativeUsages = usages
    }

    func addFallbackUsage(_ usage: AgentTurnUsage) {
        lock.lock(); defer { lock.unlock() }
        fallbackUsages.append(usage)
    }

    func snapshot(fallbackDurationMs: Int) -> (
        sessionID: String?,
        replyText: String,
        lastError: String?,
        repliedThreadIDs: Set<Int64>,
        usages: [AgentTurnUsage]
    ) {
        lock.lock(); defer { lock.unlock() }
        let usages: [AgentTurnUsage]
        if !authoritativeUsages.isEmpty {
            usages = authoritativeUsages
        } else if !fallbackUsages.isEmpty {
            usages = fallbackUsages.map { u in
                AgentTurnUsage(
                    model: u.model.isEmpty ? model : u.model,
                    inputTokens: u.inputTokens,
                    outputTokens: u.outputTokens,
                    cacheReadTokens: u.cacheReadTokens,
                    cacheWriteTokens: u.cacheWriteTokens,
                    reasoningTokens: u.reasoningTokens,
                    credits: u.credits,
                    durationMs: u.durationMs > 0 ? u.durationMs : fallbackDurationMs,
                    creditsReported: u.creditsReported,
                    calls: u.calls
                )
            }
        } else {
            usages = []
        }
        return (sessionID, replyText, lastError, repliedThreadIDs, usages)
    }
}
