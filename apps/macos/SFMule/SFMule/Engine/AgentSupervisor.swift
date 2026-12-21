import Foundation

actor AgentSupervisor {
    private let db: ChatDatabase
    private let paths: WorkspacePaths
    private let logStore: AgentLogFileStore
    private let appLog: AppLogStore
    private let git: GitWorktreeManager
    private let keepAwake: PowerKeepAwake
    private let adapters: [CLIProviderKind: any AgentRuntimeAdapter]
    private let cliSessionsDirectory: URL
    private let maxAgentStreak: Int
    private var serverPort: UInt16 = 4175
    private var permissionMode: PermissionMode = .confirm
    private var states: [String: AgentLiveState] = [:]
    private var activeThreadCounts: [String: Int] = [:]
    private var busyLanes: [String: String] = [:]
    private var deletingWorkspaces: Set<String> = []
    private var threadQueues: [String: [ChatMessage]] = [:]
    private var waitingLanes: [String: (agent: Member, config: AgentConfig, workspaceID: String, rootID: Int64)] = [:]
    private var agentStreakByThread: [Int64: Int] = [:]
    private var breakerNotifiedThreads: Set<Int64> = []
    private var stopGenerations: [String: Int] = [:]
    private var turnIDsByLane: [String: String] = [:]
    private var stateHandler: (@Sendable (String, AgentLiveState) -> Void)?
    private var permissionHandler: (@Sendable (String, AgentPermissionRequest) async -> String?)?

    init(
        db: ChatDatabase, paths: WorkspacePaths, logStore: AgentLogFileStore, appLog: AppLogStore,
        git: GitWorktreeManager, keepAwake: PowerKeepAwake,
        adapters: [CLIProviderKind: any AgentRuntimeAdapter],
        cliSessionsDirectory: URL = CopilotUsageJournal.sessionsDirectory,
        maxAgentStreak: Int = 24
    ) {
        self.db = db; self.paths = paths; self.logStore = logStore; self.appLog = appLog
        self.git = git; self.keepAwake = keepAwake; self.adapters = adapters
        self.cliSessionsDirectory = cliSessionsDirectory
        self.maxAgentStreak = max(1, maxAgentStreak)
    }

    func resetThreadStreak(_ threadID: Int64) {
        agentStreakByThread[threadID] = 0
        breakerNotifiedThreads.remove(threadID)
    }

    func configure(port: UInt16, permissionMode: PermissionMode) {
        self.serverPort = port
        self.permissionMode = permissionMode
    }

    func setPermissionMode(_ mode: PermissionMode) { self.permissionMode = mode }
    func setStateHandler(_ cb: @escaping @Sendable (String, AgentLiveState) -> Void) { self.stateHandler = cb }
    func setPermissionHandler(_ cb: @escaping @Sendable (String, AgentPermissionRequest) async -> String?) { permissionHandler = cb }

    func deleteWorkspace(id: String) async throws {
        guard !busyLanes.values.contains(id), !waitingLanes.values.contains(where: { $0.workspaceID == id }) else {
            throw StoreError.invalid("工作区还有运行中或排队的 Agent，请先停止 Agent 或等回合结束")
        }
        guard deletingWorkspaces.insert(id).inserted else {
            throw StoreError.invalid("工作区正在删除")
        }
        defer { deletingWorkspaces.remove(id) }
        try await git.deleteWorkspace(id: id)
    }

    func stopAgent(_ agentID: String) async {
        stopGenerations[agentID, default: 0] += 1
        for key in threadQueues.keys.filter({ $0.hasPrefix("\(agentID):") }) {
            waitingLanes.removeValue(forKey: key)
            threadQueues.removeValue(forKey: key)
        }
        updateState(agentID, status: .offline, activity: "已手动停止", error: nil)
        for adapter in adapters.values { await adapter.cancel(agentID: agentID) }
    }

    func handleIncomingMessage(_ message: ChatMessage) async {
        guard let wsID = try? await db.channelWorkspaceID(message.channelID),
              let members = try? await db.listMembers(workspaceID: wsID),
              let configs = try? await db.listAgentConfigs(workspaceID: wsID) else { return }
        let author = members.first(where: { $0.id == message.authorID })
        let rootID = message.threadID ?? message.id
        let enabledAgents = Dictionary(uniqueKeysWithValues: configs.filter(\.enabled).map { ($0.memberID, $0) })
        let targetIDs = await resolveTargets(message: message, author: author, rootID: rootID,
                                             enabledIDs: Set(enabledAgents.keys), members: members)
            .filter { $0 != message.authorID }
        if author?.kind == .human {
            resetThreadStreak(rootID)
        } else {
            let streak = (agentStreakByThread[rootID] ?? 0) + 1
            agentStreakByThread[rootID] = streak
            if streak > maxAgentStreak {
                if !targetIDs.isEmpty {
                    await appLog.log("warn", scope: "agent",
                                     "Thread #\(rootID) 连续 Agent 发言已达上限（\(maxAgentStreak) 条），已暂停自动派发")
                    if breakerNotifiedThreads.insert(rootID).inserted {
                        _ = try? await db.postMessage(
                            channelID: message.channelID, threadID: rootID, replyToID: message.id,
                            authorID: message.authorID,
                            body: "@you 本 Thread 连续 Agent 发言已达 \(maxAgentStreak) 条防死循环上限，自动派发已暂停（本条交接未触发队友）。请回复任意内容重置计数并继续推进。"
                        )
                    }
                }
                return
            }
        }
        for targetID in targetIDs {
            guard let member = members.first(where: { $0.id == targetID }), let config = enabledAgents[targetID] else { continue }
            enqueue(agent: member, config: config, workspaceID: wsID, rootID: rootID, message: message)
        }
    }

    private func resolveTargets(message: ChatMessage, author: Member?, rootID: Int64,
                                enabledIDs: Set<String>, members: [Member]) async -> [String] {
        let explicit = message.mentions.filter { enabledIDs.contains($0) && $0 != message.authorID }
        if !explicit.isEmpty { return explicit }
        // D-047: human unmentioned follow-up in a Thread wakes only the single Thread lead.
        guard author?.kind == .human, message.threadID != nil,
              let page = try? await db.listMessages(channelID: message.channelID, threadID: rootID, limit: 40) else { return [] }
        let history = Array(page.messages.reversed())
        let latestSpeaker = history.first(where: { enabledIDs.contains($0.authorID) })
        if let latestSpeaker, latestSpeaker.mentions.contains(ChatDatabase.localHumanID) {
            return [latestSpeaker.authorID]
        }
        let coordinators = Set(members.filter { member in
            let role = member.role.lowercased()
            return role.contains("architect") || role.contains("pm") || role.contains("product")
                || role.contains("架构") || role.contains("产品")
        }.map(\.id))
        if let coordinator = history.first(where: { coordinators.contains($0.authorID) && enabledIDs.contains($0.authorID) }) {
            return [coordinator.authorID]
        }
        if let latestSpeaker { return [latestSpeaker.authorID] }
        if let mention = history.lazy.flatMap(\.mentions).first(where: { enabledIDs.contains($0) }) {
            return [mention]
        }
        return []
    }

    private func enqueue(agent: Member, config: AgentConfig, workspaceID: String, rootID: Int64, message: ChatMessage) {
        guard !deletingWorkspaces.contains(workspaceID) else { return }
        let laneKey = "\(agent.id):\(rootID)"
        if !(threadQueues[laneKey]?.contains(where: { $0.id == message.id }) ?? false) {
            threadQueues[laneKey, default: []].append(message)
        }
        guard busyLanes[laneKey] == nil else { return }
        waitingLanes[laneKey] = (agent, config, workspaceID, rootID)
        startReadyLanes(for: agent.id)
    }

    private func startReadyLanes(for agentID: String) {
        guard activeThreadCounts[agentID, default: 0] < 3,
              let laneKey = waitingLanes.keys.sorted().first(where: { $0.hasPrefix("\(agentID):") }),
              let next = waitingLanes.removeValue(forKey: laneKey) else { return }
        busyLanes[laneKey] = next.workspaceID
        activeThreadCounts[agentID, default: 0] += 1
        Task { [weak self] in
            await self?.drainLane(laneKey: laneKey, agent: next.agent, config: next.config, workspaceID: next.workspaceID, rootID: next.rootID)
        }
        startReadyLanes(for: agentID)
    }

    private func drainLane(laneKey: String, agent: Member, config: AgentConfig, workspaceID: String, rootID: Int64) async {
        defer {
            busyLanes.removeValue(forKey: laneKey)
            threadQueues.removeValue(forKey: laneKey)
            let left = max(0, activeThreadCounts[agent.id, default: 1] - 1)
            activeThreadCounts[agent.id] = left
            if left == 0 && states[agent.id]?.status != .offline && states[agent.id]?.status != .error {
                updateState(agent.id, status: .online, activity: "已连接待命", error: nil)
            }
            startReadyLanes(for: agent.id)
        }
        while let batch = threadQueues[laneKey], !batch.isEmpty {
            // Coalesce all queued messages in this (agent, thread) lane into a single catch-up turn.
            threadQueues[laneKey] = []
            await executeTurn(agent: agent, config: config, workspaceID: workspaceID, rootID: rootID, triggers: batch)
        }
    }

    private func executeTurn(agent: Member, config: AgentConfig, workspaceID: String, rootID: Int64, triggers: [ChatMessage]) async {
        guard let trigger = triggers.last else { return }
        guard let adapter = adapters[config.provider] else {
            let msg = "\(config.provider.displayName) 适配器尚未启用（当前 v1 支持 Copilot CLI）。"
            updateState(agent.id, status: .error, activity: msg, error: msg)
            return
        }
        let generation = stopGenerations[agent.id, default: 0]
        await keepAwake.acquire(reason: "SFMule Agent @\(agent.username) 处理 Thread #\(rootID)")
        defer { Task { await self.keepAwake.release() } }
        let batchNote = triggers.count > 1 ? "（合并 \(triggers.count) 条积压消息）" : ""
        await appLog.log("info", scope: "agent", "派发 @\(agent.username)（模型 \(config.model)）处理 Thread #\(rootID)\(batchNote)")
        guard stopGenerations[agent.id, default: 0] == generation else { return }
        let turnID = UUID().uuidString
        let laneKey = "\(agent.id):\(rootID)"
        turnIDsByLane[laneKey] = turnID
        defer { turnIDsByLane.removeValue(forKey: laneKey) }
        var sessionID: String?
        var usageTask: Task<Void, Never>?
        updateState(agent.id, status: .working, activity: "正在处理 Thread #\(rootID)…", error: nil)
        do {
            let workspaces = try await db.listWorkspaces()
            guard let ws = workspaces.first(where: { $0.id == workspaceID }) else {
                throw StoreError.notFound("工作区不存在")
            }
            let rootMsg = try await db.getMessage(id: rootID)
            let session = try await logStore.beginSession(workspaceID: workspaceID, agentID: agent.id,
                                                         channelID: trigger.channelID, threadID: rootID, title: rootMsg.body)
            sessionID = session.id
            let writeLog: @Sendable (AgentLogRecord) async throws -> Void = { [logStore] record in
                var scoped = record
                scoped.sessionID = session.id
                scoped.turnID = turnID
                try await logStore.append(workspaceID: workspaceID, agentID: agent.id, record: scoped)
            }
            let startSummary = triggers.count > 1
                ? "合并处理 Thread #\(rootID) 积压的 \(triggers.count) 条触发消息（#\(triggers.first!.id)–#\(trigger.id)）"
                : "收到 Thread #\(rootID) 触发消息"
            let startDetail = triggers.count > 1
                ? triggers.map { "[#\($0.id)] \($0.body)" }.joined(separator: "\n\n---\n\n")
                : trigger.body
            try await writeLog(AgentLogRecord(
                id: UUID().uuidString, timestamp: Date(), level: "info", category: "message",
                eventType: "turn.started", threadID: rootID,
                summary: startSummary, detail: startDetail
            ))
            let worktree = try await git.ensureThreadWorktree(workspace: ws, channelID: trigger.channelID, threadID: rootID, title: rootMsg.body)
            let workDir = worktree.map { URL(fileURLWithPath: $0.worktreePath, isDirectory: true) }
                ?? ws.repoPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? paths.agentHomeDir(workspaceID, agentID: agent.id)
            let homeDir = paths.agentHomeDir(workspaceID, agentID: agent.id)
            try paths.ensureAgentHome(workspaceID, member: agent, instruction: config.systemInstruction, presetID: config.presetID)
            let built = try await buildPrompt(ws: ws, agent: agent, config: config, session: session,
                                              root: rootMsg, triggers: triggers, worktree: worktree)
            guard stopGenerations[agent.id, default: 0] == generation else { throw CancellationError() }
            let mcpURL = "http://127.0.0.1:\(serverPort)/mcp?agentId=\(agent.id)&workspaceId=\(workspaceID)&threadId=\(rootID)"
            let usage = CopilotUsageCollector(directory: cliSessionsDirectory, db: db, appLog: appLog,
                                              workspaceID: workspaceID, agentID: agent.id, threadID: rootID)
            if let runtimeID = session.runtimeSessionID { await usage.bind(runtimeID, resuming: true) }
            guard stopGenerations[agent.id, default: 0] == generation else { throw CancellationError() }
            usageTask = Task { await usage.follow() }
            var seenAttachments = Set<String>()
            let attachmentPaths = triggers.flatMap(\.attachments).map(\.localPath).filter { seenAttachments.insert($0).inserted }
            let req = AgentTurnRequest(
                workspaceID: workspaceID, agent: agent, config: config,
                channelID: trigger.channelID, threadID: rootID,
                workingDirectory: workDir, agentHomeDirectory: homeDir,
                prompt: built.prompt, attachmentPaths: attachmentPaths,
                existingSessionID: session.runtimeSessionID, mcpEndpointURL: mcpURL, permissionMode: permissionMode,
                requestPermission: { [permissionHandler] request in
                    await permissionHandler?(agent.id, request)
                },
                onSessionID: { [logStore] runtimeID in
                    try await logStore.bindSession(runtimeID, sessionID: session.id, workspaceID: workspaceID, agentID: agent.id)
                    await usage.bind(runtimeID)
                }
            )
            let result = try await adapter.runTurn(
                req,
                onActivity: { [weak self] text in
                    Task { await self?.updateActivity(agentID: agent.id, laneKey: laneKey, turnID: turnID, text: text) }
                },
                onLog: writeLog
            )
            turnIDsByLane.removeValue(forKey: laneKey)
            usageTask?.cancel()
            await usageTask?.value
            usageTask = nil
            guard stopGenerations[agent.id, default: 0] == generation else { throw CancellationError() }
            if let sid = result.sessionID {
                try await logStore.bindSession(sid, sessionID: session.id, workspaceID: workspaceID, agentID: agent.id)
            }
            if await !usage.hasSamples {
                let fallback = result.usages.filter(\.hasReportedValues)
                    .map { CopilotUsageSample(key: nil, date: Date(), usage: $0) }
                do {
                    _ = try await db.recordUsage(workspaceID: workspaceID, agentID: agent.id, threadID: rootID, samples: fallback)
                } catch {
                    await appLog.log("error", scope: "agent.usage", "Thread #\(rootID) 用量保存失败：\(error.localizedDescription)")
                }
            }
            var deliveredID = built.maxSeenMessageID
            var postedReply: ChatMessage?
            let trimmed = result.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !result.repliedThreadIDs.contains(rootID), !trimmed.isEmpty,
               trimmed.uppercased() != "[NO_REPLY]", trimmed.uppercased() != "NO_REPLY" {
                let posted = try await db.postMessage(channelID: trigger.channelID, threadID: rootID, replyToID: trigger.id, authorID: agent.id, body: trimmed)
                postedReply = posted
                deliveredID = max(deliveredID, posted.id)
            }
            try await logStore.finishSession(session.id, workspaceID: workspaceID, agentID: agent.id, status: .idle,
                                             lastSeenMessageID: deliveredID)
            try await writeLog(AgentLogRecord(
                id: UUID().uuidString, timestamp: Date(), level: "info", category: "lifecycle",
                eventType: "turn.completed", threadID: rootID, summary: "回合完成", detail: nil
            ))
            if let postedReply { await handleIncomingMessage(postedReply) }
        } catch {
            turnIDsByLane.removeValue(forKey: laneKey)
            usageTask?.cancel()
            await usageTask?.value
            let stopped = error is CancellationError || stopGenerations[agent.id, default: 0] != generation
            let errText = error.localizedDescription
            await appLog.log(stopped ? "info" : "error", scope: "agent",
                             "@\(agent.username) Thread #\(rootID) \(stopped ? "已停止" : "异常：\(errText)")")
            if !stopped { updateState(agent.id, status: .error, activity: "出错：\(errText.prefix(80))", error: errText) }
            let failure = AgentLogRecord(
                id: UUID().uuidString, timestamp: Date(), level: stopped ? "info" : "error",
                category: stopped ? "lifecycle" : "error",
                eventType: stopped ? "turn.stopped" : "turn.error", threadID: rootID,
                summary: stopped ? "回合已停止" : "回合异常：\(errText)", detail: stopped ? nil : errText,
                sessionID: sessionID, turnID: turnID
            )
            do {
                if let sessionID {
                    try await logStore.finishSession(sessionID, workspaceID: workspaceID, agentID: agent.id,
                                                     status: stopped ? .stopped : .failed, error: stopped ? nil : errText)
                }
                try await logStore.append(workspaceID: workspaceID, agentID: agent.id, record: failure)
            } catch {
                let message = "日志或 Session 无法保存：\(error.localizedDescription)"
                await appLog.log("error", scope: "agent.storage", message)
                updateState(agent.id, status: .error, activity: message, error: message)
            }
            if stopped { return }
            _ = try? await db.postMessage(
                channelID: trigger.channelID, threadID: rootID, replyToID: trigger.id, authorID: agent.id,
                body: "@you 处理本回合时遇到异常：\(errText.prefix(240))（可在我的本地日志查看详情，或直接回复我继续）。"
            )
        }
    }

    private func buildPrompt(
        ws: Workspace, agent: Member, config: AgentConfig, session: AgentSession,
        root: ChatMessage, triggers: [ChatMessage], worktree: ThreadWorktree?
    ) async throws -> (prompt: String, maxSeenMessageID: Int64) {
        let latest = triggers.last ?? root
        let members = try await db.listMembers(workspaceID: ws.id)
        let byID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        func format(_ message: ChatMessage) -> String {
            let who = byID[message.authorID].map { "@\($0.username)" } ?? message.authorID
            return "[\(who) #\(message.id)]: \(message.body)"
        }
        let triggerIDs = Set(triggers.map(\.id))
        let triggerBlock: String = if triggers.count == 1 {
            "最新触发消息（#\(latest.id)）：\n\(format(latest))"
        } else {
            "最新积压触发消息（共 \(triggers.count) 条，已合并为本回合一次处理）：\n" + triggers.map(format).joined(separator: "\n")
        }
        let wtLine = worktree.map { "当前 Thread 专属 Worktree：\($0.worktreePath)（分支 \($0.branch)）" } ?? "当前为本地对话工作区"
        var maxSeenID = max(root.id, triggers.map(\.id).max() ?? root.id)

        if session.runtimeSessionID != nil {
            let unseen: [ChatMessage]
            if let lastSeen = session.lastSeenMessageID {
                unseen = try await db.listMessagesAfter(channelID: latest.channelID, threadID: root.id, after: lastSeen, limit: 16)
            } else {
                unseen = try await db.listMessages(channelID: latest.channelID, threadID: root.id, limit: 6).messages
            }
            let intermediate = unseen.filter { !triggerIDs.contains($0.id) }
            maxSeenID = max(maxSeenID, unseen.map(\.id).max() ?? 0)
            let deltaSection = intermediate.isEmpty ? "" : "\n距你上次处理后的新增对话（\(intermediate.count) 条）：\n"
                + intermediate.map(format).joined(separator: "\n") + "\n"
            let prompt = """
            继续在工作区「\(ws.name)」Thread #\(root.id) 以 @\(agent.username)（\(agent.role)）协作。\(wtLine)
            提醒：直接输出正文即自动回复本 Thread；仅用不带反引号的裸 @username 唤醒需要立刻接棒的 1–2 个队友（引用/致谢/预告后续阶段请用反引号如 `@qa`，不会触发唤醒）；无需行动仅输出 [NO_REPLY]。
            \(deltaSection)
            \(triggerBlock)
            """
            return (prompt, maxSeenID)
        }

        let teamList = members.map { "- @\($0.username) (\($0.displayName) · \($0.role))" }.joined(separator: "\n")
        let replies = try await db.listMessages(channelID: latest.channelID, threadID: root.id, limit: 16).messages
        maxSeenID = max(maxSeenID, replies.map(\.id).max() ?? 0)
        let history = ([root] + replies).map(format).joined(separator: "\n")
        let prompt = """
        你是 SFMule 本地 Slack 工作区「\(ws.name)」中的 @\(agent.username)（\(agent.displayName) · \(agent.role)）。
        角色指令：\(config.systemInstruction)
        预设与个人技能：\(paths.agentHomeDir(ws.id, agentID: agent.id).appendingPathComponent("skills").path)。首轮先阅读 role-\(config.presetID)/SKILL.md（若有），再按任务选择其余技能；不把技能名当作已执行结果。
        \(wtLine)

        协作规则：
        - 直接输出正文即可自动回复到当前 Thread #\(root.id)；如需新开独立话题（1 行标题 + detail）、跨 Thread 发言或查团队信息，请调用 MCP `sfmule` 工具。
        - 收到 `sfmule://chat` 消息链接时，用 `chat_resolve_message_link` 读取对应话题和指定消息；不能跨工作区读取。
        - 仅在需要队友立刻接棒行动时写出不带反引号的裸 @username（只点当前步骤的 1–2 个角色，不要提前点名后续阶段）；纯引用、致谢、预告后续阶段或复述其他 Thread 分工时一律用反引号（如 `@qa`），反引号不会触发唤醒。
        - 需求不清或需要拍板时，在当前 Thread 汇总具体问题并写裸 @you 寻求澄清；人类 @you 指令优先级最高；无需行动时仅输出 [NO_REPLY]，不发纯“收到/待命”空帖。

        团队成员：
        \(teamList)

        当前 Thread #\(root.id) 近期对话：
        \(history)

        \(triggerBlock)
        """
        return (prompt, maxSeenID)
    }

    private func updateActivity(agentID: String, laneKey: String, turnID: String, text: String) {
        guard turnIDsByLane[laneKey] == turnID, states[agentID]?.status != .offline else { return }
        updateState(agentID, status: .working, activity: text, error: nil)
    }

    private func updateState(_ agentID: String, status: AgentRunStatus, activity: String, error: String?) {
        var st = states[agentID] ?? AgentLiveState()
        st.status = status; st.activity = activity; st.activeThreads = activeThreadCounts[agentID, default: 0]; st.lastError = error
        states[agentID] = st
        stateHandler?(agentID, st)
    }
}
