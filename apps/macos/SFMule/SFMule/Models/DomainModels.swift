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
        case .confirm: return "安全确认模式（推荐）"
        case .allowAll: return "全放行模式（Allow All）"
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

nonisolated struct Workspace: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var shortName: String
    var gitURL: String
    var defaultBranch: String
    var rootPath: String
    var repoPath: String?
    var status: String
    var error: String?
    var createdAt: Date
    var updatedAt: Date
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
        ("view", "读取文件"), ("edit", "编辑文件"), ("create", "创建文件"),
        ("glob", "查找文件"), ("grep", "搜索内容"), ("bash", "运行命令"), ("skill", "调用 Skill"),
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
        AgentModelOption(id: "gemini-4-neon", label: "Gemini 4 Neon（默认 · 强推理/架构编码）"),
        AgentModelOption(id: "gemini-4-hydrogen", label: "Gemini 4 Hydrogen（均衡推理）"),
        AgentModelOption(id: "gemini-4-carbon", label: "Gemini 4 Carbon（高性价比）"),
        AgentModelOption(id: "gemini-4-argon", label: "Gemini 4 Argon（轻量省成本 · 适合协调/PM/汇总）"),
        AgentModelOption(id: "mai-code-2-flash", label: "MAI Code 2 Flash（极速轻量 · 适合简单任务）"),
        AgentModelOption(id: "mai-code-2", label: "MAI Code 2（代码专项）"),
        AgentModelOption(id: "grok-4.7", label: "Grok 4.7"),
        AgentModelOption(id: "gpt-6.2-sol", label: "GPT-6.2 Sol"),
        AgentModelOption(id: "gpt-6.1-sol", label: "GPT-6.1 Sol"),
        AgentModelOption(id: "gpt-5.3-codex", label: "GPT-5.3-Codex"),
        AgentModelOption(id: "auto", label: "Auto（由 Copilot 自动选择）"),
    ]

    static func contains(_ id: String) -> Bool {
        copilotOptions.contains(where: { $0.id == id })
    }
}

nonisolated struct AgentLiveState: Hashable, Sendable {
    var status: AgentRunStatus = .offline
    var activity: String = "未启动"
    var activeThreads: Int = 0
    var activePID: Int32?
    var lastError: String?
}
