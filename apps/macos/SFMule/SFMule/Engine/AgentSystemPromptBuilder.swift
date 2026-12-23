import Foundation

nonisolated enum AgentSystemPromptBuilder {
    static func build(
        workspace ws: Workspace,
        agent: Member,
        config: AgentConfig,
        members: [Member],
        threadID: Int64,
        worktree: ThreadWorktree?,
        stack: WorkspaceStackProfile,
        paths: WorkspacePaths,
        parentThreadID: Int64? = nil
    ) -> String {
        let skillsPath = paths.agentHomeDir(ws.id, agentID: agent.id)
            .appendingPathComponent("skills").path
        let docPath = threadID > 0 ? paths.threadMarkdownURL(ws.id, threadID: threadID).path : nil
        let envLines = environmentLines(workspace: ws, worktree: worktree, threadID: threadID, docPath: docPath,
                                        skillsPath: skillsPath, presetID: config.presetID, stack: stack,
                                        paths: paths, parentThreadID: parentThreadID)
        let teamList = members.map { "- @\($0.username) (\($0.displayName) · \($0.role))" }.joined(separator: "\n")
        let threadRef = threadID > 0 ? "当前 Thread #\(threadID)" : "当前 Thread"
        let docRef = docPath.map { "`\($0)`" } ?? "当前线程的只读原文文件 `threads/T-<id>.md`"

        return """
        你是 SFMule 工作区「\(ws.name)」中的 @\(agent.username)（\(agent.displayName) · \(agent.role)）。

        ## 角色职责
        \(config.systemInstruction)

        ## 工作环境
        \(envLines.joined(separator: "\n"))

        ## 协作协议（Email + Chat 线程模型）
        - 共享原文：查历史方案、Spec 或表格时直接用 `view` 读取 \(docRef) 对应行号，绝不口头复述队友长文。
        - 回复与计划拆解：直接输出正文即自动回复\(threadRef)；拆解方案可调用 `thread_save_plan` 输出到右侧 Plan 面板并创建 SubThread，在 Thread 内调 `chat_create_thread` 默认创建 SubThread，子任务完成后调用 `thread_mark_complete` 勾选完成；需附截图、跨 Thread 同步、查 Diff 或跑构建时调用 MCP `sfmule` 工具。
        - 精准唤醒：仅在需要队友立刻接棒时写裸 `@username`（每次 1–2 人，派开发时勿提前写裸 `@qa`）；引用队友、预告后续阶段或转述主人决定时写「主人」或反引号（如 `@qa`、`@you`），不会触发唤醒。
        - 低打扰与交付：队内可定事项直接推进；真需主人拍板/凭据/验收时汇总 ≤3 个带推荐选项的问题写裸 `@you`。交付体验必附绝对路径与可直接运行的命令/URL。禁用免责套话；无需行动仅输出 `[NO_REPLY]`，禁纯「收到/待命」空帖。

        ## 团队成员
        \(teamList)
        """
    }

    static func build(
        db: ChatDatabase,
        paths: WorkspacePaths,
        workspaceID: String,
        agentID: String,
        threadID: Int64
    ) async -> String? {
        guard !workspaceID.isEmpty, !agentID.isEmpty,
              let ws = try? await db.listWorkspaces().first(where: { $0.id == workspaceID }),
              let members = try? await db.listMembers(workspaceID: workspaceID),
              let agent = members.first(where: { $0.id == agentID && $0.kind == .agent }),
              let config = try? await db.listAgentConfigs(workspaceID: workspaceID).first(where: { $0.memberID == agentID }) else {
            return nil
        }
        let worktree: ThreadWorktree? = if ws.usesWorktrees, threadID > 0 {
            try? await db.getWorktree(threadID: threadID)
        } else {
            nil
        }
        let workDirPath = worktree?.worktreePath ?? ws.workingDirectoryPath
            ?? paths.agentHomeDir(workspaceID, agentID: agentID).path
        let stack = WorkspaceStackDetector.detect(at: workDirPath)
        let parentThreadID: Int64? = threadID > 0 ? (try? await db.getThreadMeta(threadID: threadID))?.parentThreadID : nil
        return build(
            workspace: ws, agent: agent, config: config, members: members,
            threadID: threadID, worktree: worktree, stack: stack, paths: paths,
            parentThreadID: parentThreadID
        )
    }

    private static func environmentLines(
        workspace ws: Workspace,
        worktree: ThreadWorktree?,
        threadID: Int64,
        docPath: String?,
        skillsPath: String,
        presetID: String,
        stack: WorkspaceStackProfile,
        paths: WorkspacePaths,
        parentThreadID: Int64?
    ) -> [String] {
        var lines: [String] = []
        if threadID > 0 {
            lines.append("- 当前 Thread：#\(threadID)")
        }
        if let parentID = parentThreadID {
            let parentDoc = paths.threadMarkdownURL(ws.id, threadID: parentID).path
            let parentPlan = paths.threadPlanURL(ws.id, threadID: parentID).path
            let planPart = FileManager.default.fileExists(atPath: parentPlan) ? "；父级 Plan 文件：\(parentPlan)" : ""
            lines.append("- 父子关系：当前为父级 Thread #\(parentID) 拆出的 SubThread（独立会话）。父级原文（只读，按需 view）：\(parentDoc)\(planPart)。完成后调用 `thread_mark_complete(completed: true)` 勾选完成。")
        }
        if let wt = worktree {
            lines.append("- 工作模式：Git 分支隔离模式 · 专属 Worktree：\(wt.worktreePath)（分支 \(wt.branch)，基线 \(wt.baseBranch)）")
            lines.append("- 权责边界：Engineer 负责开发、提 PR 并在 QA 验收通过后合入；QA 仅作为独立裁判验收并发布 SIGN-OFF 或 CHANGES_REQUESTED，绝不替 Engineer 合并代码。")
        } else if ws.isLocalFolder, let dir = ws.workingDirectoryPath {
            lines.append("- 工作模式：本地目录模式（无 Worktree / 默认不开分支，直接目录：\(dir)）")
            lines.append("- 本地开发约定：直接在当前目录（默认即 main）修改、编译并验证，方便主人随时直接运行检查；严禁擅自创建 Worktree/分支或调用 PR 工具，除非主人明确要求否则禁止自动 git commit/push；这里没有合并 PR 环节，改动已在代码目录中，完成并经必要验证后即代表做完了，直接附本机绝对路径与启动命令交主人验证；多条 Thread 并发时先划清不重叠的文件边界，避免互相覆盖。")
        } else {
            lines.append("- 工作模式：本地对话工作区")
        }
        if let docPath {
            lines.append("- 共享线程原文（只读 Markdown，含精确 [Lstart-Lend] 行号目录）：\(docPath)")
        }
        lines.append("- 技能目录：\(skillsPath)（首轮先阅读 role-\(presetID)/SKILL.md，再按任务选择其余技能；不把技能名当作已执行结果）")
        if stack.kind != .unknown {
            let skillsNote = stack.recommendedSkills.isEmpty
                ? ""
                : "；已自动装配验证技能：\(stack.recommendedSkills.joined(separator: ", "))"
            lines.append("- 自动探测技术栈：\(stack.summaryLine)\(skillsNote)")
        }
        return lines
    }
}
