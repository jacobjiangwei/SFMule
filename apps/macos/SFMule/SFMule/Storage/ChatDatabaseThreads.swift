import Foundation
import SQLite3

extension ChatDatabase {
    func getThreadMeta(threadID: Int64) throws -> ThreadMeta? {
        let stmt = try sql.prepare("""
        SELECT threadID, workspaceID, parentThreadID, status, planFilePath, completedAt, updatedAt
        FROM thread_meta WHERE threadID = ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindInt64(stmt, 1, threadID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readThreadMeta(stmt)
    }

    func resolveTopLevelParentID(for threadID: Int64) throws -> Int64 {
        var current = threadID
        var visited: Set<Int64> = [current]
        while let meta = try getThreadMeta(threadID: current),
              let parent = meta.parentThreadID,
              visited.insert(parent).inserted {
            current = parent
        }
        return current
    }

    @discardableResult
    func setThreadParent(threadID: Int64, workspaceID: String, parentThreadID: Int64?) throws -> ThreadMeta {
        let resolvedParent: Int64?
        if let parentThreadID, parentThreadID != threadID {
            let parentMsg = try getMessage(id: parentThreadID)
            guard parentMsg.threadID == nil, try channelWorkspaceID(parentMsg.channelID) == workspaceID else {
                throw StoreError.invalid("父级 Thread 不属于当前工作区")
            }
            resolvedParent = try resolveTopLevelParentID(for: parentThreadID)
        } else {
            resolvedParent = nil
        }
        let existing = try getThreadMeta(threadID: threadID)
        let now = Date()
        let meta = ThreadMeta(
            threadID: threadID,
            workspaceID: workspaceID,
            parentThreadID: resolvedParent,
            status: existing?.status ?? "open",
            planFilePath: existing?.planFilePath,
            completedAt: existing?.completedAt,
            updatedAt: now
        )
        return try upsertThreadMeta(meta)
    }

    @discardableResult
    func setThreadCompleted(threadID: Int64, workspaceID: String, completed: Bool) throws -> ThreadMeta {
        let root = try getMessage(id: threadID)
        guard root.threadID == nil, try channelWorkspaceID(root.channelID) == workspaceID else {
            throw StoreError.invalid("Thread 不属于当前工作区")
        }
        let existing = try getThreadMeta(threadID: threadID)
        let now = Date()
        let meta = ThreadMeta(
            threadID: threadID,
            workspaceID: workspaceID,
            parentThreadID: existing?.parentThreadID,
            status: completed ? "completed" : "open",
            planFilePath: existing?.planFilePath,
            completedAt: completed ? now : nil,
            updatedAt: now
        )
        return try upsertThreadMeta(meta)
    }

    @discardableResult
    func setThreadPlanPath(threadID: Int64, workspaceID: String, planFilePath: String?) throws -> ThreadMeta {
        let root = try getMessage(id: threadID)
        guard root.threadID == nil, try channelWorkspaceID(root.channelID) == workspaceID else {
            throw StoreError.invalid("Thread 不属于当前工作区")
        }
        let existing = try getThreadMeta(threadID: threadID)
        let now = Date()
        let meta = ThreadMeta(
            threadID: threadID,
            workspaceID: workspaceID,
            parentThreadID: existing?.parentThreadID,
            status: existing?.status ?? "open",
            planFilePath: planFilePath,
            completedAt: existing?.completedAt,
            updatedAt: now
        )
        return try upsertThreadMeta(meta)
    }

    func listSubThreads(parentThreadID: Int64, workspaceID: String) throws -> [ThreadMeta] {
        let stmt = try sql.prepare("""
        SELECT threadID, workspaceID, parentThreadID, status, planFilePath, completedAt, updatedAt
        FROM thread_meta WHERE workspaceID = ? AND parentThreadID = ?
        ORDER BY threadID ASC
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        SQLValue.bindInt64(stmt, 2, parentThreadID)
        var out: [ThreadMeta] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(readThreadMeta(stmt))
        }
        return out
    }

    private func upsertThreadMeta(_ meta: ThreadMeta) throws -> ThreadMeta {
        let stmt = try sql.prepare("""
        INSERT INTO thread_meta(threadID, workspaceID, parentThreadID, status, planFilePath, completedAt, updatedAt)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(threadID) DO UPDATE SET
          parentThreadID = excluded.parentThreadID,
          status = excluded.status,
          planFilePath = excluded.planFilePath,
          completedAt = excluded.completedAt,
          updatedAt = excluded.updatedAt
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindInt64(stmt, 1, meta.threadID)
        SQLValue.bindText(stmt, 2, meta.workspaceID)
        SQLValue.bindInt64(stmt, 3, meta.parentThreadID)
        SQLValue.bindText(stmt, 4, meta.status)
        SQLValue.bindText(stmt, 5, meta.planFilePath)
        SQLValue.bindText(stmt, 6, meta.completedAt.map(SQLValue.iso))
        SQLValue.bindText(stmt, 7, SQLValue.iso(meta.updatedAt))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        _ = try recordEvent(workspaceID: meta.workspaceID, type: "thread.meta_updated", payloadJSON: SQLValue.encodeJSON(meta))
        return meta
    }

    private func readThreadMeta(_ stmt: OpaquePointer) -> ThreadMeta {
        ThreadMeta(
            threadID: SQLValue.int64(stmt, 0),
            workspaceID: SQLValue.text(stmt, 1),
            parentThreadID: SQLValue.optInt64(stmt, 2),
            status: SQLValue.text(stmt, 3),
            planFilePath: SQLValue.optText(stmt, 4),
            completedAt: SQLValue.optText(stmt, 5).map(SQLValue.parseDate),
            updatedAt: SQLValue.parseDate(SQLValue.text(stmt, 6))
        )
    }
}
