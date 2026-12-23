import Foundation
import SQLite3

extension ChatDatabase {
    func preferredMentionMessageID(thread: ChatMessage, memberID: String) throws -> Int64? {
        let stmt = try sql.prepare("""
        SELECT m.id FROM messages m
        WHERE m.channelID = ? AND (m.id = ? OR m.threadID = ?) AND m.authorID != ? AND m.mentions LIKE ?
        ORDER BY EXISTS(SELECT 1 FROM mention_reads r WHERE r.memberID = ? AND r.messageID = m.id), m.id DESC
        LIMIT 1
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, thread.channelID)
        SQLValue.bindInt64(stmt, 2, thread.id); SQLValue.bindInt64(stmt, 3, thread.id)
        SQLValue.bindText(stmt, 4, memberID); SQLValue.bindText(stmt, 5, "%\"\(memberID)\"%")
        SQLValue.bindText(stmt, 6, memberID)
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return SQLValue.int64(stmt, 0)
        case SQLITE_DONE: return nil
        default: throw StoreError.sqlite(sql.lastError())
        }
    }

    func listMentions(memberID: String, workspaceID: String) throws -> [MentionItem] {
        let stmt = try sql.prepare("""
        SELECT m.id, c.name, EXISTS(SELECT 1 FROM mention_reads r WHERE r.memberID = ? AND r.messageID = m.id) AS isRead
        FROM messages m JOIN channels c ON c.id = m.channelID
        WHERE c.workspaceID = ? AND m.authorID != ? AND m.mentions LIKE ?
        ORDER BY m.id DESC
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID); SQLValue.bindText(stmt, 2, workspaceID)
        SQLValue.bindText(stmt, 3, memberID); SQLValue.bindText(stmt, 4, "%\"\(memberID)\"%")
        var out: [MentionItem] = []
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            let msg = try getMessage(id: SQLValue.int64(stmt, 0))
            if msg.mentions.contains(memberID) {
                let root = try msg.threadID.map { try getMessage(id: $0) } ?? msg
                let isRead = SQLValue.int64(stmt, 2) != 0
                out.append(MentionItem(message: msg, root: root, channelName: SQLValue.text(stmt, 1), unread: !isRead, replied: false))
            }
            result = sqlite3_step(stmt)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        return out
    }

