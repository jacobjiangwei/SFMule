import Foundation
@testable import SFMule

@main struct AgentSessionRegression {
    static let workspace = "fixture"
    static let agent = "qa"

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fakeCLI = CommandLine.arguments[2]
        let paths = WorkspacePaths(baseURL: root)
        try paths.ensureBaseDirs()
        try await storage(paths)
        try await timeline()
        try await runtime(paths, executable: fakeCLI)
        try await recovery(paths)
        try AgentUsageRegression.journal(paths)
        try await MessageInteractionRegression.run(paths)
        try await supervisor(paths)
        try await efficiency(paths)
        try await builtinSkillUpgrade(paths)
        try await localFolderWorkspace(paths)
        try await CopilotWorkbenchRegression.run(paths)
        try await EmailThreadRegression.run(paths)
        try await ProviderContractRegression.run(paths)
        print("PASS: Session logs, recovery, retries, usage, message links, image collection, routing, skills, local-folder workspaces, Markdown/Diff workbench, hard gates, Email+Chat thread model, and provider/Keychain contracts")
    }

    static func record(_ number: Int, session: String?, turn: String? = nil,
                       type: String = "assistant.reasoning", detail: String? = nil) -> AgentLogRecord {
        AgentLogRecord(id: "\(number)", timestamp: Date(timeIntervalSince1970: Double(number)),
                       level: "info", category: "fixture", eventType: type, threadID: 6,
                       summary: "\(number)", detail: detail, sessionID: session, turnID: turn)
    }

    static func storage(_ paths: WorkspacePaths) async throws {
        let store = AgentLogFileStore(paths: paths)
        let session = try await store.beginSession(workspaceID: workspace, agentID: agent,
                                                  channelID: "general", threadID: 6, title: "Test")
        try await store.bindSession("cli-fixture", sessionID: session.id, workspaceID: workspace, agentID: agent)
        let (_, stream) = try await store.observe(workspaceID: workspace, agentID: agent, sessionID: session.id, limit: 1)
        var iterator = stream.makeAsyncIterator()
        try await store.append(workspaceID: "other-workspace", agentID: agent, record: record(-1, session: session.id))
        try await store.append(workspaceID: workspace, agentID: agent, record: record(0, session: session.id))
        let live = await iterator.next()
        precondition(live?.id == "0" && live?.fileOffset == 0, "Cross-workspace live leak or missing persisted log")
        do {
            try await store.clear(workspaceID: workspace, agentID: agent, sessionID: session.id)
            preconditionFailure("Allowed clearing an active Session")
        } catch { precondition(error.localizedDescription.contains("运行中")) }
        for index in 1...370 {
            let detail = index == 198 ? String(repeating: "分页中文🚲", count: 25_000) : "payload \(index)"
            try await store.append(workspaceID: workspace, agentID: agent, record: record(index, session: session.id, detail: detail))
        }
        let reopened = AgentLogFileStore(paths: paths)
        var all: [AgentLogRecord] = []
        var offset: UInt64?
        repeat {
            let page = try await reopened.readTail(workspaceID: workspace, agentID: agent, sessionID: session.id,
                                                   beforeOffset: offset, limit: 17)
            precondition(!page.entries.isEmpty)
            all = page.entries + all
            if !page.hasMore { break }
            precondition(offset == nil || page.nextEndOffset < offset!)
            offset = page.nextEndOffset
        } while true
        precondition(all.map(\.id) == (0...370).map(String.init), "UTF-8/long-line paging skipped or duplicated records")
        precondition(all[198].detail == String(repeating: "分页中文🚲", count: 25_000))
        try await store.finishSession(session.id, workspaceID: workspace, agentID: agent, status: .failed, error: "fixture failure")
        let reused = try await reopened.beginSession(workspaceID: workspace, agentID: agent,
                                                     channelID: "general", threadID: 6, title: "Again")
        precondition(reused.id == session.id && reused.runtimeSessionID == "cli-fixture", "Failed turn lost its Session")
        let interrupted = try await AgentLogFileStore(paths: paths).sessions(workspaceID: workspace, agentID: agent)
        precondition(interrupted.first?.status == .interrupted)
        let other = try await store.beginSession(workspaceID: workspace, agentID: agent, channelID: "general", threadID: 7, title: "Other")
        precondition(other.id != session.id)
        let empty = try await store.readTail(workspaceID: workspace, agentID: agent, sessionID: other.id)
        precondition(empty.entries.isEmpty, "Cross-Session log leakage")
        try await store.append(workspaceID: workspace, agentID: agent, record: record(900, session: nil))
        let legacy = try await store.readTail(workspaceID: workspace, agentID: agent)
        precondition(legacy.entries.map(\.id) == ["900"])
        try await store.finishSession(other.id, workspaceID: workspace, agentID: agent, status: .idle)
        try await store.clear(workspaceID: workspace, agentID: agent, sessionID: other.id)
        let retained = try await store.readTail(workspaceID: workspace, agentID: agent, sessionID: session.id, limit: 1)
        precondition(retained.entries.first?.id == "370", "Clearing another Session removed these logs")
        let legacyHome = paths.agentHomeDir(workspace, agentID: "legacy")
        try FileManager.default.createDirectory(at: legacyHome, withIntermediateDirectories: true)
        try JSONEncoder().encode(["general:9": "old-cli-id"]).write(to: paths.agentSessionsFile(workspace, agentID: "legacy"))
        let migrated = try await store.beginSession(workspaceID: workspace, agentID: "legacy", channelID: "general", threadID: 9, title: "Legacy")
        precondition(migrated.runtimeSessionID == "old-cli-id")
        let badPath = paths.agentLogsDir(workspace, agentID: "unwritable")
        try FileManager.default.createDirectory(at: badPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a directory".utf8).write(to: badPath)
        do {
            try await store.append(workspaceID: workspace, agentID: "unwritable", record: record(1, session: nil))
            preconditionFailure("Suppressed log write failure")
        } catch {}
    }

    static func timeline() async throws {
        let id = UUID().uuidString
        var state = CopilotTimelineState()
        state.append(record(0, session: id, turn: "a", type: "turn.started"))
        state.append(record(1, session: id, turn: "a", type: "session.start"))
        state.append(record(2, session: id, turn: "a", detail: "thinking"))
        state.append(record(3, session: id, turn: "a", type: "session.error"))
        state.append(record(4, session: id, turn: "a", type: "turn.stream_eof_retry"))
        state.append(record(5, session: id, turn: "a", type: "session.start"))
        precondition(state.turns.count == 1 && state.turns[0].running, "Retry split or finalized the outer turn")
        state.append(record(6, session: id, turn: "a", type: "turn.error"))
        precondition(state.turns[0].failed && !state.turns[0].running)
        state.append(record(7, session: id, turn: "b", type: "turn.started"))
        for index in 8...710 { state.append(record(index, session: id, turn: "b", detail: "thinking")) }
        state.trimOldestContent(maxItems: 300)
        precondition(state.turns.reduce(0) { $0 + $1.items.count } == 300, "Single-turn timeline is unbounded")
        state.append(record(711, session: id, turn: "b", type: "turn.stopped"))
        precondition(state.turns.last?.stopped == true && state.turns.first?.failed == true)
        state.append(record(712, session: id, turn: "c", type: "turn.started"))
        state.reconcile(status: .interrupted)
        precondition(state.turns.last?.interrupted == true && state.turns.last?.running == false)
    }

    static func request(_ paths: WorkspacePaths, mode: String, existing: String? = nil,
                        permissionMode: PermissionMode = .allowAll,
                        onSession: (@Sendable (String) async throws -> Void)? = nil) throws -> AgentTurnRequest {
        let directory = paths.baseURL.appendingPathComponent("runtime/\(mode)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let member = Member(id: "runtime", workspaceID: workspace, username: "qa", displayName: "QA", kind: .agent, role: "QA", bio: "")
        let config = AgentConfig(memberID: member.id, presetID: "qa", provider: .copilot, model: "fixture-model",
                                 systemInstruction: "", enabled: true, lastError: nil, updatedAt: Date())
        return AgentTurnRequest(workspaceID: workspace, agent: member, config: config, channelID: "general", threadID: 6,
            workingDirectory: directory, agentHomeDirectory: paths.agentHomeDir(workspace, agentID: member.id),
            prompt: "original fixture request", attachmentPaths: [], existingSessionID: existing,
            mcpEndpointURL: "http://127.0.0.1:1/mcp", permissionMode: permissionMode, requestPermission: { _ in nil }, onSessionID: onSession)
    }

    static func invocations(_ request: AgentTurnRequest) throws -> [[String]] {
        let file = request.workingDirectory.appendingPathComponent("invocations.jsonl")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode([String].self, from: Data($0.utf8))
        }
    }

    static func runtime(_ paths: WorkspacePaths, executable: String) async throws {
        let adapter = CopilotCLIAdapter(cliPath: executable)
        let log = RecordProbe()
        let retry = try request(paths, mode: "retry", onSession: { id in await log.bind(id) })
        let result = try await adapter.runTurn(retry, onActivity: { _ in }, onLog: { record in try await log.append(record) })
        precondition(result.replyText == "fixture reply")
        for (mode, expectedThreadID) in [
            ("reply-cross-thread", Optional<Int64>.none),
            ("reply-current-thread", Optional<Int64>(6)),
            ("reply-failed", Optional<Int64>.none),
        ] {
            let req = try request(paths, mode: mode)
            let turn = try await adapter.runTurn(req, onActivity: { _ in }, onLog: { _ in })
            precondition(turn.repliedThreadIDs.contains(6) == (expectedThreadID == 6),
                         "CLI reply routing incorrectly handled \(mode)")
            precondition(turn.replyText == "fixture reply", "CLI dropped the final reply for \(mode)")
        }
        let attempts = try invocations(retry)
        precondition(attempts.count == 3 && attempts[0].contains("--trust-folder"))
        for attempt in attempts.dropFirst() {
            precondition(attempt.contains("--resume") && !attempt.contains("--trust-folder"))
            precondition(attempt[1] == StreamRecoveryPolicy.resumePrompt)
        }
        let before = try request(paths, mode: "before-session")
        _ = try await adapter.runTurn(before, onActivity: { _ in }, onLog: { _ in })
        let beforeAttempts = try invocations(before)
        precondition(beforeAttempts.count == 2 && beforeAttempts[1][1] == before.prompt, "Lost original request before obtaining Session ID")
        for mode in ["permanent", "partial-failure", "exhausted"] {
            let req = try request(paths, mode: mode)
            do {
                _ = try await adapter.runTurn(req, onActivity: { _ in }, onLog: { _ in })
                preconditionFailure("Expected \(mode) to fail")
            } catch {}
            let count = try invocations(req).count
            precondition(count == (mode == "exhausted" ? 3 : 1), "Incorrect retry bound for \(mode)")
        }
        let bulk = try request(paths, mode: "bulk")
        let bulkLog = RecordProbe()
        _ = try await adapter.runTurn(bulk, onActivity: { _ in }, onLog: { record in await bulkLog.capture(record) })
        let bulkRecords = await bulkLog.records
        precondition(bulkRecords.count == 502 && bulkRecords.last?.eventType == "assistant.message", "Process exit lost buffered stdout")
        let cancel = try request(paths, mode: "cancel")
        do {
            _ = try await adapter.runTurn(cancel, onActivity: { _ in }, onLog: { record in
                if record.eventType == "turn.stream_eof_retry" { await adapter.cancel(agentID: cancel.agent.id) }
            })
            preconditionFailure("Cancel did not abort retry")
        } catch is CancellationError {}
        let canceledAttempts = try invocations(cancel)
        precondition(canceledAttempts.count == 1, "Cancellation started another process")
        let running = try request(paths, mode: "running")
        let cancellation = RecordProbe()
        do {
            _ = try await adapter.runTurn(running, onActivity: { _ in }, onLog: { record in
                if record.eventType == "session.start" {
                    await cancellation.markTime()
                    await adapter.cancel(agentID: running.agent.id)
                }
            })
            preconditionFailure("Cancel did not stop active process")
        } catch is CancellationError {}
        let canceledAt = await cancellation.date!
        precondition(Date().timeIntervalSince(canceledAt) < 3)
        let early = try request(paths, mode: "acp-early", permissionMode: .confirm,
                                onSession: { id in await cancellation.bind(id) })
        do {
            _ = try await adapter.runTurn(early, onActivity: { _ in }, onLog: { _ in })
            preconditionFailure("Expected ACP model error")
        } catch { precondition(error.localizedDescription.contains("invalid model")) }
        let acquired = await cancellation.sessionID
        precondition(acquired != nil, "ACP failed to persist Session before the prompt")
        let acpRetry = try request(paths, mode: "acp-retry", permissionMode: .confirm)
        _ = try await adapter.runTurn(acpRetry, onActivity: { _ in }, onLog: { _ in })
        let rpc = try String(contentsOf: acpRetry.workingDirectory.appendingPathComponent("rpc.jsonl"), encoding: .utf8)
        precondition(rpc.contains("session/new") && rpc.contains("session/load"), "ACP retry did not resume the acquired Session")
        for (mode, shouldReplyToCurrentThread) in [
            ("acp-reply-cross-thread", false),
            ("acp-reply-current-thread", true),
            ("acp-reply-failed", false),
        ] {
            let req = try request(paths, mode: mode, permissionMode: .confirm)
            let turn = try await adapter.runTurn(req, onActivity: { _ in }, onLog: { _ in })
            precondition(turn.repliedThreadIDs.contains(6) == shouldReplyToCurrentThread,
                         "ACP reply routing incorrectly handled \(mode)")
        }
    }

    static func recovery(_ paths: WorkspacePaths) async throws {
        let id = UUID().uuidString
        let directory = paths.baseURL.appendingPathComponent("history/\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let prompt = "你是 SFMule 本地 Slack 工作区「Fixture」中的 @qa（QA · QA）。\n当前 Thread #6 近期对话：\nfixture"
        let events: [[String: Any]] = [
            ["type": "session.start", "data": ["sessionId": id, "context": ["cwd": paths.worktreesDir(workspace).path + "/t-6"]]],
            ["type": "user.message", "data": ["content": prompt]],
            ["type": "assistant.reasoning", "data": ["content": "recovered thought"]],
            ["type": "session.error", "data": ["message": "fixture EOF"]],
        ]
        let sourceFile = directory.appendingPathComponent("events.jsonl")
        var content = Data()
        for event in events {
            var event = event
            event["timestamp"] = "2026-12-18T07:00:00.123Z"
            content.append(try JSONSerialization.data(withJSONObject: event))
            content.append(0x0A)
        }
        content.append(try AgentUsageRegression.usageLine("restore-usage", sessionID: id))
        try content.write(to: sourceFile)
        let store = AgentLogFileStore(paths: paths)
        for (name, username, ws) in [("Wrong", "qa", workspace), ("Fixture", "pm", workspace), ("Fixture", "qa", "other")] {
            do {
                _ = try await store.inspectCLIHistory(directory: directory, workspaceName: name, username: username, workspaceID: ws)
                preconditionFailure("Accepted mismatched historical identity")
            } catch {}
        }
        let source = try await store.inspectCLIHistory(directory: directory, workspaceName: "Fixture", username: "qa", workspaceID: workspace)
        let usage = try await store.readHistoricalUsage(source)
        precondition(usage.count == 1 && usage[0].usage.outputTokens == 15)
        let lock = directory.appendingPathComponent(".inuse.\(ProcessInfo.processInfo.processIdentifier).lock")
        try Data().write(to: lock)
        do {
            _ = try await store.inspectCLIHistory(directory: directory, workspaceName: "Fixture", username: "qa", workspaceID: workspace)
            preconditionFailure("Accepted an active historical Session")
        } catch { precondition(error.localizedDescription.contains("使用中")) }
        try FileManager.default.removeItem(at: lock)
        let recovered = try await store.importCLIHistory(source, workspaceID: workspace, agentID: "recovered", channelID: "general", title: "History")
        let page = try await store.readTail(workspaceID: workspace, agentID: "recovered", sessionID: recovered.id)
        precondition(page.entries.contains { $0.detail == "recovered thought" } && page.entries.last?.eventType == "turn.error")
        do {
            _ = try await store.importCLIHistory(source, workspaceID: workspace, agentID: "recovered", channelID: "general", title: "History")
            preconditionFailure("Duplicated historical import")
        } catch {}
        let original = try Data(contentsOf: sourceFile)
        precondition(original == content, "Modified source CLI history")
        let fresh = try await store.beginSession(workspaceID: workspace, agentID: "recovered", channelID: "general", threadID: 6, title: "New")
        precondition(fresh.id != recovered.id && fresh.runtimeSessionID == nil, "Silently resumed an archived import")
        try (content + Data([0x0A])).write(to: sourceFile)
        do {
            _ = try await store.importCLIHistory(source, workspaceID: workspace, agentID: "changed-source", channelID: "general", title: "Changed")
            preconditionFailure("Imported a changed source")
        } catch { precondition(error.localizedDescription.contains("变化")) }
    }

    static func supervisor(_ paths: WorkspacePaths) async throws {
        let db = try ChatDatabase(paths: paths)
        let wsID = "supervisor"
        _ = try await db.createWorkspaceRecord(id: wsID, name: "Supervisor", shortName: "SF", gitURL: "",
            defaultBranch: "main", rootPath: paths.workspaceRoot(wsID).path, repoPath: nil)
        let channel = try await db.listChannels(workspaceID: wsID)[0]
        let (member, _) = try await db.createAgent(workspaceID: wsID, presetID: "qa", username: "qa", displayName: "QA",
            provider: .copilot, model: "fixture", instruction: "")
        let logs = AgentLogFileStore(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let journal = paths.baseURL.appendingPathComponent("supervisor-cli-sessions")
        let adapter = FailingFixtureAdapter(journal: journal)
        let supervisor = AgentSupervisor(db: db, paths: paths, logStore: logs, appLog: appLog, git: git,
            keepAwake: PowerKeepAwake(), adapters: [.copilot: adapter], cliSessionsDirectory: journal)
        let probe = RecordProbe()
        await supervisor.setStateHandler { _, state in Task { await probe.setState(state) } }
        let root = try await db.postMessage(channelID: channel.id, threadID: nil, replyToID: nil, authorID: ChatDatabase.localHumanID, body: "@qa fixture")
        let usageEvents = await db.subscribeEvents()
        await supervisor.handleIncomingMessage(root)
        let live = try await AgentUsageRegression.waitForUsage(db: db, workspaceID: wsID, agentID: member.id, calls: 1)
        let liveSession = try await logs.sessions(workspaceID: wsID, agentID: member.id)
        precondition(liveSession.first?.status == .running && live.totalTokens == 140 && live.credits == 1.25)
        let liveUpdate = await withTaskGroup(of: StoredEvent?.self) { group in
            group.addTask { await usageEvents.first { $0.type == "agent.usage" } }
            group.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            let update = await group.next()
            group.cancelAll()
            return update ?? nil
        }
        precondition(liveUpdate?.type == "agent.usage" && liveUpdate?.workspaceID == wsID)
        await adapter.releaseFailure()
        let first = try await waitForStatus(.failed, store: logs, workspaceID: wsID, agentID: member.id)
        try await Task.sleep(for: .milliseconds(50))
        let state = await probe.state
        precondition(state?.status == .error, "Drain replaced failure with online")
        precondition(first.runtimeSessionID == FailingFixtureAdapter.runtimeID)
        let failedUsage = try await db.usageSummaries(workspaceID: wsID)[member.id]
        precondition(failedUsage?.callCount == 2 && failedUsage?.unknownCreditRecords == 1, "Failure dropped final usage")
        let next = try await db.postMessage(channelID: channel.id, threadID: root.id, replyToID: nil,
                                            authorID: ChatDatabase.localHumanID, body: "@qa retry")
        await supervisor.handleIncomingMessage(next)
        let second = try await waitForStatus(.idle, store: logs, workspaceID: wsID, agentID: member.id)
        let dir = journal.appendingPathComponent(FailingFixtureAdapter.runtimeID)
        let samples = try CopilotUsageJournal.read(directory: dir, sessionID: FailingFixtureAdapter.runtimeID, from: 0).samples
        let duplicates = try await db.recordUsage(workspaceID: wsID, agentID: member.id, threadID: root.id, samples: samples, restoring: true)
        let usage = try await db.usageSummaries(workspaceID: wsID)[member.id]
        let records = try await db.listUsageRecords(agentID: member.id)
        precondition(duplicates == 0 && usage?.callCount == 3 && usage?.inputTokens == 375 && usage?.credits == 1.25
                     && usage?.unknownCreditRecords == 1 && records.count == 3,
                     "Resume or historical import duplicated records or used aggregate fallback")
        let requests = await adapter.requests
        precondition(requests.count == 2 && requests[0] == nil && requests[1] == FailingFixtureAdapter.runtimeID)
        precondition(first.id == second.id)
        let page = try await logs.readTail(workspaceID: wsID, agentID: member.id, sessionID: second.id)
        precondition(Set(page.entries.compactMap(\.turnID)).count == 2)
        let turns = CopilotTimelineBuilder.build(from: page.entries)
        precondition(turns.count == 2 && turns[0].failed && !turns[1].failed && !turns[1].running)
        let legacy = CopilotUsageSample(key: nil, date: Date(), usage: AgentTurnUsage(model: "legacy", inputTokens: 7,
            outputTokens: 1, cacheReadTokens: 0, cacheWriteTokens: 0, reasoningTokens: 0, credits: 1, durationMs: 1))
        _ = try await db.recordUsage(workspaceID: wsID, agentID: member.id, threadID: root.id, samples: [legacy])
        do {
            _ = try await db.recordUsage(workspaceID: wsID, agentID: member.id, threadID: root.id, samples: samples, restoring: true)
            preconditionFailure("Accepted an ambiguous historical import over aggregate records")
        } catch { precondition(error.localizedDescription.contains("避免重复")) }
        let migratedSummary = try await db.usageSummaries(workspaceID: wsID)[member.id]
        precondition(migratedSummary?.totalTokens == 428 && migratedSummary?.credits == 1.25
                     && migratedSummary?.uncountedRecords == 1, "Unverified legacy credits were counted")
    }

    static func efficiency(_ paths: WorkspacePaths) async throws {
        let db = try ChatDatabase(paths: paths)
        let wsID = "efficiency"
        _ = try await db.createWorkspaceRecord(id: wsID, name: "Efficiency", shortName: "EF", gitURL: "",
            defaultBranch: "main", rootPath: paths.workspaceRoot(wsID).path, repoPath: nil)
        let channel = try await db.listChannels(workspaceID: wsID)[0]
        let (pm, _) = try await db.createAgent(workspaceID: wsID, presetID: "pm", username: "pm", displayName: "PM",
            provider: .copilot, model: "fixture", instruction: "PM role")
        let (eng, _) = try await db.createAgent(workspaceID: wsID, presetID: "engineer", username: "engineer", displayName: "Engineer",
            provider: .copilot, model: "fixture", instruction: "Engineer role")
        let (qa, _) = try await db.createAgent(workspaceID: wsID, presetID: "qa", username: "qa", displayName: "QA",
            provider: .copilot, model: "fixture", instruction: "QA role")

        // 1. Bare mentions wake agents; inline backtick references and fenced code do not.
        let mentionMsg = try await db.postMessage(
            channelID: channel.id, authorID: pm.id,
            body: "收到 `@qa` 报告，请 @engineer 修复，后续交 `@qa` 验收；同步，@pm\n```\n@qa\n```"
        )
        precondition(mentionMsg.mentions == [eng.id, pm.id], "Backticked or fenced mention leaked into mentions: \(mentionMsg.mentions)")
        let zhPunct = try await db.postMessage(
            channelID: channel.id, threadID: mentionMsg.id, authorID: pm.id,
            body: "请处理，@engineer、@qa：email@qa.com"
        )
        precondition(zhPunct.mentions == [eng.id, qa.id], "Chinese-punctuated bare mentions failed: \(zhPunct.mentions)")

        // 2. Coalescing queued messages + incremental delta prompt on resumed sessions.
        let logs = AgentLogFileStore(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let adapter = CoalescingFixtureAdapter()
        let supervisor = AgentSupervisor(
            db: db, paths: paths, logStore: logs, appLog: appLog, git: git,
            keepAwake: PowerKeepAwake(), adapters: [.copilot: adapter],
            cliSessionsDirectory: paths.baseURL.appendingPathComponent("efficiency-cli"),
            maxAgentStreak: 2
        )
        let root = try await db.postMessage(channelID: channel.id, authorID: ChatDatabase.localHumanID, body: "@engineer INITIAL_UNIQUE_ROOT_TOKEN")
        await supervisor.handleIncomingMessage(root)
        try await adapter.waitForTurnCount(1)
        let side = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: pm.id, body: "UNMENTIONED_INTERMEDIATE_NOTE")
        let q1 = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: ChatDatabase.localHumanID, body: "@engineer queued_one")
        let q2 = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: ChatDatabase.localHumanID, body: "@engineer queued_two")
        let q3 = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: ChatDatabase.localHumanID, body: "@engineer queued_three")
        await supervisor.handleIncomingMessage(q1)
        await supervisor.handleIncomingMessage(q2)
        await supervisor.handleIncomingMessage(q3)
        await adapter.releaseFirstTurn()
        try await adapter.waitForCompleted(2)
        try await Task.sleep(for: .milliseconds(80))
        let prompts = await adapter.prompts
        let systemPrompts = await adapter.systemPrompts
        precondition(prompts.count == 2 && systemPrompts.count == 2, "Expected 3 queued messages to coalesce into 1 catch-up turn, got \(prompts.count)")
        precondition(prompts[0].contains("INITIAL_UNIQUE_ROOT_TOKEN") && !prompts[0].contains("## 团队成员"),
                     "Bootstrap user prompt should contain mail envelope without duplicating static team section")
        precondition(systemPrompts[0].contains("## 团队成员") && systemPrompts[0].contains("## 协作协议"),
                     "System prompt missing static team/protocol instructions")
        precondition(systemPrompts[0] == systemPrompts[1],
                     "System prompt must remain identical across resumed turns for prompt-cache stability")
        precondition(!prompts[1].contains("INITIAL_UNIQUE_ROOT_TOKEN") && !prompts[1].contains("## 团队成员")
                     && !prompts[1].contains("协作协议") && !prompts[1].contains("提醒："),
                     "Resumed turn re-injected old history or static boilerplate into user prompt")
        precondition(prompts[1].contains("UNMENTIONED_INTERMEDIATE_NOTE") && prompts[1].contains("queued_one")
                     && prompts[1].contains("queued_two") && prompts[1].contains("queued_three"),
                     "Delta coalesced prompt missed intermediate or queued messages")
        _ = side

        // 3. Anti-loop breaker posts visible @you notice once, pauses dispatch, and resumes after streak reset.
        let bRoot = try await db.postMessage(channelID: channel.id, authorID: pm.id, body: "breaker topic")
        let m1 = try await db.postMessage(channelID: channel.id, threadID: bRoot.id, authorID: pm.id, body: "step 1")
        let m2 = try await db.postMessage(channelID: channel.id, threadID: bRoot.id, authorID: pm.id, body: "step 2")
        let m3 = try await db.postMessage(channelID: channel.id, threadID: bRoot.id, authorID: pm.id, body: "step 3 @qa")
        let m4 = try await db.postMessage(channelID: channel.id, threadID: bRoot.id, authorID: pm.id, body: "step 4 @qa")
        await supervisor.handleIncomingMessage(m1)
        await supervisor.handleIncomingMessage(m2)
        await supervisor.handleIncomingMessage(m3)
        await supervisor.handleIncomingMessage(m4)
        try await Task.sleep(for: .milliseconds(80))
        let afterTrip = try await db.listMessages(channelID: channel.id, threadID: bRoot.id, limit: 20).messages
        let notices = afterTrip.filter { $0.mentions.contains(ChatDatabase.localHumanID) && $0.body.contains("防死循环上限") }
        precondition(notices.count == 1, "Expected exactly 1 visible @you breaker notice, got \(notices.count)")
        let qaTurnsBeforeReset = await adapter.turns(for: qa.id)
        precondition(qaTurnsBeforeReset == 0, "Breaker allowed dispatch past maxAgentStreak")
        await supervisor.resetThreadStreak(bRoot.id)
        let m5 = try await db.postMessage(channelID: channel.id, threadID: bRoot.id, authorID: pm.id, body: "after reset @qa")
        await supervisor.handleIncomingMessage(m5)
        try await adapter.waitForAgentTurn(qa.id, count: 1)
    }

    static func builtinSkillUpgrade(_ paths: WorkspacePaths) async throws {
        // Every preset default skill must render valid markdown.
        for preset in RolePresets.all {
            precondition(!preset.systemInstruction.isEmpty)
            for slug in preset.defaultSkills where slug != "local-chat" {
                precondition(BuiltinAgentSkills.markdown(for: slug) != nil, "Missing builtin skill \(slug)")
            }
        }
        // Unmodified legacy DB instructions migrate; custom user instructions stay intact.
        let db = try ChatDatabase(paths: paths)
        let wsID = "skill-upgrade"
        _ = try await db.createWorkspaceRecord(id: wsID, name: "Upgrade", shortName: "UP", gitURL: "",
            defaultBranch: "main", rootPath: paths.workspaceRoot(wsID).path, repoPath: nil)
        let legacyQA = RolePresets.legacyInstructions["qa"]![1]
        let (unmodified, _) = try await db.createAgent(workspaceID: wsID, presetID: "qa", username: "qa_old",
            displayName: "QA Old", provider: .copilot, model: "fixture", instruction: legacyQA)
        let customInstruction = "User custom QA instruction — never overwrite"
        let (customized, _) = try await db.createAgent(workspaceID: wsID, presetID: "qa", username: "qa_custom",
            displayName: "QA Custom", provider: .copilot, model: "fixture", instruction: customInstruction)
        let reopened = try ChatDatabase(paths: paths)
        let configs = try await reopened.listAgentConfigs(workspaceID: wsID)
        let migratedInst = configs.first(where: { $0.memberID == unmodified.id })?.systemInstruction
        let preservedInst = configs.first(where: { $0.memberID == customized.id })?.systemInstruction
        precondition(migratedInst == RolePresets.find("qa")?.systemInstruction, "Legacy unmodified QA instruction did not upgrade")
        precondition(preservedInst == customInstruction, "User customized instruction was overwritten")

        // Unmodified legacy SKILL.md upgrades; user customized SKILL.md stays intact.
        let qaSkillFile = paths.agentHomeDir(wsID, agentID: unmodified.id).appendingPathComponent("skills/role-qa/SKILL.md")
        let oldQASkill = "---\nname: role-qa\ndescription: QA 按产品平台真实验收功能、视觉与可访问性。\n---\n\n# QA · 真实场景验收\n1. 根据 PM 场景和 UX 规格选择工具；Web 在浏览器中检查点击、控制台、网络和响应式；原生应用使用可用的原生 UI/辅助功能测试，不把浏览器结果冒充桌面实测。\n2. 覆盖首次使用、主要任务、六态、异常恢复、快捷键/IME、焦点和读屏等适用边界。\n3. 提供步骤、预期/实际、截图或测试输出；截图仅限真实观察，无法实测须说清原因。\n4. 阻断缺陷交 @engineer，设计问题交 @ux；仅在关键场景实测通过后先在 Thread 独立回复一行 SIGN-OFF 与证据，再调用 workspace_merge_pr(qaVerdict=\"SIGN-OFF\")。安全确认模式下该工具会要求主人在 Thread 面板手动确认合入。\n"
        try oldQASkill.write(to: qaSkillFile, atomically: true, encoding: .utf8)
        let customSkillFile = paths.agentHomeDir(wsID, agentID: customized.id).appendingPathComponent("skills/role-qa/SKILL.md")
        let customSkill = "---\nname: role-qa\ndescription: custom\n---\n\n# My Custom QA SOP\n"
        try customSkill.write(to: customSkillFile, atomically: true, encoding: .utf8)
        try paths.ensureAgentHome(wsID, member: unmodified, instruction: migratedInst ?? "", presetID: "qa")
        try paths.ensureAgentHome(wsID, member: customized, instruction: customInstruction, presetID: "qa")
        let upgradedQASkill = try String(contentsOf: qaSkillFile, encoding: .utf8)
        let preservedCustomSkill = try String(contentsOf: customSkillFile, encoding: .utf8)
        precondition(upgradedQASkill == BuiltinAgentSkills.markdown(for: "role-qa"),
                     "Legacy unmodified role-qa SKILL.md did not upgrade")
        precondition(preservedCustomSkill == customSkill,
                     "User customized role-qa SKILL.md was overwritten")
    }

    static func localFolderWorkspace(_ paths: WorkspacePaths) async throws {
        let fm = FileManager.default
        let db = try ChatDatabase(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)

        // 1. Validation rejects missing path, regular file, and SFMule managed directory.
        let externalRoot = paths.baseURL.deletingLastPathComponent().appendingPathComponent("sfmule-user-project-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: externalRoot) }
        let markerFile = externalRoot.appendingPathComponent("README.md")
        try "user code".write(to: markerFile, atomically: true, encoding: .utf8)
        let pngFile = externalRoot.appendingPathComponent("screen.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: pngFile)

        for badPath in [externalRoot.appendingPathComponent("missing").path, markerFile.path, paths.workspacesDir.path] {
            do {
                _ = try await git.createLocalFolderWorkspace(folderPath: badPath, explicitName: nil)
                preconditionFailure("Accepted invalid local folder path: \(badPath)")
            } catch {}
        }

        // 2. Creation, persistence, and no worktrees directory.
        let ws = try await git.createLocalFolderWorkspace(folderPath: externalRoot.path, explicitName: "My Local App")
        precondition(ws.mode == .localFolder && ws.isLocalFolder && !ws.usesWorktrees && ws.isConfigured)
        precondition(ws.workingDirectoryPath == externalRoot.standardizedFileURL.path && ws.defaultBranch.isEmpty && ws.gitURL.isEmpty)
        precondition(!fm.fileExists(atPath: paths.worktreesDir(ws.id).path), "Local folder created unused worktrees directory")
        let reopened = try ChatDatabase(paths: paths)
        let reloaded = try await reopened.listWorkspaces().first(where: { $0.id == ws.id })
        precondition(reloaded?.mode == .localFolder && reloaded?.workingDirectoryPath == externalRoot.standardizedFileURL.path)

        // 3. No thread worktree created.
        let channel = try await db.listChannels(workspaceID: ws.id)[0]
        let (qa, _) = try await db.createAgent(workspaceID: ws.id, presetID: "qa", username: "qa", displayName: "QA",
            provider: .copilot, model: "fixture", instruction: "")
        let root = try await db.postMessage(channelID: channel.id, authorID: ChatDatabase.localHumanID, body: "@qa inspect local dir")
        let wt = try await git.ensureThreadWorktree(workspace: ws, channelID: channel.id, threadID: root.id, title: root.body)
        let worktrees = try await db.listWorktrees(workspaceID: ws.id)
        precondition(wt == nil && worktrees.isEmpty, "Local folder created a worktree")

        // 4. MCP bridge omits/rejects PR tools for local folder, exposes mode context, and allows local-folder image attachments.
        let mcp = MCPBridgeHandler(db: db, git: git, paths: paths)
        await mcp.setPermissionMode(.allowAll)
        func rpc(_ method: String, _ params: [String: Any], workspaceID: String = ws.id) async throws -> [String: Any] {
            let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
            let (_, data) = await mcp.handleRequest(body: body, query: ["agentId": qa.id, "workspaceId": workspaceID, "threadId": "\(root.id)"], headers: [:])
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        func toolJSON(_ name: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
            let resp = try await rpc("tools/call", ["name": name, "arguments": args])
            let text = (((resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "{}"
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        let localTools = (((try await rpc("tools/list", [:])["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        precondition(!localTools.contains("workspace_submit_pr") && !localTools.contains("workspace_merge_pr"), "Local folder exposed PR tools")
        let gitWS = try await db.createWorkspaceRecord(id: "git-mode-check", name: "Git", shortName: "GT", mode: .gitWorktree,
            gitURL: "https://example.com/repo.git", defaultBranch: "main", rootPath: paths.workspaceRoot("git-mode-check").path,
            repoPath: paths.repoDir("git-mode-check").path)
        let gitTools = (((try await rpc("tools/list", [:], workspaceID: gitWS.id)["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        precondition(gitTools.contains("workspace_submit_pr") && gitTools.contains("workspace_merge_pr"), "Git workspace lost PR tools")
        for prTool in ["workspace_submit_pr", "workspace_merge_pr"] {
            let out = try await toolJSON(prTool, prTool == "workspace_merge_pr" ? ["qaVerdict": "SIGN-OFF"] : [:])
            precondition((out["ok"] as? Bool) == false && ((out["error"] as? String)?.contains("本地目录模式") == true))
        }
        let ctx = try await toolJSON("workspace_get_context")
        precondition((ctx["mode"] as? String) == "localFolder" && (ctx["usesWorktrees"] as? Bool) == false
                     && (ctx["workingDirectory"] as? String) == externalRoot.standardizedFileURL.path)
        let imgReply = try await toolJSON("chat_reply_thread", ["channelId": channel.id, "threadId": root.id, "body": "screenshot", "imagePaths": ["screen.png"]])
        precondition((imgReply["ok"] as? Bool) == true, "Local folder screenshot attachment rejected: \(imgReply)")

        // 5. AgentSupervisor runs directly in local folder with single-directory no-auto-git system prompt.
        let logs = AgentLogFileStore(paths: paths)
        let adapter = CoalescingFixtureAdapter()
        await adapter.releaseFirstTurn()
        let supervisor = AgentSupervisor(
            db: db, paths: paths, logStore: logs, appLog: appLog, git: git,
            keepAwake: PowerKeepAwake(), adapters: [.copilot: adapter],
            cliSessionsDirectory: paths.baseURL.appendingPathComponent("local-folder-cli")
        )
        await supervisor.handleIncomingMessage(root)
        try await adapter.waitForCompleted(1)
        _ = try await waitForStatus(.idle, store: logs, workspaceID: ws.id, agentID: qa.id)
        let prompts = await adapter.prompts
        let systemPrompts = await adapter.systemPrompts
        let cwds = await adapter.workingDirectories
        precondition(cwds.first?.standardizedFileURL.path == externalRoot.standardizedFileURL.path, "Supervisor did not run in local folder")
        precondition(systemPrompts.first?.contains("本地目录模式") == true && systemPrompts.first?.contains("禁止自动 git commit/push") == true,
                     "System prompt missing local-folder rules")
        precondition(prompts.first?.contains("[SFMule · My Local App · @qa · Thread #\(root.id)]") == true
                     && prompts.first?.contains("本地目录模式") == false,
                     "User prompt should stay slim while system prompt carries local-folder rules")

        // Verify MCP initialize returns System Prompt in `instructions` unless X-SFMule-Skip-Instructions: 1 is set.
        let initResp = try await rpc("initialize", ["protocolVersion": "2025-03-26"])
        let initInstructions = (initResp["result"] as? [String: Any])?["instructions"] as? String ?? ""
        precondition(initInstructions.contains("本地目录模式") && initInstructions.contains("## 协作协议"),
                     "MCP initialize did not inject System Prompt instructions")
        let skipBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 2, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]])
        let (_, skipData) = await mcp.handleRequest(
            body: skipBody,
            query: ["agentId": qa.id, "workspaceId": ws.id, "threadId": "\(root.id)"],
            headers: ["x-sfmule-skip-instructions": "1"]
        )
        let skipJSON = (try JSONSerialization.jsonObject(with: skipData) as? [String: Any]) ?? [:]
        precondition(((skipJSON["result"] as? [String: Any])?["instructions"]) == nil,
                     "MCP initialize should omit instructions when X-SFMule-Skip-Instructions: 1 is set")

        // 6. CLI history recovery accepts cwd == local folder for both legacy and new [SFMule · ...] headers.
        let histID = UUID().uuidString
        let histDir = paths.baseURL.appendingPathComponent("local-history/\(histID)")
        try fm.createDirectory(at: histDir, withIntermediateDirectories: true)
        let histEvents: [[String: Any]] = [
            ["type": "session.start", "timestamp": "2026-12-20T00:00:00Z", "data": ["sessionId": histID, "context": ["cwd": externalRoot.path]]],
            ["type": "user.message", "timestamp": "2026-12-20T00:00:01Z", "data": ["content": "[SFMule · My Local App · @qa · Thread #\(root.id)]\n邮件信封 · Thread #\(root.id)"]],
        ]
        var histData = Data()
        for e in histEvents { histData.append(try JSONSerialization.data(withJSONObject: e)); histData.append(0x0A) }
        try histData.write(to: histDir.appendingPathComponent("events.jsonl"))
        let verified = try await logs.inspectCLIHistory(directory: histDir, workspaceName: ws.name, username: "qa",
                                                        workspaceID: ws.id, workingDirectory: externalRoot)
        precondition(verified.threadID == root.id)

        // 7. Deleting local-folder workspace deletes SFMule metadata only and leaves user's local folder intact.
        try await git.deleteWorkspace(id: ws.id)
        let trashedCopy = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash/\(ws.id)")
        try? fm.removeItem(at: trashedCopy)
        let remainingWorkspaces = try await db.listWorkspaces()
        let preservedContent = try String(contentsOf: markerFile, encoding: .utf8)
        precondition(!remainingWorkspaces.contains(where: { $0.id == ws.id }))
        precondition(!fm.fileExists(atPath: paths.workspaceRoot(ws.id).path))
        precondition(fm.fileExists(atPath: markerFile.path) && preservedContent == "user code",
                     "Deleting local-folder workspace modified or removed user directory!")

        // 8. Legacy workspaces table without `mode` column migrates cleanly to `.gitWorktree`.
        let legacyRoot = paths.baseURL.appendingPathComponent("legacy-mode-migration", isDirectory: true)
        let legacyPaths = WorkspacePaths(baseURL: legacyRoot)
        try legacyPaths.ensureBaseDirs()
        do {
            let raw = try SQLiteHandle(path: legacyPaths.databaseURL.path)
            try raw.exec("""
            CREATE TABLE workspaces (
              id TEXT PRIMARY KEY, name TEXT NOT NULL, shortName TEXT NOT NULL,
              gitURL TEXT NOT NULL DEFAULT '', defaultBranch TEXT NOT NULL DEFAULT 'main',
              rootPath TEXT NOT NULL, repoPath TEXT, status TEXT NOT NULL DEFAULT 'ready',
              error TEXT, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL
            );
            INSERT INTO workspaces(id, name, shortName, gitURL, defaultBranch, rootPath, repoPath, status, error, createdAt, updatedAt)
            VALUES ('ws-old', 'OldRepo', 'OR', 'https://example.com/old.git', 'main', '/tmp/ws-old', '/tmp/ws-old/repo', 'ready', NULL, '2026-12-19T10:00:00Z', '2026-12-19T10:00:00Z');
            """)
        }
        let migratedDB = try ChatDatabase(paths: legacyPaths)
        let migratedWS = try await migratedDB.listWorkspaces().first(where: { $0.id == "ws-old" })
        precondition(migratedWS?.mode == .gitWorktree && migratedWS?.usesWorktrees == true && migratedWS?.name == "OldRepo",
                     "Legacy workspaces table failed to migrate to .gitWorktree")
    }

    static func waitForStatus(_ status: AgentSessionStatus, store: AgentLogFileStore,
                              workspaceID: String, agentID: String) async throws -> AgentSession {
        for _ in 0..<250 {
            if let session = try await store.sessions(workspaceID: workspaceID, agentID: agentID).first, session.status == status {
                let page = try await store.readTail(workspaceID: workspaceID, agentID: agentID, sessionID: session.id, limit: 1)
                if ["turn.error", "turn.completed"].contains(page.entries.first?.eventType ?? "") { return session }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw StoreError.invalid("Timed out waiting for fixture \(status)")
    }
}

actor RecordProbe {
    var records: [AgentLogRecord] = []
    var sessionID: String?
    var state: AgentLiveState?
    var date: Date?
    func bind(_ id: String) { sessionID = id }
    func capture(_ record: AgentLogRecord) { records.append(record) }
    func setState(_ value: AgentLiveState) { state = value }
    func markTime() { date = Date() }
    func append(_ record: AgentLogRecord) throws {
        precondition(sessionID != nil, "Logs arrived before Session binding")
        records.append(record)
    }
}

actor FailingFixtureAdapter: AgentRuntimeAdapter {
    nonisolated let provider: CLIProviderKind = .copilot
    static let runtimeID = AgentUsageRegression.runtimeID
    let journal: URL
    var requests: [String?] = []
    private var allowFailure = false
    init(journal: URL) { self.journal = journal }
    func releaseFailure() { allowFailure = true }
    func cancel(agentID: String) {}
    func runTurn(_ request: AgentTurnRequest, onActivity: @escaping @Sendable (String) -> Void,
                 onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void) async throws -> AgentTurnResult {
        requests.append(request.existingSessionID)
        try await request.onSessionID?(Self.runtimeID)
        let dir = journal.appendingPathComponent(Self.runtimeID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("events.jsonl")
        if requests.count == 1 {
            try AgentUsageRegression.usageLine("live").write(to: file)
            while !allowFailure { try await Task.sleep(for: .milliseconds(20)) }
            try append(AgentUsageRegression.usageLine("failure", nanoCredits: nil), to: file)
            throw StoreError.invalid("fixture permanent failure")
        }
        try append(AgentUsageRegression.usageLine("live") + AgentUsageRegression.usageLine("resume", nanoCredits: 0), to: file)
        let fallback = AgentTurnUsage(model: "fallback", inputTokens: 999, outputTokens: 999, cacheReadTokens: 0,
                                      cacheWriteTokens: 0, reasoningTokens: 0, credits: 987, durationMs: 1, creditsReported: true)
        return AgentTurnResult(replyText: "fixture done", sessionID: Self.runtimeID,
                               repliedThreadIDs: [], usages: [fallback])
    }

    private func append(_ data: Data, to file: URL) throws {
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        _ = try output.seekToEnd()
        try output.write(contentsOf: data)
    }
}

actor CoalescingFixtureAdapter: AgentRuntimeAdapter {
    nonisolated let provider: CLIProviderKind = .copilot
    var prompts: [String] = []
    var systemPrompts: [String] = []
    var workingDirectories: [URL] = []
    private var completed = 0
    private var countsByAgent: [String: Int] = [:]
    private var allowFirst = false

    func releaseFirstTurn() { allowFirst = true }
    func cancel(agentID: String) {}
    func turns(for agentID: String) -> Int { countsByAgent[agentID, default: 0] }

    func waitForTurnCount(_ count: Int) async throws {
        for _ in 0..<200 {
            if prompts.count >= count { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw StoreError.invalid("Timed out waiting for turn count \(count)")
    }

    func waitForCompleted(_ count: Int) async throws {
        for _ in 0..<200 {
            if completed >= count { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw StoreError.invalid("Timed out waiting for completed count \(count)")
    }

    func waitForAgentTurn(_ agentID: String, count: Int) async throws {
        for _ in 0..<200 {
            if countsByAgent[agentID, default: 0] >= count { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw StoreError.invalid("Timed out waiting for agent \(agentID) turn \(count)")
    }

    func runTurn(_ request: AgentTurnRequest, onActivity: @escaping @Sendable (String) -> Void,
                 onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void) async throws -> AgentTurnResult {
        prompts.append(request.prompt)
        systemPrompts.append(request.systemPrompt)
        workingDirectories.append(request.workingDirectory)
        countsByAgent[request.agent.id, default: 0] += 1
        let turnNumber = prompts.count
        let sid = "coalesce-\(request.agent.id)-\(request.threadID)"
        try await request.onSessionID?(sid)
        if turnNumber == 1 {
            while !allowFirst { try await Task.sleep(for: .milliseconds(15)) }
        }
        completed += 1
        return AgentTurnResult(replyText: "[NO_REPLY]", sessionID: sid, repliedThreadIDs: [], usages: [])
    }
}
