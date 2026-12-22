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
                    Text("正在启动 SFMule…").font(.callout).foregroundStyle(.secondary)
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
                    Button("关闭") { store.statusBanner = nil }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 10)
            }
        }
    }

    // D-056: Single left column — Workspace switcher on top, followed by 聊天, @我的, Agents, and Settings.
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
                Button {
                    store.forceOnboardingFromStep1 = false
                    store.showCreateWorkspace = true
                } label: {
                    Label("新建工作区…", systemImage: "plus.square")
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
            .help("切换或新建 Workspace")

            railButton(tab: .chat, icon: "number", title: "话题", badge: store.unreadMentionThreadCount > 0 ? store.unreadMentionThreadCount : store.unreadThreadCount)
            railButton(tab: .agents, icon: "cpu", title: "Agents", badge: 0)

            Spacer()

            Circle()
                .fill(store.serverPort > 0 ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
                .help(store.serverPort > 0 ? "本机 HTTP MCP 服务已运行：127.0.0.1:\(store.serverPort)/mcp" : "本机 MCP 服务启动中")

            Button { store.showAppLogs = true } label: {
                VStack(spacing: 3) {
                    Image(systemName: "terminal").font(.system(size: 15))
                    Text("日志").font(InterfaceTypography.metadata)
                }
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 60, height: 44)
            }
            .buttonStyle(InteractiveRowStyle(cornerRadius: 10))
            .frame(width: 60)
            .help("查看 SFMule App 运行日志 (logs/app.jsonl)")

            SettingsLink {
                VStack(spacing: 3) {
                    Image(systemName: "gearshape.fill").font(.system(size: 16))
                    Text("设置").font(InterfaceTypography.metadata)
                }
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 60, height: 44)
            }
            .buttonStyle(InteractiveRowStyle(cornerRadius: 10))
            .frame(width: 60)
            .help("设置 CLI 登录与权限 (⌘,)")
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
                    Label("原文 .md", systemImage: "doc.text")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.borderless).help("在 Finder 中查看共享线程只读 Markdown 文件 (T-\(root.id).md)")
                Button { store.startNewThread() } label: {
                    Label("新话题", systemImage: "square.and.pencil")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                Button {
                    store.showDiffInspector.toggle()
                } label: {
                    let count = store.activeThreadChangedFileCount
                    Label(count > 0 ? "变更 (\(count))" : "变更 / 详情", systemImage: "sidebar.right")
                        .font(InterfaceTypography.secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("展开或收起右侧代码变更与运行详情检查器")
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
                placeholder: "在 Thread #\(root.id) 回复或 @agent 接棒（Enter 发送 / Shift+Enter 换行）",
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
                Text("开启新话题").font(.headline)
                Spacer()
                Text("\(store.members.count) 位成员").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "envelope.open.badge.clock")
                    .font(.system(size: 36)).foregroundStyle(.secondary)
                Text("发起新的协作邮件串（Thread）")
                    .font(.title3.weight(.semibold))
                Text("每个话题即一条独立邮件串，全员共享只读 Markdown 原文（threads/T-<id>.md），按需阅读、零传话损耗。明确任务直接 `@engineer`，模糊方向 `@pm` / `@researcher`，改完交 `@qa` 独立真跑验收。")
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
                placeholder: "输入主题与内容并 @agent 开启新话题（Enter 发送 / Shift+Enter 换行）",
                members: store.members,
                quote: nil,
                onClearQuote: {},
                onPickFile: { store.copyAttachment(from: $0) },
                onSend: { body, atts in await store.sendMessage(body: body, threadID: nil, replyToID: nil, attachments: atts) }
            )
        }
    }
}
