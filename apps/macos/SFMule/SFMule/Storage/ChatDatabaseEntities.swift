import Foundation
import SQLite3

extension ChatDatabase {
    func localHuman() throws -> Member {
        let stmt = try sql.prepare("SELECT id, workspaceID, username, displayName, kind, role, bio FROM members WHERE id = ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, Self.localHumanID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw StoreError.notFound("本地用户不存在") }
        return readMember(stmt)
    }

    func listWorkspaces() throws -> [Workspace] {
        let stmt = try sql.prepare("SELECT id, name, shortName, gitURL, defaultBranch, rootPath, repoPath, status, error, createdAt, updatedAt, mode FROM workspaces ORDER BY createdAt ASC")
        defer { sqlite3_finalize(stmt) }
        var out: [Workspace] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(readWorkspace(stmt)) }
        return out
    }

    func createWorkspaceRecord(
        id: String, name: String, shortName: String, mode: WorkspaceMode = .gitWorktree,
        gitURL: String, defaultBranch: String, rootPath: String, repoPath: String?
    ) throws -> Workspace {
        let now = Date()
        let resolvedBranch = mode == .localFolder ? "" : (defaultBranch.isEmpty ? "main" : defaultBranch)
        let ws = Workspace(
            id: id, name: name, shortName: shortName, mode: mode, gitURL: gitURL,
            defaultBranch: resolvedBranch,
            rootPath: rootPath, repoPath: repoPath, status: "ready", error: nil, createdAt: now, updatedAt: now
        )
        let stmt = try sql.prepare("INSERT INTO workspaces(id, name, shortName, mode, gitURL, defaultBranch, rootPath, repoPath, status, error, createdAt, updatedAt) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, ws.id); SQLValue.bindText(stmt, 2, ws.name); SQLValue.bindText(stmt, 3, ws.shortName)
        SQLValue.bindText(stmt, 4, ws.mode.rawValue); SQLValue.bindText(stmt, 5, ws.gitURL); SQLValue.bindText(stmt, 6, ws.defaultBranch)
        SQLValue.bindText(stmt, 7, ws.rootPath); SQLValue.bindText(stmt, 8, ws.repoPath); SQLValue.bindText(stmt, 9, ws.status)
        SQLValue.bindText(stmt, 10, ws.error); SQLValue.bindText(stmt, 11, SQLValue.iso(ws.createdAt)); SQLValue.bindText(stmt, 12, SQLValue.iso(ws.updatedAt))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        _ = try recordEvent(workspaceID: ws.id, type: "workspace.created", payloadJSON: SQLValue.encodeJSON(ws))
        _ = try createChannel(workspaceID: ws.id, name: "general", topic: "主协作频道：1 行标题开新话题，详情在右侧 Thread 讨论")
        return ws
    }

    func updateWorkspaceRepo(workspaceID: String, repoPath: String?, defaultBranch: String, status: String, error: String?) throws {
        let stmt = try sql.prepare("UPDATE workspaces SET repoPath = ?, defaultBranch = ?, status = ?, error = ?, updatedAt = ? WHERE id = ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, repoPath); SQLValue.bindText(stmt, 2, defaultBranch)
        SQLValue.bindText(stmt, 3, status); SQLValue.bindText(stmt, 4, error)
        SQLValue.bindText(stmt, 5, SQLValue.iso(Date())); SQLValue.bindText(stmt, 6, workspaceID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
    }

    func listChannels(workspaceID: String) throws -> [Channel] {
        let stmt = try sql.prepare("SELECT id, workspaceID, name, topic FROM channels WHERE workspaceID = ? ORDER BY CASE WHEN name='general' THEN 0 ELSE 1 END, name ASC")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        var out: [Channel] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(Channel(id: SQLValue.text(stmt, 0), workspaceID: SQLValue.text(stmt, 1), name: SQLValue.text(stmt, 2), topic: SQLValue.text(stmt, 3)))
        }
        return out
    }

    func createChannel(workspaceID: String, name: String, topic: String = "") throws -> Channel {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "^#", with: "", options: .regularExpression)
        guard !clean.isEmpty else { throw StoreError.invalid("频道名不能为空") }
        let ch = Channel(id: "\(workspaceID):\(clean)", workspaceID: workspaceID, name: clean, topic: topic)
        let stmt = try sql.prepare("INSERT INTO channels(id, workspaceID, name, topic) VALUES (?, ?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, ch.id); SQLValue.bindText(stmt, 2, ch.workspaceID); SQLValue.bindText(stmt, 3, ch.name); SQLValue.bindText(stmt, 4, ch.topic)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        _ = try recordEvent(workspaceID: workspaceID, type: "channel.created", payloadJSON: SQLValue.encodeJSON(ch))
        return ch
    }

    func listMembers(workspaceID: String) throws -> [Member] {
        let stmt = try sql.prepare("SELECT id, workspaceID, username, displayName, kind, role, bio FROM members WHERE workspaceID IS NULL OR workspaceID = ? ORDER BY kind DESC, username ASC")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        var out: [Member] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(readMember(stmt)) }
        return out
    }

    func updateLocalHumanDisplayName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else {
            throw StoreError.invalid("显示名须为 1–40 个字符")
        }
        let stmt = try sql.prepare("UPDATE members SET displayName = ? WHERE id = ? AND kind = 'human'")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, trimmed); SQLValue.bindText(stmt, 2, Self.localHumanID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
    }

