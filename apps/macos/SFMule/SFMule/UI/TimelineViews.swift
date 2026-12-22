import AppKit
import ImageIO
import QuickLook
import SwiftUI

struct TimelineView: View {
    var rootMessage: ChatMessage? = nil
    let messages: [ChatMessage]
    let members: [Member]
    let hasMore: Bool
    let inThread: Bool
    let activeThreadID: Int64?
    let highlightMessageID: Int64?
    let onLoadOlder: () async -> Void
    let onReply: (ChatMessage) -> Void
    let onCopyLink: (ChatMessage) -> Void

    private var threadImageURLs: [URL] {
        Self.imageURLs(messages: (rootMessage.map { [$0] } ?? []) + messages)
    }

    static func imageURLs(messages: [ChatMessage]) -> [URL] {
        var seen = Set<URL>()
        return messages.flatMap(\.attachments).filter { $0.mimeType.hasPrefix("image/") }
            .map { URL(fileURLWithPath: $0.localPath) }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        let images = inThread ? threadImageURLs : []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let root = rootMessage {
                        MessageRowView(
                            message: root, members: members, inThread: true,
                            isActive: false, isHighlighted: highlightMessageID == root.id,
                            imageURLs: images, onReply: onReply, onCopyLink: onCopyLink
                        )
                        .id(root.id)
                        HStack {
                            Text("Replies: \(root.replyCount)").font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                            VStack { Divider().overlay(Color.white.opacity(0.1)) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 6)
                    }
                    if hasMore {
                        HStack {
                            Spacer()
                            Button(inThread ? "Load earlier replies" : "Load earlier messages") {
                                Task { await onLoadOlder() }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                    if rootMessage == nil && messages.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 32)).foregroundStyle(.secondary)
                            Text("Start a thread and mention an agent such as @pm, @architect, or @engineer.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 80)
                    }
                    ForEach(messages) { msg in
                        MessageRowView(
                            message: msg, members: members, inThread: inThread,
                            isActive: !inThread && activeThreadID == msg.id,
                            isHighlighted: highlightMessageID == msg.id,
                            imageURLs: inThread ? images : Self.imageURLs(messages: [msg]),
                            onReply: onReply, onCopyLink: onCopyLink
                        )
                        .id(msg.id)
                    }
                }
                .padding(.vertical, 10)
            }
            .onChange(of: messages.last?.id) { _, lastID in
                if let lastID, highlightMessageID == nil {
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
            .onChange(of: highlightMessageID, initial: true) { _, target in
                if let target { proxy.scrollTo(target, anchor: .center) }
            }
        }
    }
}

struct MessageRowView: View {
    let message: ChatMessage
    let members: [Member]
    let inThread: Bool
    let isActive: Bool
    let isHighlighted: Bool
    let imageURLs: [URL]
    let onReply: (ChatMessage) -> Void
    let onCopyLink: (ChatMessage) -> Void
    @State private var hovered = false
    @State private var previewURL: URL?
    @State private var interaction = MessageRowInteraction()
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var author: Member? { members.first(where: { $0.id == message.authorID }) }
    private var selfMention: String? {
        guard message.mentions.contains(ChatDatabase.localHumanID) else { return nil }
        return members.first(where: { $0.id == ChatDatabase.localHumanID })?.username
    }

