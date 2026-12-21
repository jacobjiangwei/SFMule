import Foundation

nonisolated enum AgentSessionStatus: String, Codable, Sendable {
    case running, idle, failed, stopped, interrupted, imported

    var label: String {
        switch self {
        case .running: "运行中"
        case .idle: "回合完成"
        case .failed: "失败"
        case .stopped: "已停止"
        case .interrupted: "运行已中断"
        case .imported: "历史恢复"
        }
    }
}

nonisolated struct AgentSession: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let channelID: String
    let threadID: Int64
    var title: String
    var runtimeSessionID: String?
    let createdAt: Date
    var updatedAt: Date
    var status: AgentSessionStatus
    var lastError: String?
    var lastSeenMessageID: Int64? = nil
}
