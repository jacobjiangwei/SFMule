import Foundation

nonisolated enum CLIProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case copilot
    case claude

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .copilot: return "GitHub Copilot CLI"
        case .claude: return "Claude Code CLI"
        }
    }

    var binaryName: String { rawValue }
    var isSupportedInV1: Bool { true }
    var supportsCustomProvider: Bool { true }

    var installCommand: String {
        switch self {
        case .copilot: return "brew install --cask copilot-cli"
        case .claude: return "curl -fsSL https://claude.ai/install.sh | bash"
        }
    }

    var loginCommand: String {
        switch self {
        case .copilot: return "copilot login --web-flow"
        case .claude: return "claude auth login"
        }
    }

    var docsURLString: String {
        switch self {
        case .copilot: return "https://docs.github.com/en/copilot/how-tos/copilot-cli"
        case .claude: return "https://docs.anthropic.com/en/docs/claude-code/overview"
        }
    }
}

nonisolated enum AgentRuntimeChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case copilotCLI
    case claudeCLI
    case copilotBYOK

    var id: String { rawValue }

    var title: String {
        switch self {
        case .copilotCLI: return "Copilot CLI"
        case .claudeCLI: return "Claude CLI"
        case .copilotBYOK: return "Copilot CLI + BYOK"
        }
    }

    var cliProvider: CLIProviderKind {
        switch self {
        case .copilotCLI, .copilotBYOK: return .copilot
        case .claudeCLI: return .claude
        }
    }

    var usesBYOK: Bool { self == .copilotBYOK }

    static func resolve(
        provider: CLIProviderKind,
        customProviderID: String?,
        hasDefaultCustomProvider: Bool
    ) -> AgentRuntimeChoice {
        if provider == .claude { return .claudeCLI }
        let trimmed = customProviderID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed == CustomLLMProviderConfig.nativeSentinel { return .copilotCLI }
        if !trimmed.isEmpty || hasDefaultCustomProvider { return .copilotBYOK }
        return .copilotCLI
    }
}

nonisolated enum CustomLLMProviderPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepseek
    case openrouter
    case ollama
    case openai
    case anthropic
    case azure
    case google
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .openrouter: return "OpenRouter"
        case .ollama: return "Ollama（本地）"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .azure: return "Azure OpenAI"
        case .google: return "Google Gemini"
        case .custom: return "自定义（Custom）"
        }
    }

    var defaultType: CustomLLMProviderType {
        switch self {
        case .deepseek, .openrouter, .ollama, .openai, .custom: return .openai
        case .anthropic: return .anthropic
        case .azure: return .azure
        case .google: return .google
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        case .azure: return ""
        case .google: return "https://generativelanguage.googleapis.com"
        case .custom: return ""
        }
    }

    var defaultWireAPI: CustomLLMWireAPI? {
        switch self {
        case .deepseek, .openrouter, .ollama, .openai: return .completions
        case .anthropic, .azure, .google, .custom: return nil
        }
    }

    var defaultWireModel: String {
        switch self {
        case .deepseek: return "deepseek-chat"
        case .openrouter: return "anthropic/claude-sonnet-4"
        case .ollama: return "qwen2.5-coder:14b"
        case .openai: return "gpt-4.1"
        case .anthropic: return "claude-sonnet-4-20250514"
        case .azure: return ""
        case .google: return "gemini-2.5-pro"
        case .custom: return ""
        }
    }

    var defaultOffline: Bool { self == .ollama }
    var requiresAPIKey: Bool { self != .ollama }

    func makeDefaultConfig(
        id: String = "provider-\(UUID().uuidString.lowercased())",
        name: String? = nil,
        isDefault: Bool = false,
        now: Date = Date()
    ) -> CustomLLMProviderConfig {
        CustomLLMProviderConfig(
            id: id,
            name: name ?? displayName,
            preset: self,
            type: defaultType,
            baseURL: defaultBaseURL,
            wireAPI: defaultWireAPI,
            wireModel: defaultWireModel,
            headers: [:],
            offline: defaultOffline,
            isDefault: isDefault,
            createdAt: now,
            updatedAt: now
        )
    }
}

nonisolated enum CustomLLMProviderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case openai
    case anthropic
    case azure
    case google

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openai: return "OpenAI Compatible"
        case .anthropic: return "Anthropic"
        case .azure: return "Azure OpenAI"
        case .google: return "Google Gemini"
        }
    }
}