    private var otherMentions: Set<String> {
        guard !message.mentions.isEmpty else { return [] }
        let ids = Set(message.mentions)
        return Set(members.lazy.filter { $0.id != ChatDatabase.localHumanID && ids.contains($0.id) }
            .map { $0.username.lowercased() })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(author?.kind == .human ? Color.blue.opacity(0.65) : Color.purple.opacity(0.65))
                    .frame(width: 34, height: 34)
                Text(String((author?.displayName ?? "?").prefix(1)).uppercased())
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(author?.displayName ?? String(localized: "Unknown member")).font(InterfaceTypography.primary.weight(.semibold))
                    if let author, author.kind == .agent {
                        Text(author.role.isEmpty ? "APP" : "APP · \(author.role)")
                            .font(InterfaceTypography.metadata.weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Text(message.createdAt, format: .dateTime.hour().minute())
                        .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                    Spacer()
                }

                MarkdownBodyView(text: message.body, selfMention: selfMention, otherMentions: otherMentions,
                                 onCopyLink: { interaction.handleControl { onCopyLink(message) } },
                                 onControlInteraction: { interaction.handleControl() })

                if !message.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(message.attachments) { att in
                                Button {
                                    interaction.handleControl {
                                        let url = URL(fileURLWithPath: att.localPath)
                                        if att.mimeType.hasPrefix("image/") { previewURL = url }
                                        else { NSWorkspace.shared.open(url) }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        if att.mimeType.hasPrefix("image/") {
                                            AttachmentThumbnailView(path: att.localPath)
                                        } else {
                                            Image(systemName: "doc.fill")
                                        }
                                        Text(att.name).font(InterfaceTypography.secondary).lineLimit(1)
                                    }
                                    .padding(6)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Copy message link") { onCopyLink(message) }
                                    Button("Show in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: att.localPath)])
                                    }
                                    Button("Copy file path") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(att.localPath, forType: .string)
                                    }
                                }
                            }
                        }
                    }
                }

                if !inThread, let wt = message.worktree {
                    HStack(spacing: 6) {
                        Label(wt.branch, systemImage: "arrow.triangle.branch")
                            .font(InterfaceTypography.metadata).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.mint.opacity(0.16), in: Capsule())
                            .foregroundStyle(.mint)
                        if let pr = wt.prNumber {
                            Text("PR #\(pr) · \(wt.prState ?? "OPEN")")
                                .font(InterfaceTypography.metadata).foregroundStyle(.cyan)
                        }
                    }
                }

                if !inThread && message.replyCount > 0 {
                    Button { interaction.handleControl { onReply(message) } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "text.bubble.fill").font(.caption)
                            Text("Replies: \(message.replyCount)").font(InterfaceTypography.secondary.weight(.semibold))
                            if let preview = message.threadPreview {
                                Text("Last reply: \(preview.lastReplyAt.formatted(date: .omitted, time: .shortened))")
                                    .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(Color(red: 0.48, green: 0.76, blue: 0.99))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            interaction.openThread { onReply(message) }
        },
                 including: inThread || isActive ? .subviews : .all)
        .accessibilityActions {
            if !inThread && !isActive {
                Button("Open thread") { onReply(message) }
            }
        }
        .background {
            ZStack {
                isActive ? Color.blue.opacity(0.12) : (hovered ? Color.white.opacity(0.04) : Color.clear)
                Color(red: 0.46, green: 0.34, blue: 0.13).opacity(isHighlighted ? 0.34 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: isHighlighted)
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovered {
                HStack(spacing: 4) {
                    Button { interaction.handleControl { onCopyLink(message) } } label: {
                        Image(systemName: "link").font(.caption).padding(5)
                    }.help("Copy message link").accessibilityLabel("Copy message link")
                    Button { interaction.handleControl { onReply(message) } } label: {
                        Label(inThread ? "Quote" : "Reply in thread", systemImage: inThread ? "quote.bubble" : "text.bubble")
                            .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                    }
                }
                .buttonStyle(.plain)
                .background(Color(red: 0.16, green: 0.18, blue: 0.22), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.12)))
                .padding(.trailing, 14).padding(.top, 4)
            }
        }
        .onHover { hovered = $0 }
        .environment(\.openURL, OpenURLAction { url in
            interaction.handleControl { openURL(url) }
            return .handled
        })
        .quickLookPreview($previewURL, in: imageURLs)
        .contextMenu {
            Button(inThread && message.threadID != nil ? "Copy message link" : "Copy thread link") { onCopyLink(message) }
            Button(inThread ? "Quote reply" : "Open thread") { onReply(message) }
        }
    }
}

private struct AttachmentThumbnailView: View {
    let path: String
    @State private var image: NSImage?

    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 120
        return c
    }()

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.06)
                    .overlay(Image(systemName: "photo").font(.caption).foregroundStyle(.secondary))
            }
        }
        .frame(width: 56, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: path) {
            if let cached = Self.cache.object(forKey: path as NSString) {
                image = cached
                return
            }
            let targetPath = path
            let loaded: NSImage? = await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: targetPath)
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            if let loaded {
                Self.cache.setObject(loaded, forKey: targetPath as NSString)
                image = loaded
            }
        }
    }
}
