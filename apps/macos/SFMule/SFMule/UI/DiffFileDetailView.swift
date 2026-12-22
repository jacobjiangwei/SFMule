import AppKit
import SwiftUI

nonisolated struct RenderedDiffLine: Identifiable, Sendable {
    var id: Int { line.id }
    let line: DiffLine
    let attributed: AttributedString?
}

struct DiffFileDetailView: View {
    let directory: String
    let file: ChangedFileDiff
    let lines: [RenderedDiffLine]
    let loading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                statusBadge(file.status)
                Text(file.path)
                    .font(InterfaceTypography.secondary.monospaced().weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                    .help(file.path)
                if file.isUIFile {
                    Text("UI")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.purple.opacity(0.28), in: Capsule())
                        .foregroundStyle(.purple)
                }
                Spacer()
                Text("+\(file.additions)").font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.green)
                Text("-\(file.deletions)").font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.red)
                Button {
                    let full = URL(fileURLWithPath: directory).appendingPathComponent(file.path).path
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(full, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").font(.caption)
                }
                .buttonStyle(.borderless).help("Copy absolute path")
                Button {
                    let full = URL(fileURLWithPath: directory).appendingPathComponent(file.path)
                    NSWorkspace.shared.activateFileViewerSelecting([full])
                } label: {
                    Image(systemName: "folder").font(.caption)
                }
                .buttonStyle(.borderless).help("Show in Finder")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.05))

            Divider().overlay(Color.white.opacity(0.08))

            if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading diff…").font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                Text("No text diff. This may be an empty file, a permission change, or a binary file.")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            diffRow(line)
                        }
                    }
                    .frame(minWidth: 360, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .background(Color(red: 0.07, green: 0.08, blue: 0.11))
            }
        }
    }

    private func diffRow(_ item: RenderedDiffLine) -> some View {
        let line = item.line
        let bg: Color = switch line.kind {
        case .added: Color.green.opacity(0.16)
        case .removed: Color.red.opacity(0.16)
        case .hunkHeader: Color.blue.opacity(0.15)
        case .meta: Color.white.opacity(0.04)
        case .context: .clear
        }
        let gutter: String = switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .hunkHeader: "@"
        case .meta: "·"
        case .context: " "
        }
        let gutterColor: Color = switch line.kind {
        case .added: .green
        case .removed: .red
        case .hunkHeader: .cyan
        default: .secondary.opacity(0.6)
        }
        return HStack(spacing: 0) {
            Text(line.oldLine.map(String.init) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary.opacity(0.55))
                .frame(width: 36, alignment: .trailing)
                .padding(.trailing, 4)
            Text(line.newLine.map(String.init) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary.opacity(0.55))
                .frame(width: 36, alignment: .trailing)
                .padding(.trailing, 6)
            Text(gutter)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(gutterColor)
                .frame(width: 14, alignment: .center)
            if let attr = item.attributed {
                Text(attr)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            } else {
                Text(verbatim: line.text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(line.kind == .hunkHeader ? .cyan : .secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 16)
        }
        .padding(.vertical, 1)
        .background(bg)
    }

    private func statusBadge(_ status: DiffFileStatus) -> some View {
        let color: Color = switch status {
        case .added, .untracked: .green
        case .deleted: .red
        case .renamed: .cyan
        case .modified: .orange
        }
        return Text(status.rawValue)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .frame(width: 18, height: 18)
            .background(color.opacity(0.20), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(color)
    }
}
