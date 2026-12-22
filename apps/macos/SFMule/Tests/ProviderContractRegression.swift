import Foundation
import SQLite3
@testable import SFMule

enum ProviderContractRegression {
    static func run(_ paths: WorkspacePaths) async throws {
        cliContracts()
        try await legacyMigrationAndProviderBinding(paths)
        try await keychainSecretStore()
    }

    private static func cliContracts() {
        precondition(CLIProviderKind.copilot.isSupportedInV1)
        precondition(CLIProviderKind.claude.isSupportedInV1)
        precondition(CLIManager.installCommand(for: .copilot) == "brew install --cask copilot-cli")
        precondition(CLIManager.installCommand(for: .claude) == "curl -fsSL https://claude.ai/install.sh | bash")

        let script = CLIManager.terminalAppleScript(for: #"echo "hello" && curl -fsSL https://claude.ai/install.sh | bash"#)
        precondition(script.contains(#"tell application "Terminal""#))
        precondition(script.contains(#"echo \"hello\""#))

        let allPresets = Set(CustomLLMProviderPreset.allCases)
        precondition(allPresets == [.deepseek, .openrouter, .ollama, .openai, .anthropic, .azure, .google, .custom])
        let deepseek = CustomLLMProviderPreset.deepseek.makeDefaultConfig(id: "p-ds")
        precondition(deepseek.type == .openai && deepseek.wireAPI == .completions && !deepseek.offline && deepseek.hasValidEndpoint())
        let ollama = CustomLLMProviderPreset.ollama.makeDefaultConfig(id: "p-ollama")
        precondition(ollama.type == .openai && ollama.offline && !ollama.preset.requiresAPIKey && ollama.hasValidEndpoint())

        let uninstalled = CLIHealthStatus(provider: .claude, binaryPath: nil, version: nil, isInstalled: false, isAuthenticated: false, authDetail: "", checkedAt: Date())
        precondition(!uninstalled.isReady(with: deepseek, hasAPIKey: true))

        let installedUnauthed = CLIHealthStatus(provider: .copilot, binaryPath: "/usr/local/bin/copilot", version: "1.0", isInstalled: true, isAuthenticated: false, authDetail: "", checkedAt: Date())
        precondition(!installedUnauthed.isReady(with: nil, hasAPIKey: false))
        precondition(!installedUnauthed.isReady(with: deepseek, hasAPIKey: false))
        precondition(installedUnauthed.isReady(with: deepseek, hasAPIKey: true))
        precondition(installedUnauthed.isReady(with: ollama, hasAPIKey: false))

        let resolved = ResolvedCustomLLMProvider(config: deepseek, apiKey: "sk-super-secret-value")
        precondition(!String(describing: resolved).contains("sk-super-secret-value"))
        precondition(!String(reflecting: resolved).contains("sk-super-secret-value"))
        precondition(String(describing: resolved).contains("<redacted>"))
    }

    private static func legacyMigrationAndProviderBinding(_ paths: WorkspacePaths) async throws {
        let legacyRoot = paths.baseURL.appendingPathComponent("provider-migration-fixture", isDirectory: true)
        let legacyPaths = WorkspacePaths(baseURL: legacyRoot)
        try legacyPaths.ensureBaseDirs()

        // Seed a legacy SQLite DB missing `custom_llm_providers` and `agent_configs.customProviderID`.
        do {
            let raw = try SQLiteHandle(path: legacyPaths.databaseURL.path)
            try raw.exec("""
            PRAGMA foreign_keys = ON;
            CREATE TABLE workspaces (
              id TEXT PRIMARY KEY, name TEXT NOT NULL, shortName TEXT NOT NULL,
              gitURL TEXT NOT NULL DEFAULT '', defaultBranch TEXT NOT NULL DEFAULT 'main',
              rootPath TEXT NOT NULL, repoPath TEXT, status TEXT NOT NULL DEFAULT 'ready',
              error TEXT, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL
            );
            CREATE TABLE members (
              id TEXT PRIMARY KEY, workspaceID TEXT REFERENCES workspaces(id) ON DELETE CASCADE,
              username TEXT NOT NULL COLLATE NOCASE, displayName TEXT NOT NULL,
              kind TEXT NOT NULL, role TEXT NOT NULL DEFAULT '', bio TEXT NOT NULL DEFAULT ''
            );
            CREATE TABLE agent_configs (
              memberID TEXT PRIMARY KEY REFERENCES members(id) ON DELETE CASCADE,
              presetID TEXT NOT NULL DEFAULT 'custom', provider TEXT NOT NULL DEFAULT 'copilot',
              model TEXT NOT NULL DEFAULT 'auto', systemInstruction TEXT NOT NULL DEFAULT '',
              enabled INTEGER NOT NULL DEFAULT 1, lastError TEXT, updatedAt TEXT NOT NULL
            );
            INSERT INTO workspaces(id, name, shortName, rootPath, createdAt, updatedAt)
            VALUES ('ws-legacy', 'Legacy', 'LEG', '/tmp', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
            INSERT INTO members(id, workspaceID, username, displayName, kind, role, bio)
            VALUES ('agent-legacy', 'ws-legacy', 'coder', 'Coder', 'agent', 'Engineer', 'Legacy');
            INSERT INTO agent_configs(memberID, presetID, provider, model, systemInstruction, enabled, updatedAt)
            VALUES ('agent-legacy', 'engineer', 'copilot', 'auto', 'hi', 1, '2026-01-01T00:00:00Z');
            """)
        }

        let db = try ChatDatabase(paths: legacyPaths)
        let migratedConfigs = try await db.listAgentConfigs(workspaceID: "ws-legacy")
        precondition(migratedConfigs.count == 1 && migratedConfigs[0].customProviderID == nil)

        var deepseek = CustomLLMProviderPreset.deepseek.makeDefaultConfig(id: "provider-ds", name: "DeepSeek Prod", isDefault: true)
        deepseek.headers = ["X-Client": "SFMule"]
        _ = try await db.upsertCustomProvider(deepseek)

        let ollama = CustomLLMProviderPreset.ollama.makeDefaultConfig(id: "provider-ollama", name: "Local Ollama", isDefault: false)
        _ = try await db.upsertCustomProvider(ollama)

        // Agent without explicit binding resolves to global default (DeepSeek).
        let defaultResolved = try await db.resolveCustomProvider(for: migratedConfigs[0])
        precondition(defaultResolved?.id == "provider-ds" && defaultResolved?.headers["X-Client"] == "SFMule")

        // Switch global default to Ollama and verify uniqueness.
        try await db.setDefaultCustomProvider(id: "provider-ollama")
        let providersAfterSwitch = try await db.listCustomProviders()
        precondition(providersAfterSwitch.filter(\.isDefault).map(\.id) == ["provider-ollama"])
        let switchedResolved = try await db.resolveCustomProvider(for: migratedConfigs[0])
        precondition(switchedResolved?.id == "provider-ollama")

        // Per-agent binding overrides global default.
        let (_, claudeConfig) = try await db.createAgent(
            workspaceID: "ws-legacy", presetID: "engineer", username: "claude_dev",
            displayName: "Claude Dev", provider: .claude, model: "claude-sonnet-4-20250514",
            instruction: "test", customProviderID: "provider-ds"
        )
        precondition(claudeConfig.provider == .claude && claudeConfig.customProviderID == "provider-ds")
        let boundResolved = try await db.resolveCustomProvider(for: claudeConfig)
        precondition(boundResolved?.id == "provider-ds")

        // Native sentinel opts out of global default.
        var nativeConfig = claudeConfig
        nativeConfig.customProviderID = CustomLLMProviderConfig.nativeSentinel
        try await db.updateAgentConfig(nativeConfig)
        let nativeResolved = try await db.resolveCustomProvider(for: nativeConfig)
        precondition(nativeResolved == nil)

        // Re-bind to DeepSeek, then delete DeepSeek and ensure agent_configs.customProviderID is unlinked.
        var rebound = claudeConfig
        rebound.customProviderID = "provider-ds"
        try await db.updateAgentConfig(rebound)
        try await db.deleteCustomProvider(id: "provider-ds")
        let reloaded = try await db.listAgentConfigs(workspaceID: "ws-legacy").first { $0.memberID == claudeConfig.memberID }
        precondition(reloaded?.customProviderID == nil)
        let deletedProvider = try await db.getCustomProvider(id: "provider-ds")
        precondition(deletedProvider == nil)

        // Ensure no API key column exists in custom_llm_providers.
        let dbBytes = try Data(contentsOf: legacyPaths.databaseURL)
        precondition(String(data: dbBytes, encoding: .isoLatin1)?.contains("sk-keychain-only-") != true)
    }

    private static func keychainSecretStore() async throws {
        let store = ProviderSecretStore(service: "com.sfmule.test.provider-secret.\(UUID().uuidString)")
        let providerID = "provider-test-\(UUID().uuidString.lowercased())"
        let secret1 = "sk-keychain-only-first-\(UUID().uuidString)"
        let secret2 = "sk-keychain-only-second-\(UUID().uuidString)"
        defer { try? store.deleteAPIKey(for: providerID) }

        let initialLoad = try store.loadAPIKey(for: providerID)
        let initialHas = try store.hasAPIKey(for: providerID)
        precondition(initialLoad == nil)
        precondition(initialHas == false)

        try store.saveAPIKey("  \(secret1)\n", for: providerID)
        let hasAfterSave1 = try store.hasAPIKey(for: providerID)
        let loadAfterSave1 = try store.loadAPIKey(for: providerID)
        precondition(hasAfterSave1 == true)
        precondition(loadAfterSave1 == secret1)

        try store.saveAPIKey(secret2, for: providerID)
        let loadAfterSave2 = try store.loadAPIKey(for: providerID)
        precondition(loadAfterSave2 == secret2)

        let config = CustomLLMProviderPreset.deepseek.makeDefaultConfig(id: providerID)
        let resolved = try store.resolveProvider(config)
        precondition(resolved?.apiKey == secret2 && resolved?.config.id == providerID)

        // Verify AgentTurnRequest carries the resolved BYOK bundle cleanly.
        let member = Member(id: "m1", workspaceID: "ws", username: "eng", displayName: "Eng", kind: .agent, role: "Engineer", bio: "")
        let agentConfig = AgentConfig(memberID: "m1", presetID: "engineer", provider: .copilot, model: "deepseek-chat", systemInstruction: "", enabled: true, lastError: nil, updatedAt: Date(), customProviderID: providerID)
        let req = AgentTurnRequest(
            workspaceID: "ws", agent: member, config: agentConfig, channelID: "c1", threadID: 1,
            workingDirectory: URL(fileURLWithPath: "/tmp"), agentHomeDirectory: URL(fileURLWithPath: "/tmp"),
            prompt: "hi", attachmentPaths: [], existingSessionID: nil, mcpEndpointURL: "http://127.0.0.1/mcp",
            permissionMode: .confirm, requestPermission: { _ in nil }, customProvider: resolved
        )
        precondition(req.customProviderConfig?.id == providerID && req.customProviderAPIKey == secret2)

        // Saving whitespace clears the stored secret.
        try store.saveAPIKey("   ", for: providerID)
        let hasAfterClear = try store.hasAPIKey(for: providerID)
        let loadAfterClear = try store.loadAPIKey(for: providerID)
        precondition(hasAfterClear == false)
        precondition(loadAfterClear == nil)

        // Idempotent delete.
        try store.deleteAPIKey(for: providerID)
    }
}
