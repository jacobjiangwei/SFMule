import Foundation
import SQLite3

actor ChatDatabase {
    let sql: SQLiteHandle
    let paths: WorkspacePaths
    private var eventContinuations: [UUID: AsyncStream<StoredEvent>.Continuation] = [:]

    static let localHumanID = "human-local"

    init(paths: WorkspacePaths) throws {
        self.paths = paths
        try paths.ensureBaseDirs()
        self.sql = try SQLiteHandle(path: paths.databaseURL.path)
        try Self.migrate(sql)
        try Self.refreshUnmodifiedRoleInstructions(sql)
        try Self.seedLocalHuman(sql)
    }

    private static func refreshUnmodifiedRoleInstructions(_ sql: SQLiteHandle) throws {
        let stmt = try sql.prepare("UPDATE agent_configs SET systemInstruction = ? WHERE presetID = ? AND systemInstruction = ?")
        defer { sqlite3_finalize(stmt) }
        for preset in RolePresets.all {
            for legacy in RolePresets.legacyInstructions[preset.id] ?? [] {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                SQLValue.bindText(stmt, 1, preset.systemInstruction)
                SQLValue.bindText(stmt, 2, preset.id)
                SQLValue.bindText(stmt, 3, legacy)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
            }
        }
    }

    private static func migrate(_ sql: SQLiteHandle) throws {
        try sql.exec("""
        PRAGMA busy_timeout = 5000;
        PRAGMA journal_mode = WAL;
        PRAGMA foreign_keys = ON;
        CREATE TABLE IF NOT EXISTS workspaces (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, shortName TEXT NOT NULL,
          mode TEXT NOT NULL DEFAULT 'gitWorktree',
          gitURL TEXT NOT NULL DEFAULT '', defaultBranch TEXT NOT NULL DEFAULT 'main',
          rootPath TEXT NOT NULL, repoPath TEXT, status TEXT NOT NULL DEFAULT 'ready',
          error TEXT, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS channels (
          id TEXT PRIMARY KEY, workspaceID TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
          name TEXT NOT NULL COLLATE NOCASE, topic TEXT NOT NULL DEFAULT '',
          UNIQUE(workspaceID, name)
        );
        CREATE TABLE IF NOT EXISTS members (
          id TEXT PRIMARY KEY, workspaceID TEXT REFERENCES workspaces(id) ON DELETE CASCADE,
          username TEXT NOT NULL COLLATE NOCASE, displayName TEXT NOT NULL,
          kind TEXT NOT NULL, role TEXT NOT NULL DEFAULT '', bio TEXT NOT NULL DEFAULT ''
        );
        CREATE UNIQUE INDEX IF NOT EXISTS idx_members_ws_user ON members(COALESCE(workspaceID, ''), username COLLATE NOCASE);
        CREATE TABLE IF NOT EXISTS agent_configs (
          memberID TEXT PRIMARY KEY REFERENCES members(id) ON DELETE CASCADE,
          presetID TEXT NOT NULL DEFAULT 'custom', provider TEXT NOT NULL DEFAULT 'copilot',
          model TEXT NOT NULL DEFAULT 'auto', systemInstruction TEXT NOT NULL DEFAULT '',
          enabledMcpServers TEXT NOT NULL DEFAULT '[]',
          disabledTools TEXT NOT NULL DEFAULT '[]',
          enabled INTEGER NOT NULL DEFAULT 1, lastError TEXT, updatedAt TEXT NOT NULL,
          customProviderID TEXT
        );
        CREATE TABLE IF NOT EXISTS custom_llm_providers (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          preset TEXT NOT NULL DEFAULT 'custom',
          type TEXT NOT NULL DEFAULT 'openai',
          baseURL TEXT NOT NULL DEFAULT '',
          wireAPI TEXT,
          wireModel TEXT NOT NULL DEFAULT '',
          headers TEXT NOT NULL DEFAULT '{}',
          offline INTEGER NOT NULL DEFAULT 0,
          isDefault INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL
        );
        CREATE UNIQUE INDEX IF NOT EXISTS idx_custom_llm_providers_default ON custom_llm_providers(isDefault) WHERE isDefault = 1;
        CREATE TABLE IF NOT EXISTS messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          channelID TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
          threadID INTEGER REFERENCES messages(id) ON DELETE CASCADE,
          replyToID INTEGER REFERENCES messages(id) ON DELETE SET NULL,
          authorID TEXT NOT NULL REFERENCES members(id),
          body TEXT NOT NULL, mentions TEXT NOT NULL DEFAULT '[]',
          attachments TEXT NOT NULL DEFAULT '[]', createdAt TEXT NOT NULL,
          clientID TEXT NOT NULL, UNIQUE(authorID, clientID)
        );
        CREATE INDEX IF NOT EXISTS idx_messages_scope ON messages(channelID, threadID, id);
        CREATE TABLE IF NOT EXISTS mention_reads (
          memberID TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
          messageID INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
          readAt TEXT NOT NULL, PRIMARY KEY (memberID, messageID)
        );
        CREATE TABLE IF NOT EXISTS thread_reads (
          memberID TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
          threadID INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
          lastReadMessageID INTEGER NOT NULL DEFAULT 0,
          readAt TEXT NOT NULL, PRIMARY KEY (memberID, threadID)
        );
        CREATE TABLE IF NOT EXISTS thread_worktrees (
          threadID INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
          workspaceID TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
          channelID TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
          branch TEXT NOT NULL, baseBranch TEXT NOT NULL, worktreePath TEXT NOT NULL,
          status TEXT NOT NULL, error TEXT, prNumber INTEGER, prURL TEXT, prState TEXT, updatedAt TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS thread_meta (
          threadID INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
          workspaceID TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
          parentThreadID INTEGER REFERENCES messages(id) ON DELETE CASCADE,
          status TEXT NOT NULL DEFAULT 'open',
          planFilePath TEXT,
          completedAt TEXT,
          updatedAt TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_thread_meta_parent ON thread_meta(workspaceID, parentThreadID);
        CREATE TABLE IF NOT EXISTS agent_usage (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          agentID TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
          threadID INTEGER, model TEXT NOT NULL DEFAULT '',
          inputTokens INTEGER NOT NULL DEFAULT 0, outputTokens INTEGER NOT NULL DEFAULT 0,
          cacheReadTokens INTEGER NOT NULL DEFAULT 0, cacheWriteTokens INTEGER NOT NULL DEFAULT 0,
          reasoningTokens INTEGER NOT NULL DEFAULT 0, credits REAL NOT NULL DEFAULT 0,
          durationMs INTEGER NOT NULL DEFAULT 0, createdAt TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_agent_usage_agent ON agent_usage(agentID, id);
        CREATE TABLE IF NOT EXISTS events (
          seq INTEGER PRIMARY KEY AUTOINCREMENT, workspaceID TEXT,
          type TEXT NOT NULL, payloadJSON TEXT NOT NULL
        );
        """)
        func tableColumns(_ table: String) throws -> Set<String> {
            let stmt = try sql.prepare("SELECT name FROM pragma_table_info('\(table)')")
            defer { sqlite3_finalize(stmt) }
            var names = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW { names.insert(SQLValue.text(stmt, 0)) }
            return names
        }
        if !(try tableColumns("workspaces")).contains("mode") {
            try sql.exec("ALTER TABLE workspaces ADD COLUMN mode TEXT NOT NULL DEFAULT 'gitWorktree'")
        }
        let existingColumns = try tableColumns("agent_configs")
        if !existingColumns.contains("enabledMcpServers") {
            try sql.exec("ALTER TABLE agent_configs ADD COLUMN enabledMcpServers TEXT NOT NULL DEFAULT '[]'")
        }
        if !existingColumns.contains("disabledTools") {
            try sql.exec("ALTER TABLE agent_configs ADD COLUMN disabledTools TEXT NOT NULL DEFAULT '[]'")
        }
        if !existingColumns.contains("customProviderID") {
            try sql.exec("ALTER TABLE agent_configs ADD COLUMN customProviderID TEXT")
        }
        let existingUsageColumns = try tableColumns("agent_usage")
        for (name, definition) in [("sourceKey", "TEXT"), ("creditsReported", "INTEGER NOT NULL DEFAULT 0"),
                                   ("calls", "INTEGER NOT NULL DEFAULT 0")] where !existingUsageColumns.contains(name) {
            try sql.exec("ALTER TABLE agent_usage ADD COLUMN \(name) \(definition)")
        }
        try sql.exec("CREATE UNIQUE INDEX IF NOT EXISTS idx_agent_usage_source ON agent_usage(agentID, sourceKey)")
        try sql.exec("CREATE INDEX IF NOT EXISTS idx_agent_usage_history ON agent_usage(agentID, createdAt DESC, id DESC)")
    }

    private static func seedLocalHuman(_ sql: SQLiteHandle) throws {
        let stmt = try sql.prepare("""
        INSERT OR IGNORE INTO members(id, workspaceID, username, displayName, kind, role, bio)
        VALUES (?, NULL, 'you', ?, 'human', 'Owner', ?)
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, localHumanID)
        SQLValue.bindText(stmt, 2, String(localized: "You"))
        SQLValue.bindText(stmt, 3, String(localized: "Local workspace owner"))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        // Clean up any legacy auto-seeded empty "默认工作区" that had no Git repo and zero messages.
        try sql.exec("""
        DELETE FROM workspaces
        WHERE name = '默认工作区' AND gitURL = '' AND repoPath IS NULL
          AND NOT EXISTS (
            SELECT 1 FROM messages m JOIN channels c ON c.id = m.channelID WHERE c.workspaceID = workspaces.id
          );
        """)
    }

    func subscribeEvents() -> AsyncStream<StoredEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) { eventContinuations.removeValue(forKey: id) }

    func recordEvent(workspaceID: String?, type: String, payloadJSON: String) throws -> StoredEvent {
        let event = try insertEvent(workspaceID: workspaceID, type: type, payloadJSON: payloadJSON)
        publishEvent(event)
        return event
    }

    func insertEvent(workspaceID: String?, type: String, payloadJSON: String) throws -> StoredEvent {
        let stmt = try sql.prepare("INSERT INTO events(workspaceID, type, payloadJSON) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        SQLValue.bindText(stmt, 2, type)
        SQLValue.bindText(stmt, 3, payloadJSON)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        return StoredEvent(seq: sql.lastInsertRowID(), workspaceID: workspaceID, type: type, payloadJSON: payloadJSON)
    }

    func publishEvent(_ event: StoredEvent) {
        for cont in eventContinuations.values { cont.yield(event) }
    }
}
