import Foundation

extension AgentLogFileStore {
    func sessions(workspaceID: String, agentID: String) throws -> [AgentSession] {
        try readSessions(workspaceID: workspaceID, agentID: agentID).map { session in
            var displayed = session
            if session.status == .running && !activeSessions.contains(session.id) { displayed.status = .interrupted }
            return displayed
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func beginSession(workspaceID: String, agentID: String, channelID: String,
                      threadID: Int64, title: String) throws -> AgentSession {
        var records = try readSessions(workspaceID: workspaceID, agentID: agentID)
        var current = records.filter { $0.channelID == channelID && $0.threadID == threadID && $0.status != .imported }
            .max { $0.updatedAt < $1.updatedAt }
        if current == nil {
            let legacy = paths.agentSessionsFile(workspaceID, agentID: agentID)
            let map = FileManager.default.fileExists(atPath: legacy.path)
                ? try decoder.decode([String: String].self, from: Data(contentsOf: legacy)) : [:]
            current = AgentSession(id: UUID().uuidString, channelID: channelID, threadID: threadID, title: title,
                                   runtimeSessionID: map["\(channelID):\(threadID)"], createdAt: Date(),
                                   updatedAt: Date(), status: .running, lastError: nil)
        }
        guard var session = current else { throw StoreError.invalid("无法创建 Session") }
        session.title = title
        session.updatedAt = Date()
        session.status = .running
        session.lastError = nil
        records.removeAll { $0.id == session.id }
        records.append(session)
        try writeSessions(records, workspaceID: workspaceID, agentID: agentID)
        activeSessions.insert(session.id)
        return session
    }

    func bindSession(_ runtimeID: String, sessionID: String, workspaceID: String, agentID: String) throws {
        guard !runtimeID.isEmpty else { throw StoreError.invalid("CLI 返回空 Session ID") }
        var records = try readSessions(workspaceID: workspaceID, agentID: agentID)
        guard let index = records.firstIndex(where: { $0.id == sessionID }) else {
            throw StoreError.invalid("找不到当前 Session 的持久化记录")
        }
        if let existing = records[index].runtimeSessionID, existing != runtimeID {
            throw StoreError.invalid("CLI 返回了不同的 Session ID，已停止以免混淆历史")
        }
        records[index].runtimeSessionID = runtimeID
        records[index].updatedAt = Date()
        try writeSessions(records, workspaceID: workspaceID, agentID: agentID)
    }

    func finishSession(_ sessionID: String, workspaceID: String, agentID: String,
                       status: AgentSessionStatus, error: String? = nil,
                       lastSeenMessageID: Int64? = nil) throws {
        defer { activeSessions.remove(sessionID) }
        var records = try readSessions(workspaceID: workspaceID, agentID: agentID)
        guard let index = records.firstIndex(where: { $0.id == sessionID }) else {
            throw StoreError.invalid("找不到已结束的 Session")
        }
        records[index].status = status
        records[index].lastError = error
        if let lastSeenMessageID {
            records[index].lastSeenMessageID = max(records[index].lastSeenMessageID ?? 0, lastSeenMessageID)
        }
        records[index].updatedAt = Date()
        try writeSessions(records, workspaceID: workspaceID, agentID: agentID)
    }

    func readSessions(workspaceID: String, agentID: String) throws -> [AgentSession] {
        let url = sessionIndexURL(workspaceID: workspaceID, agentID: agentID)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try decoder.decode([AgentSession].self, from: Data(contentsOf: url))
    }

    func writeSessions(_ sessions: [AgentSession], workspaceID: String, agentID: String) throws {
        let url = sessionIndexURL(workspaceID: workspaceID, agentID: agentID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(sessions).write(to: url, options: .atomic)
    }

    private func sessionIndexURL(workspaceID: String, agentID: String) -> URL {
        paths.agentHomeDir(workspaceID, agentID: agentID).appendingPathComponent("session-history.json")
    }
}
