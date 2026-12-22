import Foundation
@testable import SFMule

@main struct CopilotBYOKRegression {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let paths = WorkspacePaths(baseURL: root)
        try paths.ensureBaseDirs()

        try testEnvironmentGeneration()
        try testNativeZeroContaminationUnit(paths)
        let fakeCLI = try writeFakeBYOKCLI(in: root)
        try await testCLIDualPathAndRedaction(paths, fakeCLI: fakeCLI.path)

        print("PASS: Copilot BYOK env generation (DeepSeek/OpenRouter/Ollama/Anthropic), CLI & ACP injection, native zero-contamination, and secret redaction")
    }

    private static func testEnvironmentGeneration() throws {
        // 1. DeepSeek
        let dsConfig = CustomLLMProviderPreset.deepseek.makeDefaultConfig(id: "p-ds", name: "DeepSeek")
        let dsResolved = ResolvedCustomLLMProvider(config: dsConfig, apiKey: "  sk-ds-live-secret-999 \n")
        let dsEnv = try CopilotBYOKEnvironment.environmentVariables(for: dsResolved, configuredModel: "gemini-4-neon")
        precondition(dsEnv["COPILOT_PROVIDER_TYPE"] == "openai")
        precondition(dsEnv["COPILOT_PROVIDER_BASE_URL"] == "https://api.deepseek.com/v1")
        precondition(dsEnv["COPILOT_PROVIDER_API_KEY"] == "sk-ds-live-secret-999")
        precondition(dsEnv["COPILOT_PROVIDER_WIRE_API"] == "completions")
        precondition(dsEnv["COPILOT_PROVIDER_WIRE_MODEL"] == "deepseek-chat")
        precondition(dsEnv["COPILOT_PROVIDER_HEADERS"] == nil)
        precondition(dsEnv["COPILOT_OFFLINE"] == nil)

        // 2. OpenRouter with custom headers
        var orConfig = CustomLLMProviderPreset.openrouter.makeDefaultConfig(id: "p-or", name: "OpenRouter")
        orConfig.headers = [
            "X-Title": "SFMule\nApp",
            "HTTP-Referer": "https://sfmule.app",
            "  ": "ignored",
        ]
        let orResolved = ResolvedCustomLLMProvider(config: orConfig, apiKey: "sk-or-secret-888")
        let orEnv = try CopilotBYOKEnvironment.environmentVariables(for: orResolved, configuredModel: "auto")
        precondition(orEnv["COPILOT_PROVIDER_TYPE"] == "openai")
        precondition(orEnv["COPILOT_PROVIDER_BASE_URL"] == "https://openrouter.ai/api/v1")
        precondition(orEnv["COPILOT_PROVIDER_API_KEY"] == "sk-or-secret-888")
        precondition(orEnv["COPILOT_PROVIDER_WIRE_API"] == "completions")
        precondition(orEnv["COPILOT_PROVIDER_WIRE_MODEL"] == "anthropic/claude-sonnet-4")
        precondition(orEnv["COPILOT_PROVIDER_HEADERS"] == "HTTP-Referer: https://sfmule.app\nX-Title: SFMule App")
        precondition(orEnv["COPILOT_OFFLINE"] == nil)

        // 3. Ollama (local, offline, no API key)
        let ollamaConfig = CustomLLMProviderPreset.ollama.makeDefaultConfig(id: "p-ollama", name: "Local Ollama")
        let ollamaResolved = ResolvedCustomLLMProvider(config: ollamaConfig, apiKey: nil)
        let ollamaEnv = try CopilotBYOKEnvironment.environmentVariables(for: ollamaResolved, configuredModel: "gemini-4-neon")
        precondition(ollamaEnv["COPILOT_PROVIDER_TYPE"] == "openai")
        precondition(ollamaEnv["COPILOT_PROVIDER_BASE_URL"] == "http://127.0.0.1:11434/v1")
        precondition(ollamaEnv["COPILOT_PROVIDER_API_KEY"] == nil)
        precondition(ollamaEnv["COPILOT_PROVIDER_WIRE_API"] == "completions")
        precondition(ollamaEnv["COPILOT_PROVIDER_WIRE_MODEL"] == "qwen2.5-coder:14b")
        precondition(ollamaEnv["COPILOT_OFFLINE"] == "true")

        // 4. Anthropic (no wire API by default)
        let antConfig = CustomLLMProviderPreset.anthropic.makeDefaultConfig(id: "p-ant", name: "Anthropic")
        let antResolved = ResolvedCustomLLMProvider(config: antConfig, apiKey: "sk-ant-secret-777")
        let antEnv = try CopilotBYOKEnvironment.environmentVariables(for: antResolved, configuredModel: "")
        precondition(antEnv["COPILOT_PROVIDER_TYPE"] == "anthropic")
        precondition(antEnv["COPILOT_PROVIDER_BASE_URL"] == "https://api.anthropic.com")
        precondition(antEnv["COPILOT_PROVIDER_API_KEY"] == "sk-ant-secret-777")
        precondition(antEnv["COPILOT_PROVIDER_WIRE_API"] == nil)
        precondition(antEnv["COPILOT_PROVIDER_WIRE_MODEL"] == "claude-sonnet-4-20250514")
        precondition(antEnv["COPILOT_OFFLINE"] == nil)

        // 5. Model priority: wireModel > non-auto config.model > preset default
        var noWireDS = dsConfig
        noWireDS.wireModel = ""
        let noWireResolved = ResolvedCustomLLMProvider(config: noWireDS, apiKey: "sk-test")
        precondition(CopilotBYOKEnvironment.resolvedModel(configuredModel: "deepseek-reasoner", provider: noWireResolved) == "deepseek-reasoner")
        precondition(CopilotBYOKEnvironment.resolvedModel(configuredModel: "auto", provider: noWireResolved) == "deepseek-chat")
        precondition(CopilotBYOKEnvironment.resolvedModel(configuredModel: "", provider: nil) == AgentModelCatalog.defaultModel)
        precondition(CopilotBYOKEnvironment.resolvedModel(configuredModel: "gpt-5.4", provider: nil) == "gpt-5.4")

        // 6. Invalid endpoint rejected cleanly
        var badConfig = CustomLLMProviderPreset.custom.makeDefaultConfig(id: "p-bad", name: "Broken")
        badConfig.baseURL = "ftp://invalid.local"
        do {
            _ = try CopilotBYOKEnvironment.environmentVariables(for: ResolvedCustomLLMProvider(config: badConfig, apiKey: "sk-x"))
            preconditionFailure("Expected invalid endpoint error")
        } catch {
            precondition(error.localizedDescription.contains("Broken"))
        }
    }

    private static func testNativeZeroContaminationUnit(_ paths: WorkspacePaths) throws {
        let workDir = paths.baseURL.appendingPathComponent("unit-native", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let req = makeRequest(paths: paths, workDir: workDir, model: "gemini-4-neon", permissionMode: .allowAll, customProvider: nil)
        let pollutedBase: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "COPILOT_PROVIDER_TYPE": "openai",
            "COPILOT_PROVIDER_BASE_URL": "https://stale.example.com/v1",
            "COPILOT_PROVIDER_API_KEY": "sk-stale-leaked",
            "COPILOT_PROVIDER_WIRE_API": "responses",
            "COPILOT_PROVIDER_WIRE_MODEL": "stale-model",
            "COPILOT_PROVIDER_HEADERS": "X-Stale: 1",
            "COPILOT_OFFLINE": "true",
        ]
        let cleanEnv = try CopilotBYOKEnvironment.processEnvironment(for: req, base: pollutedBase)
        for key in CopilotBYOKEnvironment.managedKeys {
            precondition(cleanEnv[key] == nil, "Native env leaked managed key: \(key)")
        }
        precondition(cleanEnv["COPILOT_PLUGIN_DIR_ONLY"] == "true")
    }

    private static func testCLIDualPathAndRedaction(_ paths: WorkspacePaths, fakeCLI: String) async throws {
        let adapter = CopilotCLIAdapter(cliPath: fakeCLI)

        // A. CLI path with DeepSeek BYOK
        let cliDSDir = paths.baseURL.appendingPathComponent("cli-deepseek", isDirectory: true)
        try FileManager.default.createDirectory(at: cliDSDir, withIntermediateDirectories: true)
        var dsConfig = CustomLLMProviderPreset.deepseek.makeDefaultConfig(id: "p-ds-cli", name: "DeepSeek CLI")
        dsConfig.wireModel = "deepseek-reasoner"
        let dsKey = "sk-deepseek-cli-secret-abc123"
        let cliDSReq = makeRequest(
            paths: paths, workDir: cliDSDir, model: "gemini-4-neon", permissionMode: .allowAll,
            customProvider: ResolvedCustomLLMProvider(config: dsConfig, apiKey: dsKey)
        )
        let cliDSResult = try await adapter.runTurn(cliDSReq, onActivity: { _ in }, onLog: { _ in })
        precondition(cliDSResult.replyText == "ok-byok-cli")
        let cliDSCapture = try readCapture(in: cliDSDir)
        precondition(cliDSCapture.env["COPILOT_PROVIDER_TYPE"] == "openai")
        precondition(cliDSCapture.env["COPILOT_PROVIDER_BASE_URL"] == "https://api.deepseek.com/v1")
        precondition(cliDSCapture.env["COPILOT_PROVIDER_API_KEY"] == dsKey)
        precondition(cliDSCapture.env["COPILOT_PROVIDER_WIRE_API"] == "completions")
        precondition(cliDSCapture.env["COPILOT_PROVIDER_WIRE_MODEL"] == "deepseek-reasoner")
        precondition(cliDSCapture.env["COPILOT_OFFLINE"] == nil)
        precondition(argumentValue(cliDSCapture.args, flag: "--model") == "deepseek-reasoner")

        // B. CLI path with Ollama BYOK (offline, no API key)
        let cliOllamaDir = paths.baseURL.appendingPathComponent("cli-ollama", isDirectory: true)
        try FileManager.default.createDirectory(at: cliOllamaDir, withIntermediateDirectories: true)
        let ollamaConfig = CustomLLMProviderPreset.ollama.makeDefaultConfig(id: "p-ollama-cli", name: "Ollama CLI")
        let cliOllamaReq = makeRequest(
            paths: paths, workDir: cliOllamaDir, model: "gemini-4-neon", permissionMode: .allowAll,
            customProvider: ResolvedCustomLLMProvider(config: ollamaConfig, apiKey: nil)
        )
        _ = try await adapter.runTurn(cliOllamaReq, onActivity: { _ in }, onLog: { _ in })
        let cliOllamaCapture = try readCapture(in: cliOllamaDir)
        precondition(cliOllamaCapture.env["COPILOT_PROVIDER_TYPE"] == "openai")
        precondition(cliOllamaCapture.env["COPILOT_PROVIDER_BASE_URL"] == "http://127.0.0.1:11434/v1")
        precondition(cliOllamaCapture.env["COPILOT_PROVIDER_API_KEY"] == nil)
        precondition(cliOllamaCapture.env["COPILOT_OFFLINE"] == "true")
        precondition(argumentValue(cliOllamaCapture.args, flag: "--model") == "qwen2.5-coder:14b")

        // C. ACP path with OpenRouter BYOK (confirm mode)
        let acpORDir = paths.baseURL.appendingPathComponent("acp-openrouter", isDirectory: true)
        try FileManager.default.createDirectory(at: acpORDir, withIntermediateDirectories: true)
        var orConfig = CustomLLMProviderPreset.openrouter.makeDefaultConfig(id: "p-or-acp", name: "OpenRouter ACP")
        orConfig.headers = ["HTTP-Referer": "https://sfmule.app", "X-Title": "SFMule"]
        let orKey = "sk-openrouter-acp-secret-xyz789"
        let acpORReq = makeRequest(
            paths: paths, workDir: acpORDir, model: "gemini-4-neon", permissionMode: .confirm,
            customProvider: ResolvedCustomLLMProvider(config: orConfig, apiKey: orKey)
        )
        let acpORResult = try await adapter.runTurn(acpORReq, onActivity: { _ in }, onLog: { _ in })
        precondition(acpORResult.replyText == "ok-byok-acp")
        precondition(acpORResult.usages.first?.model == "anthropic/claude-sonnet-4")
        let acpORCapture = try readCapture(in: acpORDir)
        precondition(acpORCapture.env["COPILOT_PROVIDER_TYPE"] == "openai")
        precondition(acpORCapture.env["COPILOT_PROVIDER_BASE_URL"] == "https://openrouter.ai/api/v1")
        precondition(acpORCapture.env["COPILOT_PROVIDER_API_KEY"] == orKey)
        precondition(acpORCapture.env["COPILOT_PROVIDER_WIRE_API"] == "completions")
        precondition(acpORCapture.env["COPILOT_PROVIDER_WIRE_MODEL"] == "anthropic/claude-sonnet-4")
        precondition(acpORCapture.env["COPILOT_PROVIDER_HEADERS"] == "HTTP-Referer: https://sfmule.app\nX-Title: SFMule")
        precondition(acpORCapture.setModelID == "anthropic/claude-sonnet-4")

        // D. Native CLI & ACP zero contamination
        let nativeCLIDir = paths.baseURL.appendingPathComponent("cli-native", isDirectory: true)
        try FileManager.default.createDirectory(at: nativeCLIDir, withIntermediateDirectories: true)
        let nativeCLIReq = makeRequest(paths: paths, workDir: nativeCLIDir, model: "gemini-4-neon", permissionMode: .allowAll, customProvider: nil)
        _ = try await adapter.runTurn(nativeCLIReq, onActivity: { _ in }, onLog: { _ in })
        let nativeCLICapture = try readCapture(in: nativeCLIDir)
        for key in CopilotBYOKEnvironment.managedKeys {
            precondition(nativeCLICapture.env[key] == nil, "Native CLI had unexpected env \(key)")
        }
        precondition(argumentValue(nativeCLICapture.args, flag: "--model") == "gemini-4-neon")

        let nativeACPDir = paths.baseURL.appendingPathComponent("acp-native", isDirectory: true)
        try FileManager.default.createDirectory(at: nativeACPDir, withIntermediateDirectories: true)
        let nativeACPReq = makeRequest(paths: paths, workDir: nativeACPDir, model: "gemini-4-neon", permissionMode: .confirm, customProvider: nil)
        _ = try await adapter.runTurn(nativeACPReq, onActivity: { _ in }, onLog: { _ in })
        let nativeACPCapture = try readCapture(in: nativeACPDir)
        for key in CopilotBYOKEnvironment.managedKeys {
            precondition(nativeACPCapture.env[key] == nil, "Native ACP had unexpected env \(key)")
        }
        precondition(nativeACPCapture.setModelID == "gemini-4-neon")

        // E. Secret redaction in CLI logs, activity stream, and thrown error
        let cliLeakDir = paths.baseURL.appendingPathComponent("cli-leak-error", isDirectory: true)
        try FileManager.default.createDirectory(at: cliLeakDir, withIntermediateDirectories: true)
        let leakKey = "sk-must-never-appear-in-logs-424242"
        var antConfig = CustomLLMProviderPreset.anthropic.makeDefaultConfig(id: "p-ant-leak", name: "Anthropic")
        antConfig.headers = ["X-Gateway-Token": "gw-secret-token-999999"]
        let leakReq = makeRequest(
            paths: paths, workDir: cliLeakDir, model: "claude-sonnet-4-20250514", permissionMode: .allowAll,
            customProvider: ResolvedCustomLLMProvider(config: antConfig, apiKey: leakKey)
        )
        let collector = EventCollector()
        do {
            _ = try await adapter.runTurn(
                leakReq,
                onActivity: { collector.addActivity($0) },
                onLog: { collector.addLog($0) }
            )
            preconditionFailure("Expected CLI leak error")
        } catch {
            let errMsg = error.localizedDescription
            precondition(!errMsg.contains(leakKey), "CLI error leaked API key: \(errMsg)")
            precondition(!errMsg.contains("gw-secret-token-999999"), "CLI error leaked header token: \(errMsg)")
            precondition(errMsg.contains(CopilotBYOKEnvironment.redactedPlaceholder))
        }
        let events = collector.snapshot()
        precondition(!events.activities.isEmpty && !events.logs.isEmpty)
        for activity in events.activities {
            precondition(!activity.contains(leakKey), "Activity leaked API key: \(activity)")
        }
        for log in events.logs {
            precondition(!log.summary.contains(leakKey), "Log summary leaked API key: \(log.summary)")
            precondition(!(log.detail ?? "").contains(leakKey), "Log detail leaked API key")
        }

        // F. Secret redaction in ACP JSON-RPC error
        let acpLeakDir = paths.baseURL.appendingPathComponent("acp-leak-error", isDirectory: true)
        try FileManager.default.createDirectory(at: acpLeakDir, withIntermediateDirectories: true)
        let acpLeakReq = makeRequest(
            paths: paths, workDir: acpLeakDir, model: "claude-sonnet-4-20250514", permissionMode: .confirm,
            customProvider: ResolvedCustomLLMProvider(config: antConfig, apiKey: leakKey)
        )
        do {
            _ = try await adapter.runTurn(acpLeakReq, onActivity: { _ in }, onLog: { _ in })
            preconditionFailure("Expected ACP leak error")
        } catch {
            let errMsg = error.localizedDescription
            precondition(!errMsg.contains(leakKey), "ACP error leaked API key: \(errMsg)")
            precondition(errMsg.contains(CopilotBYOKEnvironment.redactedPlaceholder))
        }
    }

    private static func makeRequest(
        paths: WorkspacePaths,
        workDir: URL,
        model: String,
        permissionMode: PermissionMode,
        customProvider: ResolvedCustomLLMProvider?
    ) -> AgentTurnRequest {
        let member = Member(id: "agent-byok", workspaceID: "ws-byok", username: "engineer", displayName: "Engineer", kind: .agent, role: "Engineer", bio: "")
        let config = AgentConfig(
            memberID: member.id, presetID: "engineer", provider: .copilot, model: model,
            systemInstruction: "", enabled: true, lastError: nil, updatedAt: Date(),
            customProviderID: customProvider?.config.id
        )
        let home = paths.agentHomeDir("ws-byok", agentID: member.id)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return AgentTurnRequest(
            workspaceID: "ws-byok", agent: member, config: config, channelID: "general", threadID: 610,
            workingDirectory: workDir, agentHomeDirectory: home, prompt: "hello", attachmentPaths: [],
            existingSessionID: nil, mcpEndpointURL: "http://127.0.0.1:19999/mcp",
            permissionMode: permissionMode, requestPermission: { _ in nil },
            customProvider: customProvider
        )
    }

    private struct Capture {
        let args: [String]
        let env: [String: String]
        let setModelID: String?
    }

    private static func readCapture(in dir: URL) throws -> Capture {
        let data = try Data(contentsOf: dir.appendingPathComponent("capture.json"))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        return Capture(
            args: obj["args"] as? [String] ?? [],
            env: obj["env"] as? [String: String] ?? [:],
            setModelID: obj["setModelId"] as? String
        )
    }

    private static func argumentValue(_ args: [String], flag: String) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func writeFakeBYOKCLI(in root: URL) throws -> URL {
        let script = """
        #!/usr/bin/python3
        import json
        import os
        import pathlib
        import sys

        args = sys.argv[1:]
        cwd = pathlib.Path(args[args.index("-C") + 1])
        mode = cwd.name
        byok_keys = [
            "COPILOT_PROVIDER_TYPE",
            "COPILOT_PROVIDER_BASE_URL",
            "COPILOT_PROVIDER_API_KEY",
            "COPILOT_PROVIDER_WIRE_API",
            "COPILOT_PROVIDER_WIRE_MODEL",
            "COPILOT_PROVIDER_HEADERS",
            "COPILOT_OFFLINE",
            "COPILOT_PLUGIN_DIR_ONLY",
        ]
        captured_env = {k: os.environ[k] for k in byok_keys if k in os.environ}
        capture = {"args": args, "env": captured_env, "setModelId": None}

        def save():
            (cwd / "capture.json").write_text(json.dumps(capture))

        if "--acp" in args:
            session = "byok-acp-session-1"
            for line in sys.stdin:
                msg = json.loads(line)
                method = msg.get("method")
                resp = {"jsonrpc": "2.0", "id": msg["id"], "result": {}}
                if method in ("session/new", "session/load"):
                    resp["result"] = {"sessionId": session}
                elif method == "session/set_model":
                    capture["setModelId"] = msg.get("params", {}).get("modelId")
                    save()
                    if mode == "acp-leak-error":
                        key = os.environ.get("COPILOT_PROVIDER_API_KEY", "")
                        resp = {"jsonrpc": "2.0", "id": msg["id"], "error": {"message": f"upstream 401 with key {key}"}}
                elif method == "session/prompt":
                    print(json.dumps({
                        "jsonrpc": "2.0", "method": "session/update",
                        "params": {"sessionId": session, "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": "ok-byok-acp"}
                        }}
                    }), flush=True)
                    resp["result"] = {"stopReason": "end_turn", "usage": {"inputTokens": 10, "outputTokens": 5}}
                print(json.dumps(resp), flush=True)
            save()
            sys.exit(0)

        save()
        def emit(kind, data):
            print(json.dumps({"type": kind, "data": data}), flush=True)

        emit("session.start", {"sessionId": "byok-cli-session-1"})
        if mode == "cli-leak-error":
            key = os.environ.get("COPILOT_PROVIDER_API_KEY", "")
            hdr = os.environ.get("COPILOT_PROVIDER_HEADERS", "")
            emit("tool.execution_start", {
                "toolCallId": "t1", "toolName": "http",
                "arguments": {"description": f"calling with {key}"}
            })
            emit("session.error", {"message": f"401 unauthorized for {key} and {hdr}"})
            sys.stderr.write(f"fatal auth failure: {key} {hdr}\\n")
            sys.exit(1)

        emit("assistant.message", {"content": "ok-byok-cli"})
        """
        let url = root.appendingPathComponent("FakeBYOKCopilot.py")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}

private nonisolated final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var activities: [String] = []
    private var logs: [AgentLogRecord] = []

    func addActivity(_ text: String) {
        lock.lock(); activities.append(text); lock.unlock()
    }

    func addLog(_ record: AgentLogRecord) {
        lock.lock(); logs.append(record); lock.unlock()
    }

    func snapshot() -> (activities: [String], logs: [AgentLogRecord]) {
        lock.lock(); defer { lock.unlock() }
        return (activities, logs)
    }
}
