import Foundation

nonisolated struct MessageAttachment: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let mimeType: String
    let size: Int
    let localPath: String
}

nonisolated struct ThreadPreview: Codable, Hashable, Sendable {
    let participantIDs: [String]
    let lastReplyAt: Date
}

nonisolated struct ThreadWorktree: Identifiable, Codable, Hashable, Sendable {
    var id: Int64 { threadID }
    let threadID: Int64
    let workspaceID: String
    let channelID: String
    var branch: String
    var baseBranch: String
    var worktreePath: String
    var status: String
    var error: String?
    var prNumber: Int?
    var prURL: String?
    var prState: String?
    var updatedAt: Date
}

nonisolated struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    let id: Int64
    let channelID: String
    let threadID: Int64?
    let replyToID: Int64?
    let authorID: String
    let body: String
    let mentions: [String]
    let attachments: [MessageAttachment]
    let createdAt: Date
    let clientID: String
    var replyCount: Int
    var threadPreview: ThreadPreview?
    var worktree: ThreadWorktree?
}

nonisolated struct MessagePage: Codable, Sendable {
    let messages: [ChatMessage]
    let hasMore: Bool
}

nonisolated struct ThreadMeta: Identifiable, Codable, Hashable, Sendable {
    var id: Int64 { threadID }
    let threadID: Int64
    let workspaceID: String
    var parentThreadID: Int64?
    var status: String
    var planFilePath: String?
    var completedAt: Date?
    var updatedAt: Date

    var isCompleted: Bool { status == "completed" }
}

nonisolated struct ThreadInboxItem: Identifiable, Codable, Hashable, Sendable {
    var id: Int64 { root.id }
    var root: ChatMessage
    let latestMessageID: Int64
    let latestActivityAt: Date
    let latestAuthorID: String
    let latestSnippet: String
    let participantIDs: [String]
    var hasUnread: Bool
    var hasUnreadMention: Bool
    var hasAnyMention: Bool
    var parentThreadID: Int64? = nil
    var isCompleted: Bool = false
    var planFilePath: String? = nil
}

nonisolated struct ThreadInboxPage: Codable, Sendable {
    let threads: [ThreadInboxItem]
    let hasMore: Bool
}

nonisolated struct MentionItem: Identifiable, Codable, Hashable, Sendable {
    var id: Int64 { message.id }
    let message: ChatMessage
    let root: ChatMessage
    let channelName: String
    var unread: Bool
    var replied: Bool
}

nonisolated struct AgentLogRecord: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let timestamp: Date
    let level: String
    let category: String
    let eventType: String
    let threadID: Int64?
    let summary: String
    let detail: String?
    var sessionID: String? = nil
    var turnID: String? = nil
    var fileOffset: UInt64? = nil
}

nonisolated struct StoredEvent: Codable, Sendable {
    let seq: Int64
    let workspaceID: String?
    let type: String
    let payloadJSON: String
}

nonisolated struct AgentUsageRecord: Identifiable, Codable, Hashable, Sendable {
    let id: Int64
    let agentID: String
    let threadID: Int64?
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int
    let reasoningTokens: Int
    let credits: Double
    var creditsReported = false
    let durationMs: Int
    let createdAt: Date
}

nonisolated struct AgentUsageSummary: Codable, Hashable, Sendable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWriteTokens: Int = 0
    var reasoningTokens: Int = 0
    var credits: Double = 0
    var callCount: Int = 0
    var recordCount: Int = 0
    var uncountedRecords: Int = 0
    var unknownCreditRecords: Int = 0
    var lastModel: String? = nil

    var totalTokens: Int { inputTokens + outputTokens }
}

nonisolated struct CLIHealthStatus: Identifiable, Hashable, Sendable {
    var id: String { provider.rawValue }
    let provider: CLIProviderKind
    var binaryPath: String?
    var version: String?
    var isInstalled: Bool
    var isAuthenticated: Bool
    var authDetail: String
    var checkedAt: Date

    var installCommand: String { provider.installCommand }
    var loginCommand: String { provider.loginCommand }
    var docsURLString: String { provider.docsURLString }

    /// Returns true if this CLI is installed and either natively authenticated or backed by a valid BYOK profile.
    func isReady(with customProvider: CustomLLMProviderConfig?, hasAPIKey: Bool) -> Bool {
        guard isInstalled else { return false }
        if isAuthenticated { return true }
        guard let customProvider, customProvider.hasValidEndpoint() else { return false }
        if customProvider.offline || !customProvider.preset.requiresAPIKey { return true }
        return hasAPIKey
    }
}
