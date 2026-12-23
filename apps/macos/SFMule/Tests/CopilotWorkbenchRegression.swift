import Foundation
@testable import SFMule

enum CopilotWorkbenchRegression {
    static func run(_ paths: WorkspacePaths) async throws {
        await markdownAndHighlight()
        await splitLayoutBounds()
        try await revealInFinderResolution(paths)
        try stackDetection(paths)
        try await diffAndHardGates(paths)
        try await mergeRoleAuthorityAndLocalBranchMerge(paths)
        try await rolesAndStackSkills(paths)
    }

    @MainActor private static func splitLayoutBounds() {
        let base = MainWindowSplitLayout.resolve(
            totalWidth: 1280,
            showingInspector: true,
            preferredSidebarWidth: MainWindowSplitLayout.sidebarDefaultWidth,
            preferredInspectorWidth: MainWindowSplitLayout.inspectorDefaultWidth
        )
        let expectedMain = 1280 - MainWindowSplitLayout.railWidth - MainWindowSplitLayout.dividerWidth * 2
            - MainWindowSplitLayout.sidebarDefaultWidth - MainWindowSplitLayout.inspectorDefaultWidth
        precondition(base.sidebarWidth == MainWindowSplitLayout.sidebarDefaultWidth
                     && base.inspectorWidth == MainWindowSplitLayout.inspectorDefaultWidth
                     && base.mainWidth == expectedMain,
                     "Default split layout mismatch: \(base)")

        let widerInspector = MainWindowSplitLayout.dragInspector(
            startWidth: base.inspectorWidth, deltaX: -200, totalWidth: 1280, lockedSidebarWidth: base.sidebarWidth
        )
        let expectedMaxInspector = 1280 - MainWindowSplitLayout.railWidth - MainWindowSplitLayout.dividerWidth * 2
            - base.sidebarWidth - MainWindowSplitLayout.mainMinWidth
        precondition(widerInspector == expectedMaxInspector,
                     "Inspector drag should clamp to leave mainMinWidth (\(MainWindowSplitLayout.mainMinWidth)): got \(widerInspector)")

        let narrowerInspector = MainWindowSplitLayout.dragInspector(
            startWidth: base.inspectorWidth, deltaX: 400, totalWidth: 1280, lockedSidebarWidth: base.sidebarWidth
        )
        precondition(narrowerInspector == MainWindowSplitLayout.inspectorMinWidth,
                     "Inspector drag right should clamp at minimum: got \(narrowerInspector)")

        let widerSidebar = MainWindowSplitLayout.dragSidebar(
            startWidth: base.sidebarWidth, deltaX: 300, totalWidth: 1280, showingInspector: true, lockedInspectorWidth: base.inspectorWidth
        )
        let expectedMaxSidebar = 1280 - MainWindowSplitLayout.railWidth - MainWindowSplitLayout.dividerWidth * 2
            - base.inspectorWidth - MainWindowSplitLayout.mainMinWidth
        precondition(widerSidebar == expectedMaxSidebar,
                     "Sidebar drag with inspector open should respect locked inspector & mainMinWidth: got \(widerSidebar)")

        let noInspectorSidebar = MainWindowSplitLayout.dragSidebar(
            startWidth: base.sidebarWidth, deltaX: 400, totalWidth: 1280, showingInspector: false, lockedInspectorWidth: 0
        )
        precondition(noInspectorSidebar == MainWindowSplitLayout.sidebarMaxWidth,
                     "Sidebar drag without inspector should cap at sidebarMaxWidth: got \(noInspectorSidebar)")

        let narrowWindow = MainWindowSplitLayout.resolve(
            totalWidth: MainWindowSplitLayout.splitMinimum, showingInspector: true, preferredSidebarWidth: 460, preferredInspectorWidth: 600
        )
        precondition(narrowWindow.mainWidth >= MainWindowSplitLayout.mainMinWidth
                     && narrowWindow.sidebarWidth >= MainWindowSplitLayout.sidebarMinWidth
                     && narrowWindow.inspectorWidth >= MainWindowSplitLayout.inspectorMinWidth
                     && MainWindowSplitLayout.railWidth + narrowWindow.sidebarWidth + narrowWindow.mainWidth + narrowWindow.inspectorWidth + 2 <= MainWindowSplitLayout.splitMinimum,
                     "Narrow window layout overflowed: \(narrowWindow)")
    }

