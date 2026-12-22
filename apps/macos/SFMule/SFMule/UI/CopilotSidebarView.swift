import SwiftUI

struct CopilotSidebarView: View {
    @Bindable var store: AppStore
    @State private var sidebarSearch = ""

    private var filteredThreads: [ThreadInboxItem] {
        store.inboxThreads.filter { item in
            let filterOK: Bool = switch store.inboxFilter {
            case .all: true
            case .unread: item.hasUnread || item.hasUnreadMention
            case .mentions: item.hasAnyMention
            }
            guard filterOK else { return false }
            guard !sidebarSearch.isEmpty else { return true }
            return item.root.body.localizedCaseInsensitiveContains(sidebarSearch)
                || item.latestSnippet.localizedCaseInsensitiveContains(sidebarSearch)
                || "#\(item.id)".contains(sidebarSearch)
        }
    }

    private var filteredAgents: [Member] {
        store.agents.filter {
            sidebarSearch.isEmpty || $0.username.localizedCaseInsensitiveContains(sidebarSearch)
                || $0.displayName.localizedCaseInsensitiveContains(sidebarSearch)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.activeWorkspace?.name ?? "SFMule")
                        .font(.headline).foregroundStyle(.white).lineLimit(1)
                    if let ws = store.activeWorkspace {
                        Text(ws.isLocalFolder ? "Local folder · No worktree" : (ws.usesWorktrees ? "\(ws.defaultBranch) · Git workspace" : "Local workspace"))
                            .font(InterfaceTypography.metadata).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    if let ws = store.activeWorkspace {
                        Button { store.revealWorkspaceInFinder(ws) } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(6)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .help("Reveal workspace in Finder")
                    }
                    Button { store.startNewThread() } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(6)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .help("Start a thread")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            Divider().overlay(Color.white.opacity(0.08))

            TextField("Search threads, replies, or #ID", text: $sidebarSearch)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)

            filterBar
                .padding(.horizontal, 12).padding(.bottom, 8)
            Divider().overlay(Color.white.opacity(0.08))

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    threadsSection
                    agentsSection
                }
                .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.13, green: 0.08, blue: 0.15))
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            ForEach(InboxFilter.allCases, id: \.self) { tab in
                let selected = store.inboxFilter == tab
                let count: Int = switch tab {
                case .all: 0
                case .unread: store.unreadThreadCount
                case .mentions: store.unreadMentionThreadCount
                }
                Button {
                    store.inboxFilter = tab
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.title)
                            .font(InterfaceTypography.metadata.weight(selected ? .semibold : .regular))
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(tab == .mentions ? Color.red : Color.blue.opacity(0.85), in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(selected ? Color.white.opacity(0.18) : Color.white.opacity(0.05), in: Capsule())
                    .foregroundStyle(selected ? .white : .white.opacity(0.76))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if store.unreadThreadCount > 0 {
                Button {
                    Task { await store.markAllThreadsRead() }
                } label: {
                    Label("Mark all read", systemImage: "checkmark.circle")
                .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.68))
                .help("Mark all threads and mentions as read")
            }
        }
    }

    private var threadsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            if filteredThreads.isEmpty {
                Text(store.inboxFilter == .all ? "No threads yet. Use the compose button to start one." : "No threads match this filter.")
                    .font(InterfaceTypography.metadata).foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }

            ForEach(filteredThreads) { item in
                threadRow(item)
            }

            if store.inboxHasMore {
                Button("Load more threads") {
                    Task { await store.loadMoreInboxThreads() }
                }
                .buttonStyle(.borderless)
                .font(InterfaceTypography.metadata)
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
    }

    private func threadRow(_ item: ThreadInboxItem) -> some View {
        let active = store.activeTab == .chat && store.openThreadRoot?.id == item.id
        let working = store.agents.contains { store.agentStates[$0.id]?.status == .working && store.agentStates[$0.id]?.activity.contains("#\(item.id)") == true }
        let isUnread = item.hasUnread || item.hasUnreadMention
        let participantsText = item.participantIDs.compactMap { pid in
            store.members.first(where: { $0.id == pid }).map { "@\($0.username)" }
        }.prefix(3).joined(separator: " ")

        return Button {
            let fromMentions = store.inboxFilter == .mentions
            store.activeTab = .chat
            store.composingNewThread = false
            Task {
                if fromMentions { await store.openMentionThread(item.root) }
                else { await store.openThread(item.root) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    if working {
                        Circle().fill(Color.orange).frame(width: 7, height: 7)
                    } else if item.hasUnreadMention {
                        Text("@")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 15, height: 15)
                            .background(Color.red, in: Circle())
                            .foregroundStyle(.white)
                    } else if item.hasUnread {
                        Circle().fill(Color(red: 0.35, green: 0.68, blue: 1.0)).frame(width: 7, height: 7)
                    } else if item.hasAnyMention {
                        Text("@")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.38))
                    }
                    Text(threadTitle(item.root.body))
                        .font(InterfaceTypography.secondary.weight(isUnread ? .semibold : .regular))
                        .foregroundStyle(isUnread ? .white : .white.opacity(active ? 0.92 : 0.64))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(item.latestActivityAt, format: .dateTime.month().day())
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(isUnread ? 0.72 : 0.42))
                }

                if !item.latestSnippet.isEmpty && item.root.replyCount > 0 {
                    Text(item.latestSnippet)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(isUnread ? 0.72 : 0.45))
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    Text("#\(item.id)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                    if !participantsText.isEmpty {
                        Text(participantsText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    Spacer()
                    if item.root.replyCount > 0 {
                        Text("\(item.root.replyCount)")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    if let pr = item.root.worktree?.prNumber {
                        Text("PR #\(pr)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.cyan)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .buttonStyle(InteractiveRowStyle(
            selected: active,
            baseOpacity: item.hasUnreadMention ? 0.07 : 0,
            selectedColor: Color(red: 0.25, green: 0.44, blue: 0.72),
            selectedOpacity: 0.48
        ))
        .padding(.horizontal, 8)
        .contextMenu {
            Button(isUnread ? "Mark as read" : "Mark as unread") {
                Task { await store.setThreadRead(item.id, read: isUnread) }
            }
            Button("Reveal thread Markdown in Finder (T-\(item.id).md)") {
                Task { await store.openThreadMarkdownInFinder(threadID: item.id) }
            }
            Button("Copy thread link") { store.copyMessageLink(item.root) }
        }
    }

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().overlay(Color.white.opacity(0.08)).padding(.top, 8)
            HStack {
                Text("Agents").font(InterfaceTypography.metadata.weight(.semibold)).foregroundStyle(.white.opacity(0.68))
                Spacer()
                Button { store.showAddAgent = true } label: {
                    Image(systemName: "plus").font(.caption).foregroundStyle(.white.opacity(0.7))
                }.buttonStyle(.plain).help("Add Agent")
            }
            .padding(.horizontal, 14).padding(.top, 6)

            ForEach(filteredAgents) { agent in
                let state = store.agentStates[agent.id] ?? AgentLiveState()
                let selected = store.activeTab == .agents && store.selectedAgentID == agent.id
                Button {
                    store.selectedAgentID = agent.id
                    store.activeTab = .agents
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(statusColor(state.status)).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(agent.displayName).font(InterfaceTypography.secondary).lineLimit(1)
                            Text("@\(agent.username) · \(state.status == .working ? state.activity : agent.role)")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .foregroundStyle(.white.opacity(0.88))
                }
                .buttonStyle(InteractiveRowStyle(selected: selected))
                .padding(.horizontal, 8)
            }
        }
    }

    private func threadTitle(_ body: String) -> String {
        let first = body.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? body
        return first.isEmpty ? String(localized: "Untitled thread") : first
    }

    private func statusColor(_ status: AgentRunStatus) -> Color {
        switch status {
        case .online: return .green
        case .working: return .orange
        case .recovering: return .yellow
        case .error: return .red
        case .offline: return .gray.opacity(0.6)
        }
    }
}
