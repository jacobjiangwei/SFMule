import SwiftUI

struct MarkdownTableView: View {
    let headers: [String]
    let alignments: [MarkdownColumnAlignment]
    let rows: [[String]]
    var selfMention: String? = nil
    var otherMentions: Set<String> = []

    private var columnCount: Int {
        max(headers.count, rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<columnCount, id: \.self) { col in
                        cellView(
                            text: col < headers.count ? headers[col] : "",
                            alignment: alignment(for: col),
                            isHeader: true,
                            isLastCol: col + 1 == columnCount
                        )
                    }
                }
                .background(Color.white.opacity(0.09))

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    Divider().overlay(Color.white.opacity(0.12)).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { col in
                            cellView(
                                text: col < row.count ? row[col] : "",
                                alignment: alignment(for: col),
                                isHeader: false,
                                isLastCol: col + 1 == columnCount
                            )
                        }
                    }
                    .background(rowIdx.isMultiple(of: 2) ? Color.white.opacity(0.02) : Color.white.opacity(0.05))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.14)))
        }
    }

    private func alignment(for col: Int) -> Alignment {
        guard col < alignments.count else { return .topLeading }
        switch alignments[col] {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    private func textAlignment(for col: Alignment) -> TextAlignment {
        switch col {
        case .top: return .center
        case .topTrailing: return .trailing
        default: return .leading
        }
    }

    private func cellView(text: String, alignment: Alignment, isHeader: Bool, isLastCol: Bool) -> some View {
        let lines = text.components(separatedBy: "\n")
        return VStack(alignment: alignment == .topTrailing ? .trailing : (alignment == .top ? .center : .leading), spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(MarkdownInlineFormatter.attributed(line, selfMention: selfMention, otherMentions: otherMentions))
                    .font(isHeader ? InterfaceTypography.secondary.weight(.semibold) : InterfaceTypography.secondary)
                    .multilineTextAlignment(textAlignment(for: alignment))
                    .textSelection(.enabled)
            }
        }
        .frame(minWidth: 96, maxWidth: 280, alignment: alignment)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay(alignment: .trailing) {
            if !isLastCol {
                Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1)
            }
        }
    }
}
