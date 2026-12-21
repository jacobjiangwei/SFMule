import Foundation
import SQLite3

extension ChatDatabase {
    func recordUsage(workspaceID: String, agentID: String, threadID: Int64, samples: [CopilotUsageSample],
                     restoring: Bool = false) throws -> Int {
        guard !samples.isEmpty else { return 0 }
        if restoring {
            let legacy = try sql.prepare("SELECT 1 FROM agent_usage WHERE agentID = ? AND threadID = ? AND sourceKey IS NULL LIMIT 1")
            defer { sqlite3_finalize(legacy) }
            SQLValue.bindText(legacy, 1, agentID)
            SQLValue.bindInt64(legacy, 2, threadID)
            switch sqlite3_step(legacy) {
            case SQLITE_ROW: throw StoreError.invalid("该话题已有旧版统计，无法核对会话归属；为避免重复计入，未补录")
            case SQLITE_DONE: break
            default: throw StoreError.sqlite(sql.lastError())
            }
        }
        let stmt = try sql.prepare("""
        INSERT INTO agent_usage(agentID, threadID, model, inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens,
          reasoningTokens, credits, durationMs, createdAt, sourceKey, creditsReported, calls)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(agentID, sourceKey) DO NOTHING
        """)
        defer { sqlite3_finalize(stmt) }
        var inserted = 0
        var change: StoredEvent?
        try sql.exec("BEGIN IMMEDIATE")
        do {
            for sample in samples {
                let u = sample.usage
                sqlite3_reset(stmt)
                SQLValue.bindText(stmt, 1, agentID)
                SQLValue.bindInt64(stmt, 2, threadID)
                SQLValue.bindText(stmt, 3, u.model)
                SQLValue.bindInt64(stmt, 4, Int64(u.inputTokens))
                SQLValue.bindInt64(stmt, 5, Int64(u.outputTokens))
                SQLValue.bindInt64(stmt, 6, Int64(u.cacheReadTokens))
                SQLValue.bindInt64(stmt, 7, Int64(u.cacheWriteTokens))
                SQLValue.bindInt64(stmt, 8, Int64(u.reasoningTokens))
                sqlite3_bind_double(stmt, 9, u.credits)
                SQLValue.bindInt64(stmt, 10, Int64(u.durationMs))
                SQLValue.bindText(stmt, 11, SQLValue.iso(sample.date))
                SQLValue.bindText(stmt, 12, sample.key)
                SQLValue.bindInt64(stmt, 13, u.creditsReported ? 1 : 0)
                SQLValue.bindInt64(stmt, 14, Int64(u.calls))
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
                inserted += Int(sqlite3_changes(sql.db))
            }
            if inserted > 0 {
                change = try insertEvent(workspaceID: workspaceID, type: "agent.usage",
                                         payloadJSON: SQLValue.encodeJSON(["agentID": agentID]))
            }
            try sql.exec("COMMIT")
        } catch {
            if sqlite3_get_autocommit(sql.db) == 0 { try sql.exec("ROLLBACK") }
            throw error
        }
        if let change { publishEvent(change) }
        return inserted
    }

    func usageSummaries(workspaceID: String) throws -> [String: AgentUsageSummary] {
        let stmt = try sql.prepare("""
        SELECT u.agentID,
               SUM(u.inputTokens), SUM(u.outputTokens), SUM(u.cacheReadTokens),
               SUM(u.cacheWriteTokens), SUM(CASE WHEN u.sourceKey IS NOT NULL OR u.creditsReported = 1 THEN u.credits ELSE 0 END),
               SUM(u.reasoningTokens), SUM(u.calls), COUNT(*),
               SUM(u.calls = 0), SUM(u.creditsReported = 0),
               (SELECT model FROM agent_usage u2 WHERE u2.agentID = u.agentID ORDER BY u2.createdAt DESC, u2.id DESC LIMIT 1)
        FROM agent_usage u JOIN members m ON m.id = u.agentID
        WHERE m.workspaceID = ? GROUP BY u.agentID
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        var out: [String: AgentUsageSummary] = [:]
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw StoreError.sqlite(sql.lastError()) }
            let aid = SQLValue.text(stmt, 0)
            out[aid] = AgentUsageSummary(
                inputTokens: Int(SQLValue.int64(stmt, 1)),
                outputTokens: Int(SQLValue.int64(stmt, 2)),
                cacheReadTokens: Int(SQLValue.int64(stmt, 3)),
                cacheWriteTokens: Int(SQLValue.int64(stmt, 4)),
                reasoningTokens: Int(SQLValue.int64(stmt, 6)),
                credits: sqlite3_column_double(stmt, 5),
                callCount: Int(SQLValue.int64(stmt, 7)),
                recordCount: Int(SQLValue.int64(stmt, 8)),
                uncountedRecords: Int(SQLValue.int64(stmt, 9)),
                unknownCreditRecords: Int(SQLValue.int64(stmt, 10)),
                lastModel: SQLValue.optText(stmt, 11)
            )
        }
        return out
    }

    func listUsageRecords(agentID: String, limit: Int = 200) throws -> [AgentUsageRecord] {
        let stmt = try sql.prepare("""
        SELECT id, agentID, threadID, model, inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, reasoningTokens,
          CASE WHEN sourceKey IS NOT NULL OR creditsReported = 1 THEN credits ELSE 0 END, creditsReported, durationMs, createdAt
        FROM agent_usage WHERE agentID = ? ORDER BY createdAt DESC, id DESC LIMIT ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, agentID)
        SQLValue.bindInt64(stmt, 2, Int64(max(1, min(limit, 500))))
        var out: [AgentUsageRecord] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw StoreError.sqlite(sql.lastError()) }
            out.append(AgentUsageRecord(
                id: SQLValue.int64(stmt, 0), agentID: SQLValue.text(stmt, 1), threadID: SQLValue.optInt64(stmt, 2),
                model: SQLValue.text(stmt, 3), inputTokens: Int(SQLValue.int64(stmt, 4)), outputTokens: Int(SQLValue.int64(stmt, 5)),
                cacheReadTokens: Int(SQLValue.int64(stmt, 6)), cacheWriteTokens: Int(SQLValue.int64(stmt, 7)),
                reasoningTokens: Int(SQLValue.int64(stmt, 8)), credits: sqlite3_column_double(stmt, 9),
                creditsReported: SQLValue.int64(stmt, 10) != 0,
                durationMs: Int(SQLValue.int64(stmt, 11)), createdAt: SQLValue.parseDate(SQLValue.text(stmt, 12))
            ))
        }
        return out
    }
}