nonisolated enum CustomLLMWireAPI: String, Codable, CaseIterable, Identifiable, Sendable {
    case completions
    case responses

    var id: String { rawValue }
}

nonisolated struct CustomLLMProviderConfig: Identifiable, Codable, Hashable, Sendable {
    /// Sentinel value for `AgentConfig.customProviderID` to force native CLI auth even when a global default custom provider exists.
    static let nativeSentinel = "__native__"

    let id: String
    var name: String
    var preset: CustomLLMProviderPreset
    var type: CustomLLMProviderType
    var baseURL: String
    var wireAPI: CustomLLMWireAPI?
    var wireModel: String
    var headers: [String: String]
    var offline: Bool
    var isDefault: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: String = "provider-\(UUID().uuidString.lowercased())",
        name: String,
        preset: CustomLLMProviderPreset = .custom,
        type: CustomLLMProviderType? = nil,
        baseURL: String? = nil,
        wireAPI: CustomLLMWireAPI? = nil,
        wireModel: String? = nil,
        headers: [String: String] = [:],
        offline: Bool? = nil,
        isDefault: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.preset = preset
        self.type = type ?? preset.defaultType
        self.baseURL = baseURL ?? preset.defaultBaseURL
        self.wireAPI = wireAPI ?? preset.defaultWireAPI
        self.wireModel = wireModel ?? preset.defaultWireModel
        self.headers = headers
        self.offline = offline ?? preset.defaultOffline
        self.isDefault = isDefault
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var trimmedBaseURL: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedWireModel: String {
        wireModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func hasValidEndpoint() -> Bool {
        let raw = trimmedBaseURL
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }
}

/// Runtime-only resolved BYOK bundle combining persisted metadata and the Keychain secret.
/// Intentionally not `Codable` and redacts `apiKey` in string descriptions.
nonisolated struct ResolvedCustomLLMProvider: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let config: CustomLLMProviderConfig
    let apiKey: String?

    var hasAPIKey: Bool {
        guard let apiKey else { return false }
        return !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var description: String {
        "ResolvedCustomLLMProvider(id: \(config.id), preset: \(config.preset.rawValue), type: \(config.type.rawValue), baseURL: \(config.trimmedBaseURL), apiKey: \(hasAPIKey ? "<redacted>" : "nil"))"
    }

    var debugDescription: String { description }
}

nonisolated enum PermissionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case allowAll
    case confirm

    static let defaultMode: PermissionMode = .allowAll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allowAll: return String(localized: "Allow all (recommended)")
        case .confirm: return String(localized: "Ask before running")
        }
    }
}

nonisolated enum MemberKind: String, Codable, Sendable {
    case human
    case agent
}

nonisolated enum AgentRunStatus: String, Codable, Sendable {
    case offline
    case online
    case working
    case recovering
    case error
}

nonisolated enum WorkspaceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case localFolder
    case gitWorktree

    var id: String { rawValue }

    var title: String {
        switch self {
        case .localFolder: return String(localized: "Local folder (direct on main, recommended)")
        case .gitWorktree: return String(localized: "Git branches (clone + worktree per thread)")
        }
    }
}

nonisolated struct Workspace: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var shortName: String
    var mode: WorkspaceMode
    var gitURL: String
    var defaultBranch: String
    var rootPath: String
    var repoPath: String?
    var status: String
    var error: String?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: String, name: String, shortName: String, mode: WorkspaceMode = .gitWorktree,
        gitURL: String, defaultBranch: String, rootPath: String, repoPath: String?,
        status: String, error: String?, createdAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.mode = mode
        self.gitURL = gitURL
        self.defaultBranch = defaultBranch
        self.rootPath = rootPath
        self.repoPath = repoPath
        self.status = status
        self.error = error
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        shortName = try c.decode(String.self, forKey: .shortName)
        mode = try c.decodeIfPresent(WorkspaceMode.self, forKey: .mode) ?? .gitWorktree
        gitURL = try c.decode(String.self, forKey: .gitURL)
        defaultBranch = try c.decode(String.self, forKey: .defaultBranch)
        rootPath = try c.decode(String.self, forKey: .rootPath)
        repoPath = try c.decodeIfPresent(String.self, forKey: .repoPath)
        status = try c.decode(String.self, forKey: .status)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    var isLocalFolder: Bool { mode == .localFolder }
    var workingDirectoryPath: String? { repoPath.flatMap { $0.isEmpty ? nil : $0 } }
    var usesWorktrees: Bool { mode == .gitWorktree && workingDirectoryPath != nil }
    var isConfigured: Bool { workingDirectoryPath != nil }
}

