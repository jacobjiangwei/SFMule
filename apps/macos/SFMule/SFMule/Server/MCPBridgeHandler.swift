import Foundation

actor MCPBridgeHandler {
    private let db: ChatDatabase
    private let git: GitWorktreeManager
    private let paths: WorkspacePaths
    private var permissionMode: PermissionMode = .defaultMode
    var onMessagePosted: (@Sendable (ChatMessage) -> Void)?
    var onWorktreeMilestone: (@Sendable (Int64) -> Void)?

    init(db: ChatDatabase, git: GitWorktreeManager, paths: WorkspacePaths) {
        self.db = db
        self.git = git
        self.paths = paths
    }

    func setOnMessagePosted(_ cb: @escaping @Sendable (ChatMessage) -> Void) { onMessagePosted = cb }
    func setOnWorktreeMilestone(_ cb: @escaping @Sendable (Int64) -> Void) { onWorktreeMilestone = cb }
    func setPermissionMode(_ mode: PermissionMode) { permissionMode = mode }

    func handleRequest(body: Data, query: [String: String], headers: [String: String]) async -> (status: Int, data: Data) {
        guard let req = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = req["method"] as? String else {
            return (400, jsonData(["jsonrpc": "2.0", "error": ["code": -32700, "message": "Invalid JSON-RPC"]]))
        }
        let id = req["id"]
        if method == "notifications/initialized" || id == nil {
            return (202, Data())
        }
        let params = req["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let proto = (params["protocolVersion"] as? String) ?? "2025-03-26"
            let skipInstructions = headers["x-sfmule-skip-instructions"] == "1" || query["skipInstructions"] == "1"
            var result: [String: Any] = [
                "protocolVersion": proto,
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "sfmule-local", "version": "0.1.0"],
            ]
            if !skipInstructions {
                let agentID = headers["x-sfmule-agent-id"] ?? query["agentId"] ?? ""
                let wsID = headers["x-sfmule-workspace-id"] ?? query["workspaceId"] ?? ""
                let threadID = Int64(query["threadId"] ?? "") ?? 0
                if let instructions = await AgentSystemPromptBuilder.build(
                    db: db, paths: paths, workspaceID: wsID, agentID: agentID, threadID: threadID
                ) {
                    result["instructions"] = instructions
                }
            }
            return (200, rpcResult(id: id!, result: result))
        case "tools/list":
            let wsID = headers["x-sfmule-workspace-id"] ?? query["workspaceId"] ?? ""
            let ws = wsID.isEmpty ? nil : (try? await db.listWorkspaces().first(where: { $0.id == wsID }))
            let includePRTools = ws?.usesWorktrees ?? true
            return (200, rpcResult(id: id!, result: ["tools": Self.toolDefinitions(includePRTools: includePRTools)]))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let agentID = headers["x-sfmule-agent-id"] ?? query["agentId"] ?? ""
            let wsID = headers["x-sfmule-workspace-id"] ?? query["workspaceId"] ?? ""
            let currentThreadID = Int64(query["threadId"] ?? "") ?? 0
            let output = await executeTool(name: name, args: args, agentID: agentID, workspaceID: wsID, currentThreadID: currentThreadID)
            let text = String(data: jsonData(output), encoding: .utf8) ?? "{}"
            return (200, rpcResult(id: id!, result: ["content": [["type": "text", "text": text]]]))
        default:
            return (200, jsonData(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Unknown method: \(method)"]]))
        }
    }

    private func executeTool(name: String, args: [String: Any], agentID: String, workspaceID: String, currentThreadID: Int64) async -> [String: Any] {
        do {
            let channels = try await db.listChannels(workspaceID: workspaceID)
            let members = try await db.listMembers(workspaceID: workspaceID)
            guard members.contains(where: { $0.id == agentID && $0.kind == .agent }) else {
                throw StoreError.invalid("当前 Agent 不属于该工作区")
            }
            func resolveChannel(_ raw: String?) -> String {
                let cleaned = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^#", with: "", options: .regularExpression)
                if cleaned.isEmpty { return channels.first(where: { $0.name == "general" })?.id ?? channels.first?.id ?? "" }
                return channels.first(where: { $0.id == cleaned || $0.name.lowercased() == cleaned.lowercased() })?.id ?? cleaned
            }
            switch name {
            case "chat_get_team_setup":
                return ["ok": true, "channels": channels.map { ["id": $0.id, "name": $0.name] },
                        "members": members.map { ["id": $0.id, "username": $0.username, "displayName": $0.displayName, "role": $0.role, "kind": $0.kind.rawValue] }]
            case "chat_pull_channel_messages":
                let ch = resolveChannel(args["channelId"] as? String)
                guard channels.contains(where: { $0.id == ch }) else { throw StoreError.invalid("频道不属于当前工作区") }
                let page = try await db.listMessages(channelID: ch, threadID: nil, limit: 30)
                return ["ok": true, "channelId": ch, "messages": page.messages.map { ["id": $0.id, "authorId": $0.authorID, "body": $0.body, "replyCount": $0.replyCount] }]
            case "chat_pull_thread_messages":
                let ch = resolveChannel(args["channelId"] as? String)
                let tid = Int64((args["threadId"] as? NSNumber)?.int64Value ?? 0)
                let root = try await db.getMessage(id: tid)
                guard root.channelID == ch, root.threadID == nil, channels.contains(where: { $0.id == ch }) else {
                    throw StoreError.invalid("Thread 不属于当前工作区频道")
                }
                let page = try await db.listMessages(channelID: ch, threadID: tid, limit: 50)
                return ["ok": true, "root": ["id": root.id, "authorId": root.authorID, "body": root.body],
                        "replies": page.messages.map { ["id": $0.id, "authorId": $0.authorID, "body": $0.body] }]
            case "chat_resolve_message_link":
                guard let raw = args["url"] as? String, let url = URL(string: raw),
                      let link = ChatMessageLink(url: url), link.workspaceID == workspaceID,
                      channels.contains(where: { $0.id == link.channelID }) else {
                    throw StoreError.invalid("消息链接无效或不属于当前工作区")
                }
                let root = try await db.getMessage(id: link.threadID)
                let target = try await db.getMessage(id: link.messageID)
                guard root.channelID == link.channelID, root.threadID == nil,
                      target.channelID == link.channelID,
                      target.id == root.id || target.threadID == root.id else {
                    throw StoreError.invalid("消息不属于链接指定的话题")
                }
                let page = try await db.listMessages(channelID: link.channelID, threadID: root.id, limit: 50)
                func describe(_ message: ChatMessage) -> [String: Any] {
                    ["id": message.id, "authorId": message.authorID, "body": message.body,
                     "attachments": message.attachments.map { ["name": $0.name, "path": $0.localPath, "mimeType": $0.mimeType] }]
                }
                return ["ok": true, "channelId": link.channelID, "threadId": root.id,
                        "root": describe(root), "message": describe(target),
                        "replies": page.messages.map(describe), "hasMore": page.hasMore]
            case "chat_create_thread":
                let ch = resolveChannel(args["channelId"] as? String)
                guard channels.contains(where: { $0.id == ch }) else { throw StoreError.invalid("频道不属于当前工作区") }
                let body = (args["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = (args["detail"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { throw StoreError.invalid("话题标题不能为空") }
                let standalone = (args["standalone"] as? Bool) ?? false
                let explicitParent = (args["parentThreadId"] as? NSNumber)?.int64Value ?? 0
                let effectiveParent: Int64? = standalone ? nil : (explicitParent > 0 ? explicitParent : (currentThreadID > 0 ? currentThreadID : nil))
                let root = try await db.postMessage(channelID: ch, threadID: nil, authorID: agentID, body: body)
                var linkedParentID: Int64? = nil
                if let parentID = effectiveParent {
                    let meta = try await db.setThreadParent(threadID: root.id, workspaceID: workspaceID, parentThreadID: parentID)
                    linkedParentID = meta.parentThreadID
                }
                onMessagePosted?(root)
                if let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }) {
                    if let wt = try await git.ensureThreadWorktree(workspace: ws, channelID: ch, threadID: root.id, title: body),
                       wt.status != "ready" {
                        return ["ok": false, "threadId": root.id, "error": wt.error ?? "Worktree 创建失败"]
                    }
                }
                if !detail.isEmpty {
                    let reply = try await db.postMessage(channelID: ch, threadID: root.id, replyToID: root.id, authorID: agentID, body: detail)
                    onMessagePosted?(reply)
                }
                var out: [String: Any] = ["ok": true, "threadId": root.id, "channelId": ch]
                if let linkedParentID { out["parentThreadId"] = linkedParentID }
                return out
            case "thread_save_plan":
                let targetTid = (args["threadId"] as? NSNumber)?.int64Value ?? currentThreadID
                guard targetTid > 0 else { throw StoreError.invalid("请指定有效的 threadId") }
                let root = try await db.getMessage(id: targetTid)
                guard root.threadID == nil, try await db.channelWorkspaceID(root.channelID) == workspaceID else {
                    throw StoreError.invalid("Thread 不属于当前工作区")
                }
                let markdown = (args["markdown"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !markdown.isEmpty else { throw StoreError.invalid("Plan 内容不能为空") }
                try paths.ensureWorkspaceDirs(workspaceID, includeWorktrees: false)
                let planURL = paths.threadPlanURL(workspaceID, threadID: targetTid)
                try markdown.write(to: planURL, atomically: true, encoding: .utf8)
                _ = try await db.setThreadPlanPath(threadID: targetTid, workspaceID: workspaceID, planFilePath: planURL.path)
                var createdSubThreadIDs: [Int64] = []
                if let subSpecs = args["subThreads"] as? [[String: Any]], !subSpecs.isEmpty {
                    let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID })
                    for spec in subSpecs.prefix(12) {
                        let title = ((spec["title"] as? String) ?? (spec["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty else { continue }
                        let subDetail = (spec["detail"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let subRoot = try await db.postMessage(channelID: root.channelID, threadID: nil, authorID: agentID, body: title)
                        _ = try await db.setThreadParent(threadID: subRoot.id, workspaceID: workspaceID, parentThreadID: targetTid)
                        onMessagePosted?(subRoot)
                        if let ws {
                            _ = try? await git.ensureThreadWorktree(workspace: ws, channelID: root.channelID, threadID: subRoot.id, title: title)
                        }
                        if !subDetail.isEmpty {
                            let reply = try await db.postMessage(channelID: root.channelID, threadID: subRoot.id, replyToID: subRoot.id, authorID: agentID, body: subDetail)
                            onMessagePosted?(reply)
                        }
                        createdSubThreadIDs.append(subRoot.id)
                    }
                }
                return ["ok": true, "threadId": targetTid, "planFilePath": planURL.path, "subThreadIds": createdSubThreadIDs]
            case "thread_mark_complete":
                let targetTid = (args["threadId"] as? NSNumber)?.int64Value ?? currentThreadID
                guard targetTid > 0 else { throw StoreError.invalid("请指定有效的 threadId") }
                let completed = (args["completed"] as? Bool) ?? true
                let meta = try await db.setThreadCompleted(threadID: targetTid, workspaceID: workspaceID, completed: completed)
                return ["ok": true, "threadId": meta.threadID, "completed": meta.isCompleted, "status": meta.status]
            case "chat_reply_thread":
                let ch = resolveChannel(args["channelId"] as? String)
                let tid = Int64((args["threadId"] as? NSNumber)?.int64Value ?? 0)
                let root = try await db.getMessage(id: tid)
                guard root.channelID == ch, root.threadID == nil, channels.contains(where: { $0.id == ch }) else {
                    throw StoreError.invalid("Thread 不属于当前工作区频道")
                }
                let body = (args["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let images = try await imageAttachments(args["imagePaths"] as? [String] ?? [], workspaceID: workspaceID, agentID: agentID, threadID: tid)
                guard !body.isEmpty || !images.isEmpty else { throw StoreError.invalid("回复内容或图片不能为空") }
                if members.contains(where: { $0.id == agentID && DeliveryGateEngine.isQARole($0.role) }),
                   DeliveryGateEngine.isSignOffText(body),
                   images.isEmpty,
                   let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }),
                   let scope = await resolveWorkingDirectory(workspace: ws, threadID: tid) {
                    let diff = await WorkspaceDiffEngine.inspect(directory: scope.dir, baseBranch: scope.baseBranch)
                    let history = try await db.listMessages(channelID: ch, threadID: tid, limit: 80).messages
                    let implementerIDs = DeliveryGateEngine.implementerIDs(in: members)
                    let gate = DeliveryGateEngine.evaluateQASignOff(diff: diff, messages: history, qaAgentID: agentID, implementerIDs: implementerIDs)
                    if !gate.passed { throw StoreError.invalid(gate.reason) }
                }
                let msg = try await db.postMessage(channelID: ch, threadID: tid, replyToID: tid, authorID: agentID, body: body, attachments: images)
                onMessagePosted?(msg)
                return ["ok": true, "messageId": msg.id, "threadId": tid]
            case "workspace_get_context":
                let workspaces = try await db.listWorkspaces()
                guard let ws = workspaces.first(where: { $0.id == workspaceID }) else {
                    throw StoreError.invalid("工作区不存在")
                }
                let scope = await resolveWorkingDirectory(workspace: ws, threadID: currentThreadID)
                let stack = scope.map { WorkspaceStackDetector.detect(at: $0.dir) }
                let diff = if let scope { await WorkspaceDiffEngine.inspect(directory: scope.dir, baseBranch: scope.baseBranch) } else { nil as WorkspaceDiffSnapshot? }
                if ws.isLocalFolder {
                    return [
                        "ok": true, "workspaceId": workspaceID, "name": ws.name,
                        "mode": ws.mode.rawValue, "usesWorktrees": false,
                        "workingDirectory": ws.workingDirectoryPath ?? "",
                        "repoPath": ws.repoPath ?? "", "defaultBranch": "",
                        "stack": stack?.displayName ?? "",
                        "suggestedBuildCommand": stack?.suggestedBuildCommand ?? "",
                        "changedFileCount": diff?.files.count ?? 0,
                        "changedUIFiles": diff?.uiFiles.map(\.path) ?? [],
                        "activeWipCount": 0, "openPrCount": 0, "threads": [],
                        "note": "当前为本地目录模式（默认不开分支/Worktree/PR），全员直接在原目录开发并验证，改完验收通过即交付主人体验，不自动 git commit/push。",
                    ]
                }
                let board = try await db.listWorktrees(workspaceID: workspaceID)
                var threadSummaries: [[String: Any]] = []
                for item in board {
                    let title = (try? await db.getMessage(id: item.threadID).body) ?? ""
                    threadSummaries.append([
                        "threadId": item.threadID,
                        "title": String(title.prefix(100)),
                        "branch": item.branch,
                        "status": item.status,
                        "prUrl": item.prURL ?? "",
                        "prState": item.prState ?? "",
                    ])
                }
                return ["ok": true, "workspaceId": workspaceID, "name": ws.name,
                        "mode": ws.mode.rawValue, "usesWorktrees": ws.usesWorktrees,
                        "workingDirectory": scope?.dir ?? ws.workingDirectoryPath ?? "",
                        "repoPath": ws.repoPath ?? "",
                        "defaultBranch": ws.defaultBranch,
                        "stack": stack?.displayName ?? "",
                        "suggestedBuildCommand": stack?.suggestedBuildCommand ?? "",
                        "changedFileCount": diff?.files.count ?? 0,
                        "changedUIFiles": diff?.uiFiles.map(\.path) ?? [],
                        "activeWipCount": board.filter { $0.prState != "MERGED" && $0.status == "ready" }.count,
                        "openPrCount": board.filter { $0.prState == "OPEN" }.count,
                        "threads": threadSummaries]
            case "workspace_get_diff":
                guard let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }),
                      let scope = await resolveWorkingDirectory(workspace: ws, threadID: currentThreadID) else {
                    throw StoreError.invalid("当前工作区无可用目录")
                }
                let diff = await WorkspaceDiffEngine.inspect(directory: scope.dir, baseBranch: scope.baseBranch)
                if let target = (args["filePath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
                    guard let file = diff.files.first(where: { $0.path == target }) else {
                        throw StoreError.invalid("未在改动列表中找到文件：\(target)")
                    }
                    let lines = await WorkspaceDiffEngine.fileDiffLines(directory: scope.dir, file: file, baseBranch: scope.baseBranch, resolvedDiffRef: diff.resolvedDiffRef)
                    let rendered = lines.prefix(400).map { line -> String in
                        let prefix = line.kind == .added ? "+" : (line.kind == .removed ? "-" : (line.kind == .context ? " " : ""))
                        return "\(prefix)\(line.text)"
                    }.joined(separator: "\n")
                    return ["ok": true, "filePath": file.path, "status": file.status.rawValue,
                            "isUIFile": file.isUIFile, "additions": file.additions, "deletions": file.deletions,
                            "truncated": lines.count > 400, "diff": rendered]
                }
                let redFlags = await DeliveryGateEngine.scanDiffRedFlags(directory: scope.dir, files: diff.files, baseBranch: scope.baseBranch, resolvedDiffRef: diff.resolvedDiffRef)
                return [
                    "ok": true, "isGitRepository": diff.isGitRepository, "branch": diff.branch,
                    "totalAdditions": diff.totalAdditions, "totalDeletions": diff.totalDeletions,
                    "uiFileCount": diff.uiFiles.count, "redFlags": redFlags,
                    "files": diff.files.map { [
                        "path": $0.path, "status": $0.status.rawValue,
                        "additions": $0.additions, "deletions": $0.deletions, "isUIFile": $0.isUIFile,
                    ] },
                ]
            case "workspace_run_build_check":
                guard let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }),
                      let scope = await resolveWorkingDirectory(workspace: ws, threadID: currentThreadID) else {
                    throw StoreError.invalid("当前工作区无可用目录")
                }
                let res = await DeliveryGateEngine.runBuildCheck(directory: scope.dir, customCommand: args["command"] as? String)
                return ["ok": res.passed, "passed": res.passed, "command": res.command,
                        "exitCode": Int(res.exitCode), "summary": res.summary, "outputTail": res.outputTail]
            case "workspace_submit_pr":
                guard let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }),
                      ws.usesWorktrees else {
                    throw StoreError.invalid("当前工作区为本地目录模式（无 Worktree），不支持提交或合入 PR；请直接在本地目录修改并验证。")
                }
                guard permissionMode == .allowAll else {
                    throw StoreError.invalid("安全确认模式下请主人在 Thread 面板手动确认推送并创建 PR")
                }
                guard let wt = try await db.getWorktree(threadID: currentThreadID), wt.workspaceID == workspaceID,
                      wt.status == "ready" else { throw StoreError.invalid("当前 Thread 尚无就绪 Worktree") }
                let root = try await db.getMessage(id: currentThreadID)
                let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let updated = try await git.submitPR(
                    worktree: wt, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? String(root.body.prefix(100)),
                    commitMessage: args["commitMessage"] as? String
                )
                onWorktreeMilestone?(currentThreadID)
                return ["ok": true, "prNumber": updated.prNumber ?? 0, "prUrl": updated.prURL ?? ""]
            case "workspace_merge_pr":
                guard let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }),
                      ws.usesWorktrees else {
                    throw StoreError.invalid("当前工作区为本地目录模式（无 Worktree），不支持提交或合入 PR；请直接在本地目录修改并验证。")
                }
                guard (args["qaVerdict"] as? String) == "SIGN-OFF" else { throw StoreError.invalid("仅接受 QA SIGN-OFF 合入") }
                guard let wt = try await db.getWorktree(threadID: currentThreadID), wt.workspaceID == workspaceID else {
                    throw StoreError.invalid("当前 Thread 尚无关联 Worktree")
                }
                guard permissionMode == .allowAll else {
                    throw StoreError.invalid("安全确认模式下请主人在 Thread 面板手动确认合入；全放行模式允许 Engineer 在 QA SIGN-OFF 后自动合入")
                }
                guard let caller = members.first(where: { $0.id == agentID }),
                      DeliveryGateEngine.isEngineerRole(caller.role) else {
                    throw StoreError.invalid("仅 Engineer 可发起合入；QA 仅负责独立验收并发布 SIGN-OFF，绝不替开发合代码")
                }
                let diff = await WorkspaceDiffEngine.inspect(directory: wt.worktreePath, baseBranch: wt.baseBranch)
                let history = try await db.listMessages(channelID: wt.channelID, threadID: wt.threadID, limit: 80).messages
                let qaIDs = Set(members.filter { DeliveryGateEngine.isQARole($0.role) }.map(\.id))
                guard let qaVerdictMsg = history.last(where: { qaIDs.contains($0.authorID) && DeliveryGateEngine.isSignOffText($0.body) }) else {
                    throw StoreError.invalid("尚未见到 QA 在该 Thread 的有效 SIGN-OFF")
                }
                let implementerIDs = DeliveryGateEngine.implementerIDs(in: members)
                let gate = DeliveryGateEngine.evaluateQASignOff(diff: diff, messages: history, qaAgentID: qaVerdictMsg.authorID, implementerIDs: implementerIDs)
                guard gate.passed else { throw StoreError.invalid(gate.reason) }
                let (merged, warning) = try await git.mergeSignedOffPR(worktree: wt, workspace: ws)
                _ = try? await db.setThreadCompleted(threadID: currentThreadID, workspaceID: workspaceID, completed: true)
                onWorktreeMilestone?(currentThreadID)
                return ["ok": true, "prUrl": merged.prURL ?? "", "mergedBranch": merged.branch, "warning": warning ?? ""]
            default:
                return ["ok": false, "error": "Unknown tool: \(name)"]
            }
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func resolveWorkingDirectory(workspace: Workspace, threadID: Int64) async -> (dir: String, baseBranch: String)? {
        if workspace.usesWorktrees {
            if threadID > 0, let wt = try? await db.getWorktree(threadID: threadID),
               wt.workspaceID == workspace.id, wt.status == "ready" {
                return (wt.worktreePath, wt.baseBranch)
            }
            if let repo = workspace.repoPath, !repo.isEmpty { return (repo, workspace.defaultBranch) }
            return nil
        }
        if let dir = workspace.workingDirectoryPath, !dir.isEmpty { return (dir, "") }
        return nil
    }

    private func imageAttachments(_ imagePaths: [String], workspaceID: String, agentID: String, threadID: Int64) async throws -> [MessageAttachment] {
        guard !imagePaths.isEmpty else { return [] }
        guard imagePaths.count <= 6 else { throw StoreError.invalid("单条回复最多附 6 张图片") }
        let fm = FileManager.default
        let home = paths.agentHomeDir(workspaceID, agentID: agentID).resolvingSymlinksInPath()
        let worktree = try await db.getWorktree(threadID: threadID)
        let threadDir = worktree.flatMap { $0.workspaceID == workspaceID ? URL(fileURLWithPath: $0.worktreePath).resolvingSymlinksInPath() : nil }
        let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID })
        let localDir = ws.flatMap { $0.isLocalFolder ? $0.workingDirectoryPath : nil }
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
        let baseDir = threadDir ?? localDir ?? home
        let allowed = [home, threadDir, localDir].compactMap { $0 }
        let uploads = paths.uploadsDir(workspaceID)
        try fm.createDirectory(at: uploads, withIntermediateDirectories: true)
        return try imagePaths.map { raw in
            let source = (raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : baseDir.appendingPathComponent(raw)).standardizedFileURL.resolvingSymlinksInPath()
            guard allowed.contains(where: { source.path.hasPrefix($0.path + "/") }) else {
                throw StoreError.invalid("图片不在当前 Agent 或工作区目录内")
            }
            let ext = source.pathExtension.lowercased()
            guard let mime = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp"][ext],
                  let size = (try fm.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue,
                  size <= 10_000_000 else { throw StoreError.invalid("仅支持不超过 10 MB 的 PNG、JPEG 或 WebP 图片") }
            let name = "att-\(UUID().uuidString.lowercased()).\(ext)"
            let destination = uploads.appendingPathComponent(name)
            try fm.copyItem(at: source, to: destination)
            return MessageAttachment(id: name, name: source.lastPathComponent, mimeType: mime, size: size, localPath: destination.path)
        }
    }

    private func rpcResult(id: Any, result: [String: Any]) -> Data { jsonData(["jsonrpc": "2.0", "id": id, "result": result]) }
    private func jsonData(_ obj: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8) }

    static func toolDefinitions(includePRTools: Bool = true) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            ["name": "chat_get_team_setup", "description": "查询当前 SFMule 工作区的频道列表与成员/Agent 名录", "inputSchema": ["type": "object", "properties": [:]]],
            ["name": "chat_pull_channel_messages", "description": "拉取频道主时间线的话题列表", "inputSchema": ["type": "object", "properties": ["channelId": ["type": "string"]]]],
            ["name": "chat_pull_thread_messages", "description": "拉取指定 Thread 的根消息和历史回复", "inputSchema": ["type": "object", "required": ["threadId"], "properties": ["channelId": ["type": "string"], "threadId": ["type": "integer"]]]],
            ["name": "chat_resolve_message_link", "description": "解析当前工作区的 sfmule 消息链接，读取对应话题、准确消息和近期回复", "inputSchema": ["type": "object", "required": ["url"], "properties": ["url": ["type": "string"]]]],
            ["name": "chat_create_thread", "description": "开启新 Thread 或基于当前 Thread 拆出子任务 SubThread（在 Thread 内调用默认归属当前 Thread 为 SubThread，传 standalone:true 可开独立顶层话题）", "inputSchema": ["type": "object", "required": ["body"], "properties": ["channelId": ["type": "string"], "body": ["type": "string"], "detail": ["type": "string"], "parentThreadId": ["type": "integer"], "standalone": ["type": "boolean"]]]],
            ["name": "thread_save_plan", "description": "将当前 Thread 的任务方案/拆解计划保存为右侧 Plan 面板展示的 Markdown 文件，并可一次性创建对应的子任务 SubThreads", "inputSchema": ["type": "object", "required": ["markdown"], "properties": ["threadId": ["type": "integer"], "markdown": ["type": "string"], "subThreads": ["type": "array", "items": ["type": "object", "properties": ["title": ["type": "string"], "detail": ["type": "string"]]]]]]],
            ["name": "thread_mark_complete", "description": "将当前（或指定）Thread / SubThread 标记为绿色打勾完成（或取消完成），实时同步至父级 Plan 进度", "inputSchema": ["type": "object", "properties": ["threadId": ["type": "integer"], "completed": ["type": "boolean"]]]],
            ["name": "chat_reply_thread", "description": "回复指定 Thread，可附当前 Agent/工作区目录中的图片并 @队友或 @you", "inputSchema": ["type": "object", "required": ["threadId"], "properties": ["channelId": ["type": "string"], "threadId": ["type": "integer"], "body": ["type": "string"], "imagePaths": ["type": "array", "items": ["type": "string"]]]]],
            ["name": "workspace_get_context", "description": "查询当前 Workspace 模式、技术栈、工作目录、改动统计及 Thread/PR 看板", "inputSchema": ["type": "object", "properties": [:]]],
            ["name": "workspace_get_diff", "description": "获取当前工作区/Thread 的改动文件列表、UI 文件标记、自动红旗提示及单文件统一 Diff（供 QA 与 Reviewer 独立盲审）", "inputSchema": ["type": "object", "properties": ["filePath": ["type": "string", "description": "可选：指定文件路径查看逐行统一 Diff；留空则返回改动文件清单与红旗扫描结果"]]]],
            ["name": "workspace_run_build_check", "description": "在当前工作区/Thread 目录执行确定性构建检查（未传 command 时自动使用探测到的技术栈构建命令）", "inputSchema": ["type": "object", "properties": ["command": ["type": "string", "description": "可选：自定义构建或测试命令"]]]],
        ]
        if includePRTools {
            tools.append(["name": "workspace_submit_pr", "description": "全放行模式下将当前 Thread Worktree 的改动提交、推送并创建 GitHub PR；安全确认模式下请主人在 Thread 界面操作", "inputSchema": ["type": "object", "properties": ["title": ["type": "string"], "commitMessage": ["type": "string"]]]])
            tools.append(["name": "workspace_merge_pr", "description": "由 Engineer 在获得 QA SIGN-OFF 后合入当前 Thread PR（或无远程时的本地分支）；安全确认模式需主人从界面手动执行", "inputSchema": ["type": "object", "required": ["qaVerdict"], "properties": ["qaVerdict": ["type": "string"]]]])
        }
        return tools
    }
}
