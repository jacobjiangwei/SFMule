import AppKit
import SwiftUI
@testable import SFMule

enum MessageInteractionRegression {
    @MainActor static func run(_ paths: WorkspacePaths) async throws {
        mentions()
        await rowClicks()
        markedText()
        try await mentionReadState(paths)
        let store = AppStore(paths: paths)
        let db = store.db
        let workspaceID = "link-fixture"
        let workspace = try await db.createWorkspaceRecord(id: workspaceID, name: "Link", shortName: "L", gitURL: "",
            defaultBranch: "main", rootPath: paths.workspaceRoot(workspaceID).path, repoPath: nil)
        let channel = try await db.listChannels(workspaceID: workspaceID)[0]
        let (agent, _) = try await db.createAgent(workspaceID: workspaceID, presetID: "qa", username: "qa",
            displayName: "QA", provider: .copilot, model: "fixture", instruction: "")
        let a = MessageAttachment(id: "a", name: "a.png", mimeType: "image/png", size: 1, localPath: "/tmp/a.png")
        let b = MessageAttachment(id: "b", name: "b.png", mimeType: "image/png", size: 1, localPath: "/tmp/b.png")
        let file = MessageAttachment(id: "doc", name: "doc.txt", mimeType: "text/plain", size: 1, localPath: "/tmp/doc.txt")
        let root = try await db.postMessage(channelID: channel.id, authorID: agent.id, body: "root", attachments: [a, file])
        let reply = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: agent.id,
                                             body: "old target", attachments: [b, a])
        for i in 0..<51 {
            _ = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: agent.id, body: "reply \(i)")
        }
        let link = ChatMessageLink(workspaceID: workspaceID, message: reply)
        guard let url = link.url else { preconditionFailure("Missing URL") }
        precondition(ChatMessageLink(url: url) == link)
        precondition(ChatMessageLink(workspaceID: workspaceID, message: root).threadID == root.id)
        precondition(ChatMessageLink(url: URL(string: "\(url.absoluteString)&thread=999")!) == nil)
        precondition(TimelineView.imageURLs(messages: [root, reply]) ==
                     [URL(fileURLWithPath: a.localPath), URL(fileURLWithPath: b.localPath)])
        store.workspaces = [workspace]
        store.activeWorkspaceID = workspaceID
        store.channels = [channel]
        store.selectedChannelID = channel.id
        store.hasBootstrapped = true
        await store.openDeepLink(url)
        precondition(store.openThreadRoot?.id == root.id && store.highlightedMessageID == reply.id)
        precondition(store.threadReplies.contains { $0.id == reply.id }, "Old message was not loaded")

        let appLog = AppLogStore(paths: paths)
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        let bridge = MCPBridgeHandler(db: db, git: git, paths: paths)
        func call(_ value: String) async throws -> [String: Any] {
            let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "chat_resolve_message_link", "arguments": ["url": value]]]
            let result = await bridge.handleRequest(body: try JSONSerialization.data(withJSONObject: request),
                query: ["agentId": agent.id, "workspaceId": workspaceID], headers: [:])
            let response = try JSONSerialization.jsonObject(with: result.data) as! [String: Any]
            let payload = response["result"] as! [String: Any]
            let text = (payload["content"] as! [[String: Any]])[0]["text"] as! String
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        }
        let resolved = try await call(url.absoluteString)
        precondition(resolved["ok"] as? Bool == true && resolved["threadId"] as? Int64 == root.id)
        precondition((resolved["message"] as? [String: Any])?["body"] as? String == "old target")
        precondition(resolved["hasMore"] as? Bool == true)
        let crossWorkspace = url.absoluteString.replacingOccurrences(of: workspaceID, with: "other")
        let rejected = try await call(crossWorkspace)
        precondition(rejected["ok"] as? Bool == false)
        let otherRoot = try await db.postMessage(channelID: channel.id, authorID: agent.id, body: "different thread")
        let mismatched = url.absoluteString.replacingOccurrences(of: "thread=\(root.id)", with: "thread=\(otherRoot.id)")
        let wrongThread = try await call(mismatched)
        precondition(wrongThread["ok"] as? Bool == false)
    }

    @MainActor private static func mentionReadState(_ paths: WorkspacePaths) async throws {
        let store = AppStore(paths: paths)
        let db = store.db
        let workspaceID = "mention-fixture"
        let workspace = try await db.createWorkspaceRecord(id: workspaceID, name: "Mentions", shortName: "M",
            gitURL: "", defaultBranch: "main", rootPath: paths.workspaceRoot(workspaceID).path, repoPath: nil)
        let channel = try await db.listChannels(workspaceID: workspaceID)[0]
        let (agent, _) = try await db.createAgent(workspaceID: workspaceID, presetID: "qa", username: "qa",
            displayName: "QA", provider: .copilot, model: "fixture", instruction: "")
        let root = try await db.postMessage(channelID: channel.id, authorID: agent.id, body: "root")
        for index in 0..<105 {
            _ = try await db.postMessage(channelID: channel.id, threadID: root.id, authorID: agent.id,
                                         body: "@you reminder \(index)")
        }
        let initial = try await db.listMentions(memberID: ChatDatabase.localHumanID, workspaceID: workspaceID)
        precondition(initial.count == 105 && initial.allSatisfy(\.unread), "Mention history was truncated")
        store.workspaces = [workspace]
        store.activeWorkspaceID = workspaceID
        store.mentions = initial
        await store.setMentionRead(initial[0], read: true)
        precondition(store.mentions.count == 105 && !store.mentions[0].unread && store.unreadMentionCount == 104)
        await store.setMentionRead(store.mentions[0], read: false)
        precondition(store.mentions[0].unread && store.unreadMentionCount == 105, "Mark unread did not restore the reminder")
        let reopened = try ChatDatabase(paths: paths)
        let persisted = try await reopened.listMentions(memberID: ChatDatabase.localHumanID, workspaceID: workspaceID)
        precondition(persisted[0].unread, "Mark unread did not persist")
        do {
            try await db.setMentionRead(memberID: ChatDatabase.localHumanID, workspaceID: "other",
                                        messageID: initial[0].message.id, read: true)
            preconditionFailure("Cross-workspace mention mutation was allowed")
        } catch {}
        await store.markAllMentionsRead()
        precondition(store.mentions.count == 105 && store.unreadMentionCount == 0, "Mark all hid or missed mentions")
        await store.openThread(root)
        let oldest = initial.last!
        await store.setMentionRead(oldest, read: false)
        let restored = try await reopened.listMentions(memberID: ChatDatabase.localHumanID, workspaceID: workspaceID)
        precondition(restored.last?.unread == true && restored.dropLast().allSatisfy { !$0.unread },
                     "Mark unread did not persist while its thread was open")
        await store.openMentionThread(root)
        precondition(store.highlightedMessageID == oldest.message.id, "The @me filter should open the unread mention even on an earlier page")
        try await Task.sleep(for: .seconds(2))
        precondition(store.highlightedMessageID == oldest.message.id, "The highlight disappeared before the reading window")
        await store.openMentionThread(root)
        precondition(store.highlightedMessageID == initial[0].message.id, "The newest mention should be selected when all are read")
        try await Task.sleep(for: .milliseconds(2300))
        precondition(store.highlightedMessageID == initial[0].message.id, "The first jump's timer cleared the second highlight")
        try await Task.sleep(for: .seconds(2))
        precondition(store.highlightedMessageID == nil, "The message highlight did not expire")
    }

    private static func mentions() {
        let members = [
            Member(id: "qa", workspaceID: nil, username: "qa", displayName: "Research QA", kind: .agent, role: "", bio: ""),
            Member(id: "researcher", workspaceID: nil, username: "researcher", displayName: "调研顾问", kind: .agent, role: "", bio: ""),
            Member(id: "other", workspaceID: nil, username: "other", displayName: "André", kind: .human, role: "", bio: "")
        ]
        func query(_ text: String, caret: Int? = nil, length: Int = 0) -> MentionQuery? {
            MentionQuery.atCaret(in: text, selection: NSRange(location: caret ?? text.utf16.count, length: length))
        }
        precondition(query("@res")?.candidates(in: members).map(\.id) == ["researcher", "qa"])
        precondition(query("@RES")?.candidates(in: members).first?.id == "researcher")
        precondition(query("@调研")?.candidates(in: members).map(\.id) == ["researcher"])
        precondition(query("@andre")?.candidates(in: members).map(\.id) == ["other"])
        precondition(query("@")?.candidates(in: members).count == 3)
        precondition(query("@missing")?.candidates(in: members).isEmpty == true)
        precondition(query("mail@res") == nil && query("https://example.com/@res") == nil)
        precondition(query("@res more") == nil && query("@res", length: 1) == nil)
        precondition(query("@res", caret: 999) == nil)
        precondition(query("(@res")?.text == "res")
        precondition(query("first\n@res")?.text == "res")
        let source = "😀 ask @researcher please"
        let caret = "😀 ask @res".utf16.count
        guard let current = query(source, caret: caret) else { preconditionFailure("Missing caret query") }
        precondition(current.text == "res" && (source as NSString).substring(with: current.range) == "@researcher")
        let completion = current.completion(in: source, username: "researcher")
        let completed = (source as NSString).replacingCharacters(in: current.range, with: completion.replacement)
        precondition(completed == source, "Completion duplicated an existing suffix or space")
        precondition(completion.caret == "😀 ask @researcher ".utf16.count)
        let multiple = "@qa and @res"
        guard let last = query(multiple) else { preconditionFailure("Missing last mention") }
        let accepted = last.completion(in: multiple, username: "researcher")
        precondition((multiple as NSString).replacingCharacters(in: last.range, with: accepted.replacement) == "@qa and @researcher ")
    }

    @MainActor private static func rowClicks() async {
        let interaction = MessageRowInteraction()
        let event = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        let next = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
        var opens = 0, controls = 0
        func drain() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        interaction.openThread(event: event) { opens += 1 }
        await drain()
        precondition(opens == 1, "An ordinary row click did not open its Thread")
        interaction.handleControl(event: event) { controls += 1 }
        interaction.openThread(event: event) { opens += 1 }
        await drain()
        precondition(opens == 1 && controls == 1, "An embedded control also opened its row")
        interaction.openThread(event: next) { opens += 1 }
        interaction.handleControl(event: next) { controls += 1 }
        await drain()
        precondition(opens == 1 && controls == 2, "Gesture ordering bypassed an embedded control")
        interaction.openThread(event: event) { opens += 1 }
        await drain()
        precondition(opens == 2, "A later row click was incorrectly suppressed")
    }

    @MainActor private static func markedText() {
        var draft = "@res"
        var sends = 0
        let editor = IMEAwareComposerTextView(text: Binding(get: { draft }, set: { draft = $0 }),
            placeholder: "", members: [], onSubmit: { sends += 1 }, onPasteAttachment: { _ in })
        let coordinator = editor.makeCoordinator()
        let textView = NSTextView()
        textView.string = draft
        textView.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: 4, length: 0))
        precondition(textView.hasMarkedText())
        precondition(!coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        precondition(!coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        precondition(sends == 0 && draft == "@res", "IME confirmation sent or replaced unfinished text")
        textView.unmarkText()
    }
}
