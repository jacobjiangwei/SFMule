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
    var isSupportedInV1: Bool { self == .copilot }
}

nonisolated enum PermissionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case confirm
    case allowAll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .confirm: return String(localized: "Ask before running (recommended)")
        case .allowAll: return String(localized: "Allow all")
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
    case gitWorktree
    case localFolder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gitWorktree: return String(localized: "Git repository (clone + worktrees)")
        case .localFolder: return String(localized: "Local folder (no worktrees)")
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

    static func contains(_ id: String) -> Bool {
        copilotOptions.contains(where: { $0.id == id })
    }
}

nonisolated struct AgentLiveState: Hashable, Sendable {
    var status: AgentRunStatus = .offline
    var activity: String = String(localized: "Not started")
    var activeThreads: Int = 0
    var activePID: Int32?
    var lastError: String?
}