    func setMentionRead(memberID: String, workspaceID: String, messageID: Int64, read: Bool) throws {
        let message = try getMessage(id: messageID)
        guard message.authorID != memberID, message.mentions.contains(memberID),
              try channelWorkspaceID(message.channelID) == workspaceID else {
            throw StoreError.invalid("提醒不属于当前工作区或用户")
        }
        let stmt = try sql.prepare(read
            ? "INSERT OR IGNORE INTO mention_reads(memberID, messageID, readAt) VALUES (?, ?, ?)"
            : "DELETE FROM mention_reads WHERE memberID = ? AND messageID = ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID)
        SQLValue.bindInt64(stmt, 2, messageID)
        if read { SQLValue.bindText(stmt, 3, SQLValue.iso(Date())) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
    }

    func markThreadMentionsRead(memberID: String, channelID: String, threadID: Int64) throws {
        let stmt = try sql.prepare("""
        INSERT OR IGNORE INTO mention_reads(memberID, messageID, readAt)
        SELECT ?, id, ? FROM messages WHERE channelID = ? AND (id = ? OR threadID = ?) AND mentions LIKE ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID); SQLValue.bindText(stmt, 2, SQLValue.iso(Date()))
        SQLValue.bindText(stmt, 3, channelID); SQLValue.bindInt64(stmt, 4, threadID)
        SQLValue.bindInt64(stmt, 5, threadID); SQLValue.bindText(stmt, 6, "%\"\(memberID)\"%")
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
    }

    func markAllMentionsRead(memberID: String, workspaceID: String) throws {
        let stmt = try sql.prepare("""
        INSERT OR IGNORE INTO mention_reads(memberID, messageID, readAt)
        SELECT ?, m.id, ? FROM messages m JOIN channels c ON c.id = m.channelID
        WHERE c.workspaceID = ? AND m.authorID != ? AND m.mentions LIKE ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID); SQLValue.bindText(stmt, 2, SQLValue.iso(Date()))
        SQLValue.bindText(stmt, 3, workspaceID); SQLValue.bindText(stmt, 4, memberID)
        SQLValue.bindText(stmt, 5, "%\"\(memberID)\"%")
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
    }

    func listWorkspaceThreads(workspaceID: String, memberID: String, limit: Int = 80) throws -> ThreadInboxPage {
        let cap = max(1, min(limit, 200))
        let mentionPattern = "%\"\(memberID)\"%"
        let stmt = try sql.prepare("""
        SELECT m.id,
               COALESCE((SELECT MAX(r.id) FROM messages r WHERE r.channelID = m.channelID AND r.threadID = m.id), m.id) AS latestID,
               COALESCE((SELECT MAX(x.id) FROM messages x WHERE x.channelID = m.channelID AND (x.id = m.id OR x.threadID = m.id) AND x.authorID != ?), 0) AS latestNonSelfID,
               (SELECT tr.lastReadMessageID FROM thread_reads tr WHERE tr.memberID = ? AND tr.threadID = m.id) AS lastReadID,
               EXISTS(SELECT 1 FROM messages x WHERE x.channelID = m.channelID AND (x.id = m.id OR x.threadID = m.id)
                      AND x.authorID != ? AND x.mentions LIKE ?) AS hasAnyMention,
               EXISTS(SELECT 1 FROM messages x WHERE x.channelID = m.channelID AND (x.id = m.id OR x.threadID = m.id)
                      AND x.authorID != ? AND x.mentions LIKE ?
                      AND NOT EXISTS(SELECT 1 FROM mention_reads mr WHERE mr.memberID = ? AND mr.messageID = x.id)) AS hasUnreadMention,
               tm.parentThreadID,
               COALESCE(tm.status, 'open'),
               tm.planFilePath
        FROM messages m
        JOIN channels c ON c.id = m.channelID
        LEFT JOIN thread_meta tm ON tm.threadID = m.id
        WHERE c.workspaceID = ? AND m.threadID IS NULL
        ORDER BY latestID DESC
        LIMIT ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID); SQLValue.bindText(stmt, 2, memberID)
        SQLValue.bindText(stmt, 3, memberID); SQLValue.bindText(stmt, 4, mentionPattern)
        SQLValue.bindText(stmt, 5, memberID); SQLValue.bindText(stmt, 6, mentionPattern)
        SQLValue.bindText(stmt, 7, memberID); SQLValue.bindText(stmt, 8, workspaceID)
        SQLValue.bindInt64(stmt, 9, Int64(cap + 1))

        var rows: [(rootID: Int64, latestID: Int64, latestNonSelfID: Int64, lastReadID: Int64?, hasAnyMention: Bool, hasUnreadMention: Bool, parentThreadID: Int64?, isCompleted: Bool, planFilePath: String?)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((
                SQLValue.int64(stmt, 0), SQLValue.int64(stmt, 1), SQLValue.int64(stmt, 2),
                SQLValue.optInt64(stmt, 3), SQLValue.int64(stmt, 4) != 0, SQLValue.int64(stmt, 5) != 0,
                SQLValue.optInt64(stmt, 6), SQLValue.text(stmt, 7) == "completed", SQLValue.optText(stmt, 8)
            ))
        }
        let hasMore = rows.count > cap
        var items: [ThreadInboxItem] = []
        for row in rows.prefix(cap) {
            let root = try getMessage(id: row.rootID)
            let latest = row.latestID == row.rootID ? root : try getMessage(id: row.latestID)
            let unread: Bool
            if row.lastReadID == -1 { unread = true }
            else if row.latestNonSelfID == 0 { unread = false }
            else { unread = (row.lastReadID ?? 0) < row.latestNonSelfID }
            let snippet = latest.body.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? ""
            var participants = root.threadPreview?.participantIDs ?? []
            if !participants.contains(root.authorID) { participants.append(root.authorID) }
            items.append(ThreadInboxItem(
                root: root, latestMessageID: row.latestID, latestActivityAt: latest.createdAt,
                latestAuthorID: latest.authorID, latestSnippet: String(snippet.prefix(120)),
                participantIDs: participants, hasUnread: unread,
                hasUnreadMention: row.hasUnreadMention, hasAnyMention: row.hasAnyMention,
                parentThreadID: row.parentThreadID, isCompleted: row.isCompleted, planFilePath: row.planFilePath
            ))
        }
        return ThreadInboxPage(threads: items, hasMore: hasMore)
    }

    func setThreadRead(memberID: String, workspaceID: String, threadID: Int64, read: Bool) throws {
        let root = try getMessage(id: threadID)
        guard root.threadID == nil, try channelWorkspaceID(root.channelID) == workspaceID else {
            throw StoreError.invalid("话题不属于当前工作区")
        }
        let targetReadID: Int64
        if read {
            let maxStmt = try sql.prepare("SELECT COALESCE(MAX(id), ?) FROM messages WHERE channelID = ? AND (id = ? OR threadID = ?)")
            defer { sqlite3_finalize(maxStmt) }
            SQLValue.bindInt64(maxStmt, 1, threadID); SQLValue.bindText(maxStmt, 2, root.channelID)
            SQLValue.bindInt64(maxStmt, 3, threadID); SQLValue.bindInt64(maxStmt, 4, threadID)
            targetReadID = sqlite3_step(maxStmt) == SQLITE_ROW ? SQLValue.int64(maxStmt, 0) : threadID
        } else {
            targetReadID = -1
        }
        let stmt = try sql.prepare("""
        INSERT INTO thread_reads(memberID, threadID, lastReadMessageID, readAt) VALUES (?, ?, ?, ?)
        ON CONFLICT(memberID, threadID) DO UPDATE SET lastReadMessageID = excluded.lastReadMessageID, readAt = excluded.readAt
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID); SQLValue.bindInt64(stmt, 2, threadID)
        SQLValue.bindInt64(stmt, 3, targetReadID); SQLValue.bindText(stmt, 4, SQLValue.iso(Date()))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        if read {
            try markThreadMentionsRead(memberID: memberID, channelID: root.channelID, threadID: threadID)
        }
    }

    func markAllThreadsRead(memberID: String, workspaceID: String) throws {
        let now = SQLValue.iso(Date())
        let stmt = try sql.prepare("""
        INSERT INTO thread_reads(memberID, threadID, lastReadMessageID, readAt)
        SELECT ?, m.id,
               COALESCE((SELECT MAX(r.id) FROM messages r WHERE r.channelID = m.channelID AND r.threadID = m.id), m.id),
               ?
        FROM messages m JOIN channels c ON c.id = m.channelID
        WHERE c.workspaceID = ? AND m.threadID IS NULL
        ON CONFLICT(memberID, threadID) DO UPDATE SET lastReadMessageID = excluded.lastReadMessageID, readAt = excluded.readAt
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, memberID); SQLValue.bindText(stmt, 2, now); SQLValue.bindText(stmt, 3, workspaceID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        try markAllMentionsRead(memberID: memberID, workspaceID: workspaceID)
    }

    func upsertWorktree(_ wt: ThreadWorktree) throws -> ThreadWorktree {
        let stmt = try sql.prepare("""
        INSERT INTO thread_worktrees(threadID, workspaceID, channelID, branch, baseBranch, worktreePath, status, error, prNumber, prURL, prState, updatedAt)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(threadID) DO UPDATE SET
          branch = excluded.branch, baseBranch = excluded.baseBranch, worktreePath = excluded.worktreePath,
          status = excluded.status, error = excluded.error,
          prNumber = COALESCE(excluded.prNumber, thread_worktrees.prNumber),
          prURL = COALESCE(excluded.prURL, thread_worktrees.prURL),
          prState = COALESCE(excluded.prState, thread_worktrees.prState),
          updatedAt = excluded.updatedAt
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindInt64(stmt, 1, wt.threadID); SQLValue.bindText(stmt, 2, wt.workspaceID); SQLValue.bindText(stmt, 3, wt.channelID)
        SQLValue.bindText(stmt, 4, wt.branch); SQLValue.bindText(stmt, 5, wt.baseBranch); SQLValue.bindText(stmt, 6, wt.worktreePath)
        SQLValue.bindText(stmt, 7, wt.status); SQLValue.bindText(stmt, 8, wt.error)
        SQLValue.bindInt64(stmt, 9, wt.prNumber.map(Int64.init)); SQLValue.bindText(stmt, 10, wt.prURL)
        SQLValue.bindText(stmt, 11, wt.prState); SQLValue.bindText(stmt, 12, SQLValue.iso(wt.updatedAt))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        _ = try recordEvent(workspaceID: wt.workspaceID, type: "thread.worktree_updated", payloadJSON: SQLValue.encodeJSON(wt))
        return wt
    }

    func getWorktree(threadID: Int64) throws -> ThreadWorktree? {
        let stmt = try sql.prepare("SELECT threadID, workspaceID, channelID, branch, baseBranch, worktreePath, status, error, prNumber, prURL, prState, updatedAt FROM thread_worktrees WHERE threadID = ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindInt64(stmt, 1, threadID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return ThreadWorktree(
            threadID: SQLValue.int64(stmt, 0), workspaceID: SQLValue.text(stmt, 1), channelID: SQLValue.text(stmt, 2),
            branch: SQLValue.text(stmt, 3), baseBranch: SQLValue.text(stmt, 4), worktreePath: SQLValue.text(stmt, 5),
            status: SQLValue.text(stmt, 6), error: SQLValue.optText(stmt, 7),
            prNumber: SQLValue.optInt64(stmt, 8).map(Int.init), prURL: SQLValue.optText(stmt, 9),
            prState: SQLValue.optText(stmt, 10), updatedAt: SQLValue.parseDate(SQLValue.text(stmt, 11))
        )
    }

    func listWorktrees(workspaceID: String) throws -> [ThreadWorktree] {
        let stmt = try sql.prepare("SELECT threadID FROM thread_worktrees WHERE workspaceID = ? ORDER BY threadID DESC")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        var result: [ThreadWorktree] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let wt = try getWorktree(threadID: SQLValue.int64(stmt, 0)) { result.append(wt) }
        }
        return result
    }

    func latestCursor() throws -> Int64 {
        let stmt = try sql.prepare("SELECT COALESCE(MAX(seq), 0) FROM events")
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? SQLValue.int64(stmt, 0) : 0
    }

    func eventsAfter(seq: Int64, workspaceID: String? = nil, limit: Int = 500) throws -> [StoredEvent] {
        let stmt = try sql.prepare(workspaceID == nil
            ? "SELECT seq, workspaceID, type, payloadJSON FROM events WHERE seq > ? ORDER BY seq ASC LIMIT ?"
            : "SELECT seq, workspaceID, type, payloadJSON FROM events WHERE seq > ? AND (workspaceID IS NULL OR workspaceID = ?) ORDER BY seq ASC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindInt64(stmt, 1, seq)
        if let workspaceID {
            SQLValue.bindText(stmt, 2, workspaceID); SQLValue.bindInt64(stmt, 3, Int64(limit))
        } else {
            SQLValue.bindInt64(stmt, 2, Int64(limit))
        }
        var out: [StoredEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(StoredEvent(seq: SQLValue.int64(stmt, 0), workspaceID: SQLValue.optText(stmt, 1), type: SQLValue.text(stmt, 2), payloadJSON: SQLValue.text(stmt, 3)))
        }
        return out
    }
}
