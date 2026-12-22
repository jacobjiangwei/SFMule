import Foundation

actor CopilotCLIAdapter: AgentRuntimeAdapter {
    nonisolated let provider: CLIProviderKind = .copilot
    private var runningProcesses: [String: Set<Process>] = [:]
    private let acp = CopilotACPAdapter()
    private var turns: [String: [UUID: Task<AgentTurnResult, Error>]] = [:]
    private let cliPath: String?

    init(cliPath: String? = nil) { self.cliPath = cliPath }

    func cancel(agentID: String) async {
        for task in turns[agentID]?.values ?? [:].values { task.cancel() }
        for proc in runningProcesses.removeValue(forKey: agentID) ?? [] where proc.isRunning { proc.terminate() }
        await acp.cancel(agentID: agentID)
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
        guard let cliPath = cliPath ?? ShellRunner.findBinary("copilot") else {
            throw StoreError.invalid("未找到本机 copilot CLI，请先在「设置 → CLI 与登录」中检查安装。")
        }
        let sessionBox = SessionIDBox(request.existingSessionID)
        for attempt in 0...2 {
            try Task.checkCancellation()
            let promptText = attempt == 0 || sessionBox.get() == nil ? request.prompt : StreamRecoveryPolicy.resumePrompt
            let saveSession: @Sendable (String) async throws -> Void = { sessionID in
                try await request.onSessionID?(sessionID)
                sessionBox.set(sessionID)
            }
            do {
                if request.permissionMode == .confirm {
                    return try await acp.runTurn(
                        request, cliPath: cliPath, prompt: promptText,
                        resumeSessionID: sessionBox.get(), onSessionID: saveSession,
                        onActivity: onActivity, onLog: onLog
                    )
                }
                return try await invokeOnce(
                    cliPath: cliPath,
                    request: request,
                    prompt: promptText,
                    resumeSessionID: sessionBox.get(),
                    onSessionID: saveSession,
                    onActivity: onActivity,
                    onLog: onLog
                )
            } catch {
                try Task.checkCancellation()
                let msg = CopilotBYOKEnvironment.redact(error.localizedDescription, provider: request.customProvider)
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
        onSessionID: @escaping @Sendable (String) async throws -> Void,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        let mcpConfig: [String: Any] = [
            "mcpServers": [
                "sfmule": [
                    "type": "http",
                    "url": request.mcpEndpointURL,
                    "headers": [
                        "X-SFMule-Agent-Id": request.agent.id,
                        "X-SFMule-Workspace-Id": request.workspaceID,
                    ],
                ],
            ],
        ]
        let mcpJSON = (try? String(data: JSONSerialization.data(withJSONObject: mcpConfig), encoding: .utf8)) ?? "{}"
        let usageFile = FileManager.default.temporaryDirectory.appendingPathComponent("sfmule-usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: usageFile) }
        let resolvedModel = CopilotBYOKEnvironment.resolvedModel(for: request)
        let processEnv = try CopilotBYOKEnvironment.processEnvironment(for: request)
        let safeActivity: @Sendable (String) -> Void = { text in
            onActivity(CopilotBYOKEnvironment.redact(text, provider: request.customProvider))
        }
        let safeLog: @Sendable (AgentLogRecord) async throws -> Void = { record in
            try await onLog(CopilotBYOKEnvironment.redact(record, provider: request.customProvider))
        }
        var args = [
            "-p", prompt,
            "--output-format", "json",
            "--stream", "on",
            "--no-ask-user",
            "--model", resolvedModel,
            "-C", request.workingDirectory.path,
            "--add-dir", request.agentHomeDirectory.path,
            "--additional-mcp-config", mcpJSON,
            "--allow-all-mcp-server-instructions",
            "--usage-output-file", usageFile.path,
        ]
        args += Self.sessionArguments(resumeSessionID)
        if request.permissionMode == .allowAll {
            args.append("--allow-all")
        } else {
            args += ["--allow-tool", "sfmule"]
        }
        let extensions = AgentExtensions(paths: request.workspacePaths)
        for plugin in extensions.installedPlugins(workspaceID: request.workspaceID, agentID: request.agent.id) {
            args += ["--plugin-dir", plugin.path.path]
        }
        args += try await extensions.mcpArguments(
            workspaceID: request.workspaceID, agentID: request.agent.id,
            enabled: request.config.enabledMcpServers
        )
        for tool in request.config.disabledTools { args += ["--excluded-tools", tool] }
        for att in request.attachmentPaths.prefix(6) { args += ["--attachment", att] }

        let state = TurnAccumulator()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.arguments = args
        proc.currentDirectoryURL = request.workingDirectory
        proc.environment = processEnv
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
        for await line in output.lines {
            try Task.checkCancellation()
            try await Self.processJSONLine(line, threadID: request.threadID, state: state,
                                           onSessionID: onSessionID, onActivity: safeActivity, onLog: safeLog)
        }
        try Task.checkCancellation()
        let processResult = output.result()
        guard let exitCode = processResult.exitCode else { throw StoreError.invalid("CLI 未返回退出状态") }
        let elapsedMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
        let snap = state.snapshot()
        var usages = snap.usages
        if usages.isEmpty, let fileUsages = Self.parseUsageFile(usageFile, defaultModel: resolvedModel, fallbackDurationMs: elapsedMs) {
            usages = fileUsages
        }
        if let err = snap.lastError, !err.isEmpty {
            throw StoreError.invalid(CopilotBYOKEnvironment.redact(err, provider: request.customProvider))
        }
        if exitCode != 0 {
            let errText = processResult.stderr.isEmpty
                ? "copilot CLI 退出码 \(exitCode)"
                : String(CopilotBYOKEnvironment.redact(processResult.stderr, provider: request.customProvider).suffix(4_000))
            throw StoreError.invalid(errText)
        }
        return AgentTurnResult(replyText: snap.replyText, sessionID: snap.sessionID ?? resumeSessionID,
                               repliedThreadIDs: snap.repliedThreadIDs, usages: usages)
    }

    static func sessionArguments(_ sessionID: String?) -> [String] {
        if let sessionID, !sessionID.isEmpty { return ["--resume", sessionID] }
        return ["--trust-folder"]
    }

    private static func processJSONLine(
        _ line: String,
        threadID: Int64,
        state: TurnAccumulator,
        onSessionID: @Sendable (String) async throws -> Void,
        onActivity: @Sendable (String) -> Void,
        onLog: @Sendable (AgentLogRecord) async throws -> Void
    ) async throws {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }
        let payload = obj["data"] as? [String: Any] ?? [:]
        switch type {
        case "session.start":
            if let sid = payload["sessionId"] as? String {
                try await onSessionID(sid)
                state.setSessionID(sid)
                try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "info", category: "lifecycle", eventType: type, threadID: threadID, summary: "会话启动 (\(sid.prefix(8)))", detail: nil))
            }
        case "assistant.reasoning":
            let text = (payload["content"] as? String) ?? ""
            if !text.isEmpty {
                onActivity("正在思考…")
                try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "debug", category: "sdk", eventType: type, threadID: threadID, summary: "思考：\(text.prefix(160))", detail: text))
            }
        case "tool.execution_start":
            let name = (payload["mcpToolName"] as? String) ?? (payload["toolName"] as? String) ?? "tool"
            let args = (payload["arguments"] as? [String: Any]) ?? [:]
            if name.contains("chat_reply_thread"),
               let callID = payload["toolCallId"] as? String,
               let targetThreadID = (args["threadId"] as? NSNumber)?.int64Value {
                state.beginThreadReply(callID: callID, threadID: targetThreadID)
            }
            let target = (args["path"] as? String)?.split(separator: "/").last.map(String.init)
                ?? (args["description"] as? String)
                ?? (args["pattern"] as? String)
            onActivity(target.map { "正在执行 \(name) (\($0.prefix(32)))…" } ?? "正在执行 \(name)…")
            try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "info", category: "tool", eventType: type, threadID: threadID, summary: "调用工具：\(name)", detail: line))
        case "tool.execution_complete":
            let callID = (payload["toolCallId"] as? String) ?? ""
            let success = payload["success"] as? Bool == true
            let resultObj = (payload["result"] as? [String: Any]) ?? [:]
            state.completeThreadReply(callID: callID, succeeded: success, result: resultObj)
            let rawContent = (resultObj["detailedContent"] as? String) ?? (resultObj["content"] as? String) ?? ""
            let compact: [String: Any] = [
                "toolCallId": callID,
                "success": success,
                "content": String(rawContent.prefix(6000)),
            ]
            let detailJSON = (try? String(data: JSONSerialization.data(withJSONObject: compact), encoding: .utf8)) ?? "{}"
            try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: success ? "info" : "error", category: "tool", eventType: type, threadID: threadID, summary: success ? "工具完成" : "工具失败", detail: detailJSON))
        case "assistant.usage":
            let usage = AgentTurnUsage(
                model: (payload["modelDisplayName"] as? String) ?? (payload["model"] as? String) ?? "",
                inputTokens: (payload["inputTokens"] as? NSNumber)?.intValue ?? 0,
                outputTokens: (payload["outputTokens"] as? NSNumber)?.intValue ?? 0,
                cacheReadTokens: (payload["cacheReadTokens"] as? NSNumber)?.intValue ?? 0,
                cacheWriteTokens: (payload["cacheWriteTokens"] as? NSNumber)?.intValue ?? 0,
                reasoningTokens: (payload["reasoningTokens"] as? NSNumber)?.intValue ?? 0,
                credits: (payload["aiCredits"] as? NSNumber)?.doubleValue ?? 0,
                durationMs: (payload["duration"] as? NSNumber)?.intValue ?? 0,
                creditsReported: payload["aiCredits"] is NSNumber, calls: 1
            )
            state.addUsage(usage)
            try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "debug", category: "sdk", eventType: type, threadID: threadID, summary: "模型用量统计", detail: line))
        case "result":
            if state.snapshot().usages.isEmpty, let usageObj = obj["usage"] as? [String: Any] {
                let usage = AgentTurnUsage(
                    model: (usageObj["model"] as? String) ?? "",
                    inputTokens: (usageObj["inputTokens"] as? NSNumber)?.intValue ?? 0,
                    outputTokens: (usageObj["outputTokens"] as? NSNumber)?.intValue ?? 0,
                    cacheReadTokens: (usageObj["cacheReadTokens"] as? NSNumber)?.intValue ?? 0,
                    cacheWriteTokens: (usageObj["cacheWriteTokens"] as? NSNumber)?.intValue ?? 0,
                    reasoningTokens: (usageObj["reasoningTokens"] as? NSNumber)?.intValue ?? 0,
                    credits: (usageObj["aiCredits"] as? NSNumber)?.doubleValue ?? 0,
                    durationMs: (usageObj["totalApiDurationMs"] as? NSNumber)?.intValue ?? 0,
                    creditsReported: usageObj["aiCredits"] is NSNumber
                )
                if usage.hasReportedValues { state.addUsage(usage) }
            }
        case "assistant.message":
            let text = (payload["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty {
                state.setReplyText(text)
                try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "info", category: "message", eventType: type, threadID: threadID, summary: "助手输出（\(text.count) 字）：\(text.prefix(140))", detail: text))
            }
        case "session.error":
            let msg = (payload["message"] as? String) ?? "未知 SDK 错误"
            state.setError(msg)
            try await onLog(AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "error", category: "error", eventType: type, threadID: threadID, summary: "错误：\(msg)", detail: line))
        default:
            break
        }
    }
    private static func parseUsageFile(_ url: URL, defaultModel: String, fallbackDurationMs: Int) -> [AgentTurnUsage]? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func intVal(_ d: [String: Any], _ keys: [String]) -> Int {
            for k in keys { if let n = d[k] as? NSNumber { return n.intValue } }
            return 0
        }
        func dblVal(_ d: [String: Any], _ keys: [String]) -> Double? {
            for k in keys { if let n = d[k] as? NSNumber { return n.doubleValue } }
            return nil
        }
        var out: [AgentTurnUsage] = []
        if let models = root["models"] as? [String: Any] {
            for (modelName, val) in models {
                guard let d = val as? [String: Any] else { continue }
                let tok = (d["tokens"] as? [String: Any]) ?? d
                let credits = dblVal(d, ["aiCredits", "credits"])
                let u = AgentTurnUsage(
                    model: modelName,
                    inputTokens: intVal(tok, ["input", "inputTokens"]),
                    outputTokens: intVal(tok, ["output", "outputTokens"]),
                    cacheReadTokens: intVal(tok, ["cacheRead", "cacheReadTokens"]),
                    cacheWriteTokens: intVal(tok, ["cacheWrite", "cacheWriteTokens"]),
                    reasoningTokens: intVal(tok, ["reasoning", "reasoningTokens"]),
                    credits: credits ?? 0,
                    durationMs: intVal(d, ["durationMs", "apiDurationMs"]) > 0 ? intVal(d, ["durationMs", "apiDurationMs"]) : fallbackDurationMs,
                    creditsReported: credits != nil
                )
                if u.hasReportedValues { out.append(u) }
            }
        }
        if out.isEmpty {
            let tok = (root["tokens"] as? [String: Any]) ?? (root["totals"] as? [String: Any]) ?? root
            let credits = dblVal(root, ["aiCredits", "totalAiCredits", "credits"])
            let u = AgentTurnUsage(
                model: (root["model"] as? String) ?? defaultModel,
                inputTokens: intVal(tok, ["input", "inputTokens", "totalInputTokens"]),
                outputTokens: intVal(tok, ["output", "outputTokens", "totalOutputTokens"]),
                cacheReadTokens: intVal(tok, ["cacheRead", "cacheReadTokens"]),
                cacheWriteTokens: intVal(tok, ["cacheWrite", "cacheWriteTokens"]),
                reasoningTokens: intVal(tok, ["reasoning", "reasoningTokens"]),
                credits: credits ?? 0,
                durationMs: fallbackDurationMs, creditsReported: credits != nil
            )
            if u.hasReportedValues { out.append(u) }
        }
        return out.isEmpty ? nil : out
    }
}

