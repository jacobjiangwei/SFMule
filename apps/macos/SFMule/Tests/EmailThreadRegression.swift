import Foundation
@testable import SFMule

enum EmailThreadRegression {
    static func run(_ paths: WorkspacePaths) async throws {
        try await threadProjectionAndInbox(paths)
        try await serverNoWebSocketAndPortFallback(paths)
        try await mailEnvelopeContextSavings(paths)
    }

    private static func threadProjectionAndInbox(_ paths: WorkspacePaths) async throws {
        let db = try ChatDatabase(paths: paths)
        let wsID = "email-inbox"
        _ = try await db.createWorkspaceRecord(id: wsID, name: "EmailInbox", shortName: "EI", gitURL: "",
            defaultBranch: "main", rootPath: paths.workspaceRoot(wsID).path, repoPath: nil)
        let general = try await db.listChannels(workspaceID: wsID)[0]
        let extra = try await db.createChannel(workspaceID: wsID, name: "extra")
        let (eng, _) = try await db.createAgent(workspaceID: wsID, presetID: "engineer", username: "engineer",
            displayName: "Engineer", provider: .copilot, model: "fixture", instruction: "")

        // Thread 1 in general, Thread 2 in extra — flat workspace inbox must include both.
        let t1 = try await db.postMessage(channelID: general.id, authorID: ChatDatabase.localHumanID, body: "Subject One\nDetail line")
        let t2 = try await db.postMessage(channelID: extra.id, authorID: ChatDatabase.localHumanID, body: "Subject Two")
        let r1 = try await db.postMessage(channelID: general.id, threadID: t1.id, authorID: eng.id, body: "Agent update without mention\nSecond line")
        let r2 = try await db.postMessage(channelID: extra.id, threadID: t2.id, authorID: eng.id, body: "@you please review this")

        // Verify shared read-only Markdown projection and exact 1-based line ranges.
        let proj = try await db.syncThreadDocument(workspaceID: wsID, channelID: general.id, threadID: t1.id)
        precondition(FileManager.default.fileExists(atPath: proj.url.path), "Thread Markdown projection missing")
        let lines = proj.markdown.components(separatedBy: "\n")
        for msgID in [t1.id, r1.id] {
            guard let range = proj.lineRanges[msgID], range.start >= 1, range.start <= lines.count else {
                preconditionFailure("Missing or out-of-bounds line range for message #\(msgID)")
            }
            precondition(lines[range.start - 1].hasPrefix("## [#\(msgID)]"),
                         "Line \(range.start) mismatch for #\(msgID): got '\(lines[range.start - 1])'")
        }

        // Verify flat inbox sorting (t2 had latest reply r2 so t2 is first) & unread / @mention distinctions.
        let inbox1 = try await db.listWorkspaceThreads(workspaceID: wsID, memberID: ChatDatabase.localHumanID).threads
        precondition(inbox1.count == 2 && inbox1[0].id == t2.id && inbox1[1].id == t1.id,
                     "Flat workspace inbox missing channels or wrong order: \(inbox1.map(\.id))")
        precondition(inbox1[0].hasUnread && inbox1[0].hasUnreadMention && inbox1[0].hasAnyMention, "Unread @mention thread state wrong")
        precondition(inbox1[1].hasUnread && !inbox1[1].hasUnreadMention && !inbox1[1].hasAnyMention, "Unread non-mention thread state wrong")
        _ = r2

        // Mark t2 read -> clears unread & unreadMention, preserves hasAnyMention.
        try await db.setThreadRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID, threadID: t2.id, read: true)
        let inbox2 = try await db.listWorkspaceThreads(workspaceID: wsID, memberID: ChatDatabase.localHumanID).threads
        let t2AfterRead = inbox2.first(where: { $0.id == t2.id })!
        precondition(!t2AfterRead.hasUnread && !t2AfterRead.hasUnreadMention && t2AfterRead.hasAnyMention,
                     "Reading thread did not clear unread/mention state")

