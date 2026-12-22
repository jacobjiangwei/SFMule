import Foundation
import SQLite3

extension ChatDatabase {
    func listCustomProviders() throws -> [CustomLLMProviderConfig] {
        let stmt = try sql.prepare("""
        SELECT id, name, preset, type, baseURL, wireAPI, wireModel, headers, offline, isDefault, createdAt, updatedAt
        FROM custom_llm_providers
        ORDER BY isDefault DESC, name COLLATE NOCASE ASC, createdAt ASC
        """)
        defer { sqlite3_finalize(stmt) }
        var out: [CustomLLMProviderConfig] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(readCustomProvider(stmt))
        }
        return out
    }

    func getCustomProvider(id: String) throws -> CustomLLMProviderConfig? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stmt = try sql.prepare("""
        SELECT id, name, preset, type, baseURL, wireAPI, wireModel, headers, offline, isDefault, createdAt, updatedAt
        FROM custom_llm_providers
        WHERE id = ?
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, trimmed)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readCustomProvider(stmt)
    }

    func defaultCustomProvider() throws -> CustomLLMProviderConfig? {
        let stmt = try sql.prepare("""
        SELECT id, name, preset, type, baseURL, wireAPI, wireModel, headers, offline, isDefault, createdAt, updatedAt
        FROM custom_llm_providers
        WHERE isDefault = 1
        LIMIT 1
        """)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readCustomProvider(stmt)
    }

    func upsertCustomProvider(_ config: CustomLLMProviderConfig) throws -> CustomLLMProviderConfig {
        let cleanID = config.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { throw StoreError.invalid("Provider ID 不能为空") }
        guard !cleanName.isEmpty else { throw StoreError.invalid("Provider 名称不能为空") }

        let now = Date()
        let existing = try getCustomProvider(id: cleanID)
        let saved = CustomLLMProviderConfig(
            id: cleanID,
            name: cleanName,
            preset: config.preset,
            type: config.type,
            baseURL: config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            wireAPI: config.wireAPI,
            wireModel: config.wireModel.trimmingCharacters(in: .whitespacesAndNewlines),
            headers: config.headers,
            offline: config.offline,
            isDefault: config.isDefault,
            createdAt: existing?.createdAt ?? config.createdAt,
            updatedAt: now
        )

        try sql.exec("BEGIN IMMEDIATE")
        do {
            if saved.isDefault {
                let clearStmt = try sql.prepare("UPDATE custom_llm_providers SET isDefault = 0 WHERE id != ? AND isDefault = 1")
                defer { sqlite3_finalize(clearStmt) }
                SQLValue.bindText(clearStmt, 1, saved.id)
                guard sqlite3_step(clearStmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
            }
            let stmt = try sql.prepare("""
            INSERT INTO custom_llm_providers(id, name, preset, type, baseURL, wireAPI, wireModel, headers, offline, isDefault, createdAt, updatedAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
              name = excluded.name,
              preset = excluded.preset,
              type = excluded.type,
              baseURL = excluded.baseURL,
              wireAPI = excluded.wireAPI,
              wireModel = excluded.wireModel,
              headers = excluded.headers,
              offline = excluded.offline,
              isDefault = excluded.isDefault,
              updatedAt = excluded.updatedAt
            """)
            defer { sqlite3_finalize(stmt) }
            SQLValue.bindText(stmt, 1, saved.id)
            SQLValue.bindText(stmt, 2, saved.name)
            SQLValue.bindText(stmt, 3, saved.preset.rawValue)
            SQLValue.bindText(stmt, 4, saved.type.rawValue)
            SQLValue.bindText(stmt, 5, saved.baseURL)
            SQLValue.bindText(stmt, 6, saved.wireAPI?.rawValue)
            SQLValue.bindText(stmt, 7, saved.wireModel)
            SQLValue.bindText(stmt, 8, SQLValue.encodeJSON(saved.headers))
            SQLValue.bindInt64(stmt, 9, saved.offline ? 1 : 0)
            SQLValue.bindInt64(stmt, 10, saved.isDefault ? 1 : 0)
            SQLValue.bindText(stmt, 11, SQLValue.iso(saved.createdAt))
            SQLValue.bindText(stmt, 12, SQLValue.iso(saved.updatedAt))
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
            try sql.exec("COMMIT")
        } catch {
            try? sql.exec("ROLLBACK")
            throw error
        }
        return saved
    }

    func setDefaultCustomProvider(id: String?) throws {
        let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            guard try getCustomProvider(id: trimmed) != nil else {
                throw StoreError.notFound("自定义 Provider 不存在：\(trimmed)")
            }
        }
        try sql.exec("BEGIN IMMEDIATE")
        do {
            try sql.exec("UPDATE custom_llm_providers SET isDefault = 0 WHERE isDefault = 1")
            if let trimmed, !trimmed.isEmpty {
                let stmt = try sql.prepare("UPDATE custom_llm_providers SET isDefault = 1, updatedAt = ? WHERE id = ?")
                defer { sqlite3_finalize(stmt) }
                SQLValue.bindText(stmt, 1, SQLValue.iso(Date()))
                SQLValue.bindText(stmt, 2, trimmed)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
            }
            try sql.exec("COMMIT")
        } catch {
            try? sql.exec("ROLLBACK")
            throw error
        }
    }

    func deleteCustomProvider(id: String) throws {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try sql.exec("BEGIN IMMEDIATE")
        do {
            let unlink = try sql.prepare("UPDATE agent_configs SET customProviderID = NULL WHERE customProviderID = ?")
            defer { sqlite3_finalize(unlink) }
            SQLValue.bindText(unlink, 1, trimmed)
            guard sqlite3_step(unlink) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }

            let del = try sql.prepare("DELETE FROM custom_llm_providers WHERE id = ?")
            defer { sqlite3_finalize(del) }
            SQLValue.bindText(del, 1, trimmed)
            guard sqlite3_step(del) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
            try sql.exec("COMMIT")
        } catch {
            try? sql.exec("ROLLBACK")
            throw error
        }
    }

    /// Resolves the effective custom LLM provider for an agent:
    /// - `CustomLLMProviderConfig.nativeSentinel` -> `nil` (force native CLI auth)
    /// - Non-empty `agentConfig.customProviderID` -> that specific profile (or `nil` if deleted)
    /// - `nil` / empty -> global default custom provider (if configured)
    func resolveCustomProvider(for config: AgentConfig) throws -> CustomLLMProviderConfig? {
        if let boundID = config.customProviderID?.trimmingCharacters(in: .whitespacesAndNewlines), !boundID.isEmpty {
            if boundID == CustomLLMProviderConfig.nativeSentinel { return nil }
            return try getCustomProvider(id: boundID)
        }
        return try defaultCustomProvider()
    }

    private func readCustomProvider(_ stmt: OpaquePointer) -> CustomLLMProviderConfig {
        let preset = CustomLLMProviderPreset(rawValue: SQLValue.text(stmt, 2)) ?? .custom
        let type = CustomLLMProviderType(rawValue: SQLValue.text(stmt, 3)) ?? preset.defaultType
        let wireAPI = SQLValue.optText(stmt, 5).flatMap { CustomLLMWireAPI(rawValue: $0) }
        let headers = SQLValue.decodeJSON(SQLValue.text(stmt, 7), as: [String: String].self, fallback: [:])
        return CustomLLMProviderConfig(
            id: SQLValue.text(stmt, 0),
            name: SQLValue.text(stmt, 1),
            preset: preset,
            type: type,
            baseURL: SQLValue.text(stmt, 4),
            wireAPI: wireAPI,
            wireModel: SQLValue.text(stmt, 6),
            headers: headers,
            offline: SQLValue.int64(stmt, 8) != 0,
            isDefault: SQLValue.int64(stmt, 9) != 0,
            createdAt: SQLValue.parseDate(SQLValue.text(stmt, 10)),
            updatedAt: SQLValue.parseDate(SQLValue.text(stmt, 11))
        )
    }
}
