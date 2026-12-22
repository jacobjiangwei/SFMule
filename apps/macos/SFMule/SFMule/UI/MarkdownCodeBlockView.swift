import AppKit
import SwiftUI

struct MarkdownCodeBlockView: View {
    let language: String
    let source: String
    var onCopyLink: (() -> Void)? = nil
    var onControlInteraction: (() -> Void)? = nil

    @State private var copied = false

    private var lines: [String] {
        source.components(separatedBy: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(language.isEmpty ? "text" : language)
                    .font(InterfaceTypography.metadata.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onControlInteraction?()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(InterfaceTypography.metadata)
                        .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06))

            Divider().overlay(Color.white.opacity(0.08))

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .top, spacing: 10) {
                    if lines.count > 1 {
                        VStack(alignment: .trailing, spacing: 0) {
                            ForEach(1...lines.count, id: \.self) { num in
                                Text("\(num)")
                                    .font(InterfaceTypography.code)
                                    .foregroundStyle(.secondary.opacity(0.55))
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.vertical, 8)
                        .accessibilityHidden(true)
                    }
                    Text(CodeSyntaxHighlighter.highlight(source, language: language))
                        .font(InterfaceTypography.code)
                        .textSelection(.enabled)
                        .padding(.vertical, 8)
                        .padding(.trailing, 12)
                        .padding(.leading, lines.count > 1 ? 0 : 10)
                        .contextMenu {
                            if let onCopyLink { Button("Copy message link", action: onCopyLink) }
                            Button("Copy source") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(source, forType: .string)
                            }
                        }
                }
            }
        }
        .background(Color(red: 0.08, green: 0.09, blue: 0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.10)))
    }
}
