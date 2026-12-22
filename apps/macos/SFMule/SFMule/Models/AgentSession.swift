import Foundation

nonisolated enum AgentSessionStatus: String, Codable, Sendable {
    case running, idle, failed, stopped, interrupted, imported

    var label: String {
        switch self {
        case .running: String(localized: "Running")
        case .idle: String(localized: "Turn complete")
        case .failed: String(localized: "Failed")
        case .stopped: String(localized: "Stopped")
        case .interrupted: String(localized: "Interrupted")
        case .imported: String(localized: "Restored from history")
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