    @MainActor private static func markdownAndHighlight() {
        let sample = """
        ### 候选方案对比矩阵

        - **目标平台**：iOS / iPadOS App Store
        - [x] 已完成实测

        > 说明：支持独立配置。

        ---

        | 方案 | App Name | 重名实测 |
        | :--- | :---: | ---: |
        | **A. 推荐**<br>英 `AirRoll` | 英：`AirRoll`<br>中：`净册` | 0 命中 |

        ```swift
        struct DemoView: View { let count = 42 }
        ```

        ```mermaid
        flowchart LR
          A --> B
        ```
        """
        let blocks = MarkdownParser.parse(sample)
        precondition(blocks.contains(where: { if case .heading(3, _) = $0 { return true }; return false }), "Heading not parsed")
        precondition(blocks.contains(where: { if case .list(false, let items) = $0 { return items.count == 2 && items[1].checked == true }; return false }), "List/task list not parsed")
        precondition(blocks.contains(where: { if case .blockquote(let q) = $0 { return q.contains("独立配置") }; return false }), "Blockquote not parsed")
        precondition(blocks.contains(.thematicBreak), "Thematic break not parsed")
        let table = blocks.compactMap { block -> ([String], [MarkdownColumnAlignment], [[String]])? in
            if case .table(let h, let a, let r) = block { return (h, a, r) }
            return nil
        }.first
        precondition(table != nil && table!.0.count == 3 && table!.1 == [.leading, .center, .trailing], "GFM table alignment failed")
        precondition(table!.2.first?.first?.contains("\n") == true, "<br> inside GFM table cell did not convert to newline")
        precondition(blocks.contains(where: { if case .code("swift", let src) = $0 { return src.contains("DemoView") }; return false }), "Code fence not parsed")
        precondition(blocks.contains(where: { if case .mermaid(let src) = $0 { return src.contains("A --> B") }; return false }), "Mermaid fence not parsed")
        let highlighted = CodeSyntaxHighlighter.highlight("let x = \"hi\" // ok", language: "swift")
        precondition(String(highlighted.characters) == "let x = \"hi\" // ok", "Syntax highlighter altered source characters")

        let message = "请确认，@YOU 和 @engineer 不是 @unknown；`@you` [@you](https://example.com) a@you.com @you-test @you.edu (@you)"
        let mention = MarkdownInlineFormatter.attributed(message, selfMention: "you", otherMentions: ["engineer"])
        let plain = MarkdownInlineFormatter.attributed(message)
        let highlightColor = mention.runs.first(where: { $0.backgroundColor != nil })?.backgroundColor
        let marked = mention.runs.filter { $0.backgroundColor != nil && $0.backgroundColor == highlightColor }
            .map { String(mention[$0.range].characters) }
        precondition(marked == ["@YOU", "@you"], "Only exact self-mentions in normal Markdown text should be highlighted")
        let otherColor = mention.runs.first(where: { String(mention[$0.range].characters) == "@engineer" })?.backgroundColor
        precondition(otherColor != nil && otherColor != highlightColor, "Other members should use a distinct highlight")
        precondition(!mention.runs.contains { $0.backgroundColor != nil && String(mention[$0.range].characters).contains("@unknown") },
                     "Unknown handles should not be highlighted")
        precondition(plain.runs.filter { $0.backgroundColor != nil }.count == 1, "The mention highlight leaked into ordinary Markdown")
    }

