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
                        WorkspaceRailView(store: store)
                        Group {
                            if store.activeTab == .agents {
                                AgentSidebarView(store: store)
                            } else {
                                CopilotSidebarView(store: store)
                            }
                        }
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
        let item = store.inboxItem(for: root.id)
        let parent = store.parentThread(of: root.id)
        let isCompleted = item?.isCompleted ?? false
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let parent {
                    Button {
                        Task { await store.openThread(parent.root) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.turn.left.up").font(.caption2)
                            Text("#\(parent.id)").font(.caption.monospaced().weight(.semibold))
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.purple.opacity(0.24), in: Capsule())
                        .foregroundStyle(.white.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    .help("Return to parent thread #\(parent.id)")
                }
                Text("#\(root.id)")
                    .font(.headline.monospaced())
                Text(root.body.components(separatedBy: .newlines).first ?? root.body)
                    .font(.headline)
                    .lineLimit(1).truncationMode(.tail)
                Spacer()
                Button {
                    Task { await store.toggleThreadCompleted(root.id) }
                } label: {
                    Label(isCompleted ? "Completed" : "Mark done",
                          systemImage: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(InterfaceTypography.secondary)
                        .foregroundStyle(isCompleted ? .green : .secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help(isCompleted ? "Marked complete — click to reopen" : "Mark this thread complete with a green checkmark")
                Button {
                    Task { await store.openThreadMarkdownInFinder(threadID: root.id) }
                } label: {
                    Label("Thread .md", systemImage: "doc.text")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.borderless).help("Reveal the shared, read-only thread Markdown in Finder (T-\(root.id).md)")
                Button { store.revealThreadInFinder(root) } label: {
                    Label("Finder", systemImage: "folder")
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
                    Label(count > 0 ? "Inspector (\(count))" : "Inspector", systemImage: "sidebar.right")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Toggle the plan, changes, and activity inspector")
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
                Text("Describe what you need — no @mention required. SFMule automatically analyzes your intent and routes the thread to the best-fit agent, or you can @mention specific teammates anytime.")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 480)
            }
            .padding(24)
            Spacer()
            MessageComposerView(
                placeholder: String(localized: "Describe your task or question (@mention optional — auto-routed by intent)"),
                members: store.members,
                quote: nil,
                onClearQuote: {},
                onPickFile: { store.copyAttachment(from: $0) },
                onSend: { body, atts in await store.sendMessage(body: body, threadID: nil, replyToID: nil, attachments: atts) }
            )
        }
    }
}
