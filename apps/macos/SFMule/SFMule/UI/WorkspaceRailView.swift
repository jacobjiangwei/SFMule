import SwiftUI

struct WorkspaceRailView: View {
    @Bindable var store: AppStore
    @State private var collapsedWorkspaceIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Workspaces")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Button {
                    store.forceOnboardingFromStep1 = false
                    store.showCreateWorkspace = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(5)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("New workspace…")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.08))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(store.workspaces) { ws in
                        workspaceGroup(ws)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
            }

            Divider().overlay(Color.white.opacity(0.08))

            footerBar
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(width: MainWindowSplitLayout.railWidth)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.16, green: 0.08, blue: 0.19))
    }

    private func workspaceGroup(_ ws: Workspace) -> some View {
        let isActive = ws.id == store.activeWorkspaceID
        let isExpanded = !collapsedWorkspaceIDs.contains(ws.id) && (isActive || store.workspaces.count <= 4)

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button {
                    if collapsedWorkspaceIDs.contains(ws.id) {
                        collapsedWorkspaceIDs.remove(ws.id)
                    } else {
                        collapsedWorkspaceIDs.insert(ws.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 14, height: 22)
                }
                .buttonStyle(.plain)

                Button {
                    collapsedWorkspaceIDs.remove(ws.id)
                    Task { await store.selectWorkspace(ws.id, tab: .chat) }
                } label: {
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: isActive
                                        ? [Color(red: 0.52, green: 0.28, blue: 0.72), Color(red: 0.34, green: 0.17, blue: 0.50)]
                                        : [Color.white.opacity(0.14), Color.white.opacity(0.08)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 22, height: 22)
                            .overlay(
                                Text(String(ws.shortName.prefix(2)).uppercased())
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                            )

                        Text(ws.name)
                            .font(InterfaceTypography.secondary.weight(isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? .white : .white.opacity(0.78))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                    }
                    .padding(.vertical, 4)
                    .padding(.trailing, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .background(
                isActive ? Color.white.opacity(0.10) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contextMenu {
                Button("Reveal in Finder") { store.revealWorkspaceInFinder(ws) }
                Button("New workspace…") {
                    store.forceOnboardingFromStep1 = false
                    store.showCreateWorkspace = true
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    subItemButton(
                        icon: "number",
                        title: String(localized: "Threads"),
                        badge: isActive ? (store.unreadMentionThreadCount > 0 ? store.unreadMentionThreadCount : store.unreadThreadCount) : 0,
                        isMentionBadge: isActive && store.unreadMentionThreadCount > 0,
                        selected: isActive && store.activeTab == .chat
                    ) {
                        Task { await store.selectWorkspace(ws.id, tab: .chat) }
                    }

                    subItemButton(
                        icon: "cpu",
                        title: String(localized: "Agents"),
                        badge: 0,
                        isMentionBadge: false,
                        selected: isActive && store.activeTab == .agents
                    ) {
                        Task { await store.selectWorkspace(ws.id, tab: .agents) }
                    }
                }
                .padding(.leading, 18)
                .padding(.bottom, 4)
            }
        }
    }

    private func subItemButton(
        icon: String,
        title: String,
        badge: Int,
        isMentionBadge: Bool,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 14)
                Text(title)
                    .font(InterfaceTypography.metadata.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(isMentionBadge ? Color.red : Color.blue.opacity(0.85), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? .white : .white.opacity(0.72))
        }
        .buttonStyle(InteractiveRowStyle(
            selected: selected,
            selectedColor: Color(red: 0.44, green: 0.28, blue: 0.68),
            selectedOpacity: 0.55,
            cornerRadius: 6
        ))
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(store.serverPort > 0 ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
                .help(store.serverPort > 0 ? "Local MCP service: 127.0.0.1:\(store.serverPort)/mcp" : "Starting the local MCP service")

            Button { store.showAppLogs = true } label: {
                Label("Logs", systemImage: "terminal")
                    .font(InterfaceTypography.metadata)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help("View SFMule logs (logs/app.jsonl)")

            Spacer()

            SettingsLink {
                Label("Settings", systemImage: "gearshape.fill")
                    .font(InterfaceTypography.metadata)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help("Configure CLI sign-in and permissions (⌘,)")
        }
    }
}
