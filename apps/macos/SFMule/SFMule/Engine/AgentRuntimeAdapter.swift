import Foundation

nonisolated struct AgentTurnRequest: Sendable {
    let workspaceID: String
    let agent: Member
    let config: AgentConfig
    let channelID: String
    let threadID: Int64
    let workingDirectory: URL
    let agentHomeDirectory: URL
    let prompt: String
    var systemPrompt: String = ""
    let attachmentPaths: [String]
    let existingSessionID: String?
    let mcpEndpointURL: String
    let permissionMode: PermissionMode
    let requestPermission: @Sendable (AgentPermissionRequest) async -> String?
    var onSessionID: (@Sendable (String) async throws -> Void)? = nil
    var customProvider: ResolvedCustomLLMProvider? = nil

    var customProviderConfig: CustomLLMProviderConfig? { customProvider?.config }
    var customProviderAPIKey: String? { customProvider?.apiKey }

    var workspacePaths: WorkspacePaths {
        WorkspacePaths(baseURL: agentHomeDirectory.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent())
    }
}

nonisolated struct AgentPermissionRequest: Sendable {
    let title: String
    let detail: String
    let options: [AgentPermissionOption]
}

nonisolated struct AgentPermissionOption: Sendable {
    let id: String
    let kind: String
}

nonisolated struct AgentTurnUsage: Sendable {
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int
    let reasoningTokens: Int
    let credits: Double
    let durationMs: Int
    var creditsReported: Bool = false
    var calls: Int = 0

    var hasReportedValues: Bool {
        inputTokens > 0 || outputTokens > 0 || cacheReadTokens > 0 || cacheWriteTokens > 0
            || reasoningTokens > 0 || creditsReported || calls > 0
    }
}

nonisolated struct AgentTurnResult: Sendable {
    let replyText: String
    let sessionID: String?
    let repliedThreadIDs: Set<Int64>
    let usages: [AgentTurnUsage]
}

nonisolated enum AgentThreadReplyResult {
    static func confirmedThreadID(_ value: Any?) -> Int64? {
        if let object = value as? [String: Any] {
            if object["ok"] as? Bool == true,
               let threadID = (object["threadId"] as? NSNumber)?.int64Value {
                return threadID
            }
            for key in ["structuredContent", "content", "detailedContent", "rawOutput", "text", "result"] {
                if let threadID = confirmedThreadID(object[key]) { return threadID }
            }
        } else if let values = value as? [Any] {
            for item in values {
                if let threadID = confirmedThreadID(item) { return threadID }
            }
        } else if let text = value as? String, let data = text.data(using: .utf8),
                  let decoded = try? JSONSerialization.jsonObject(with: data) {
            return confirmedThreadID(decoded)
        }
        return nil
    }
}

nonisolated protocol AgentRuntimeAdapter: Sendable {
    var provider: CLIProviderKind { get }
    func runTurn(
        _ request: AgentTurnRequest,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult
    func cancel(agentID: String) async
}

nonisolated enum StreamRecoveryPolicy {
    static func isStreamInterruption(_ message: String) -> Bool {
        let patterns = [
            "unexpected EOF",
            "error decoding response body",
            "error reading a body from conn",
            "socket hang up",
            "stream closed",
            "ETIMEDOUT",
            "ECONNRESET",
            "ECONNREFUSED",
            "EAI_AGAIN",
            "timed out",
            "connection reset",
            "connection prematurely closed",
            "ACP 连接提前关闭",
            "HTTP 429",
            "429 Too Many Requests",
            "HTTP 502",
            "HTTP 503",
            "HTTP 504",
        ]
        return patterns.contains { message.localizedCaseInsensitiveContains($0) }
    }

    static let resumePrompt = """
    【模型连接中断，自动续跑】请继续同一任务。先核对当前已有改动和上一步工具操作是否已生效；不要重复发消息、重复提交、推送或开 PR。仅继续剩余步骤，大改动请拆小步完成。
    """
}
