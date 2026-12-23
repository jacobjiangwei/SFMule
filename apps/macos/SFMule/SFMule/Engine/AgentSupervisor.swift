import Foundation

actor AgentSupervisor {
    private let db: ChatDatabase
    private let paths: WorkspacePaths
    private let logStore: AgentLogFileStore
    private let appLog: AppLogStore
    private let git: GitWorktreeManager
    private let keepAwake: PowerKeepAwake
    private let adapters: [CLIProviderKind: any AgentRuntimeAdapter]
    private let secretStore: ProviderSecretStore
    private let cliSessionsDirectory: URL
    private let maxAgentStreak: Int
    private var serverPort: UInt16 = 4175
    private var permissionMode: PermissionMode = .defaultMode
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
    private var autoRouteByLane: [String: IntentRouteDecision] = [:]
    private var stateHandler: (@Sendable (String, AgentLiveState) -> Void)?
    private var permissionHandler: (@Sendable (String, AgentPermissionRequest) async -> String?)?
    private var autoRouteHandler: (@Sendable (Int64, IntentRouteDecision) -> Void)?

    init(
        db: ChatDatabase, paths: WorkspacePaths, logStore: AgentLogFileStore, appLog: AppLogStore,
        git: GitWorktreeManager, keepAwake: PowerKeepAwake,
        adapters: [CLIProviderKind: any AgentRuntimeAdapter],
        secretStore: ProviderSecretStore = ProviderSecretStore(),
        cliSessionsDirectory: URL = CopilotUsageJournal.sessionsDirectory,
        maxAgentStreak: Int = 24
    ) {
        self.db = db; self.paths = paths; self.logStore = logStore; self.appLog = appLog
        self.git = git; self.keepAwake = keepAwake; self.adapters = adapters
        self.secretStore = secretStore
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
    func setAutoRouteHandler(_ cb: @escaping @Sendable (Int64, IntentRouteDecision) -> Void) { autoRouteHandler = cb }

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
        updateState(agentID, status: .offline, activity: String(localized: "Stopped manually"), error: nil)
        for adapter in adapters.values { await adapter.cancel(agentID: agentID) }
    }

    func handleIncomingMessage(_ message: ChatMessage) async {
        guard let wsID = try? await db.channelWorkspaceID(message.channelID),
              let members = try? await db.listMembers(workspaceID: wsID),
              let configs = try? await db.listAgentConfigs(workspaceID: wsID) else { return }
        let author = members.first(where: { $0.id == message.authorID })
        let rootID = message.threadID ?? message.id
        let enabledAgents = Dictionary(uniqueKeysWithValues: configs.filter(\.enabled).map { ($0.memberID, $0) })
        let resolved = await resolveTargets(message: message, author: author, rootID: rootID,
                                            enabledIDs: Set(enabledAgents.keys), members: members, configs: configs)
        let targetIDs = resolved.targetIDs.filter { $0 != message.authorID }
        if let autoDecision = resolved.autoDecision, targetIDs.contains(autoDecision.targetID) {
            autoRouteByLane["\(autoDecision.targetID):\(rootID)"] = autoDecision
            await appLog.log("info", scope: "agent.router",
                             "自动意图路由：Thread #\(rootID) 未 @ 成员，识别意图「\(autoDecision.reason)」→ 派发 @\(autoDecision.targetUsername)")
            autoRouteHandler?(rootID, autoDecision)
        }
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
                                enabledIDs: Set<String>, members: [Member],
                                configs: [AgentConfig]) async -> (targetIDs: [String], autoDecision: IntentRouteDecision?) {
        let explicit = message.mentions.filter { enabledIDs.contains($0) && $0 != message.authorID }
        if !explicit.isEmpty { return (explicit, nil) }
        guard author?.kind == .human else { return ([], nil) }
        // D-047: human unmentioned follow-up in a Thread wakes the existing Thread lead first.
        if message.threadID != nil,
           let page = try? await db.listMessages(channelID: message.channelID, threadID: rootID, limit: 40) {
            let history = Array(page.messages.reversed())
            let latestSpeaker = history.first(where: { enabledIDs.contains($0.authorID) })
            if let latestSpeaker, latestSpeaker.mentions.contains(ChatDatabase.localHumanID) {
                return ([latestSpeaker.authorID], nil)
            }
            let coordinators = Set(members.filter { member in
                let role = member.role.lowercased()
                return role.contains("architect") || role.contains("pm") || role.contains("product")
                    || role.contains("架构") || role.contains("产品")
            }.map(\.id))
            if let coordinator = history.first(where: { coordinators.contains($0.authorID) && enabledIDs.contains($0.authorID) }) {
                return ([coordinator.authorID], nil)
            }
            if let latestSpeaker { return ([latestSpeaker.authorID], nil) }
            if let mention = history.lazy.flatMap(\.mentions).first(where: { enabledIDs.contains($0) }) {
                return ([mention], nil)
            }
        }
        // New thread (or follow-up before any agent joined) without @mention: auto-route by intent.
        let enabledMembers = members.filter { $0.kind == .agent && enabledIDs.contains($0.id) }
        if let decision = ThreadIntentRouter.route(messageBody: message.body, enabledAgents: enabledMembers, configs: configs) {
            return ([decision.targetID], decision)
        }
        return ([], nil)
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
                updateState(agent.id, status: .online, activity: String(localized: "Connected and ready"), error: nil)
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
            let msg = "\(config.provider.displayName) 适配器尚未注册。"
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
        let autoRoute = autoRouteByLane.removeValue(forKey: laneKey)
        turnIDsByLane[laneKey] = turnID
        defer { turnIDsByLane.removeValue(forKey: laneKey) }
        var sessionID: String?
        var usageTask: Task<Void, Never>?
        let initialActivity = autoRoute.map {
            String(localized: "Auto-routed (\($0.reason)) · Thread #\(String(rootID))…")
        } ?? String(localized: "Working on thread #\(String(rootID))…")
        updateState(agent.id, status: .working, activity: initialActivity, error: nil)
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
            if ws.isLocalFolder {
                guard let localPath = ws.workingDirectoryPath else {
                    throw StoreError.invalid("本地目录工作区未配置目录路径")
                }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDir), isDir.boolValue else {
                    throw StoreError.invalid("本地工作区目录不存在：\(localPath)")
                }
            }
            let workDir = worktree.map { URL(fileURLWithPath: $0.worktreePath, isDirectory: true) }
                ?? ws.workingDirectoryPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? paths.agentHomeDir(workspaceID, agentID: agent.id)
            let stack = WorkspaceStackDetector.detect(at: workDir.path)
            let homeDir = paths.agentHomeDir(workspaceID, agentID: agent.id)
            try paths.ensureAgentHome(workspaceID, member: agent, instruction: config.systemInstruction,
                                      presetID: config.presetID, stackSkills: stack.recommendedSkills)
            let built = try await buildPrompt(ws: ws, agent: agent, config: config, session: session,
                                              root: rootMsg, triggers: triggers, worktree: worktree,
                                              stack: stack, autoRoute: autoRoute)
            guard stopGenerations[agent.id, default: 0] == generation else { throw CancellationError() }
            let mcpURL = "http://127.0.0.1:\(serverPort)/mcp?agentId=\(agent.id)&workspaceId=\(workspaceID)&threadId=\(rootID)"
            let customProviderConfig = try await db.resolveCustomProvider(for: config)
            let resolvedCustomProvider = try secretStore.resolveProvider(customProviderConfig)
            let usage: CopilotUsageCollector? = config.provider == .copilot
                ? CopilotUsageCollector(directory: cliSessionsDirectory, db: db, appLog: appLog,
                                        workspaceID: workspaceID, agentID: agent.id, threadID: rootID)
                : nil
            if let usage, let runtimeID = session.runtimeSessionID { await usage.bind(runtimeID, resuming: true) }
            guard stopGenerations[agent.id, default: 0] == generation else { throw CancellationError() }
            if let usage { usageTask = Task { await usage.follow() } }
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
                    if let usage { await usage.bind(runtimeID) }
                },
                customProvider: resolvedCustomProvider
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
            let hasUsageSamples = if let usage { await usage.hasSamples } else { false }
            if !hasUsageSamples {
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
            var trimmed = result.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !result.repliedThreadIDs.contains(rootID), !trimmed.isEmpty,
               trimmed.uppercased() != "[NO_REPLY]", trimmed.uppercased() != "NO_REPLY" {
                if agent.role.lowercased() == "qa", DeliveryGateEngine.isSignOffText(trimmed) {
                    let diff = await WorkspaceDiffEngine.inspect(directory: workDir.path, baseBranch: worktree?.baseBranch)
                    let history = (try? await db.listMessages(channelID: trigger.channelID, threadID: rootID, limit: 80).messages) ?? []
                    let gate = DeliveryGateEngine.evaluateQASignOff(diff: diff, messages: history, qaAgentID: agent.id)
                    if !gate.passed {
                        await appLog.log("warn", scope: "agent.gate", "拦截 @\(agent.username) Thread #\(rootID) 无截图 SIGN-OFF：\(gate.reason)")
                        let scrubbed = trimmed.replacingOccurrences(of: #"(?im)^\s*[*`#\s]*SIGN-OFF\b.*$"#, with: "[SIGN-OFF 已拦截：缺少真实运行截图证据]", options: .regularExpression)
                        trimmed = "⚠️ **\(gate.reason)**\n\n\(scrubbed)"
                    }
                }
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
            if !stopped { updateState(agent.id, status: .error, activity: String(localized: "Error: \(errText.prefix(80))"), error: errText) }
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
        root: ChatMessage, triggers: [ChatMessage], worktree: ThreadWorktree?,
        stack: WorkspaceStackProfile, autoRoute: IntentRouteDecision? = nil
    ) async throws -> (prompt: String, maxSeenMessageID: Int64) {
        let latest = triggers.last ?? root
        let members = try await db.listMembers(workspaceID: ws.id)
        let byID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        func format(_ message: ChatMessage) -> String {
            let who = byID[message.authorID].map { "@\($0.username)" } ?? message.authorID
            return "[\(who) #\(message.id)]: \(message.body)"
        }
        let triggerIDs = Set(triggers.map(\.id))
        let routeNote = autoRoute.map {
            "\n（自动意图路由：主人本帖未显式 @ 成员，系统根据意图「\($0.reason)」自动派发给你作为首棒负责人；请直接推进，若需其他角色协作可用裸 @username 交棒。）"
        } ?? ""
        let triggerBlock: String = if triggers.count == 1 {
            "最新触发消息（#\(latest.id)）：\n\(format(latest))\(routeNote)"
        } else {
            "最新积压触发消息（共 \(triggers.count) 条，已合并为本回合一次处理）：\n" + triggers.map(format).joined(separator: "\n") + routeNote
        }
        let wtLine: String = if let wt = worktree {
            "当前 Thread 专属 Worktree：\(wt.worktreePath)（分支 \(wt.branch)）"
        } else if ws.isLocalFolder, let dir = ws.workingDirectoryPath {
            "当前为本地目录模式（无 Worktree，共享目录：\(dir)）：所有成员直接在该目录修改、编译与验证；严禁创建 Worktree/分支或调用提交/合入 PR 工具；除非主人明确要求否则禁止自动 git commit/push；多条 Thread 并发时请先划清不重叠的文件边界，避免互相覆盖。"
        } else {
            "当前为本地对话工作区"
        }
        let projection = try? await db.syncThreadDocument(workspaceID: ws.id, channelID: latest.channelID, threadID: root.id)
        let docPath = projection?.url.path ?? paths.threadMarkdownURL(ws.id, threadID: root.id).path
        let threadMeta = try? await db.getThreadMeta(threadID: root.id)
        let parentContextLine: String
        if let parentID = threadMeta?.parentThreadID {
            let parentDoc = paths.threadMarkdownURL(ws.id, threadID: parentID).path
            let parentPlan = paths.threadPlanURL(ws.id, threadID: parentID).path
            let planPart = FileManager.default.fileExists(atPath: parentPlan) ? "；父级 Plan 文件：\(parentPlan)" : ""
            parentContextLine = "\n当前为父级 Thread #\(parentID) 拆出的 SubThread（独立会话）。父级原文（只读，按需 view）：\(parentDoc)\(planPart)。完成交付后请调用 `thread_mark_complete(completed: true)` 勾选完成。"
        } else {
            parentContextLine = ""
        }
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
            let deltaSection = intermediate.isEmpty ? "" : "\n距你上次已读后的新增邮件（\(intermediate.count) 条）：\n"
                + intermediate.map(format).joined(separator: "\n") + "\n"
            let prompt = """
            继续在工作区「\(ws.name)」邮件串 Thread #\(root.id) 以 @\(agent.username)（\(agent.role)）协作。\(wtLine)
            共享线程原文（只读 Markdown，按需 view 行号精读，勿重复转述）：\(docPath)
            提醒：直接输出正文即自动回复本 Thread；仅用裸 @username 唤醒此刻需接棒的 1–2 人（引用队友、预告后续阶段或转述主人历史拍板请写「主人」或反引号如 `@qa`/`@you`，不会唤醒）；交付给主人体验必附绝对路径与可直接运行的命令/URL；无需行动仅输出 [NO_REPLY]，禁纯收到/待命空帖。
            \(deltaSection)
            \(triggerBlock)
            """
            return (prompt, maxSeenID)
        }

        let teamList = members.map { "- @\($0.username) (\($0.displayName) · \($0.role))" }.joined(separator: "\n")
        let replies = try await db.listMessages(channelID: latest.channelID, threadID: root.id, limit: 16).messages
        maxSeenID = max(maxSeenID, replies.map(\.id).max() ?? 0)
        let subject = root.body.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? root.body
        let tocBlock = projection?.compactTOC ?? "- #\(root.id) \(byID[root.authorID].map { "@\($0.username)" } ?? root.authorID): \(subject.prefix(80))"
        let trimmedRoot = root.body.count > 600 ? String(root.body.prefix(600)) + "…（完整首帖见原文文件）" : root.body
        let rootExcerpt = triggerIDs.contains(root.id) ? "" : "\n主题首帖（#\(root.id)）：\n\(trimmedRoot)\n"
        let stackNote = stack.kind == .unknown ? "" : "\n自动探测技术栈：\(stack.summaryLine)" + (stack.recommendedSkills.isEmpty ? "" : "；已自动装配验证技能：\(stack.recommendedSkills.joined(separator: ", "))")
        let prompt = """
        你是 SFMule 工作区「\(ws.name)」中的 @\(agent.username)（\(agent.displayName) · \(agent.role)）。
        角色指令：\(config.systemInstruction)
        预设与个人技能：\(paths.agentHomeDir(ws.id, agentID: agent.id).appendingPathComponent("skills").path)。首轮先阅读 role-\(config.presetID)/SKILL.md（若有），再按任务选择其余技能；不把技能名当作已执行结果。
        \(wtLine)\(stackNote)\(parentContextLine)

        共享上下文协议（Email + Chat 线程模型）：
        - **共享原文（Single Source of Truth）**：本 Thread 完整历史已实时投影到只读文件 `\(docPath)`（顶部含每条消息的精确 `[Lstart-Lend]` 行号目录）。全员共享同一原文：需查前因后果、历史表格或 Spec 时直接用文件 `view` 工具读对应行号区间，绝不口头复述队友长文，最大化节省 Context。
        - **写入与计划拆解**：直接输出正文即自动回复本 Thread #\(root.id)；需要输出任务拆解方案时可调用 `thread_save_plan` 将方案呈现到右侧 Plan 面板并创建 SubThread；在 Thread 内调 `chat_create_thread` 默认创建归属于本 Thread 的 SubThread；子任务验收通过后调用 `thread_mark_complete` 标记完成；需附截图/查 Diff/跑构建时调用 MCP `sfmule` 工具。
        - **精准唤醒**：仅在需要队友此刻立刻接棒行动时写不带反引号的裸 @username（只点当前步骤 1–2 人，派开发时勿提前点裸 @qa）；引用队友、预告后续阶段或转述主人历史决定时，写「主人」或反引号（如 `@qa`、`@you`），绝不写裸 `@you` 刷屏。
        - **减少打扰与完整交付**：队内可定的 MVP 默认项直接推进，仅真需主人拍板/凭据/里程碑验收时汇总 ≤3 个带推荐默认项的问题写裸 @you；交付给主人体验必附绝对路径与可直接运行的命令或 URL；禁用防御性法务免责套话，无需行动仅输出 [NO_REPLY]（禁纯收到/待命空帖）。

        团队成员：
        \(teamList)

        邮件信封 · Thread #\(root.id)（\(subject.prefix(100))）近期消息目录（含原文行号）：
        \(tocBlock)
        \(rootExcerpt)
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