nonisolated struct Channel: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let workspaceID: String
    var name: String
    var topic: String
}

nonisolated struct Member: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let workspaceID: String?
    var username: String
    var displayName: String
    let kind: MemberKind
    var role: String
    var bio: String
}

nonisolated struct AgentConfig: Identifiable, Codable, Hashable, Sendable {
    var id: String { memberID }
    let memberID: String
    var presetID: String
    var provider: CLIProviderKind
    var model: String
    var systemInstruction: String
    var enabledMcpServers: [String] = []
    var disabledTools: [String] = []
    var enabled: Bool
    var lastError: String?
    var updatedAt: Date
    var customProviderID: String? = nil
}

nonisolated enum AgentToolCatalog {
    static let builtins: [(id: String, label: String)] = [
        ("view", String(localized: "Read files")), ("edit", String(localized: "Edit files")), ("create", String(localized: "Create files")),
        ("glob", String(localized: "Find files")), ("grep", String(localized: "Search content")), ("bash", String(localized: "Run commands")), ("skill", String(localized: "Use skills")),
    ]
}

nonisolated struct AgentModelOption: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
}

nonisolated enum AgentModelCatalog {
    static let defaultModel = "gemini-4-neon"
    static let defaultClaudeModel = "claude-sonnet-4-20250514"
    static let customSentinel = "__custom__"

    static let copilotOptions: [AgentModelOption] = [
        AgentModelOption(id: "gemini-4-neon", label: String(localized: "Gemini 4 Neon (default · reasoning and architecture)")),
        AgentModelOption(id: "gemini-4-hydrogen", label: String(localized: "Gemini 4 Hydrogen (balanced reasoning)")),
        AgentModelOption(id: "gemini-4-carbon", label: String(localized: "Gemini 4 Carbon (cost-efficient)")),
        AgentModelOption(id: "gemini-4-argon", label: String(localized: "Gemini 4 Argon (lightweight · planning and summaries)")),
        AgentModelOption(id: "mai-code-2-flash", label: String(localized: "MAI Code 2 Flash (fast · simple tasks)")),
        AgentModelOption(id: "mai-code-2", label: String(localized: "MAI Code 2 (coding)")),
        AgentModelOption(id: "grok-4.7", label: "Grok 4.7"),
        AgentModelOption(id: "gpt-6.2-sol", label: "GPT-6.2 Sol"),
        AgentModelOption(id: "gpt-6.1-sol", label: "GPT-6.1 Sol"),
        AgentModelOption(id: "gpt-5.3-codex", label: "GPT-5.3-Codex"),
        AgentModelOption(id: "auto", label: String(localized: "Auto (Copilot selects the model)")),
    ]

    static let claudeOptions: [AgentModelOption] = [
        AgentModelOption(id: "claude-sonnet-4-20250514", label: "Claude Sonnet 4 (default)"),
        AgentModelOption(id: "claude-opus-4-20250514", label: "Claude Opus 4"),
        AgentModelOption(id: "auto", label: String(localized: "Auto (CLI default model)")),
    ]

    static func options(for choice: AgentRuntimeChoice) -> [AgentModelOption] {
        switch choice {
        case .claudeCLI: return claudeOptions
        case .copilotCLI, .copilotBYOK: return copilotOptions
        }
    }

    static func defaultModel(for choice: AgentRuntimeChoice) -> String {
        switch choice {
        case .claudeCLI: return defaultClaudeModel
        case .copilotCLI, .copilotBYOK: return defaultModel
        }
    }

    static func contains(_ id: String, for choice: AgentRuntimeChoice = .copilotCLI) -> Bool {
        options(for: choice).contains(where: { $0.id == id })
    }
}

nonisolated struct AgentLiveState: Hashable, Sendable {
    var status: AgentRunStatus = .offline
    var activity: String = String(localized: "Not started")
    var activeThreads: Int = 0
    var activePID: Int32?
    var lastError: String?
}
