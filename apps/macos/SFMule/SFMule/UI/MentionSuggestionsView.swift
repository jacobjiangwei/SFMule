import SwiftUI

struct MentionSuggestionsView: View {
    let members: [Member]
    let selectedID: String
    let onSelect: (Member) -> Void
    let onHover: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Members").font(InterfaceTypography.metadata.weight(.semibold))
                .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                            Button { onSelect(member) } label: {
                                HStack(spacing: 10) {
                                    Text(String(member.displayName.prefix(1)).uppercased())
                                        .font(InterfaceTypography.primary.weight(.semibold))
                                        .frame(width: 28, height: 28)
                                        .background(member.kind == .agent ? Color.purple.opacity(0.5) : Color.blue.opacity(0.5),
                                                    in: RoundedRectangle(cornerRadius: 5))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(member.displayName).font(InterfaceTypography.secondary.weight(.semibold)).lineLimit(1)
                                        Text("@\(member.username)").font(InterfaceTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10).frame(height: 44)
                            }
                            .buttonStyle(InteractiveRowStyle(selected: member.id == selectedID, cornerRadius: 4))
                            .onHover { if $0 { onHover(index) } }
                            .id(member.id)
                        }
                    }.padding(.horizontal, 4)
                }
                .frame(height: CGFloat(min(members.count, 6)) * 44)
                .onChange(of: selectedID) { _, id in proxy.scrollTo(id) }
            }
            Divider()
            Text("↑↓ Select   Tab / Enter Insert   Esc Close")
                .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .accessibilityLabel("Mention suggestions")
    }
}