private nonisolated final class SessionIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    init(_ initial: String?) { self.value = initial }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ next: String) { lock.lock(); value = next; lock.unlock() }
}

private nonisolated final class TurnAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var sessionID: String?
    private var replyText = ""
    private var lastError: String?
    private var pendingThreadReplies: [String: Int64] = [:]
    private var repliedThreadIDs = Set<Int64>()
    private var usages: [AgentTurnUsage] = []

    func setSessionID(_ sid: String) { lock.lock(); sessionID = sid; lock.unlock() }
    func setReplyText(_ text: String) { lock.lock(); replyText = text; lock.unlock() }
    func setError(_ msg: String) { lock.lock(); lastError = msg; lock.unlock() }
    func beginThreadReply(callID: String, threadID: Int64) {
        lock.lock(); pendingThreadReplies[callID] = threadID; lock.unlock()
    }
    func completeThreadReply(callID: String, succeeded: Bool, result: Any?) {
        lock.lock(); defer { lock.unlock() }
        guard let requestedThreadID = pendingThreadReplies.removeValue(forKey: callID),
              succeeded, AgentThreadReplyResult.confirmedThreadID(result) == requestedThreadID else { return }
        repliedThreadIDs.insert(requestedThreadID)
    }
    func addUsage(_ usage: AgentTurnUsage) { lock.lock(); usages.append(usage); lock.unlock() }

    func snapshot() -> (sessionID: String?, replyText: String, lastError: String?, repliedThreadIDs: Set<Int64>, usages: [AgentTurnUsage]) {
        lock.lock(); defer { lock.unlock() }
        return (sessionID, replyText, lastError, repliedThreadIDs, usages)
    }
}
