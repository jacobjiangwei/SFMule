import Foundation

nonisolated struct ChatMessageLink: Equatable, Sendable {
    let workspaceID: String
    let channelID: String
    let threadID: Int64
    let messageID: Int64

    init(workspaceID: String, message: ChatMessage) {
        self.workspaceID = workspaceID
        self.channelID = message.channelID
        self.threadID = message.threadID ?? message.id
        self.messageID = message.id
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "sfmule", components.host == "chat",
              components.path.isEmpty, components.fragment == nil,
              components.user == nil, components.password == nil, components.port == nil,
              let items = components.queryItems else { return nil }
        func value(_ name: String) -> String? {
            let matches = items.filter { $0.name == name }
            guard matches.count == 1, let value = matches[0].value, !value.isEmpty else { return nil }
            return value
        }
        guard let workspaceID = value("workspace"), let channelID = value("channel"),
              let threadString = value("thread"), let threadID = Int64(threadString), threadID > 0 else { return nil }
        let messageItems = items.filter { $0.name == "msg" }
        let messageID: Int64
        if messageItems.isEmpty {
            messageID = threadID
        } else {
            guard let raw = value("msg"), let id = Int64(raw), id > 0 else { return nil }
            messageID = id
        }
        self.workspaceID = workspaceID
        self.channelID = channelID
        self.threadID = threadID
        self.messageID = messageID
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = "sfmule"
        components.host = "chat"
        components.queryItems = [
            URLQueryItem(name: "workspace", value: workspaceID),
            URLQueryItem(name: "channel", value: channelID),
            URLQueryItem(name: "thread", value: "\(threadID)"),
            URLQueryItem(name: "msg", value: "\(messageID)"),
        ]
        return components.url
    }
}
