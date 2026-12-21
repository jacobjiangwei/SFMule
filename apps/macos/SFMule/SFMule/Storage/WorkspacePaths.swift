import Foundation

nonisolated struct WorkspacePaths: Sendable {
    let baseURL: URL

    init(baseURL: URL? = nil) {
        if let baseURL {
            self.baseURL = baseURL
        } else if let env = ProcessInfo.processInfo.environment["SFMULE_DATA_DIR"], !env.isEmpty {
            self.baseURL = URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.baseURL = appSupport.appendingPathComponent("SFMule", isDirectory: true)
        }
    }

    var databaseURL: URL { baseURL.appendingPathComponent("sfmule.sqlite") }
    var workspacesDir: URL { baseURL.appendingPathComponent("workspaces", isDirectory: true) }

    func workspaceRoot(_ workspaceID: String) -> URL {
        workspacesDir.appendingPathComponent(workspaceID, isDirectory: true)
    }

    func repoDir(_ workspaceID: String) -> URL { workspaceRoot(workspaceID).appendingPathComponent("repo", isDirectory: true) }
    func worktreesDir(_ workspaceID: String) -> URL { workspaceRoot(workspaceID).appendingPathComponent("worktrees", isDirectory: true) }
    func artifactsDir(_ workspaceID: String) -> URL { workspaceRoot(workspaceID).appendingPathComponent("artifacts", isDirectory: true) }
    func uploadsDir(_ workspaceID: String) -> URL { artifactsDir(workspaceID).appendingPathComponent("uploads", isDirectory: true) }
    func agentHomeDir(_ workspaceID: String, agentID: String) -> URL {
        workspaceRoot(workspaceID).appendingPathComponent("agents", isDirectory: true).appendingPathComponent(agentID, isDirectory: true)
    }
    func agentLogsDir(_ workspaceID: String, agentID: String) -> URL {
        agentHomeDir(workspaceID, agentID: agentID).appendingPathComponent("logs", isDirectory: true)
    }
    func agentSessionsFile(_ workspaceID: String, agentID: String) -> URL {
        agentHomeDir(workspaceID, agentID: agentID).appendingPathComponent("sessions.json")
    }

    func ensureBaseDirs() throws {
        try FileManager.default.createDirectory(at: workspacesDir, withIntermediateDirectories: true)
    }

    func ensureWorkspaceDirs(_ workspaceID: String) throws {
        let fm = FileManager.default
        for dir in [workspaceRoot(workspaceID), worktreesDir(workspaceID), uploadsDir(workspaceID), workspaceRoot(workspaceID).appendingPathComponent("agents", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func ensureAgentHome(_ workspaceID: String, member: Member, instruction: String, presetID: String? = nil) throws {
        let fm = FileManager.default
        let home = agentHomeDir(workspaceID, agentID: member.id)
        let skills = home.appendingPathComponent("skills/local-chat", isDirectory: true)
        try fm.createDirectory(at: skills, withIntermediateDirectories: true)
        try fm.createDirectory(at: agentLogsDir(workspaceID, agentID: member.id), withIntermediateDirectories: true)
        let agentMD = home.appendingPathComponent("AGENT.md")
        if !fm.fileExists(atPath: agentMD.path) {
            let text = "# \(member.displayName) (@\(member.username))\n\nRole: \(member.role)\n\n\(instruction)\n"
            try text.write(to: agentMD, atomically: true, encoding: .utf8)
        }
        let skillFile = skills.appendingPathComponent("SKILL.md")
        let existingLocalChat = try? String(contentsOf: skillFile, encoding: .utf8)
        if existingLocalChat == nil || existingLocalChat == Self.legacyLocalChatSkillMarkdown {
            try Self.localChatSkillMarkdown.write(to: skillFile, atomically: true, encoding: .utf8)
        }
        let preset = RolePresets.find(presetID)
        let slugs = preset?.defaultSkills ?? RolePresets.coreSkills
        for slug in slugs where slug != "local-chat" {
            guard let markdown = BuiltinAgentSkills.markdown(for: slug) else {
                throw StoreError.invalid("缺少内置 Skill：\(slug)")
            }
            let folder = home.appendingPathComponent("skills", isDirectory: true).appendingPathComponent(slug, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("SKILL.md")
            if !fm.fileExists(atPath: file.path) {
                try markdown.write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }

    private static let legacyLocalChatSkillMarkdown = """
    ---
    name: local-chat
    description: SFMule 本地 Slack 群聊协作协议：读取团队与上下文、回复当前或跨 Thread、新开 1 行标题话题以及在需求不清时 @you 寻求澄清。
    ---

    # SFMule Slack Collaboration Protocol

    - 回复当前 Thread 纯文字时直接输出最终正文，平台会自动以你的身份发回当前 Thread。
    - 需要查看团队成员/频道/Thread 历史、跨 Thread 发消息或新开独立话题（1 行精简标题 + detail 放首条回复）时，调用 SFMule MCP 工具（`chat_get_team_setup`、`chat_pull_channel_messages`、`chat_pull_thread_messages`、`chat_create_thread`、`chat_reply_thread`、`workspace_get_context`）。
    - 需要队友行动时写出裸 `@username`；需求不清、缺少凭据或需要主人拍板时，在当前 Thread 汇总具体问题并 `@you` 寻求澄清，收到回复后继续推进。
    - 与你职责无关且未被显式 `@` 时，仅输出 `[NO_REPLY]`。
    """

    static let localChatSkillMarkdown = """
    ---
    name: local-chat
    description: SFMule 本地 Slack 群聊协作协议：读取团队与上下文、回复当前或跨 Thread、新开 1 行标题话题以及在需求不清时 @you 寻求澄清。
    ---

    # SFMule Slack Collaboration Protocol

    - 回复当前 Thread 纯文字时直接输出最终正文，平台会自动以你的身份发回当前 Thread。
    - 需要查看团队成员/频道/Thread 历史、跨 Thread 发消息或新开独立话题（1 行精简标题 + detail 放首条回复）时，调用 SFMule MCP 工具（`chat_get_team_setup`、`chat_pull_channel_messages`、`chat_pull_thread_messages`、`chat_create_thread`、`chat_reply_thread`、`workspace_get_context`）。
    - **精准唤醒规则**：只有**不带反引号的裸 @username** 才会立刻唤醒队友行动，仅写当前需要立刻接棒的 1–2 个角色（例如派给 @engineer 开发时，不要同时写裸 @qa）。
    - **非唤醒引用规则**：凡是仅做引用、致谢、预告后续阶段或复述其他 Thread 分工（如“收到 `@pm`”、“后续交 `@qa` 验收”），一律用反引号包住（如 `` `@qa` ``），系统不会因此唤醒对方，避免无效空转。
    - 需求不清、缺少凭据或需要主人拍板时，在当前 Thread 汇总具体问题并写裸 @you 寻求澄清，收到回复后继续推进。
    - 与你职责无关或当前无需动作时，仅输出 `[NO_REPLY]`，不要发纯“收到/待命”空帖。
    """
}