    func listAgentConfigs(workspaceID: String) throws -> [AgentConfig] {
        let stmt = try sql.prepare("""
        SELECT c.memberID, c.presetID, c.provider, c.model, c.systemInstruction, c.enabled, c.lastError, c.updatedAt, c.enabledMcpServers, c.disabledTools, c.customProviderID
        FROM agent_configs c JOIN members m ON m.id = c.memberID WHERE m.workspaceID = ? ORDER BY m.username ASC
        """)
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, workspaceID)
        var out: [AgentConfig] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let mcpData = Data(SQLValue.text(stmt, 8).utf8)
            let mcpServers = try JSONDecoder().decode([String].self, from: mcpData)
            let disabledTools = try JSONDecoder().decode([String].self, from: Data(SQLValue.text(stmt, 9).utf8))
            out.append(AgentConfig(
                memberID: SQLValue.text(stmt, 0), presetID: SQLValue.text(stmt, 1),
                provider: CLIProviderKind(rawValue: SQLValue.text(stmt, 2)) ?? .copilot,
                model: SQLValue.text(stmt, 3), systemInstruction: SQLValue.text(stmt, 4),
                enabledMcpServers: mcpServers,
                disabledTools: disabledTools,
                enabled: SQLValue.int64(stmt, 5) != 0, lastError: SQLValue.optText(stmt, 6),
                updatedAt: SQLValue.parseDate(SQLValue.text(stmt, 7)),
                customProviderID: SQLValue.optText(stmt, 10)
            ))
        }
        return out
    }

    func createAgent(workspaceID: String, presetID: String?, customRole: String = "", username: String, displayName: String, provider: CLIProviderKind, model: String, instruction: String, customProviderID: String? = nil) throws -> (Member, AgentConfig) {
        let preset = RolePresets.find(presetID)
        let roleText = preset?.roleLabel ?? (customRole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Agent" : customRole.trimmingCharacters(in: .whitespacesAndNewlines))
        let baseUser = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "^@", with: "", options: .regularExpression)
        let existing = Set(try listMembers(workspaceID: workspaceID).map { $0.username.lowercased() })
        let fallbackUser = preset?.defaultUsername ?? (roleText.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "_")))
        let candidate = baseUser.isEmpty ? (fallbackUser.isEmpty ? "agent" : fallbackUser) : baseUser
        var finalUser = candidate
        var n = 2
        while existing.contains(finalUser) { finalUser = "\(candidate)\(n)"; n += 1 }
        let finalName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (preset?.defaultDisplayName ?? roleText) : displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalInst = instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (preset?.systemInstruction ?? "你是团队的 \(roleText)，遵循 SFMule 群聊规范，遇不清楚的地方在 Thread 内 @you 确认。") : instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCustomProviderID: String? = customProviderID.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let member = Member(id: "agent-\(UUID().uuidString.lowercased())", workspaceID: workspaceID, username: finalUser, displayName: finalName, kind: .agent, role: roleText, bio: preset?.bio ?? roleText)
        let config = AgentConfig(memberID: member.id, presetID: preset?.id ?? "custom", provider: provider, model: model.isEmpty ? AgentModelCatalog.defaultModel : model, systemInstruction: finalInst, enabled: true, lastError: nil, updatedAt: Date(), customProviderID: normalizedCustomProviderID)
        let mStmt = try sql.prepare("INSERT INTO members(id, workspaceID, username, displayName, kind, role, bio) VALUES (?, ?, ?, ?, 'agent', ?, ?)")
        defer { sqlite3_finalize(mStmt) }
        SQLValue.bindText(mStmt, 1, member.id); SQLValue.bindText(mStmt, 2, workspaceID); SQLValue.bindText(mStmt, 3, member.username)
        SQLValue.bindText(mStmt, 4, member.displayName); SQLValue.bindText(mStmt, 5, member.role); SQLValue.bindText(mStmt, 6, member.bio)
        guard sqlite3_step(mStmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        let cStmt = try sql.prepare("INSERT INTO agent_configs(memberID, presetID, provider, model, systemInstruction, enabled, lastError, updatedAt, customProviderID) VALUES (?, ?, ?, ?, ?, 1, NULL, ?, ?)")
        defer { sqlite3_finalize(cStmt) }
        SQLValue.bindText(cStmt, 1, config.memberID); SQLValue.bindText(cStmt, 2, config.presetID); SQLValue.bindText(cStmt, 3, config.provider.rawValue)
        SQLValue.bindText(cStmt, 4, config.model); SQLValue.bindText(cStmt, 5, config.systemInstruction); SQLValue.bindText(cStmt, 6, SQLValue.iso(config.updatedAt))
        SQLValue.bindText(cStmt, 7, config.customProviderID)
        guard sqlite3_step(cStmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
        try paths.ensureAgentHome(workspaceID, member: member, instruction: finalInst, presetID: config.presetID)
        _ = try recordEvent(workspaceID: workspaceID, type: "agent.created", payloadJSON: SQLValue.encodeJSON(member))
        return (member, config)
    }

    func updateAgentConfig(_ config: AgentConfig) throws {
        guard Set(config.disabledTools).isSubset(of: Set(AgentToolCatalog.builtins.map(\.id))) else {
            throw StoreError.invalid("Agent 工具配置包含未知工具")
        }
        let stmt = try sql.prepare("UPDATE agent_configs SET provider = ?, model = ?, systemInstruction = ?, enabled = ?, lastError = ?, updatedAt = ?, enabledMcpServers = ?, disabledTools = ?, customProviderID = ? WHERE memberID = ?")
        defer { sqlite3_finalize(stmt) }
        SQLValue.bindText(stmt, 1, config.provider.rawValue); SQLValue.bindText(stmt, 2, config.model)
        SQLValue.bindText(stmt, 3, config.systemInstruction); SQLValue.bindInt64(stmt, 4, config.enabled ? 1 : 0)
        SQLValue.bindText(stmt, 5, config.lastError); SQLValue.bindText(stmt, 6, SQLValue.iso(Date()))
        let mcpJSON = String(decoding: try JSONEncoder().encode(config.enabledMcpServers), as: UTF8.self)
        let toolsJSON = String(decoding: try JSONEncoder().encode(config.disabledTools), as: UTF8.self)
        SQLValue.bindText(stmt, 7, mcpJSON); SQLValue.bindText(stmt, 8, toolsJSON)
        let normalizedCustomProviderID: String? = config.customProviderID.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        SQLValue.bindText(stmt, 9, normalizedCustomProviderID)
        SQLValue.bindText(stmt, 10, config.memberID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(sql.lastError()) }
    }

    func readWorkspace(_ stmt: OpaquePointer) -> Workspace {
        Workspace(
            id: SQLValue.text(stmt, 0), name: SQLValue.text(stmt, 1), shortName: SQLValue.text(stmt, 2),
            mode: WorkspaceMode(rawValue: SQLValue.text(stmt, 11)) ?? .gitWorktree,
            gitURL: SQLValue.text(stmt, 3), defaultBranch: SQLValue.text(stmt, 4), rootPath: SQLValue.text(stmt, 5),
            repoPath: SQLValue.optText(stmt, 6), status: SQLValue.text(stmt, 7), error: SQLValue.optText(stmt, 8),
            createdAt: SQLValue.parseDate(SQLValue.text(stmt, 9)), updatedAt: SQLValue.parseDate(SQLValue.text(stmt, 10))
        )
    }

    func readMember(_ stmt: OpaquePointer) -> Member {
        Member(
            id: SQLValue.text(stmt, 0), workspaceID: SQLValue.optText(stmt, 1), username: SQLValue.text(stmt, 2),
            displayName: SQLValue.text(stmt, 3), kind: MemberKind(rawValue: SQLValue.text(stmt, 4)) ?? .agent,
            role: SQLValue.text(stmt, 5), bio: SQLValue.text(stmt, 6)
        )
    }
}
