import Darwin
import Foundation
@testable import SFMule

@main struct ClaudeAdapterRegression {
    static let workspace = "ws-claude-fixture"

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fakeClaude = CommandLine.arguments[2]
        let paths = WorkspacePaths(baseURL: root)
        try paths.ensureBaseDirs()

        try await basicStreamAndMCPCleanup(paths, executable: fakeClaude)
        try await replyRouting(paths, executable: fakeClaude)
        try await permissionModesAndDisallowedTools(paths, executable: fakeClaude)
        try await sessionResumeAndRetry(paths, executable: fakeClaude)
        try await customProviderAndSecretRedaction(paths, executable: fakeClaude)
        try await cancellationAndProcessCleanup(paths, executable: fakeClaude)
        print("PASS: ClaudeCodeAdapter stream-json, session resume/retry, MCP config cleanup, permission modes, BYOK env injection/redaction, and cancel")
    }

    private struct InvocationTrace: Decodable {
        let args: [String]
        let pid: Int32
        let mcpPath: String?
        let mcpPayload: MCPPayload?
        let env: [String: String?]
    }

    private struct MCPPayload: Decodable {
        let mcpServers: [String: MCPServerEntry]
    }

    private struct MCPServerEntry: Decodable {
        let type: String
        let url: String
        let headers: [String: String]
    }

    private actor Probe {
        var sessionIDs: [String] = []
        var activities: [String] = []
        var logs: [AgentLogRecord] = []
        var cancelDate: Date?

        func recordSession(_ id: String) { sessionIDs.append(id) }
        func recordActivity(_ text: String) { activities.append(text) }
        func recordLog(_ rec: AgentLogRecord) { logs.append(rec) }
        func markCancel() { cancelDate = Date() }
    }

    private static func makeRequest(
        _ paths: WorkspacePaths,
        mode: String,
        prompt: String = "implement claude adapter",
        existingSessionID: String? = nil,
        permissionMode: PermissionMode = .allowAll,
        model: String = "claude-sonnet-4-20250514",
        disabledTools: [String] = [],
        customProvider: ResolvedCustomLLMProvider? = nil,
        onSessionID: (@Sendable (String) async throws -> Void)? = nil
    ) throws -> AgentTurnRequest {
        let dir = paths.baseURL.appendingPathComponent("claude-runtime/\(mode)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let agentHome = paths.agentHomeDir(workspace, agentID: "agent-claude")
        try FileManager.default.createDirectory(at: agentHome, withIntermediateDirectories: true)
        let member = Member(
            id: "agent-claude", workspaceID: workspace, username: "claude_eng",
            displayName: "Claude Engineer", kind: .agent, role: "Engineer", bio: ""
        )
        let config = AgentConfig(
            memberID: member.id, presetID: "engineer", provider: .claude,
            model: model, systemInstruction: "", enabledMcpServers: [],
            disabledTools: disabledTools, enabled: true, lastError: nil, updatedAt: Date()
        )
        return AgentTurnRequest(
            workspaceID: workspace, agent: member, config: config,
            channelID: "general", threadID: 6,
            workingDirectory: dir, agentHomeDirectory: agentHome,
            prompt: prompt, attachmentPaths: [],
            existingSessionID: existingSessionID,
            mcpEndpointURL: "http://127.0.0.1:4175/mcp",
            permissionMode: permissionMode,
            requestPermission: { _ in nil },
            onSessionID: onSessionID,
            customProvider: customProvider
        )
    }

    private static func loadTraces(_ request: AgentTurnRequest) throws -> [InvocationTrace] {
        let file = request.workingDirectory.appendingPathComponent("invocations.jsonl")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        return try lines.map { try JSONDecoder().decode(InvocationTrace.self, from: Data($0.utf8)) }
    }

    private static func basicStreamAndMCPCleanup(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = ClaudeCodeAdapter(cliPath: executable)
        precondition(adapter.provider == .claude)
        let probe = Probe()
        let req = try makeRequest(paths, mode: "basic", onSessionID: { sid in await probe.recordSession(sid) })
        let result = try await adapter.runTurn(
            req,
            onActivity: { text in Task { await probe.recordActivity(text) } },
            onLog: { rec in await probe.recordLog(rec) }
        )

        precondition(result.sessionID == "claude-sess-7b9d4c21", "Missing session ID from stream-json")
        precondition(result.replyText == "fixture claude reply", "Unexpected reply text: \(result.replyText)")
        precondition(result.repliedThreadIDs.contains(6), "Expected current thread 6 to be marked replied")
        precondition(result.usages.count == 1, "Expected 1 usage entry")
        let usage = result.usages[0]
        precondition(usage.model == "claude-sonnet-4-20250514")
        precondition(usage.inputTokens == 320 && usage.outputTokens == 88)
        precondition(usage.cacheReadTokens == 64 && usage.cacheWriteTokens == 16)
        precondition(usage.creditsReported && abs(usage.credits - 0.0125) < 0.0001)
        precondition(usage.durationMs == 820)

        let sessionIDs = await probe.sessionIDs
        precondition(sessionIDs == ["claude-sess-7b9d4c21"], "onSessionID should fire once with session_id")
        let logs = await probe.logs
        let eventTypes = Set(logs.map(\.eventType))
        for expected in ["session.start", "assistant.reasoning", "tool.execution_start", "tool.execution_complete", "assistant.message", "assistant.usage"] {
            precondition(eventTypes.contains(expected), "Missing expected log eventType: \(expected)")
        }

        let traces = try loadTraces(req)
        precondition(traces.count == 1)
        let trace = traces[0]
        precondition(trace.args.contains("-p") && trace.args.contains("--output-format") && trace.args.contains("stream-json") && trace.args.contains("--verbose"))
        precondition(trace.args.contains("--dangerously-skip-permissions"))
        precondition(Array(trace.args.suffix(2)) == ["--", "implement claude adapter"], "Prompt must be placed after `--` at tail of args")

        // Verify a prompt starting with `-` is safely isolated after `--`, and systemPrompt uses `--append-system-prompt` + skip MCP instructions header.
        var dashReq = try makeRequest(paths, mode: "dash-prompt", prompt: "- leading dash item\n--not-a-flag")
        dashReq.systemPrompt = "SFMule System Protocol"
        _ = try await adapter.runTurn(dashReq, onActivity: { _ in }, onLog: { _ in })
        let dashTrace = try loadTraces(dashReq)[0]
        precondition(Array(dashTrace.args.suffix(2)) == ["--", "- leading dash item\n--not-a-flag"], "Dash-prefixed prompt must follow `--`")
        if let sysIdx = dashTrace.args.firstIndex(of: "--append-system-prompt") {
            precondition(dashTrace.args[sysIdx + 1] == "SFMule System Protocol", "Unexpected --append-system-prompt payload")
        } else {
            preconditionFailure("Missing --append-system-prompt when systemPrompt is set")
        }
        precondition(dashTrace.mcpPayload?.mcpServers["sfmule"]?.headers["X-SFMule-Skip-Instructions"] == "1",
                     "Claude MCP config must set X-SFMule-Skip-Instructions: 1 when --append-system-prompt is passed")
        let mcp = try XCTUnwrapLike(trace.mcpPayload?.mcpServers["sfmule"])
        precondition(mcp.type == "http" && mcp.url == "http://127.0.0.1:4175/mcp")
        precondition(mcp.headers["X-SFMule-Agent-Id"] == "agent-claude")
        precondition(mcp.headers["X-SFMule-Workspace-Id"] == workspace)
        let mcpPath = try XCTUnwrapLike(trace.mcpPath)
        precondition(!FileManager.default.fileExists(atPath: mcpPath), "Temporary MCP config file was not cleaned up")
    }

    private static func replyRouting(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = ClaudeCodeAdapter(cliPath: executable)
        for (mode, expectedCurrentThread) in [
            ("reply-current-thread", true),
            ("reply-cross-thread", false),
            ("reply-failed", false),
        ] {
            let req = try makeRequest(paths, mode: mode)
            let result = try await adapter.runTurn(req, onActivity: { _ in }, onLog: { _ in })
            precondition(result.repliedThreadIDs.contains(6) == expectedCurrentThread,
                         "Reply routing mismatch for \(mode)")
        }
    }

    private static func permissionModesAndDisallowedTools(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = ClaudeCodeAdapter(cliPath: executable)
        let safeReq = try makeRequest(
            paths, mode: "safe-mode", permissionMode: .confirm, disabledTools: ["Bash", "WebFetch"]
        )
        _ = try await adapter.runTurn(safeReq, onActivity: { _ in }, onLog: { _ in })
        let safeTrace = try loadTraces(safeReq)[0]
        precondition(!safeTrace.args.contains("--dangerously-skip-permissions"), "Confirm mode must not bypass permissions")
        precondition(safeTrace.args.contains("--permission-mode") && safeTrace.args.contains("dontAsk"))
        precondition(safeTrace.args.contains("--allowedTools") && safeTrace.args.contains("mcp__sfmule__*"))
        precondition(safeTrace.args.contains("--disallowedTools") && safeTrace.args.contains("Bash,WebFetch"))
    }

    private static func sessionResumeAndRetry(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = ClaudeCodeAdapter(cliPath: executable)
        let resumedReq = try makeRequest(paths, mode: "explicit-resume", existingSessionID: "sess-prev-001")
        _ = try await adapter.runTurn(resumedReq, onActivity: { _ in }, onLog: { _ in })
        let resumedTrace = try loadTraces(resumedReq)[0]
        if let idx = resumedTrace.args.firstIndex(of: "--resume") {
            precondition(resumedTrace.args[idx + 1] == "sess-prev-001")
        } else {
            preconditionFailure("Expected --resume flag for existing session")
        }

        let retryReq = try makeRequest(paths, mode: "retry")
        let retryResult = try await adapter.runTurn(retryReq, onActivity: { _ in }, onLog: { _ in })
        precondition(retryResult.replyText == "fixture claude reply")
        let retryTraces = try loadTraces(retryReq)
        precondition(retryTraces.count == 2, "Expected 2 attempts for stream interruption retry")
        precondition(!retryTraces[0].args.contains("--resume"))
        precondition(retryTraces[1].args.contains("--resume") && retryTraces[1].args.contains("claude-sess-7b9d4c21"))
        precondition(retryTraces[1].args.contains(StreamRecoveryPolicy.resumePrompt))

        let permReq = try makeRequest(paths, mode: "permanent")
        do {
            _ = try await adapter.runTurn(permReq, onActivity: { _ in }, onLog: { _ in })
            preconditionFailure("Expected permanent error to throw")
        } catch {}
        let permTraces = try loadTraces(permReq)
        precondition(permTraces.count == 1, "Permanent error should not retry")
        if let mcpPath = permTraces[0].mcpPath {
            precondition(!FileManager.default.fileExists(atPath: mcpPath), "Temp MCP config must be cleaned up on error")
        }
    }

    private static func customProviderAndSecretRedaction(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = ClaudeCodeAdapter(cliPath: executable)

        // 1. Official login mode does not inject ANTHROPIC_BASE_URL / ANTHROPIC_API_KEY
        let nativeReq = try makeRequest(paths, mode: "official-login", customProvider: nil)
        _ = try await adapter.runTurn(nativeReq, onActivity: { _ in }, onLog: { _ in })
        let nativeEnv = try loadTraces(nativeReq)[0].env
        if ProcessInfo.processInfo.environment["ANTHROPIC_BASE_URL"] == nil {
            precondition((nativeEnv["ANTHROPIC_BASE_URL"] ?? nil) == nil)
        }
        if ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] == nil {
            precondition((nativeEnv["ANTHROPIC_API_KEY"] ?? nil) == nil)
        }

        // 2. DeepSeek Anthropic-compatible custom provider injects env vars and model
        var dsConfig = CustomLLMProviderPreset.deepseek.makeDefaultConfig(id: "p-deepseek", name: "DeepSeek Anthropic")
        dsConfig.baseURL = "https://api.deepseek.com/anthropic"
        dsConfig.wireModel = "deepseek-chat"
        dsConfig.headers = [
            "X-Client": "SFMule",
            "X-Custom-Token": "tok-secret-header-999",
        ]
        let secretKey = "sk-deepseek-super-secret-12345"
        let resolved = ResolvedCustomLLMProvider(config: dsConfig, apiKey: secretKey)

        let byokReq = try makeRequest(paths, mode: "byok-deepseek", model: "auto", customProvider: resolved)
        _ = try await adapter.runTurn(byokReq, onActivity: { _ in }, onLog: { _ in })
        let byokTrace = try loadTraces(byokReq)[0]
        precondition(byokTrace.env["ANTHROPIC_BASE_URL"] == "https://api.deepseek.com/anthropic")
        precondition(byokTrace.env["ANTHROPIC_API_KEY"] == secretKey)
        precondition(byokTrace.env["ANTHROPIC_MODEL"] == "deepseek-chat")
        precondition(byokTrace.env["ANTHROPIC_SMALL_FAST_MODEL"] == "deepseek-chat")
        precondition(byokTrace.env["ANTHROPIC_CUSTOM_HEADERS"] == "X-Client: SFMule\nX-Custom-Token: tok-secret-header-999")
        precondition(byokTrace.args.contains("--model") && byokTrace.args.contains("deepseek-chat"))

        // 3. Secret redaction across stderr errors, result errors, logs, and activity
        for leakMode in ["secret-leak-stderr", "secret-leak-result"] {
            let probe = Probe()
            let leakReq = try makeRequest(paths, mode: leakMode, customProvider: resolved)
            do {
                _ = try await adapter.runTurn(
                    leakReq,
                    onActivity: { text in Task { await probe.recordActivity(text) } },
                    onLog: { rec in await probe.recordLog(rec) }
                )
                preconditionFailure("Expected \(leakMode) to fail")
            } catch {
                let errMsg = error.localizedDescription
                precondition(!errMsg.contains(secretKey), "API key leaked in thrown error (\(leakMode)): \(errMsg)")
                precondition(!errMsg.contains("tok-secret-header-999"), "Sensitive header leaked in thrown error (\(leakMode)): \(errMsg)")
                precondition(errMsg.contains("<redacted>"), "Expected redaction marker in thrown error (\(leakMode))")
            }
            let logs = await probe.logs
            for rec in logs {
                precondition(!rec.summary.contains(secretKey) && !(rec.detail?.contains(secretKey) ?? false),
                             "API key leaked in log record (\(leakMode))")
                precondition(!rec.summary.contains("tok-secret-header-999") && !(rec.detail?.contains("tok-secret-header-999") ?? false),
                             "Sensitive header leaked in log record (\(leakMode))")
            }
            let activities = await probe.activities
            for act in activities {
                precondition(!act.contains(secretKey) && !act.contains("tok-secret-header-999"),
                             "Secret leaked in activity (\(leakMode))")
            }
        }

        // 4. Validation errors for invalid custom provider
        var badURLConfig = dsConfig
        badURLConfig.baseURL = "not-a-valid-url"
        let badURLReq = try makeRequest(paths, mode: "bad-url", customProvider: ResolvedCustomLLMProvider(config: badURLConfig, apiKey: secretKey))
        do {
            _ = try await adapter.runTurn(badURLReq, onActivity: { _ in }, onLog: { _ in })
            preconditionFailure("Expected invalid URL to throw")
        } catch {}

        let missingKeyReq = try makeRequest(paths, mode: "missing-key", customProvider: ResolvedCustomLLMProvider(config: dsConfig, apiKey: nil))
        do {
            _ = try await adapter.runTurn(missingKeyReq, onActivity: { _ in }, onLog: { _ in })
            preconditionFailure("Expected missing API key to throw")
        } catch {}
    }

    private static func cancellationAndProcessCleanup(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = ClaudeCodeAdapter(cliPath: executable)
        let probe = Probe()
        let req = try makeRequest(paths, mode: "running")
        do {
            _ = try await adapter.runTurn(req, onActivity: { _ in }, onLog: { rec in
                if rec.eventType == "session.start" {
                    await probe.markCancel()
                    await adapter.cancel(agentID: req.agent.id)
                }
            })
            preconditionFailure("Cancel did not terminate active Claude process")
        } catch is CancellationError {}

        let canceledAt = try XCTUnwrapLike(await probe.cancelDate)
        precondition(Date().timeIntervalSince(canceledAt) < 3, "Cancel took too long")

        let traces = try loadTraces(req)
        precondition(traces.count == 1)
        if let mcpPath = traces[0].mcpPath {
            precondition(!FileManager.default.fileExists(atPath: mcpPath), "Temp MCP config was not cleaned up on cancel")
        }
        try await Task.sleep(for: .milliseconds(200))
        let alive = kill(traces[0].pid, 0) == 0
        precondition(!alive, "Child Claude process \(traces[0].pid) is still running after cancel")
    }

    private static func XCTUnwrapLike<T>(_ value: T?) throws -> T {
        guard let value else { throw StoreError.invalid("Unexpected nil in regression assertion") }
        return value
    }
}