    private static func stackDetection(_ paths: WorkspacePaths) throws {
        let fm = FileManager.default
        let base = paths.baseURL.appendingPathComponent("stack-detect-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? fm.removeItem(at: base) }

        let iosDir = base.appendingPathComponent("ios-app/FreeupStorage/FreeupStorage.xcodeproj", isDirectory: true)
        try fm.createDirectory(at: iosDir, withIntermediateDirectories: true)
        let iosProfile = WorkspaceStackDetector.detect(at: base.appendingPathComponent("ios-app").path)
        precondition(iosProfile.kind == .appleXcode && iosProfile.recommendedSkills == ["stack-apple-verify"], "Nested Xcode project not detected")

        let webDir = base.appendingPathComponent("web-app", isDirectory: true)
        try fm.createDirectory(at: webDir, withIntermediateDirectories: true)
        try #"{"scripts":{"typecheck":"tsc --noEmit","test":"vitest"}}"#.write(to: webDir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let webProfile = WorkspaceStackDetector.detect(at: webDir.path)
        precondition(webProfile.kind == .webNode && webProfile.suggestedBuildCommand == "npm run typecheck" && webProfile.recommendedSkills == ["stack-web-verify"], "Web stack not detected")
    }

    private static func diffAndHardGates(_ paths: WorkspacePaths) async throws {
        let fm = FileManager.default
        let repo = paths.baseURL.deletingLastPathComponent().appendingPathComponent("sfmule-diff-gate-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repo) }

        _ = try await ShellRunner.run(executable: "git", arguments: ["init"], cwd: repo, timeoutSeconds: 15)
        _ = try await ShellRunner.run(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repo, timeoutSeconds: 10)
        _ = try await ShellRunner.run(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repo, timeoutSeconds: 10)
        let viewFile = repo.appendingPathComponent("DashboardView.swift")
        let modelFile = repo.appendingPathComponent("Model.swift")
        try "struct DashboardView {}\n".write(to: viewFile, atomically: true, encoding: .utf8)
        try "struct Model {}\n".write(to: modelFile, atomically: true, encoding: .utf8)
        _ = try await ShellRunner.run(executable: "git", arguments: ["add", "-A"], cwd: repo, timeoutSeconds: 10)
        _ = try await ShellRunner.run(executable: "git", arguments: ["commit", "-m", "init"], cwd: repo, timeoutSeconds: 15)

        try "struct DashboardView {\n  var isDemoMode = true\n}\n".write(to: viewFile, atomically: true, encoding: .utf8)
        try "struct NewSheet {}\n".write(to: repo.appendingPathComponent("NewSheet.swift"), atomically: true, encoding: .utf8)
        let pngURL = repo.appendingPathComponent("verified.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: pngURL)

        let snap = await WorkspaceDiffEngine.inspect(directory: repo.path)
        precondition(snap.isGitRepository && snap.mode == .workingTree && snap.files.count >= 2 && snap.uiFiles.count == 2, "Diff snapshot missed UI files: \(snap.files)")
        precondition(snap.trackedFiles.map(\.path) == ["DashboardView.swift"], "Tracked git diff should separate DashboardView from untracked files: \(snap.trackedFiles)")
        precondition(snap.untrackedFiles.contains(where: { $0.path == "NewSheet.swift" }), "Untracked list missing NewSheet.swift")
        // Ignored build/OS untracked directories must never pollute diff snapshots.
        let buildJunk = repo.appendingPathComponent("node_modules/pkg", isDirectory: true)
        try fm.createDirectory(at: buildJunk, withIntermediateDirectories: true)
        try "junk".write(to: buildJunk.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        let cleanSnap = await WorkspaceDiffEngine.inspect(directory: repo.path)
        precondition(!cleanSnap.files.contains(where: { $0.path.contains("node_modules") }), "Diff leaked node_modules untracked files")
        let viewDiff = snap.files.first(where: { $0.path == "DashboardView.swift" })!
        let lines = await WorkspaceDiffEngine.fileDiffLines(directory: repo.path, file: viewDiff)
        precondition(lines.contains(where: { $0.kind == .added && $0.text.contains("isDemoMode") }), "Unified diff parser missed added line")
        // Verify ShellRunner does not deadlock on >64KB stdout (R-173 pipe drain fix).
        let bigOut = try await ShellRunner.run(executable: "/usr/bin/python3", arguments: ["-c", "print('X' * 200000)"], timeoutSeconds: 10)
        precondition(bigOut.exitCode == 0 && bigOut.stdout.count >= 200_000, "ShellRunner truncated or failed on >64KB output")

        // Verify red-flag scanner uses single-call fast path and catches leaked Demo UI.
        let flags = await DeliveryGateEngine.scanDiffRedFlags(directory: repo.path, files: snap.files, resolvedDiffRef: snap.resolvedDiffRef)
        precondition(flags.contains(where: { $0.contains("isDemoMode") }), "Red-flag scanner missed leaked Demo UI control")

        // Deterministic build check pass & fail.
        let okBuild = await DeliveryGateEngine.runBuildCheck(directory: repo.path, customCommand: "echo build-ok")
        let failBuild = await DeliveryGateEngine.runBuildCheck(directory: repo.path, customCommand: "echo broken >&2; exit 7")
        precondition(okBuild.passed && !failBuild.passed && failBuild.exitCode == 7 && failBuild.outputTail.contains("broken"), "Build check gate failed")

        // Wire into MCP + ChatDatabase to verify hard gate blocks UI SIGN-OFF without screenshot & passes with screenshot.
        let db = try ChatDatabase(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let ws = try await git.createLocalFolderWorkspace(folderPath: repo.path, explicitName: "GateTest")
        let channel = try await db.listChannels(workspaceID: ws.id)[0]
        let (eng, _) = try await db.createAgent(workspaceID: ws.id, presetID: "engineer", username: "engineer", displayName: "Eng", provider: .copilot, model: "fixture", instruction: "")
        let (qa, _) = try await db.createAgent(workspaceID: ws.id, presetID: "qa", username: "qa", displayName: "QA", provider: .copilot, model: "fixture", instruction: "")
        let root = try await db.postMessage(channelID: channel.id, authorID: ChatDatabase.localHumanID, body: "Fix UI")
        _ = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: eng.id, body: "Done @qa")

        let mcp = MCPBridgeHandler(db: db, git: git, paths: paths)
        func tool(_ name: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
            let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]])
            let (_, data) = await mcp.handleRequest(body: body, query: ["agentId": qa.id, "workspaceId": ws.id, "threadId": "\(root.id)"], headers: [:])
            let resp = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let text = (((resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "{}"
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        let diffTool = try await tool("workspace_get_diff")
        precondition((diffTool["ok"] as? Bool) == true && (diffTool["uiFileCount"] as? Int) == 2, "workspace_get_diff failed: \(diffTool)")
        let buildTool = try await tool("workspace_run_build_check", ["command": "echo mcp-ok"])
        precondition((buildTool["passed"] as? Bool) == true, "workspace_run_build_check failed: \(buildTool)")

        // QA SIGN-OFF without screenshot MUST be rejected.
        let blocked = try await tool("chat_reply_thread", ["channelId": channel.id, "threadId": root.id, "body": "SIGN-OFF\nUnit tests passed"])
        precondition((blocked["ok"] as? Bool) == false && ((blocked["error"] as? String)?.contains("硬门禁拦截") == true),
                     "UI SIGN-OFF without screenshot was NOT blocked: \(blocked)")

        // QA SIGN-OFF WITH real screenshot MUST pass.
        let allowed = try await tool("chat_reply_thread", ["channelId": channel.id, "threadId": root.id, "body": "SIGN-OFF\nVerified in Simulator", "imagePaths": ["verified.png"]])
        precondition((allowed["ok"] as? Bool) == true, "UI SIGN-OFF with real screenshot was rejected: \(allowed)")

        // Supervisor-level raw-text SIGN-OFF without screenshot on UI diff MUST be intercepted.
        let root2 = try await db.postMessage(channelID: channel.id, authorID: ChatDatabase.localHumanID, body: "Verify UI 2")
        let trigger2 = try await db.postMessage(channelID: channel.id, threadID: root2.id, authorID: eng.id, body: "Fixed view @qa")
        let logs = AgentLogFileStore(paths: paths)
        let rawSignOffAdapter = RawReplyFixtureAdapter(reply: "SIGN-OFF\nUnit tests all green")
        let supervisor = AgentSupervisor(
            db: db, paths: paths, logStore: logs, appLog: appLog, git: git,
            keepAwake: PowerKeepAwake(), adapters: [.copilot: rawSignOffAdapter],
            cliSessionsDirectory: paths.baseURL.appendingPathComponent("gate-supervisor-cli")
        )
        await supervisor.handleIncomingMessage(trigger2)
        try await rawSignOffAdapter.waitUntilDone()
        let deadline = Date().addingTimeInterval(5)
        var qaPost: ChatMessage?
        while Date() < deadline {
            let replies2 = try await db.listMessages(channelID: channel.id, threadID: root2.id, limit: 10).messages
            if let found = replies2.last(where: { $0.authorID == qa.id }) { qaPost = found; break }
            try await Task.sleep(for: .milliseconds(25))
        }
        precondition(qaPost != nil && qaPost!.body.contains("硬门禁拦截") && !DeliveryGateEngine.isSignOffText(qaPost!.body),
                     "Supervisor allowed unverified raw SIGN-OFF on UI change: \(qaPost?.body ?? "<nil>")")
    }

    private static func mergeRoleAuthorityAndLocalBranchMerge(_ paths: WorkspacePaths) async throws {
        let fm = FileManager.default
        let originRepo = paths.baseURL.deletingLastPathComponent()
            .appendingPathComponent("sfmule-local-git-origin-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: originRepo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: originRepo) }

        _ = try await ShellRunner.run(executable: "git", arguments: ["init", "-b", "main"], cwd: originRepo, timeoutSeconds: 15)
        _ = try await ShellRunner.run(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: originRepo, timeoutSeconds: 10)
        _ = try await ShellRunner.run(executable: "git", arguments: ["config", "user.name", "Test"], cwd: originRepo, timeoutSeconds: 10)
        try "struct AppView {}\n".write(to: originRepo.appendingPathComponent("AppView.swift"), atomically: true, encoding: .utf8)
        _ = try await ShellRunner.run(executable: "git", arguments: ["add", "-A"], cwd: originRepo, timeoutSeconds: 10)
        _ = try await ShellRunner.run(executable: "git", arguments: ["commit", "-m", "initial"], cwd: originRepo, timeoutSeconds: 15)

        let db = try ChatDatabase(paths: paths)
        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let ws = try await git.createWorkspaceWithClone(gitURL: originRepo.path, explicitName: "LocalGitRoleCheck")
        let channel = try await db.listChannels(workspaceID: ws.id)[0]
        let (eng, _) = try await db.createAgent(workspaceID: ws.id, presetID: "engineer", username: "engineer", displayName: "Engineer", provider: .copilot, model: "fixture", instruction: "")
        let (qa, _) = try await db.createAgent(workspaceID: ws.id, presetID: "qa", username: "qa", displayName: "QA", provider: .copilot, model: "fixture", instruction: "")
        let (arch, _) = try await db.createAgent(workspaceID: ws.id, presetID: "architect", username: "architect", displayName: "Architect", provider: .copilot, model: "fixture", instruction: "")

        let root = try await db.postMessage(channelID: channel.id, authorID: ChatDatabase.localHumanID, body: "Ship feature")
        let wt = try await git.ensureThreadWorktree(workspace: ws, channelID: channel.id, threadID: root.id, title: root.body)!
        let wtURL = URL(fileURLWithPath: wt.worktreePath, isDirectory: true)
        _ = try await ShellRunner.run(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: wtURL, timeoutSeconds: 10)
        _ = try await ShellRunner.run(executable: "git", arguments: ["config", "user.name", "Test"], cwd: wtURL, timeoutSeconds: 10)
        try "struct AppView { let ready = true }\n".write(to: wtURL.appendingPathComponent("AppView.swift"), atomically: true, encoding: .utf8)
        _ = try await ShellRunner.run(executable: "git", arguments: ["add", "-A"], cwd: wtURL, timeoutSeconds: 10)
        _ = try await ShellRunner.run(executable: "git", arguments: ["commit", "-m", "implement AppView"], cwd: wtURL, timeoutSeconds: 15)
        let pngURL = wtURL.appendingPathComponent("qa-check.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: pngURL)
        _ = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: eng.id, body: "Ready for @qa")

        let mcp = MCPBridgeHandler(db: db, git: git, paths: paths)
        await mcp.setPermissionMode(.allowAll)
        func call(_ agentID: String, _ name: String, _ args: [String: Any]) async throws -> [String: Any] {
            let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]])
            let (_, data) = await mcp.handleRequest(body: body, query: ["agentId": agentID, "workspaceId": ws.id, "threadId": "\(root.id)"], headers: [:])
            let resp = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let text = (((resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "{}"
            return (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }

        // 1. Engineer cannot merge before QA SIGN-OFF.
        let beforeSignOff = try await call(eng.id, "workspace_merge_pr", ["qaVerdict": "SIGN-OFF"])
        precondition((beforeSignOff["ok"] as? Bool) == false && ((beforeSignOff["error"] as? String)?.contains("SIGN-OFF") == true),
                     "Engineer merged without QA SIGN-OFF: \(beforeSignOff)")

        // 2. QA posts SIGN-OFF with real screenshot, then removes temporary screenshot file.
        let signOff = try await call(qa.id, "chat_reply_thread", [
            "channelId": channel.id, "threadId": root.id,
            "body": "SIGN-OFF\n请 @engineer 合入", "imagePaths": ["qa-check.png"],
        ])
        precondition((signOff["ok"] as? Bool) == true, "QA SIGN-OFF failed: \(signOff)")
        try? fm.removeItem(at: pngURL)

        // 3. Architect posts follow-up comment after QA SIGN-OFF (must NOT invalidate QA screenshot!).
        _ = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: arch.id, body: "请 @engineer 合并")

        // 4. QA is FORBIDDEN from merging code!
        let qaMerge = try await call(qa.id, "workspace_merge_pr", ["qaVerdict": "SIGN-OFF"])
        precondition((qaMerge["ok"] as? Bool) == false && ((qaMerge["error"] as? String)?.contains("仅 Engineer 可发起合入") == true),
                     "QA was allowed to merge code: \(qaMerge)")

        // 5. Engineer CAN merge the signed-off branch cleanly into local main even without a GitHub remote.
        let engMerge = try await call(eng.id, "workspace_merge_pr", ["qaVerdict": "SIGN-OFF"])
        precondition((engMerge["ok"] as? Bool) == true, "Engineer failed to merge signed-off local branch: \(engMerge)")
        let mergedContent = try String(contentsOf: URL(fileURLWithPath: ws.repoPath!).appendingPathComponent("AppView.swift"), encoding: .utf8)
        precondition(mergedContent.contains("let ready = true"), "Merged main repo missing branch commit")
        let updatedWT = try await db.getWorktree(threadID: root.id)
        precondition(updatedWT?.prState == "MERGED", "Worktree prState not marked MERGED")
    }

    private static func rolesAndStackSkills(_ paths: WorkspacePaths) async throws {
        precondition(RolePresets.coreRoleIDs == ["engineer", "qa", "pm", "researcher"], "Core role IDs mismatch")
        precondition(RolePresets.defaultSelectedIDs == Set(RolePresets.all.map(\.id)), "Default onboarding selection should select all agents")
        precondition(AgentWorkbenchSection.allCases.first == .activity, "Activity should be the first tab in Agent workbench")
        precondition(RolePresets.find("reviewer") != nil && BuiltinAgentSkills.markdown(for: "role-reviewer") != nil, "Reviewer preset/skill missing")
        precondition(BuiltinAgentSkills.markdown(for: "stack-apple-verify") != nil && BuiltinAgentSkills.markdown(for: "stack-web-verify") != nil, "Stack skills missing")

        // Verify AgentRoleCategory grouping for categorized Agents UI.
        let now = Date()
        let sampleMembers = RolePresets.all.map {
            Member(id: "m-\($0.id)", workspaceID: "cat", username: $0.defaultUsername, displayName: $0.defaultDisplayName, kind: .agent, role: $0.roleLabel, bio: $0.bio)
        } + [Member(id: "m-devops", workspaceID: "cat", username: "devops", displayName: "DevOps", kind: .agent, role: "DevOps", bio: "CI/CD")]
        let sampleConfigs = RolePresets.all.map {
            AgentConfig(memberID: "m-\($0.id)", presetID: $0.id, provider: .copilot, model: "gemini-4-neon", systemInstruction: "", enabled: true, lastError: nil, updatedAt: now)
        } + [AgentConfig(memberID: "m-devops", presetID: "custom", provider: .copilot, model: "gemini-4-neon", systemInstruction: "", enabled: true, lastError: nil, updatedAt: now)]
        let grouped = AgentRoleCategory.grouped(agents: sampleMembers, configs: sampleConfigs)
        precondition(grouped.map(\.category) == [.planning, .building, .quality, .custom], "Agent role categories mismatch: \(grouped.map(\.category))")
        precondition(Set(grouped[0].agents.map(\.username)) == ["pm", "researcher", "architect"])
        precondition(Set(grouped[1].agents.map(\.username)) == ["engineer", "ux"])
        precondition(Set(grouped[2].agents.map(\.username)) == ["qa", "reviewer"])
        precondition(grouped[3].agents.map(\.username) == ["devops"])

        // Verify ThreadIntentRouter bilingual routing & fallback.
        precondition(ThreadIntentRouter.route(messageBody: "帮我修一下登录报错的 bug", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "engineer")
        precondition(ThreadIntentRouter.route(messageBody: "请跑一遍端到端回归测试验收一下", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "qa")
        precondition(ThreadIntentRouter.route(messageBody: "左边界面太复杂了，重新做一下布局优化", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "ux")
        precondition(ThreadIntentRouter.route(messageBody: "帮我做个方案对比和竞品调研", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "researcher")
        precondition(ThreadIntentRouter.route(messageBody: "写一份产品规划和 PRD 需求文档", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "pm")
        precondition(ThreadIntentRouter.route(messageBody: "帮我做一下 code review 和安全审计", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "reviewer")
        precondition(ThreadIntentRouter.route(messageBody: "做一下系统架构设计和模块拆分", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "architect")
        precondition(ThreadIntentRouter.route(messageBody: "DevOps pipeline failed on macOS", enabledAgents: sampleMembers, configs: sampleConfigs)?.targetUsername == "devops")
        precondition(ThreadIntentRouter.route(messageBody: "hello there", enabledAgents: sampleMembers, configs: sampleConfigs)?.roleKey == "engineer")

        // Verify R-160 legacy PM instruction auto-upgrades without losing user-customized ones.
        let db = try ChatDatabase(paths: paths)
        let wsID = "r171-upgrade"
        _ = try await db.createWorkspaceRecord(id: wsID, name: "R171", shortName: "R1", gitURL: "", defaultBranch: "main",
                                               rootPath: paths.workspaceRoot(wsID).path, repoPath: nil)
        let r160PM = RolePresets.legacyInstructions["pm"]!.last!
        let (pmOld, _) = try await db.createAgent(workspaceID: wsID, presetID: "pm", username: "pm_r160",
                                                  displayName: "PM", provider: .copilot, model: "fixture", instruction: r160PM)
        let reopened = try ChatDatabase(paths: paths)
        let upgraded = try await reopened.listAgentConfigs(workspaceID: wsID).first(where: { $0.memberID == pmOld.id })?.systemInstruction
        precondition(upgraded == RolePresets.find("pm")?.systemInstruction, "R-160 legacy PM instruction did not auto-upgrade")

        let qa = Member(id: "qa-stack", workspaceID: "ws-stack", username: "qa", displayName: "QA", kind: .agent, role: "QA", bio: "")
        let res = Member(id: "res-stack", workspaceID: "ws-stack", username: "researcher", displayName: "Researcher", kind: .agent, role: "Researcher", bio: "")
        try paths.ensureAgentHome("ws-stack", member: qa, instruction: "", presetID: "qa", stackSkills: ["stack-apple-verify"])
        try paths.ensureAgentHome("ws-stack", member: res, instruction: "", presetID: "researcher", stackSkills: ["stack-apple-verify"])
        let qaStackFile = paths.agentHomeDir("ws-stack", agentID: qa.id).appendingPathComponent("skills/stack-apple-verify/SKILL.md")
        let resStackFile = paths.agentHomeDir("ws-stack", agentID: res.id).appendingPathComponent("skills/stack-apple-verify/SKILL.md")
        precondition(FileManager.default.fileExists(atPath: qaStackFile.path), "QA did not receive stack-apple-verify skill")
        precondition(!FileManager.default.fileExists(atPath: resStackFile.path), "Researcher unexpectedly received stack-apple-verify skill")

        // Verify curated plugin ranking: no alphabetical a11ied noise by default, local Copilot CLI plugins come first.
        let sampleCatalog = [
            MarketplacePlugin(name: "a11ied", description: "Accessibility testing", marketplace: "awesome-copilot"),
            MarketplacePlugin(name: "adobe-illustrator", description: "Adobe", marketplace: "awesome-copilot"),
            MarketplacePlugin(name: "pr-review", description: "Review GitHub PRs", marketplace: "awesome-copilot"),
            MarketplacePlugin(name: "azure", description: "Azure MCP", marketplace: "awesome-copilot"),
            MarketplacePlugin(name: "custom-local", description: "Installed in CLI", marketplace: "awesome-copilot"),
        ]
        let defaultList = AgentExtensions.filterAndRankPlugins(
            sampleCatalog, query: "", localInstalledIDs: ["custom-local@awesome-copilot", "azure@awesome-copilot"]
        )
        precondition(defaultList.map(\.name) == ["azure", "custom-local", "pr-review"],
                     "Default plugin list should rank local CLI + curated engineering plugins without a11ied noise: \(defaultList.map(\.name))")
        precondition(defaultList[0].installedInLocalCLI && defaultList[1].installedInLocalCLI && !defaultList[2].installedInLocalCLI)
        let searched = AgentExtensions.filterAndRankPlugins(sampleCatalog, query: "a11", localInstalledIDs: [])
        precondition(searched.map(\.name) == ["a11ied"], "Explicit search should still find a11ied")

        // Verify 80+ skills in a code directory are discovered and batch-imported with no arbitrary count cap.
        let fm = FileManager.default
        let bulkRoot = paths.baseURL.appendingPathComponent("bulk-skills-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: bulkRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bulkRoot) }
        for idx in 1...80 {
            let dir = bulkRoot.appendingPathComponent(String(format: ".github/skills/skill-%02d", idx), isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try "---\nname: \(String(format: "skill-%02d", idx))\ndescription: Skill \(idx)\n---\nBody \(idx)\n"
                .write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        let inspected = try SkillRepositoryContents.inspect(
            root: bulkRoot, repository: URL(string: "https://github.com/example/repo")!,
            commit: String(repeating: "a", count: 40)
        )
        precondition(inspected.skills.count == 80 && inspected.rejected.isEmpty,
                     "Bulk repo skill inspection capped or rejected valid skills: count=\(inspected.skills.count), rejected=\(inspected.rejected)")
        let discoveredLocal = try SkillRepositoryContents.discoverLocalSkillDirectories(under: bulkRoot)
        precondition(discoveredLocal.count == 80, "Local skill directory discovery capped below 80: \(discoveredLocal.count)")
    }

    @MainActor private static func revealInFinderResolution(_ paths: WorkspacePaths) async throws {
        let fm = FileManager.default
        let base = paths.baseURL.appendingPathComponent("reveal-finder-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? fm.removeItem(at: base) }

        let gitRoot = base.appendingPathComponent("git-ws", isDirectory: true)
        let gitRepo = gitRoot.appendingPathComponent("repo", isDirectory: true)
        let wtDir = gitRoot.appendingPathComponent("worktrees/t-101", isDirectory: true)
        let localRoot = base.appendingPathComponent("local-ws-meta", isDirectory: true)
        let localProject = base.appendingPathComponent("local-project", isDirectory: true)
        for dir in [gitRoot, gitRepo, wtDir, localRoot, localProject] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let now = Date()
        let gitWS = Workspace(
            id: "ws-git", name: "GitWS", shortName: "GW", mode: .gitWorktree,
            gitURL: "https://example.com/repo.git", defaultBranch: "main",
            rootPath: gitRoot.path, repoPath: gitRepo.path,
            status: "ready", error: nil, createdAt: now, updatedAt: now
        )
        let localWS = Workspace(
            id: "ws-local", name: "LocalWS", shortName: "LW", mode: .localFolder,
            gitURL: "", defaultBranch: "",
            rootPath: localRoot.path, repoPath: localProject.path,
            status: "ready", error: nil, createdAt: now, updatedAt: now
        )

        // 1. Workspace path resolution priority & fallback
        precondition(AppStore.workspaceRevealPath(for: gitWS) == gitRepo.path,
                     "gitWorktree should prefer workingDirectoryPath (repo/)")
        precondition(AppStore.workspaceRevealPath(for: localWS) == localProject.path,
                     "localFolder should prefer workingDirectoryPath")

        var gitMissingRepo = gitWS
        gitMissingRepo.repoPath = base.appendingPathComponent("missing-repo").path
        precondition(AppStore.workspaceRevealPath(for: gitMissingRepo) == gitRoot.path,
                     "Missing workingDirectoryPath should fall back to existing rootPath")

        var localEmptyDir = localWS
        localEmptyDir.repoPath = nil
        precondition(AppStore.workspaceRevealPath(for: localEmptyDir) == localRoot.path,
                     "Empty workingDirectoryPath should fall back to rootPath")

        // 2. Thread reveal resolution: gitWorktree with existing worktree, without worktree, with missing worktree, and localFolder
        let store = AppStore(paths: paths)
        var revealedURLs: [URL] = []
        let capture: ([URL]) -> Void = { revealedURLs = $0 }

        let wtReady = ThreadWorktree(
            threadID: 101, workspaceID: gitWS.id, channelID: "ch-1",
            branch: "feat/t-101", baseBranch: "main", worktreePath: wtDir.path,
            status: "ready", error: nil, prNumber: nil, prURL: nil, prState: nil, updatedAt: now
        )
        let rootWithWT = ChatMessage(
            id: 101, channelID: "ch-1", threadID: nil, replyToID: nil, authorID: "u-1",
            body: "Thread with worktree", mentions: [], attachments: [], createdAt: now,
            clientID: "c-1", replyCount: 0, threadPreview: nil, worktree: wtReady
        )
        store.statusBanner = nil
        revealedURLs = []
        let ok1 = store.revealThreadInFinder(rootWithWT, in: gitWS, activate: capture)
        precondition(ok1 && revealedURLs.map(\.path) == [wtDir.path] && store.statusBanner == nil,
                     "gitWorktree thread with existing worktree should reveal worktreePath without banner")

        var rootNoWT = rootWithWT
        rootNoWT.worktree = nil
        store.statusBanner = nil
        revealedURLs = []
        let ok2 = store.revealThreadInFinder(rootNoWT, in: gitWS, activate: capture)
        precondition(ok2 && revealedURLs.map(\.path) == [gitRepo.path] && store.statusBanner != nil,
                     "gitWorktree thread without worktree should fall back to workspace folder with statusBanner")

        var missingWT = wtReady
        missingWT.worktreePath = base.appendingPathComponent("worktrees/deleted-wt").path
        var rootMissingWT = rootWithWT
        rootMissingWT.worktree = missingWT
        store.statusBanner = nil
        revealedURLs = []
        let ok3 = store.revealThreadInFinder(rootMissingWT, in: gitWS, activate: capture)
        precondition(ok3 && revealedURLs.map(\.path) == [gitRepo.path] && store.statusBanner != nil,
                     "gitWorktree thread with missing worktree directory should fall back to workspace folder with statusBanner")

        store.statusBanner = nil
        revealedURLs = []
        let ok4 = store.revealThreadInFinder(rootNoWT, in: localWS, activate: capture)
        precondition(ok4 && revealedURLs.map(\.path) == [localProject.path] && store.statusBanner == nil,
                     "localFolder thread should reveal workingDirectoryPath without fallback notice")

        // 3. Missing path on disk must not invoke Finder and must surface error via statusBanner
        let missingPath = base.appendingPathComponent("does-not-exist").path
        var brokenWS = localWS
        brokenWS.repoPath = missingPath
        brokenWS.rootPath = base.appendingPathComponent("missing-root").path
        store.statusBanner = nil
        revealedURLs = []
        let okMissing = store.revealWorkspaceInFinder(brokenWS, activate: capture)
        precondition(!okMissing && revealedURLs.isEmpty && (store.statusBanner?.contains(missingPath) == true),
                     "Missing directory should not activate Finder and should report error in statusBanner: \(store.statusBanner ?? "<nil>")")

        store.statusBanner = nil
        revealedURLs = []
        let okEmpty = store.revealInFinder("   ", activate: capture)
        precondition(!okEmpty && revealedURLs.isEmpty && store.statusBanner != nil,
                     "Empty path should not activate Finder and should report error in statusBanner")
    }
}

private actor RawReplyFixtureAdapter: AgentRuntimeAdapter {
    let provider: CLIProviderKind = .copilot
    let reply: String
    private var done = false

    init(reply: String) { self.reply = reply }

    func runTurn(
        _ request: AgentTurnRequest,
        onActivity: @escaping @Sendable (String) -> Void,
        onLog: @escaping @Sendable (AgentLogRecord) async throws -> Void
    ) async throws -> AgentTurnResult {
        done = true
        return AgentTurnResult(replyText: reply, sessionID: "raw-gate-session", repliedThreadIDs: [], usages: [])
    }

    func cancel(agentID: String) async {}

    func waitUntilDone() async throws {
        for _ in 0..<200 {
            if done { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Timed out waiting for RawReplyFixtureAdapter")
    }
}
