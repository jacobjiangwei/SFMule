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
        print("PASS: Session logs, recovery, retries, usage, message links, image collection, and routing efficiency")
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
        precondition(prompts.count == 2, "Expected 3 queued messages to coalesce into 1 catch-up turn, got \(prompts.count)")
        precondition(prompts[0].contains("INITIAL_UNIQUE_ROOT_TOKEN") && prompts[0].contains("团队成员："), "Bootstrap prompt missing context")
        precondition(!prompts[1].contains("INITIAL_UNIQUE_ROOT_TOKEN") && !prompts[1].contains("团队成员："),
                     "Resumed turn re-injected old history or full bootstrap prompt")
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
