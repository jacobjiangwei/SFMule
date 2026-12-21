import Foundation

actor MCPBridgeHandler {
    private let db: ChatDatabase
    private let git: GitWorktreeManager
    private let paths: WorkspacePaths
    private var permissionMode: PermissionMode = .confirm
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
            return (200, rpcResult(id: id!, result: [
                "protocolVersion": proto,
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "sfmule-local", "version": "0.1.0"],
            ]))
        case "tools/list":
            return (200, rpcResult(id: id!, result: ["tools": Self.toolDefinitions()]))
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
                let root = try await db.postMessage(channelID: ch, threadID: nil, authorID: agentID, body: body)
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
                return ["ok": true, "threadId": root.id, "channelId": ch]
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
                let msg = try await db.postMessage(channelID: ch, threadID: tid, replyToID: tid, authorID: agentID, body: body, attachments: images)
                onMessagePosted?(msg)
                return ["ok": true, "messageId": msg.id, "threadId": tid]
            case "workspace_get_context":
                let workspaces = try await db.listWorkspaces()
                guard let ws = workspaces.first(where: { $0.id == workspaceID }) else {
                    throw StoreError.invalid("工作区不存在")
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
                return ["ok": true, "workspaceId": workspaceID, "name": ws.name, "repoPath": ws.repoPath ?? "",
                        "defaultBranch": ws.defaultBranch,
                        "activeWipCount": board.filter { $0.prState != "MERGED" && $0.status == "ready" }.count,
                        "openPrCount": board.filter { $0.prState == "OPEN" }.count,
                        "threads": threadSummaries]
            case "workspace_submit_pr":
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
                guard (args["qaVerdict"] as? String) == "SIGN-OFF" else { throw StoreError.invalid("仅接受 QA SIGN-OFF 合入") }
                guard let wt = try await db.getWorktree(threadID: currentThreadID), wt.workspaceID == workspaceID,
                      let ws = try await db.listWorkspaces().first(where: { $0.id == workspaceID }) else {
                    throw StoreError.invalid("当前 Thread 尚无关联 PR")
                }
                guard permissionMode == .allowAll else {
                    throw StoreError.invalid("安全确认模式下请主人在 Thread 面板手动确认合入；全放行模式允许 QA 自动合入")
                }
                guard members.contains(where: { $0.id == agentID && $0.role.lowercased() == "qa" }) else {
                    throw StoreError.invalid("仅 QA 可发起自动合入")
                }
                let (merged, warning) = try await git.mergeSignedOffPR(worktree: wt, workspace: ws)
                onWorktreeMilestone?(currentThreadID)
                return ["ok": true, "prUrl": merged.prURL ?? "", "warning": warning ?? ""]
            default:
                return ["ok": false, "error": "Unknown tool: \(name)"]
            }
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func imageAttachments(_ imagePaths: [String], workspaceID: String, agentID: String, threadID: Int64) async throws -> [MessageAttachment] {
        guard !imagePaths.isEmpty else { return [] }
        guard imagePaths.count <= 6 else { throw StoreError.invalid("单条回复最多附 6 张图片") }
        let fm = FileManager.default
        let home = paths.agentHomeDir(workspaceID, agentID: agentID).resolvingSymlinksInPath()
        let worktree = try await db.getWorktree(threadID: threadID)
        let threadDir = worktree.flatMap { $0.workspaceID == workspaceID ? URL(fileURLWithPath: $0.worktreePath).resolvingSymlinksInPath() : nil }
        let allowed = [home, threadDir].compactMap { $0 }
        let uploads = paths.uploadsDir(workspaceID)
        return try imagePaths.map { raw in
            let source = (raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : (threadDir ?? home).appendingPathComponent(raw)).standardizedFileURL.resolvingSymlinksInPath()
            guard allowed.contains(where: { source.path.hasPrefix($0.path + "/") }) else {
                throw StoreError.invalid("图片不在当前 Agent 或 Thread 工作目录内")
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

    static func toolDefinitions() -> [[String: Any]] {
        [
            ["name": "chat_get_team_setup", "description": "查询当前 SFMule 工作区的频道列表与成员/Agent 名录", "inputSchema": ["type": "object", "properties": [:]]],
            ["name": "chat_pull_channel_messages", "description": "拉取频道主时间线的话题列表", "inputSchema": ["type": "object", "properties": ["channelId": ["type": "string"]]]],
            ["name": "chat_pull_thread_messages", "description": "拉取指定 Thread 的根消息和历史回复", "inputSchema": ["type": "object", "required": ["threadId"], "properties": ["channelId": ["type": "string"], "threadId": ["type": "integer"]]]],
            ["name": "chat_resolve_message_link", "description": "解析当前工作区的 sfmule 消息链接，读取对应话题、准确消息和近期回复", "inputSchema": ["type": "object", "required": ["url"], "properties": ["url": ["type": "string"]]]],
            ["name": "chat_create_thread", "description": "在频道开启新话题：body 为 1 行精简标题，detail 为首条详细回复与 @mention", "inputSchema": ["type": "object", "required": ["body"], "properties": ["channelId": ["type": "string"], "body": ["type": "string"], "detail": ["type": "string"]]]],
            ["name": "chat_reply_thread", "description": "回复指定 Thread，可附当前 Agent/Thread 目录中的图片并 @队友或 @you", "inputSchema": ["type": "object", "required": ["threadId"], "properties": ["channelId": ["type": "string"], "threadId": ["type": "integer"], "body": ["type": "string"], "imagePaths": ["type": "array", "items": ["type": "string"]]]]],
            ["name": "workspace_get_context", "description": "查询当前 Workspace 仓库、Thread/PR 看板与在途工作数", "inputSchema": ["type": "object", "properties": [:]]],
            ["name": "workspace_submit_pr", "description": "全放行模式下将当前 Thread Worktree 的改动提交、推送并创建 GitHub PR；安全确认模式下请主人在 Thread 界面操作", "inputSchema": ["type": "object", "properties": ["title": ["type": "string"], "commitMessage": ["type": "string"]]]],
            ["name": "workspace_merge_pr", "description": "QA SIGN-OFF 后 Squash 合入当前 Thread PR；安全确认模式需主人从界面手动执行", "inputSchema": ["type": "object", "required": ["qaVerdict"], "properties": ["qaVerdict": ["type": "string"]]]],
        ]
    }
}
