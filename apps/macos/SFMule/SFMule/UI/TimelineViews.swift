import AppKit
import MermaidRender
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
                            Text("\(root.replyCount) 条回复").font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                            VStack { Divider().overlay(Color.white.opacity(0.1)) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 6)
                    }
                    if hasMore {
                        HStack {
                            Spacer()
                            Button("载入更早的\(inThread ? "回复" : "消息")") {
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
                            Text("发一条消息开启话题，随时 @pm / @architect / @engineer 协同干活。")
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

    private var author: Member? { members.first(where: { $0.id == message.authorID }) }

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
                    Text(author?.displayName ?? "未知成员").font(InterfaceTypography.primary.weight(.semibold))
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

                MarkdownBodyView(text: message.body, onCopyLink: { interaction.handleControl { onCopyLink(message) } },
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
                                        if att.mimeType.hasPrefix("image/"), let img = NSImage(contentsOfFile: att.localPath) {
                                            Image(nsImage: img).resizable().scaledToFill()
                                                .frame(width: 56, height: 40).clipShape(RoundedRectangle(cornerRadius: 6))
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
                                    Button("复制消息链接") { onCopyLink(message) }
                                    Button("在 Finder 中显示") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: att.localPath)])
                                    }
                                    Button("复制文件路径") {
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
                            Text("\(message.replyCount) 条回复").font(InterfaceTypography.secondary.weight(.semibold))
                            if let preview = message.threadPreview {
                                Text("最后回复 \(preview.lastReplyAt.formatted(date: .omitted, time: .shortened))")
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
                Button("打开话题") { onReply(message) }
            }
        }
        .background(isHighlighted ? Color.yellow.opacity(0.22) :
                    (isActive ? Color.blue.opacity(0.12) : (hovered ? Color.white.opacity(0.04) : Color.clear)))
        .overlay(alignment: .topTrailing) {
            if hovered {
                HStack(spacing: 4) {
                    Button { interaction.handleControl { onCopyLink(message) } } label: {
                        Image(systemName: "link").font(.caption).padding(5)
                    }.help("复制消息链接").accessibilityLabel("复制消息链接")
                    Button { interaction.handleControl { onReply(message) } } label: {
                        Label(inThread ? "引用" : "在话题中回复", systemImage: inThread ? "quote.bubble" : "text.bubble")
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
            Button(inThread && message.threadID != nil ? "复制消息链接" : "复制话题链接") { onCopyLink(message) }
            Button(inThread ? "引用回复" : "打开话题") { onReply(message) }
        }
    }
}

struct MarkdownBodyView: View {
    let text: String
    var onCopyLink: (() -> Void)? = nil
    var onControlInteraction: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.parts(text).enumerated()), id: \.offset) { _, part in
                switch part {
                case .prose(let body):
                    let attributed = (try? AttributedString(
                        markdown: body,
                        options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                    )) ?? AttributedString(body)
                    if let onCopyLink {
                        Text(attributed).font(InterfaceTypography.message).lineSpacing(3).textSelection(.enabled)
                            .contextMenu { Button("复制消息链接", action: onCopyLink) }
                    } else {
                        Text(attributed).font(InterfaceTypography.message).lineSpacing(3).textSelection(.enabled)
                    }
                case .diagram(let source):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Mermaid 架构图", systemImage: "point.3.connected.trianglepath.dotted")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Button("复制源码") {
                                onControlInteraction?()
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(source, forType: .string)
                            }.buttonStyle(.borderless).font(.caption)
                        }
                        MermaidView(source)
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                case .code(let language, let source):
                    VStack(alignment: .leading, spacing: 5) {
                        Text(language.isEmpty ? "代码" : language)
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ScrollView(.horizontal) {
                            Text(verbatim: source)
                                .font(InterfaceTypography.code)
                                .textSelection(.enabled)
                                .contextMenu {
                                    if let onCopyLink { Button("复制消息链接", action: onCopyLink) }
                                    Button("复制源码") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(source, forType: .string)
                                    }
                                }
                        }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private enum Part {
        case prose(String)
        case diagram(String)
        case code(String, String)
    }

    private static func parts(_ text: String) -> [Part] {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?m)^```([A-Za-z0-9_+-]*)[ \t]*\r?\n([\s\S]*?)^```[ \t]*\r?$"#
        ) else { return [.prose(text)] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var result: [Part] = []
        var offset = 0
        for match in matches {
            if match.range.location > offset {
                result.append(.prose(nsText.substring(with: NSRange(location: offset, length: match.range.location - offset))))
            }
            let language = nsText.substring(with: match.range(at: 1))
            let source = nsText.substring(with: match.range(at: 2))
            result.append(language.lowercased() == "mermaid" ? .diagram(source) : .code(language, source))
            offset = NSMaxRange(match.range)
        }
        if offset < nsText.length { result.append(.prose(nsText.substring(from: offset))) }
        return result.isEmpty ? [.prose(text)] : result
    }
}
