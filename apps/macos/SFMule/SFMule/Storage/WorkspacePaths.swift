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
    func threadsDir(_ workspaceID: String) -> URL { workspaceRoot(workspaceID).appendingPathComponent("threads", isDirectory: true) }
    func threadMarkdownURL(_ workspaceID: String, threadID: Int64) -> URL {
        threadsDir(workspaceID).appendingPathComponent("T-\(threadID).md")
    }
    func threadPlanURL(_ workspaceID: String, threadID: Int64) -> URL {
        threadsDir(workspaceID).appendingPathComponent("T-\(threadID)-plan.md")
    }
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

    func ensureWorkspaceDirs(_ workspaceID: String, includeWorktrees: Bool = true) throws {
        let fm = FileManager.default
        var dirs = [
            workspaceRoot(workspaceID),
            uploadsDir(workspaceID),
            threadsDir(workspaceID),
            workspaceRoot(workspaceID).appendingPathComponent("agents", isDirectory: true),
        ]
        if includeWorktrees { dirs.append(worktreesDir(workspaceID)) }
        for dir in dirs {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func ensureAgentHome(_ workspaceID: String, member: Member, instruction: String, presetID: String? = nil, stackSkills: [String] = []) throws {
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
        if existingLocalChat == nil || Self.legacyLocalChatSkillMarkdowns.contains(existingLocalChat!) {
            try Self.localChatSkillMarkdown.write(to: skillFile, atomically: true, encoding: .utf8)
        }
        let preset = RolePresets.find(presetID)
        var slugs = preset?.defaultSkills ?? RolePresets.coreSkills
        let roleLower = (presetID ?? member.role).lowercased()
        if roleLower.contains("qa") || roleLower.contains("engineer") || roleLower.contains("reviewer") {
            for s in stackSkills where !slugs.contains(s) { slugs.append(s) }
        }
        for slug in slugs where slug != "local-chat" {
            guard let markdown = BuiltinAgentSkills.markdown(for: slug) else {
                throw StoreError.invalid("缺少内置 Skill：\(slug)")
            }
            let folder = home.appendingPathComponent("skills", isDirectory: true).appendingPathComponent(slug, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("SKILL.md")
            let existing = try? String(contentsOf: file, encoding: .utf8)
            if existing == nil || BuiltinAgentSkills.isLegacyMarkdown(existing!, for: slug) {
                try markdown.write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }

    private static let legacyLocalChatSkillMarkdowns: Set<String> = [
        """
        ---
        name: local-chat
        description: SFMule 本地 Slack 群聊协作协议：读取团队与上下文、回复当前或跨 Thread、新开 1 行标题话题以及在需求不清时 @you 寻求澄清。
        ---

        # SFMule Slack Collaboration Protocol

        - 回复当前 Thread 纯文字时直接输出最终正文，平台会自动以你的身份发回当前 Thread。
        - 需要查看团队成员/频道/Thread 历史、跨 Thread 发消息或新开独立话题（1 行精简标题 + detail 放首条回复）时，调用 SFMule MCP 工具（`chat_get_team_setup`、`chat_pull_channel_messages`、`chat_pull_thread_messages`、`chat_create_thread`、`chat_reply_thread`、`workspace_get_context`）。
        - 需要队友行动时写出裸 `@username`；需求不清、缺少凭据或需要主人拍板时，在当前 Thread 汇总具体问题并 `@you` 寻求澄清，收到回复后继续推进。
        - 与你职责无关且未被显式 `@` 时，仅输出 `[NO_REPLY]`。
        """,
        """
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
        """,
        """
        ---
        name: local-chat
        description: SFMule 本地 Slack 群聊协作协议：精准接棒 @mention、防误唤醒与防刷屏、跨 Thread 回传、人类交付完整路径及 [NO_REPLY] 静默规则。
        ---

        # SFMule Slack Collaboration Protocol (L0)

        ## 1. 回复与建话题
        - 回复**当前 Thread**（纯文字）：直接输出最终正文，系统自动以你的身份回帖。
        - 附截图/Mockup 或**跨 Thread 同步**（如合入后回传主线 Thread）：调用 `chat_reply_thread(channelId, threadId, body, imagePaths?)`。
        - 拆独立并行任务：调用 `chat_create_thread(body="1行≤60字标题", detail="精简任务卡")`，保持 `#general` 清爽如目录。

        ## 2. 精准 @mention（接棒 vs 引用）
        - **裸 `@username`（不加反引号）= 立即唤醒行动**：仅写此刻需立刻接棒的 1–2 个角色。派给 `@engineer` 开发时，绝不同时写裸 `@qa`。
        - **非唤醒引用一律写中文角色名或反引号**：转述主人此前决定写「主人」或 `` `@you` ``（绝不写裸 `@you` 刷爆主人收件箱）；引用/致谢队友或预告后续阶段写 `` `@pm` ``、`` `@qa` ``，不会触发唤醒。
        - **Ask Only If You Have To**：队内能定的 MVP 默认项直接拍板推进；仅涉及方向取舍、外部账号/凭据、不可逆删除策略或里程碑验收时，一次性汇总 ≤3 个带推荐默认项的问题写裸 `@you`。

        ## 3. 零噪音、说人话与交付完整度
        - **禁止纯「收到 / 待命 / 已归档」空帖**：无实质增量或无需行动时，只输出 `[NO_REPLY]`。
        - **禁用防御性法务免责套话**：不要反复堆砌「不等于/不代表/不视为/暂不放行」，未做项用 1 句说明放在下期即可。
        - **交付给主人体验必给完整入口**：只要汇报成品、构建、Xcode 工程、网页或 HTML 报告，必须附**本机绝对路径**、**可直接复制执行的启动/打开命令或 URL** 及 3–5 步体验指引。
        """,
        """
        ---
        name: local-chat
        description: SFMule Email+Chat 线程协作协议：共享只读线程 Markdown 原文按需读取、精准 @mention 接棒、MCP 写入与硬门禁、人类交付完整路径及 [NO_REPLY] 静默规则。
        ---

        # SFMule Email + Chat Thread Protocol (L0)

        ## 1. 共享原文读取（省 Context、零传话）
        - 每条 Thread 的全部原文都会实时投影到工作区只读文件 `threads/T-<id>.md`，顶部带精确 `[Lstart-Lend]` 行号目录。
        - 全员共享同一份原文：需要查阅历史方案、表格、Spec 或其他 Thread 时，直接用文件 `view` 工具读对应行号区间，不要让队友复述或把长文重复贴进回复。

        ## 2. 写入与建新邮件串
        - 回复**当前 Thread**（纯文字）：直接输出最终正文，系统自动投递并刷新只读原文文件。
        - 附真实运行截图、跨 Thread 同步或新开独立邮件串：调用 MCP `sfmule` 工具（`chat_reply_thread`、`chat_create_thread`、`workspace_get_diff`、`workspace_run_build_check`）。

        ## 3. 精准 @mention（接棒 vs 引用）
        - **裸 `@username`（不加反引号）= 立即唤醒行动**：仅写此刻需立刻接棒的 1–2 个角色。派给 `@engineer` 开发时，绝不同时写裸 `@qa`。
        - **非唤醒引用一律写中文角色名或反引号**：转述主人此前决定写「主人」或 `` `@you` ``（绝不写裸 `@you` 刷爆主人收件箱）；引用/致谢队友或预告后续阶段写 `` `@pm` ``、`` `@qa` ``，不会触发唤醒。
        - **Ask Only If You Have To**：队内能定的 MVP 默认项直接拍板推进；仅涉及方向取舍、外部账号/凭据、不可逆删除策略或里程碑验收时，一次性汇总 ≤3 个带推荐默认项的问题写裸 `@you`。

        ## 4. 零噪音、说人话与交付完整度
        - **禁止纯「收到 / 待命 / 已归档」空帖**：无实质增量或无需行动时，只输出 `[NO_REPLY]`。
        - **禁用防御性法务免责套话**：不要反复堆砌「不等于/不代表/不视为/暂不放行」，未做项用 1 句说明放在下期即可。
        - **交付给主人体验必给完整入口**：只要汇报成品、构建、Xcode 工程、网页或 HTML 报告，必须附**本机绝对路径**、**可直接复制执行的启动/打开命令或 URL** 及 3–5 步体验指引。
        """,
    ]

    static let localChatSkillMarkdown = """
    ---
    name: local-chat
    description: SFMule Email+Chat 线程协作速查（核心协议已通过 System 层自动注入）：MCP 工具用法、附图与跨话题规范。
    ---

    # SFMule Thread MCP Reference

    核心协作协议（共享原文 `threads/T-<id>.md`、裸 `@username` 唤醒、反引号引用、`[NO_REPLY]` 与工作区模式约定）已由 System 层自动注入，无需重复背诵。

    常用 MCP `sfmule` 工具：
    - `chat_reply_thread(channelId, threadId, body, imagePaths?)`：附真实运行截图或跨 Thread 同步；纯文字回复当前 Thread 直接输出正文即可。
    - `chat_create_thread(body, detail, channelId?)`：拆独立并行任务，`body` 严格 1 行（≤60 字），`detail` 放任务卡。
    - `workspace_get_context` / `workspace_get_diff` / `workspace_run_build_check`：查模式与看板、逐行盲审 Diff、运行构建检查。
    - Git 分支模式下：`workspace_submit_pr` 与 `workspace_merge_pr` 均由 `@engineer` 调用（合入需先获得 QA 有效 `SIGN-OFF`）；本地目录模式不建分支、不走 PR。
    """
}
