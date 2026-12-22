import SwiftUI

struct MainWindowView: View {
    @Bindable var store: AppStore
    @AppStorage("sfmule.layout.sidebarWidth") private var storedSidebarWidth = Double(MainWindowSplitLayout.sidebarDefaultWidth)
    @AppStorage("sfmule.layout.inspectorWidth") private var storedInspectorWidth = Double(MainWindowSplitLayout.inspectorDefaultWidth)
    @State private var sidebarDragOrigin: CGFloat?
    @State private var inspectorDragOrigin: CGFloat?
    @State private var lockedSiblingWidth: CGFloat?

    private var showingInspector: Bool {
        store.activeTab == .chat && store.openThreadRoot != nil && store.showDiffInspector
    }

    var body: some View {
        Group {
            if !store.hasBootstrapped {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Starting SFMule…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.10, green: 0.11, blue: 0.13))
            } else if store.workspaces.isEmpty || !store.hasConfiguredWorkspace || store.showCreateWorkspace || store.pendingSetupWorkspaceID != nil {
                CreateWorkspaceOnboardingView(
                    store: store,
                    canCancel: store.hasConfiguredWorkspace && store.pendingSetupWorkspaceID == nil,
                    initialStep: store.pendingSetupWorkspaceID != nil ? 4 : (store.hasConfiguredWorkspace && !store.forceOnboardingFromStep1 ? 3 : 1)
                )
                .id(store.onboardingGeneration)
            } else {
                GeometryReader { proxy in
                    let layout = MainWindowSplitLayout.resolve(
                        totalWidth: proxy.size.width,
                        showingInspector: showingInspector,
                        preferredSidebarWidth: CGFloat(storedSidebarWidth),
                        preferredInspectorWidth: CGFloat(storedInspectorWidth)
                    )
                    HStack(spacing: 0) {
                        navRail
                        CopilotSidebarView(store: store)
                            .frame(width: layout.sidebarWidth)
                            .frame(maxHeight: .infinity)
                        PaneResizeHandle(
                            onDragStart: {
                                sidebarDragOrigin = layout.sidebarWidth
                                lockedSiblingWidth = layout.inspectorWidth
                            },
                            onDragChanged: { deltaX in
                                guard let origin = sidebarDragOrigin else { return }
                                let updated = MainWindowSplitLayout.dragSidebar(
                                    startWidth: origin,
                                    deltaX: deltaX,
                                    totalWidth: proxy.size.width,
                                    showingInspector: showingInspector,
                                    lockedInspectorWidth: lockedSiblingWidth ?? layout.inspectorWidth
                                )
                                storedSidebarWidth = Double(updated)
                            },
                            onDragEnded: {
                                sidebarDragOrigin = nil
                                lockedSiblingWidth = nil
                            },
                            onDoubleClick: {
                                storedSidebarWidth = Double(MainWindowSplitLayout.sidebarDefaultWidth)
                            }
                        )
                        mainArea
                            .frame(minWidth: MainWindowSplitLayout.mainMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                        if showingInspector, let root = store.openThreadRoot {
                            PaneResizeHandle(
                                onDragStart: {
                                    inspectorDragOrigin = layout.inspectorWidth
                                    lockedSiblingWidth = layout.sidebarWidth
                                },
                                onDragChanged: { deltaX in
                                    guard let origin = inspectorDragOrigin else { return }
                                    let updated = MainWindowSplitLayout.dragInspector(
                                        startWidth: origin,
                                        deltaX: deltaX,
                                        totalWidth: proxy.size.width,
                                        lockedSidebarWidth: lockedSiblingWidth ?? layout.sidebarWidth
                                    )
                                    storedInspectorWidth = Double(updated)
                                },
                                onDragEnded: {
                                    inspectorDragOrigin = nil
                                    lockedSiblingWidth = nil
                                },
                                onDoubleClick: {
                                    storedInspectorWidth = Double(MainWindowSplitLayout.inspectorDefaultWidth)
                                }
                            )
                            ThreadDiffInspectorView(store: store, root: root)
                                .frame(width: layout.inspectorWidth)
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                }
                .frame(minWidth: showingInspector ? MainWindowSplitLayout.splitMinimum : nil, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.10, green: 0.11, blue: 0.13))
                .id(store.activeWorkspaceID)
                .disabled(store.deletingWorkspaceID != nil && store.deletingWorkspaceID == store.activeWorkspaceID)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $store.showAddAgent) { AddAgentWizardView(store: store) }
        .sheet(isPresented: $store.showAppLogs) { AppLogsView(store: store) }
        .overlay(alignment: .top) {
            if let banner = store.statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                    Text(banner).font(.callout).lineLimit(2)
                    Button("Close") { store.statusBanner = nil }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 10)
            }
        }
    }

    private var navRail: some View {
        VStack(spacing: 14) {
            Menu {
                ForEach(store.workspaces) { ws in
                    Button {
                        Task { await store.switchWorkspace(ws.id) }
                    } label: {
                        Label(ws.name, systemImage: ws.id == store.activeWorkspaceID ? "checkmark" : "folder")
                    }
                }
                Divider()
                if let ws = store.activeWorkspace {
                    Button {
                        store.revealWorkspaceInFinder(ws)
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                }
                Button {
                    store.forceOnboardingFromStep1 = false
                    store.showCreateWorkspace = true
                } label: {
                    Label("New workspace…", systemImage: "plus.square")
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.24, blue: 0.62), Color(red: 0.28, green: 0.15, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 40, height: 40)
                    Text(store.activeWorkspace?.shortName ?? "SF")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .menuStyle(.borderlessButton)
            .help("Switch or create a workspace")

            railButton(tab: .chat, icon: "number", title: String(localized: "Threads"), badge: store.unreadMentionThreadCount > 0 ? store.unreadMentionThreadCount : store.unreadThreadCount)
            railButton(tab: .agents, icon: "cpu", title: String(localized: "Agents"), badge: 0)

            Spacer()

            Circle()
                .fill(store.serverPort > 0 ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
                .help(store.serverPort > 0 ? "Local MCP service: 127.0.0.1:\(store.serverPort)/mcp" : "Starting the local MCP service")

            Button { store.showAppLogs = true } label: {
                VStack(spacing: 3) {
                    Image(systemName: "terminal").font(.system(size: 15))
                    Text("Logs").font(InterfaceTypography.metadata)
                }
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 60, height: 44)
            }
            .buttonStyle(InteractiveRowStyle(cornerRadius: 10))
            .frame(width: 60)
            .help("View SFMule logs (logs/app.jsonl)")

            SettingsLink {
                VStack(spacing: 3) {
                    Image(systemName: "gearshape.fill").font(.system(size: 16))
                    Text("Settings").font(InterfaceTypography.metadata)
                }
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 60, height: 44)
            }
            .buttonStyle(InteractiveRowStyle(cornerRadius: 10))
            .frame(width: 60)
            .help("Configure CLI sign-in and permissions (⌘,)")
        }
        .padding(.vertical, 14)
        .frame(width: MainWindowSplitLayout.railWidth)
        .background(Color(red: 0.18, green: 0.09, blue: 0.21))
    }

    private func railButton(tab: NavTab, icon: String, title: String, badge: Int) -> some View {
        let selected = store.activeTab == tab
        return Button {
            if tab == .agents { store.selectedAgentID = nil }
            store.activeTab = tab
        } label: {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 4) {
                    Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                    Text(title).font(InterfaceTypography.metadata)
                }
                .frame(width: 60, height: 48)
                .foregroundStyle(selected ? .white : .white.opacity(0.75))
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.red, in: Capsule())
                        .foregroundStyle(.white)
                        .offset(x: 2, y: -2)
                }
            }
        }
        .buttonStyle(InteractiveRowStyle(selected: selected, selectedOpacity: 0.18, cornerRadius: 10))
        .frame(width: 60)
        .help(title)
    }

    @ViewBuilder
    private var mainArea: some View {
        switch store.activeTab {
        case .chat:
            if let root = store.openThreadRoot {
                activeThreadWorkspace(root: root)
            } else {
                newThreadWorkspace
            }
        case .agents:
            AgentsWorkspaceView(store: store)
        }
    }

    private func activeThreadWorkspace(root: ChatMessage) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("#\(root.id)")
                    .font(.headline.monospaced())
                Text(root.body.components(separatedBy: .newlines).first ?? root.body)
                    .font(.headline)
                    .lineLimit(1).truncationMode(.tail)
                Spacer()
                Button {
                    Task { await store.openThreadMarkdownInFinder(threadID: root.id) }
                } label: {
                    Label("Thread .md", systemImage: "doc.text")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.borderless).help("Reveal the shared, read-only thread Markdown in Finder (T-\(root.id).md)")
                Button { store.revealThreadInFinder(root) } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help(store.activeWorkspace?.usesWorktrees == true
                    ? "Reveal this thread's worktree folder in Finder (falls back to workspace folder)"
                    : "Reveal the workspace folder in Finder")
                Button {
                    store.showDiffInspector.toggle()
                } label: {
                    let count = store.activeThreadChangedFileCount
                    Label(count > 0 ? "Changes (\(count))" : "Changes / Details", systemImage: "sidebar.right")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Toggle the changes and activity inspector")
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))
            ThreadWorktreeBarView(store: store, root: root)
            Divider().overlay(Color.white.opacity(0.08))
            TimelineView(
                rootMessage: root,
                messages: store.threadReplies,
                members: store.members,
                hasMore: store.threadHasMore,
                inThread: true,
                activeThreadID: root.id,
                highlightMessageID: store.highlightedMessageID,
                onLoadOlder: { await store.loadThreadReplies(before: store.threadReplies.first?.id) },
                onReply: { msg in store.quoteTarget = msg },
                onCopyLink: { store.copyMessageLink($0) }
            )
            ThreadInlineActivityView(store: store, threadID: root.id) { agentID in
                store.inspectAgentInRightPane(agentID)
            }
            MessageComposerView(
                placeholder: String(localized: "Reply or @mention an agent"),
                members: store.members,
                quote: store.quoteTarget,
                onClearQuote: { store.quoteTarget = nil },
                onPickFile: { store.copyAttachment(from: $0) },
                onSend: { [quote = store.quoteTarget] body, atts in
                    return await store.sendMessage(body: body, threadID: root.id, replyToID: quote?.id ?? root.id, attachments: atts)
                },
                conversationID: root.id
            )
        }
    }

    private var newThreadWorkspace: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Start a thread").font(.headline)
                Spacer()
                Text("Members: \(store.members.count)").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "envelope.open.badge.clock")
                    .font(.system(size: 36)).foregroundStyle(.secondary)
                Text("Start a new discussion")
                    .font(.title3.weight(.semibold))
                Text("Each thread has a shared, read-only Markdown transcript (`threads/T-<id>.md`). Mention `@engineer` for a clear task, `@pm` or `@researcher` to explore an idea, and `@qa` to check the result.")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 480)
                if !store.agents.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(store.agents.prefix(5)) { agent in
                            Text("@\(agent.username) · \(agent.displayName)")
                                .font(InterfaceTypography.metadata)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Color.white.opacity(0.06), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(24)
            Spacer()
            MessageComposerView(
                placeholder: String(localized: "Start a thread with a title, a task, and an @mention"),
                members: store.members,
                quote: nil,
                onClearQuote: {},
                onPickFile: { store.copyAttachment(from: $0) },
                onSend: { body, atts in await store.sendMessage(body: body, threadID: nil, replyToID: nil, attachments: atts) }
            )
        }
    }
}