        // Manually mark t2 unread -> persists across DB reopen.
        try await db.setThreadRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID, threadID: t2.id, read: false)
        let reopened = try ChatDatabase(paths: paths)
        let t2Reopened = try await reopened.listWorkspaceThreads(workspaceID: wsID, memberID: ChatDatabase.localHumanID).threads
            .first(where: { $0.id == t2.id })!
        precondition(t2Reopened.hasUnread, "Manual unread flag did not persist across reopen")

        // Mark all threads read clears everything.
        try await reopened.markAllThreadsRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID)
        let allRead = try await reopened.listWorkspaceThreads(workspaceID: wsID, memberID: ChatDatabase.localHumanID).threads
        precondition(allRead.allSatisfy { !$0.hasUnread && !$0.hasUnreadMention }, "markAllThreadsRead left unread items")
    }

    private static func serverNoWebSocketAndPortFallback(_ paths: WorkspacePaths) async throws {
        let db = try ChatDatabase(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let mcp = MCPBridgeHandler(db: db, git: git, paths: paths)
        let s1 = LocalHTTPWebSocketServer(db: db, mcp: mcp, appLog: appLog)
        let s2 = LocalHTTPWebSocketServer(db: db, mcp: mcp, appLog: appLog)
        let p1 = try await s1.start(preferredPort: 0)
        defer { Task { await s1.stop() } }
        precondition(p1 > 0, "First server failed to bind ephemeral port")

        // Second server asking for occupied port p1 must fallback instead of crashing (R-161 fix).
        let p2 = try await s2.start(preferredPort: p1)
        defer { Task { await s2.stop() } }
        precondition(p2 > 0 && p2 != p1, "Second server did not fallback from occupied port \(p1): got \(p2)")

        let (healthData, healthResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(p1)/health")!)
        precondition((healthResp as? HTTPURLResponse)?.statusCode == 200, "Health endpoint failed")
        precondition(String(data: healthData, encoding: .utf8)?.contains("mcp-http") == true, "Health missing mcp-http marker")

        let (_, wsResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(p1)/ws")!)
        precondition((wsResp as? HTTPURLResponse)?.statusCode == 404, "Removed /ws endpoint should return 404")
    }

    private static func mailEnvelopeContextSavings(_ paths: WorkspacePaths) async throws {
        let db = try ChatDatabase(paths: paths)
        let wsID = "mail-envelope"
        _ = try await db.createWorkspaceRecord(id: wsID, name: "Envelope", shortName: "EN", gitURL: "",
            defaultBranch: "main", rootPath: paths.workspaceRoot(wsID).path, repoPath: nil)
        let ch = try await db.listChannels(workspaceID: wsID)[0]
        let (pm, _) = try await db.createAgent(workspaceID: wsID, presetID: "pm", username: "pm", displayName: "PM", provider: .copilot, model: "fixture", instruction: "")
        _ = try await db.createAgent(workspaceID: wsID, presetID: "qa", username: "qa", displayName: "QA", provider: .copilot, model: "fixture", instruction: "")
        let root = try await db.postMessage(channelID: ch.id, authorID: ChatDatabase.localHumanID, body: "Feature subject")
        _ = try await db.postMessage(channelID: ch.id, threadID: root.id, authorID: pm.id,
                                     body: "First summary line\n" + String(repeating: "ANCIENT_VERBOSE_SPEC_BODY_TOKEN ", count: 20))
        let trigger = try await db.postMessage(channelID: ch.id, threadID: root.id, authorID: pm.id, body: "Ready for @qa check")

        let logs = AgentLogFileStore(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let adapter = EnvelopeCaptureAdapter()
        let supervisor = AgentSupervisor(
            db: db, paths: paths, logStore: logs, appLog: appLog, git: git,
            keepAwake: PowerKeepAwake(), adapters: [.copilot: adapter],
            cliSessionsDirectory: paths.baseURL.appendingPathComponent("envelope-cli")
        )
        await supervisor.handleIncomingMessage(trigger)
        let (prompt, systemPrompt) = try await adapter.waitForPrompts()
        let expectedPath = paths.threadMarkdownURL(wsID, threadID: root.id).path
        precondition(systemPrompt.contains(expectedPath), "System prompt missing shared thread Markdown path")
        precondition(prompt.contains("[L") && prompt.contains("Ready for @qa check"), "Mail envelope missing TOC line pointers or trigger")
        precondition(!prompt.contains("ANCIENT_VERBOSE_SPEC_BODY_TOKEN"),
                     "Mail envelope bloated bootstrap prompt with full historical body instead of TOC pointer")
    }
}

private actor EnvelopeCaptureAdapter: AgentRuntimeAdapter {
    let provider: CLIProviderKind = .copilot
    private var captured: (String, String)?

    func runTurn(
        _ request: AgentTurnRequest,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        captured = (request.prompt, request.systemPrompt)
        return AgentTurnResult(replyText: "[NO_REPLY]", sessionID: "env-session", repliedThreadIDs: [], usages: [])
    }

    func cancel(agentID: String) async {}

    func waitForPrompts() async throws -> (String, String) {
        for _ in 0..<200 {
            if let captured { return captured }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Timed out waiting for mail envelope prompt")
    }
}
