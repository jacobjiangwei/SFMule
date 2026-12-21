import SwiftUI

struct MainWindowView: View {
    private static let railWidth: CGFloat = 68
    private static let sidebarWidth: CGFloat = 224
    private static let mainMinimum: CGFloat = 420
    private static let threadMinimum: CGFloat = 360
    private static let splitMinimum = railWidth + sidebarWidth + mainMinimum + threadMinimum + 2

    @Bindable var store: AppStore
    @State private var addingChannel = false
    @State private var newChannelName = ""
    @State private var sidebarSearch = ""

    private var filteredChannels: [Channel] {
        store.channels.filter { sidebarSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(sidebarSearch) }
    }

    private var filteredAgents: [Member] {
        store.agents.filter {
            sidebarSearch.isEmpty || $0.username.localizedCaseInsensitiveContains(sidebarSearch)
                || $0.displayName.localizedCaseInsensitiveContains(sidebarSearch)
        }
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
            } else if store.workspaces.isEmpty || !store.hasGitWorkspace || store.showCreateWorkspace || store.pendingSetupWorkspaceID != nil {
                CreateWorkspaceOnboardingView(
                    store: store,
                    canCancel: store.hasGitWorkspace && store.pendingSetupWorkspaceID == nil,
                    initialStep: store.pendingSetupWorkspaceID != nil ? 4 : (store.hasGitWorkspace && !store.forceOnboardingFromStep1 ? 3 : 1)
                )
                .id(store.onboardingGeneration)
            } else {
                HStack(spacing: 0) {
                    navRail
                    sidebar
                    Divider().overlay(Color.white.opacity(0.08))
                    if let root = store.openThreadRoot {
                        HSplitView {
                            mainArea.frame(minWidth: Self.mainMinimum)
                            threadDrawer(root: root).frame(minWidth: Self.threadMinimum, idealWidth: 420)
                        }
                    } else {
                        mainArea
                    }
                }
                .frame(minWidth: store.openThreadRoot != nil ? Self.splitMinimum : nil, maxWidth: .infinity)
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

            railButton(tab: .chat, icon: "number", title: "聊天", badge: 0)
            railButton(tab: .mentions, icon: "at", title: "@我", badge: store.unreadMentionCount)
            railButton(tab: .agents, icon: "cpu", title: "Agents", badge: 0)

            Spacer()

            Circle()
                .fill(store.serverPort > 0 ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
                .help(store.serverPort > 0 ? "本机 WS/MCP 服务已运行：127.0.0.1:\(store.serverPort)" : "本机服务启动中")

            Button { store.showAppLogs = true } label: {
                VStack(spacing: 3) {
                    Image(systemName: "terminal").font(.system(size: 15))
                    Text("日志").font(InterfaceTypography.metadata)
                }
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 52, height: 42)
            }
            .buttonStyle(.plain)
            .help("查看 SFMule App 运行日志 (logs/app.jsonl)")

            SettingsLink {
                VStack(spacing: 3) {
                    Image(systemName: "gearshape.fill").font(.system(size: 16))
                    Text("设置").font(InterfaceTypography.metadata)
                }
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 52, height: 44)
            }
            .buttonStyle(.plain)
            .help("设置 CLI 登录与权限 (⌘,)")
        }
        .padding(.vertical, 14)
        .frame(width: Self.railWidth)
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
                .frame(width: 54, height: 48)
                .background(selected ? Color.white.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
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
        .buttonStyle(.plain)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(store.activeWorkspace?.name ?? "SFMule")
                    .font(.headline).foregroundStyle(.white).lineLimit(1)
                if let ws = store.activeWorkspace {
                    Text(ws.repoPath != nil ? "\(ws.defaultBranch) · Git Workspace" : "本地工作区")
                        .font(InterfaceTypography.secondary).foregroundStyle(.white.opacity(0.72))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            Divider().overlay(Color.white.opacity(0.08))
            TextField("搜索频道与成员", text: $sidebarSearch)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12).padding(.vertical, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("频道").font(InterfaceTypography.secondary.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Button { addingChannel.toggle() } label: {
                            Image(systemName: "plus").font(.caption).foregroundStyle(.white.opacity(0.7))
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14).padding(.top, 10)

                    if addingChannel {
                        HStack(spacing: 6) {
                            TextField("频道名", text: $newChannelName)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit {
                                    let name = newChannelName; newChannelName = ""; addingChannel = false
                                    Task { await store.createChannel(name: name) }
                                }
                            Button("建") {
                                let name = newChannelName; newChannelName = ""; addingChannel = false
                                Task { await store.createChannel(name: name) }
                            }.buttonStyle(.borderedProminent).controlSize(.small)
                        }.padding(.horizontal, 12)
                    }

                    ForEach(filteredChannels) { ch in
                        let active = store.activeTab == .chat && store.selectedChannelID == ch.id
                        Button {
                            store.activeTab = .chat
                            Task { await store.selectChannel(ch.id) }
                        } label: {
                            HStack(spacing: 6) {
                                Text("#").foregroundStyle(.white.opacity(0.55))
                                Text(ch.name).font(InterfaceTypography.primary).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .foregroundStyle(active ? .white : .white.opacity(0.82))
                        }
                        .buttonStyle(InteractiveRowStyle(selected: active, selectedColor: Color(red: 0.25, green: 0.44, blue: 0.72), selectedOpacity: 0.45))
                        .padding(.horizontal, 8)
                    }

                    HStack {
                        Text("Agents").font(InterfaceTypography.secondary.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Button { store.showAddAgent = true } label: {
                            Image(systemName: "plus").font(.caption).foregroundStyle(.white.opacity(0.7))
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14).padding(.top, 14)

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
                                    Text(agent.displayName).font(InterfaceTypography.primary).lineLimit(1)
                                    Text("@\(agent.username) · \(state.status == .working ? state.activity : agent.role)")
                                        .font(InterfaceTypography.metadata).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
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
                .padding(.bottom, 12)
            }
        }
        .frame(width: Self.sidebarWidth)
        .background(Color(red: 0.13, green: 0.08, blue: 0.15))
    }

    @ViewBuilder
    private var mainArea: some View {
        switch store.activeTab {
        case .chat:
            VStack(spacing: 0) {
                HStack {
                    Text("# \(store.selectedChannel?.name ?? "general")").font(.headline)
                    if let topic = store.selectedChannel?.topic, !topic.isEmpty {
                        Text(topic).font(InterfaceTypography.secondary).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text("\(store.members.count) 位成员").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16))
                Divider().overlay(Color.white.opacity(0.08))
                TimelineView(
                    messages: store.channelMessages,
                    members: store.members,
                    hasMore: store.channelHasMore,
                    inThread: false,
                    activeThreadID: store.openThreadRoot?.id,
                    highlightMessageID: nil,
                    onLoadOlder: { await store.loadChannelMessages(before: store.channelMessages.first?.id) },
                    onReply: { msg in Task { await store.openThread(msg) } },
                    onCopyLink: { store.copyMessageLink($0) }
                )
                MessageComposerView(
                    placeholder: "在 #\(store.selectedChannel?.name ?? "general") 开启新话题（支持 @agent，Enter 发送 / Shift+Enter 换行）",
                    members: store.members,
                    quote: nil,
                    onClearQuote: {},
                    onPickFile: { store.copyAttachment(from: $0) },
                    onSend: { body, atts in await store.sendMessage(body: body, threadID: nil, replyToID: nil, attachments: atts) }
                )
            }
        case .mentions:
            MentionsInboxView(store: store)
        case .agents:
            AgentsWorkspaceView(store: store)
        }
    }

    private func threadDrawer(root: ChatMessage) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Thread #\(root.id)").font(.headline)
                Spacer()
                Button { store.openThreadRoot = nil } label: {
                    Image(systemName: "xmark").font(.callout)
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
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
            MessageComposerView(
                placeholder: "在 Thread #\(root.id) 回复（无需重复 @ 即可唤醒当前负责人）",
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
        .background(Color(red: 0.11, green: 0.12, blue: 0.14))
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
