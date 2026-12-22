import AppKit
import MermaidRender
import SwiftUI

@MainActor
enum MarkdownInlineFormatter {
    private struct InlineKey: Hashable {
        let text: String
        let selfMention: String?
        let otherMentions: Set<String>
    }

    private static let mentionPattern = /(?:^|[\s(\[（【，、：；])(@[a-zA-Z0-9_-]{1,40})(?![a-zA-Z0-9_.-])/
    private static var inlineCache: [InlineKey: AttributedString] = [:]
    private static var blockCache: [String: [MarkdownBlock]] = [:]

    static func parseBlocks(_ raw: String) -> [MarkdownBlock] {
        if let hit = blockCache[raw] { return hit }
        let parsed = MarkdownParser.parse(raw)
        if blockCache.count >= 300 { blockCache.removeAll(keepingCapacity: true) }
        blockCache[raw] = parsed
        return parsed
    }

    static func attributed(_ raw: String, selfMention: String? = nil, otherMentions: Set<String> = []) -> AttributedString {
        let key = InlineKey(text: raw, selfMention: selfMention, otherMentions: otherMentions)
        if let hit = inlineCache[key] { return hit }
        var result: AttributedString
        if var attr = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            for run in attr.runs {
                if run.inlinePresentationIntent?.contains(.code) == true {
                    attr[run.range].font = InterfaceTypography.code
                    attr[run.range].foregroundColor = Color(red: 0.72, green: 0.87, blue: 1.0)
                    attr[run.range].backgroundColor = Color.white.opacity(0.09)
                }
                if run.link != nil {
                    attr[run.range].foregroundColor = Color(red: 0.44, green: 0.73, blue: 1.0)
                }
            }
            result = attr
        } else {
            result = AttributedString(raw)
        }
        if selfMention != nil || !otherMentions.isEmpty {
            highlightMentions(selfMention: selfMention, others: otherMentions, in: &result)
        }
        if inlineCache.count >= 1200 { inlineCache.removeAll(keepingCapacity: true) }
        inlineCache[key] = result
        return result
    }

    private static func highlightMentions(selfMention: String?, others: Set<String>, in text: inout AttributedString) {
        let rendered = String(text.characters)
        for match in rendered.matches(of: mentionPattern) {
            let token = match.output.1
            let username = token.dropFirst().lowercased()
            let isSelf = username == selfMention?.lowercased()
            guard isSelf || others.contains(username),
                  let start = AttributedString.Index(token.startIndex, within: text),
                  let end = AttributedString.Index(token.endIndex, within: text) else { continue }
            let range = start..<end
            guard !text[range].runs.contains(where: {
                $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true
            }) else { continue }
            text[range].backgroundColor = isSelf
                ? Color(red: 0.28, green: 0.22, blue: 0.11) : Color(red: 0.13, green: 0.23, blue: 0.34)
            text[range].foregroundColor = isSelf
                ? Color(red: 1.0, green: 0.84, blue: 0.44) : Color(red: 0.57, green: 0.80, blue: 1.0)
        }
    }
}

struct MarkdownBodyView: View {
    let text: String
    var selfMention: String? = nil
    var otherMentions: Set<String> = []
    var onCopyLink: (() -> Void)? = nil
    var onControlInteraction: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(MarkdownInlineFormatter.parseBlocks(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let title):
            VStack(alignment: .leading, spacing: 4) {
                styledText(title)
                    .font(headingFont(level))
                    .foregroundStyle(.primary)
                if level <= 2 {
                    Divider().overlay(Color.white.opacity(0.10))
                }
            }
            .padding(.top, level <= 2 ? 4 : 2)

        case .paragraph(let body):
            styledText(body)
                .font(InterfaceTypography.message)
                .lineSpacing(3)

        case .list(_, let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 7) {
                        if let checked = item.checked {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 13))
                                .foregroundStyle(checked ? Color.green : Color.secondary)
                                .padding(.top, 2)
                        } else {
                            Text(item.marker)
                                .font(InterfaceTypography.message.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 16, alignment: .trailing)
                        }
                        styledText(item.text)
                            .font(InterfaceTypography.message)
                            .lineSpacing(3)
                    }
                    .padding(.leading, CGFloat(min(item.indent, 4)) * 16)
                }
            }

        case .blockquote(let content):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.44, green: 0.73, blue: 1.0).opacity(0.65))
                    .frame(width: 3)
                styledText(content)
                    .font(InterfaceTypography.message)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

        case .thematicBreak:
            Divider().overlay(Color.white.opacity(0.16)).padding(.vertical, 4)

        case .table(let headers, let alignments, let rows):
            MarkdownTableView(headers: headers, alignments: alignments, rows: rows,
                              selfMention: selfMention, otherMentions: otherMentions)

        case .mermaid(let source):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Mermaid diagram", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Copy source") {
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
            MarkdownCodeBlockView(
                language: language, source: source,
                onCopyLink: onCopyLink, onControlInteraction: onControlInteraction
            )
        }
    }

    @ViewBuilder
    private func styledText(_ raw: String) -> some View {
        let base = Text(MarkdownInlineFormatter.attributed(raw, selfMention: selfMention, otherMentions: otherMentions))
            .textSelection(.enabled)
        if let onCopyLink {
            base.contextMenu { Button("Copy message link", action: onCopyLink) }
        } else {
            base
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 20, weight: .bold)
        case 2: return .system(size: 18, weight: .bold)
        case 3: return .system(size: 16, weight: .semibold)
        case 4: return .system(size: 15, weight: .semibold)
        default: return .system(size: 14, weight: .semibold)
        }
    }
}
