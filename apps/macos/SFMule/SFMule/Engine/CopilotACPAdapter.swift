import Foundation

actor CopilotACPAdapter {
    private var running: [String: Set<Process>] = [:]

    func cancel(agentID: String) {
        for process in running.removeValue(forKey: agentID) ?? [] where process.isRunning {
            process.terminate()
        }
    }

    func runTurn(
        _ request: AgentTurnRequest,
        cliPath: String,
        prompt: String,
        resumeSessionID: String?,
        onSessionID: @escaping @Sendable (String) async throws -> Void,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        let mcpConfig: [String: Any] = ["mcpServers": ["sfmule": [
            "type": "http", "url": request.mcpEndpointURL,
            "headers": [
                "X-SFMule-Agent-Id": request.agent.id,
                "X-SFMule-Workspace-Id": request.workspaceID,
            ],
        ]]]
        let configData = try JSONSerialization.data(withJSONObject: mcpConfig)
        guard let config = String(data: configData, encoding: .utf8) else {
            throw StoreError.invalid("MCP 配置编码失败")
        }
        var args = [
            "--acp", "-C", request.workingDirectory.path,
            "--add-dir", request.agentHomeDirectory.path,
            "--additional-mcp-config", config,
            "--allow-all-mcp-server-instructions", "--allow-tool", "sfmule",
        ]
        let extensions = AgentExtensions(paths: request.workspacePaths)
        for plugin in extensions.installedPlugins(workspaceID: request.workspaceID, agentID: request.agent.id) {
            args += ["--plugin-dir", plugin.path.path]
        }
        args += try await extensions.mcpArguments(
            workspaceID: request.workspaceID, agentID: request.agent.id,
            enabled: request.config.enabledMcpServers
        )
        for tool in request.config.disabledTools { args += ["--excluded-tools", tool] }
        for directory in Set(request.attachmentPaths.prefix(6).map {
            URL(fileURLWithPath: $0).deletingLastPathComponent().path
        }).sorted() {
            args += ["--add-dir", directory]
        }
        let processEnv = try CopilotBYOKEnvironment.processEnvironment(for: request)
        let safeActivity: @Sendable (String) -> Void = { text in
            onActivity(CopilotBYOKEnvironment.redact(text, provider: request.customProvider))
        }
        let safeLog: @Sendable (AgentLogRecord) async throws -> Void = { record in
            try await onLog(CopilotBYOKEnvironment.redact(record, provider: request.customProvider))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = args
        process.currentDirectoryURL = request.workingDirectory
        process.environment = processEnv
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let wire = ACPWire(input: input.fileHandleForWriting, output: output.fileHandleForReading)
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { wire.appendError(chunk) }
        }
        process.terminationHandler = { _ in wire.finish() }
        running[request.agent.id, default: []].insert(process)
        defer {
            running[request.agent.id]?.remove(process)
            if process.isRunning { process.terminate() }
            wire.finish()
            errors.fileHandleForReading.readabilityHandler = nil
        }
        try Task.checkCancellation()
        try process.run()
        try wire.send(Self.request(1, "initialize", [
            "protocolVersion": 1,
            "clientInfo": ["name": "SFMule", "version": "1"],
            "clientCapabilities": ["_meta": ["github.com/copilot": ["interactive": true]]],
        ]))
        return try await exchange(
            wire: wire, request: request, prompt: prompt, resumeSessionID: resumeSessionID,
            onSessionID: onSessionID, onActivity: safeActivity, onLog: safeLog
        )
    }

    private static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    private func exchange(
        wire: ACPWire, request: AgentTurnRequest, prompt: String, resumeSessionID: String?,
        onSessionID: @escaping @Sendable (String) async throws -> Void,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        var sessionID = resumeSessionID
        var reply = ""
        var pendingThreadReplies: [String: Int64] = [:]
        var repliedThreadIDs = Set<Int64>()
        let started = Date()
        for await line in wire.lines {
            try Task.checkCancellation()
            guard let data = line.data(using: .utf8),
                  let message = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw StoreError.invalid("ACP 返回无效 JSON")
            }
            if let method = message["method"] as? String {
                if method == "session/request_permission" {
                    onActivity("等待主人批准操作…")
                    try await answerPermission(message, request: request, wire: wire, onLog: onLog)
                } else if method == "session/update",
                          let params = message["params"] as? [String: Any],
                          let update = params["update"] as? [String: Any] {
                    let event = update["sessionUpdate"] as? String ?? ""
                    switch event {
                    case "agent_message_chunk":
                        if let content = update["content"] as? [String: Any],
                           let text = content["text"] as? String { reply += text }
                    case "tool_call":
                        let title = update["title"] as? String ?? "工具"
                        let name = update["name"] as? String ?? ""
                        let input = (update["rawInput"] as? [String: Any])
                            ?? (update["input"] as? [String: Any]) ?? [:]
                        if name.contains("chat_reply_thread"),
                           let id = update["toolCallId"] as? String,
                           let threadID = (input["threadId"] as? NSNumber)?.int64Value {
                            pendingThreadReplies[id] = threadID
                        }
                        onActivity("正在执行 \(title.prefix(80))…")
                        try await onLog(Self.log(request.threadID, "tool", event, "调用工具：\(title)", line))
                    case "tool_call_update":
                        if let id = update["toolCallId"] as? String,
                           update["status"] as? String == "completed",
                           let targetThreadID = pendingThreadReplies.removeValue(forKey: id),
                           AgentThreadReplyResult.confirmedThreadID(update["rawOutput"] ?? update["content"]) == targetThreadID {
                            repliedThreadIDs.insert(targetThreadID)
                        }
                        try await onLog(Self.log(request.threadID, "tool", event, "工具状态更新", line))
                    default: break
                    }
                } else {
                    throw StoreError.invalid("ACP 请求未支持：\(method)")
                }
                continue
            }
            guard let id = message["id"] as? Int else { continue }
            if let error = message["error"] as? [String: Any] {
                let rawMessage = error["message"] as? String ?? "ACP 请求失败"
                throw StoreError.invalid(CopilotBYOKEnvironment.redact(rawMessage, provider: request.customProvider))
            }
            let result = message["result"] as? [String: Any] ?? [:]
            let resolvedModel = CopilotBYOKEnvironment.resolvedModel(for: request)
            switch id {
            case 1:
                var params: [String: Any] = ["cwd": request.workingDirectory.path, "mcpServers": []]
                if let sessionID { params["sessionId"] = sessionID }
                try wire.send(Self.request(2, sessionID == nil ? "session/new" : "session/load", params))
            case 2:
                if let sid = result["sessionId"] as? String { sessionID = sid }
                guard let sessionID else { throw StoreError.invalid("ACP 未返回会话 ID") }
                try await onSessionID(sessionID)
                try await onLog(Self.log(request.threadID, "lifecycle", "session.start",
                                         "会话\(resumeSessionID == nil ? "启动" : "恢复") (\(sessionID.prefix(8)))", nil))
                try wire.send(Self.request(3, "session/set_model", [
                    "sessionId": sessionID,
                    "modelId": resolvedModel,
                ]))
            case 3:
                guard let sessionID else { throw StoreError.invalid("ACP 会话丢失") }
                try wire.send(Self.request(4, "session/prompt", [
                    "sessionId": sessionID, "prompt": try Self.promptBlocks(prompt, request.attachmentPaths),
                ]))
            case 4:
                guard result["stopReason"] as? String == "end_turn" else {
                    throw StoreError.invalid("ACP 回合未正常完成：\(result["stopReason"] as? String ?? "未知原因")")
                }
                if !reply.isEmpty {
                    try await onLog(Self.log(request.threadID, "message", "assistant.message",
                                   "助手输出（\(reply.count) 字）：\(reply.prefix(140))", reply))
                }
                let usage = result["usage"] as? [String: Any] ?? [:]
                let tokensIn = (usage["inputTokens"] as? NSNumber)?.intValue ?? 0
                let tokensOut = (usage["outputTokens"] as? NSNumber)?.intValue ?? 0
                let recorded = AgentTurnUsage(
                    model: request.customProvider == nil ? request.config.model : resolvedModel,
                    inputTokens: tokensIn, outputTokens: tokensOut,
                    cacheReadTokens: (usage["cachedReadTokens"] as? NSNumber)?.intValue ?? 0,
                    cacheWriteTokens: (usage["cachedWriteTokens"] as? NSNumber)?.intValue ?? 0,
                    reasoningTokens: (usage["thoughtTokens"] as? NSNumber)?.intValue ?? 0,
                    credits: 0, durationMs: Int(Date().timeIntervalSince(started) * 1000)
                )
                return AgentTurnResult(replyText: reply, sessionID: sessionID,
                                       repliedThreadIDs: repliedThreadIDs, usages: [recorded])
            default: throw StoreError.invalid("ACP 收到未知响应 ID \(id)")
            }
        }
        try Task.checkCancellation()
        let errDetail = String(CopilotBYOKEnvironment.redact(wire.errorText, provider: request.customProvider).prefix(300))
        throw StoreError.invalid("ACP 连接提前关闭：\(errDetail)")
    }

    private func answerPermission(
        _ message: [String: Any], request: AgentTurnRequest, wire: ACPWire,
        onLog: @Sendable (AgentLogRecord) async throws -> Void
    ) async throws {
        guard let id = message["id"] as? Int,
              let params = message["params"] as? [String: Any],
              let tool = params["toolCall"] as? [String: Any],
              let supplied = params["options"] as? [[String: Any]] else {
            throw StoreError.invalid("ACP 权限请求格式无效")
        }
        let options = supplied.compactMap { option -> AgentPermissionOption? in
            guard let id = option["optionId"] as? String, let kind = option["kind"] as? String else { return nil }
            return AgentPermissionOption(id: id, kind: kind)
        }
        let title = tool["title"] as? String ?? "未命名操作"
        let detail = tool["rawInput"].flatMap {
            try? String(data: JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .fragmentsAllowed]), encoding: .utf8)
        } ?? ""
        try await onLog(Self.log(request.threadID, "permission", "permission.requested", "等待主人批准：\(title)", nil))
        let chosen = await request.requestPermission(AgentPermissionRequest(title: title, detail: detail, options: options))
        let outcome: [String: Any]
        if let chosen, options.contains(where: { $0.id == chosen }) {
            outcome = ["outcome": "selected", "optionId": chosen]
        } else if let reject = options.first(where: { $0.kind == "reject_once" }) {
            outcome = ["outcome": "selected", "optionId": reject.id]
        } else {
            outcome = ["outcome": "cancelled"]
        }
        try wire.send(["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]])
        try await onLog(Self.log(request.threadID, "permission", "permission.decided",
                       outcome["optionId"] as? String == options.first(where: { $0.kind == "allow_once" })?.id
                       ? "主人仅允许本次" : "主人拒绝操作", nil))
    }

    private static func promptBlocks(_ prompt: String, _ paths: [String]) throws -> [[String: Any]] {
        var blocks: [[String: Any]] = [["type": "text", "text": prompt]]
        for path in paths.prefix(6) {
            let url = URL(fileURLWithPath: path)
            let mime: String? = switch url.pathExtension.lowercased() {
            case "png": "image/png"
            case "jpg", "jpeg": "image/jpeg"
            case "webp": "image/webp"
            default: nil
            }
            if let mime {
                let data = try Data(contentsOf: url)
                blocks.append(["type": "image", "mimeType": mime, "data": data.base64EncodedString()])
            } else {
                blocks.append(["type": "resource_link", "uri": url.absoluteString, "name": url.lastPathComponent])
            }
        }
        return blocks
    }

    private static func log(_ threadID: Int64, _ category: String, _ type: String, _ summary: String, _ detail: String?) -> AgentLogRecord {
        AgentLogRecord(id: UUID().uuidString, timestamp: Date(), level: "info", category: category,
                       eventType: type, threadID: threadID, summary: summary, detail: detail)
    }
}
