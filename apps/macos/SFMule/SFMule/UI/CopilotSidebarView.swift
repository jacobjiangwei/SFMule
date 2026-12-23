import SwiftUI

struct CopilotSidebarView: View {
    @Bindable var store: AppStore
    @State private var sidebarSearch = ""
    @State private var collapsedParentIDs: Set<Int64> = []

    private func matchesFilter(_ item: ThreadInboxItem) -> Bool {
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

    private var threadHierarchy: (roots: [ThreadInboxItem], childrenByParent: [Int64: [ThreadInboxItem]]) {
        let allIDs = Set(store.inboxThreads.map(\.id))
        var childrenMap: [Int64: [ThreadInboxItem]] = [:]
        var topLevel: [ThreadInboxItem] = []

        for item in store.inboxThreads {
            if let pid = item.parentThreadID, allIDs.contains(pid) {
                childrenMap[pid, default: []].append(item)
            } else {
                topLevel.append(item)
            }
        }
        for key in childrenMap.keys {
            childrenMap[key]?.sort { $0.id < $1.id }
        }

        let visibleRoots = topLevel.filter { root in
            if matchesFilter(root) { return true }
            return (childrenMap[root.id] ?? []).contains(where: matchesFilter)
        }
        var filteredChildren: [Int64: [ThreadInboxItem]] = [:]
        for root in visibleRoots {
            let kids = childrenMap[root.id] ?? []
            if !kids.isEmpty {
                let matchingKids = (store.inboxFilter == .all && sidebarSearch.isEmpty)
                    ? kids
                    : kids.filter { matchesFilter($0) || matchesFilter(root) }
                if !matchingKids.isEmpty {
                    filteredChildren[root.id] = matchingKids
                }
            }
        }
        return (visibleRoots, filteredChildren)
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
        let hierarchy = threadHierarchy
        return VStack(alignment: .leading, spacing: 3) {
            if hierarchy.roots.isEmpty {
                Text(store.inboxFilter == .all ? "No threads yet. Use the compose button to start one." : "No threads match this filter.")
                    .font(InterfaceTypography.metadata).foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }

            ForEach(hierarchy.roots) { root in
                let children = hierarchy.childrenByParent[root.id] ?? []
                let isCollapsed = collapsedParentIDs.contains(root.id)
                threadRow(root, children: children, isCollapsed: isCollapsed)
                if !children.isEmpty && !isCollapsed {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(children) { child in
                            subThreadRow(child)
                        }
                    }
                    .padding(.leading, 18)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.10))
                            .frame(width: 1)
                            .padding(.leading, 16)
                            .padding(.vertical, 3)
                    }
                }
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

    private func threadRow(_ item: ThreadInboxItem, children: [ThreadInboxItem], isCollapsed: Bool) -> some View {
        let active = store.activeTab == .chat && store.openThreadRoot?.id == item.id
        let working = store.agents.contains { store.agentStates[$0.id]?.status == .working && store.agentStates[$0.id]?.activity.contains("#\(item.id)") == true }
        let isUnread = item.hasUnread || item.hasUnreadMention
        let completedChildren = children.filter(\.isCompleted).count
        let allChildrenDone = !children.isEmpty && completedChildren == children.count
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
                    if !children.isEmpty {
                        Button {
                            if isCollapsed { collapsedParentIDs.remove(item.id) }
                            else { collapsedParentIDs.insert(item.id) }
                        } label: {
                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.62))
                                .frame(width: 14, height: 14)
                        }
                        .buttonStyle(.plain)
                    }
                    if working {
                        Circle().fill(Color.orange).frame(width: 7, height: 7)
                    } else if item.isCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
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
                        .foregroundStyle(isUnread ? .white : .white.opacity(active ? 0.92 : 0.68))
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
                    if !children.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: allChildrenDone ? "checkmark.circle.fill" : "arrow.turn.down.right")
                                .font(.system(size: 9))
                            Text("\(completedChildren)/\(children.count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background((allChildrenDone ? Color.green : Color.purple).opacity(0.24), in: Capsule())
                        .foregroundStyle(allChildrenDone ? .green : .white.opacity(0.82))
                    }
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
            Button(item.isCompleted ? "Reopen thread" : "Mark as completed") {
                Task { await store.toggleThreadCompleted(item.id) }
            }
            Button(isUnread ? "Mark as read" : "Mark as unread") {
                Task { await store.setThreadRead(item.id, read: isUnread) }
            }
            Button("Reveal thread Markdown in Finder (T-\(item.id).md)") {
                Task { await store.openThreadMarkdownInFinder(threadID: item.id) }
            }
            Button("Copy thread link") { store.copyMessageLink(item.root) }
        }
    }

    private func subThreadRow(_ item: ThreadInboxItem) -> some View {
        let active = store.activeTab == .chat && store.openThreadRoot?.id == item.id
        let working = store.agents.contains { store.agentStates[$0.id]?.status == .working && store.agentStates[$0.id]?.activity.contains("#\(item.id)") == true }
        let isUnread = item.hasUnread || item.hasUnreadMention

        return Button {
            store.activeTab = .chat
            store.composingNewThread = false
            Task { await store.openThread(item.root) }
        } label: {
            HStack(spacing: 7) {
                if item.isCompleted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                } else if working {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 11))
                        .foregroundStyle(isUnread ? Color(red: 0.35, green: 0.68, blue: 1.0) : .white.opacity(0.38))
                }
                Text(threadTitle(item.root.body))
                    .font(.system(size: 12, weight: isUnread ? .semibold : .regular))
                    .foregroundStyle(item.isCompleted ? .white.opacity(0.58) : (isUnread ? .white : .white.opacity(active ? 0.94 : 0.72)))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let pr = item.root.worktree?.prNumber {
                    Text("PR #\(pr)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                } else {
                    Text("#\(item.id)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.38))
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
        }
        .buttonStyle(InteractiveRowStyle(
            selected: active,
            baseOpacity: 0,
            selectedColor: Color(red: 0.25, green: 0.44, blue: 0.72),
            selectedOpacity: 0.44,
            cornerRadius: 6
        ))
        .padding(.trailing, 8)
        .contextMenu {
            Button(item.isCompleted ? "Reopen sub-thread" : "Mark as completed") {
                Task { await store.toggleThreadCompleted(item.id) }
            }
            Button("Copy thread link") { store.copyMessageLink(item.root) }
        }
    }

    private func threadTitle(_ body: String) -> String {
        let first = body.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? body
        return first.isEmpty ? String(localized: "Untitled thread") : first
    }
}
