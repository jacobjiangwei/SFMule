import SwiftUI

struct AgentDetailHeaderView: View {
    let member: Member
    let category: AgentRoleCategory
    let live: AgentLiveState
    @Binding var enabledDraft: Bool
    let onOpenFolder: () -> Void
    let onStopTurn: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(category.accentColor.opacity(enabledDraft ? 0.42 : 0.16))
                    .frame(width: 38, height: 38)
                    .overlay(
                        Text(String(member.displayName.prefix(1)).uppercased())
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                    )
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color(red: 0.12, green: 0.13, blue: 0.16), lineWidth: 2))
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(member.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(member.role)
                        .font(InterfaceTypography.metadata)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(category.accentColor.opacity(0.24), in: Capsule())
                    Text("@\(member.username)")
                        .font(InterfaceTypography.metadata.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(enabledDraft ? live.activity : String(localized: "Disabled — will not auto-respond to mentions or threads"))
                    .font(InterfaceTypography.metadata)
                    .foregroundStyle(enabledDraft ? statusColor : .orange)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Toggle("Enabled", isOn: $enabledDraft)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()

                Button("Folder", action: onOpenFolder)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()

                if live.status == .working {
                    Button("Stop turn", role: .destructive, action: onStopTurn)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Color(red: 0.12, green: 0.13, blue: 0.16))
    }

    private var statusColor: Color {
        guard enabledDraft else { return .gray.opacity(0.5) }
        switch live.status {
        case .online: return .green
        case .working: return .orange
        case .recovering: return .yellow
        case .error: return .red
        case .offline: return .secondary
        }
    }
}
