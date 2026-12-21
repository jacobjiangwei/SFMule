import Foundation
import SQLite3

extension ChatDatabase {
    func extractMentionIDs(body: String, workspaceID: String) throws -> [String] {
        // Ignore fenced code blocks and inline code spans so references like `@qa` do not wake agents.
        let stripped = body
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "`[^`\\n]+`", with: " ", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: "(?:^|[\\s(\\[（【，、：；])@([a-zA-Z0-9_-]{1,40})(?![a-zA-Z0-9_.-])") else { return [] }
        let ns = stripped as NSString
        let matches = regex.matches(in: stripped, range: NSRange(location: 0, length: ns.length))
        let byUser = Dictionary(uniqueKeysWithValues: try listMembers(workspaceID: workspaceID).map { ($0.username.lowercased(), $0.id) })
        var seen = Set<String>()
        var ids: [String] = []
        for match in matches where match.numberOfRanges > 1 {
            let token = ns.substring(with: match.range(at: 1)).lowercased()
            if let id = byUser[token], seen.insert(id).inserted { ids.append(id) }
        }
        return ids
    }

    func channelWorkspaceID(_ channelID: String) throws -> String {
        let stmt = try sql.prepare("SELECT workspaceID FROM channels WHERE id = ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, channelID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw StoreError.notFound("频道不存在") }
        return SQLValue.text(stmt, 0)
    }

    func postMessage(
        channelID: String, threadID: Int64? = nil, replyToID: Int64? = nil,
        authorID: String, body: String, attachments: [MessageAttachment] = [],
        clientID: String = UUID().uuidString
    ) throws -> ChatMessage {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { throw StoreError.invalid("消息内容不能为空") }
        let wsID = try channelWorkspaceID(channelID)
        let mentions = try extractMentionIDs(body: trimmed, workspaceID: wsID)
        let stmt = try sql.prepare("""
        INSERT INTO messages(channelID, threadID, replyToID, authorID, body, mentions, attachments, createdAt, clientID)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, channelID); SQLValue.bindInt64(stmt, 2, threadID); SQLValue.bindInt64(stmt, 3, replyToID)
        SQLValue.bindText(stmt, 4, authorID); SQLValue.bindText(stmt, 5, String(trimmed.prefix(16000)))
        SQLValue.bindText(stmt, 6, SQLValue.encodeJSON(mentions)); SQLValue.bindText(stmt, 7, SQLValue.encodeJSON(attachments))
        SQLValue.bindText(stmt, 8, SQLValue.iso(Date())); SQLValue.bindText(stmt, 9, clientID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        let msg = try getMessage(id: sql.lastInsertRowID())
        _ = try? syncThreadDocument(workspaceID: wsID, channelID: channelID, threadID: threadID ?? msg.id)
        _ = try recordEvent(workspaceID: wsID, type: "message.created", payloadJSON: SQLValue.encodeJSON(msg))
        return msg
    }

    func syncThreadDocument(workspaceID: String, channelID: String, threadID: Int64) throws -> ThreadProjection {
        let root = try getMessage(id: threadID)
        let stmt = try sql.prepare("SELECT id FROM messages WHERE channelID = ? AND threadID = ? ORDER BY id ASC LIMIT 500")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, channelID)
        SQLValue.bindInt64(stmt, 2, threadID)
        var ids: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW { ids.append(SQLValue.int64(stmt, 0)) }
        let replies = try ids.map { try getMessage(id: $0) }
        let members = try listMembers(workspaceID: workspaceID)
        return try ThreadDocumentStore.write(paths: paths, workspaceID: workspaceID, root: root, replies: replies, members: members)
    }

    func getMessage(id: Int64) throws -> ChatMessage {
        let stmt = try sql.prepare("""
        SELECT m.id, m.channelID, m.threadID, m.replyToID, m.authorID, m.body, m.mentions, m.attachments, m.createdAt, m.clientID,
               (SELECT COUNT(*) FROM messages r WHERE r.channelID = m.channelID AND r.threadID = m.id) AS replyCount
        FROM messages m WHERE m.id = ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindInt64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw StoreError.notFound("消息不存在") }
        let replyCount = Int(SQLValue.int64(stmt, 10))
        let channelID = SQLValue.text(stmt, 1)
        let threadID = SQLValue.optInt64(stmt, 2)
        let preview = replyCount > 0 ? try loadThreadPreview(channelID: channelID, rootID: id) : nil
        let wt = threadID == nil ? try getWorktree(threadID: id) : nil
        return ChatMessage(
            id: SQLValue.int64(stmt, 0), channelID: channelID, threadID: threadID, replyToID: SQLValue.optInt64(stmt, 3),
            authorID: SQLValue.text(stmt, 4), body: SQLValue.text(stmt, 5),
            mentions: SQLValue.decodeJSON(SQLValue.text(stmt, 6), as: [String].self, fallback: []),
            attachments: SQLValue.decodeJSON(SQLValue.text(stmt, 7), as: [MessageAttachment].self, fallback: []),
            createdAt: SQLValue.parseDate(SQLValue.text(stmt, 8)), clientID: SQLValue.text(stmt, 9),
            replyCount: replyCount, threadPreview: preview, worktree: wt
        )
    }

    private func loadThreadPreview(channelID: String, rootID: Int64) throws -> ThreadPreview? {
        let stmt = try sql.prepare("""
        SELECT m.authorID, m.createdAt FROM messages m JOIN (
          SELECT MAX(id) AS id FROM messages WHERE channelID = ? AND threadID = ? GROUP BY authorID ORDER BY id DESC LIMIT 3
        ) latest ON latest.id = m.id ORDER BY m.id DESC
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, channelID); SQLValue.bindInt64(stmt, 2, rootID)
        var ids: [String] = []
        var latestDate: Date?
        while sqlite3_step(stmt) == SQLITE_ROW {
            ids.append(SQLValue.text(stmt, 0))
            if latestDate == nil { latestDate = SQLValue.parseDate(SQLValue.text(stmt, 1)) }
        }
        return latestDate.map { ThreadPreview(participantIDs: ids, lastReplyAt: $0) }
    }

    func listMessages(channelID: String, threadID: Int64? = nil, before: Int64 = Int64.max, limit: Int = 50) throws -> MessagePage {
        let cap = max(1, min(limit, 100))
        let stmt = try sql.prepare(threadID == nil
            ? "SELECT id FROM messages WHERE channelID = ? AND threadID IS NULL AND id < ? ORDER BY id DESC LIMIT ?"
            : "SELECT id FROM messages WHERE channelID = ? AND threadID = ? AND id < ? ORDER BY id DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, channelID)
        if let threadID {
            SQLValue.bindInt64(stmt, 2, threadID); SQLValue.bindInt64(stmt, 3, before); SQLValue.bindInt64(stmt, 4, Int64(cap + 1))
        } else {
            SQLValue.bindInt64(stmt, 2, before); SQLValue.bindInt64(stmt, 3, Int64(cap + 1))
        }
        var ids: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW { ids.append(SQLValue.int64(stmt, 0)) }
        let hasMore = ids.count > cap
        let msgs = try ids.prefix(cap).reversed().map { try getMessage(id: $0) }
        return MessagePage(messages: msgs, hasMore: hasMore)
    }

    func listMessagesAfter(channelID: String, threadID: Int64, after: Int64, limit: Int = 20) throws -> [ChatMessage] {
        let cap = max(1, min(limit, 50))
        let stmt = try sql.prepare("""
        SELECT id FROM messages WHERE channelID = ? AND threadID = ? AND id > ? ORDER BY id ASC LIMIT ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, channelID)
        SQLValue.bindInt64(stmt, 2, threadID)
        SQLValue.bindInt64(stmt, 3, after)
        SQLValue.bindInt64(stmt, 4, Int64(cap))
        var ids: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW { ids.append(SQLValue.int64(stmt, 0)) }
        return try ids.map { try getMessage(id: $0) }
    }
}
