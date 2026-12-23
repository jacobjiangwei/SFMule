import AppKit
import Foundation
import Observation

enum NavTab: String, CaseIterable {
    case chat
    case agents
}

enum InboxFilter: String, CaseIterable {
    case all, unread, mentions

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .unread: String(localized: "Unread")
        case .mentions: String(localized: "Mentions")
        }
    }
}

@Observable
@MainActor
final class AppStore {
    let paths: WorkspacePaths
    let db: ChatDatabase
    let appLog: AppLogStore
    let logStore: AgentLogFileStore
    let git: GitWorktreeManager
    let mcp: MCPBridgeHandler
    let server: LocalHTTPWebSocketServer
    let cliManager: CLIManager
    let secretStore: ProviderSecretStore
    let keepAwake: PowerKeepAwake
    let supervisor: AgentSupervisor

    var workspaces: [Workspace] = []
    var activeWorkspaceID: String?
    var channels: [Channel] = []
    var selectedChannelID: String?
    var members: [Member] = []
    var agentConfigs: [AgentConfig] = []
    var agentUsages: [String: AgentUsageSummary] = [:]
    var agentStates: [String: AgentLiveState] = [:]
    var autoRouteByThread: [Int64: IntentRouteDecision] = [:]
    var channelMessages: [ChatMessage] = []
    var channelHasMore = false
    var inboxThreads: [ThreadInboxItem] = []
    var inboxHasMore = false
    var inboxLimit = 80
    var inboxFilter: InboxFilter = .all
    var openThreadRoot: ChatMessage?
    var threadReplies: [ChatMessage] = []
    var threadHasMore = false
    private(set) var highlightedMessageID: Int64?
    var quoteTarget: ChatMessage?
    var showDiffInspector = true
    var inspectorTab: InspectorTab = .plan
    var inspectorAgentID: String?
    var activeThreadChangedFileCount = 0
    var composingNewThread = false
    var mentions: [MentionItem] = []
    var selectedAgentID: String?
    var selectedAgentSection: AgentWorkbenchSection = .activity
    var activeTab: NavTab = .chat
    var serverPort: UInt16 = 0
    var cliStatuses: [CLIHealthStatus] = []
    var customProviders: [CustomLLMProviderConfig] = []
    var customProviderKeyPresence: [String: Bool] = [:]
    var defaultProvider: CLIProviderKind = .copilot {
        didSet { UserDefaults.standard.set(defaultProvider.rawValue, forKey: "sfmule.defaultProvider") }
    }
    var defaultRuntimeChoice: AgentRuntimeChoice = .copilotCLI {
        didSet { UserDefaults.standard.set(defaultRuntimeChoice.rawValue, forKey: "sfmule.defaultRuntimeChoice") }
    }
    var defaultModel: String = AgentModelCatalog.defaultModel {
        didSet { UserDefaults.standard.set(defaultModel, forKey: "sfmule.defaultModel") }
    }
    var permissionMode: PermissionMode = .defaultMode {
        didSet {
            UserDefaults.standard.set(permissionMode.rawValue, forKey: "sfmule.permissionMode")
            Task {
                await supervisor.setPermissionMode(permissionMode)
                await mcp.setPermissionMode(permissionMode)
            }
        }
    }
    var statusBanner: String?
    var hasBootstrapped = false
    var showCreateWorkspace = false
    var forceOnboardingFromStep1 = false
    var showAddAgent = false
    var showAppLogs = false
    var pendingSetupWorkspaceID: String?
    private(set) var deletingWorkspaceID: String?
    private(set) var onboardingGeneration = 0
    private var workspaceCreationInProgress = false
    private var workspaceConfigurationEdits: Set<String> = []
    private var pendingDeepLink: URL?
    private struct PendingPermission {
        let agentID: String
        let window: NSWindow
        let alert: NSAlert
        let allowID: String?
        let rejectID: String
        let continuation: CheckedContinuation<String?, Never>
    }
    private var permissionQueue: [PendingPermission] = []
    private var activePermission: PendingPermission?
    private var permissionSheetObserver: NSObjectProtocol?
    private var stoppingAgents: Set<String> = []

    private var eventTask: Task<Void, Never>?
    private var highlightExpiryTask: Task<Void, Never>?

    init(paths: WorkspacePaths = WorkspacePaths(), secretStore: ProviderSecretStore = ProviderSecretStore()) {
        self.paths = paths
        let db = try! ChatDatabase(paths: paths)
        self.db = db
        let appLog = AppLogStore(paths: paths)
        self.appLog = appLog
        let logStore = AgentLogFileStore(paths: paths)
        self.logStore = logStore
        let git = GitWorktreeManager(db: db, paths: paths, appLog: appLog)
        self.git = git
        let mcp = MCPBridgeHandler(db: db, git: git, paths: paths)
        self.mcp = mcp
        self.server = LocalHTTPWebSocketServer(db: db, mcp: mcp, appLog: appLog)
        self.cliManager = CLIManager()
        self.secretStore = secretStore
        let keepAwake = PowerKeepAwake()
        self.keepAwake = keepAwake
        let copilot = CopilotCLIAdapter()
        let claude = ClaudeCodeAdapter()
        self.supervisor = AgentSupervisor(
            db: db, paths: paths, logStore: logStore, appLog: appLog, git: git,
            keepAwake: keepAwake, adapters: [.copilot: copilot, .claude: claude],
            secretStore: secretStore
        )
        if let saved = UserDefaults.standard.string(forKey: "sfmule.permissionMode"),
           let mode = PermissionMode(rawValue: saved) {
            self.permissionMode = mode
        }
        if let savedProv = UserDefaults.standard.string(forKey: "sfmule.defaultProvider"),
           let prov = CLIProviderKind(rawValue: savedProv) {
            self.defaultProvider = prov
        }
        if let savedChoice = UserDefaults.standard.string(forKey: "sfmule.defaultRuntimeChoice"),
           let choice = AgentRuntimeChoice(rawValue: savedChoice) {
            self.defaultRuntimeChoice = choice
            self.defaultProvider = choice.cliProvider
        } else {
            self.defaultRuntimeChoice = self.defaultProvider == .claude ? .claudeCLI : .copilotCLI
        }
        if let savedModel = UserDefaults.standard.string(forKey: "sfmule.defaultModel"), !savedModel.isEmpty {
            self.defaultModel = savedModel
        }
    }

    var activeWorkspace: Workspace? { workspaces.first(where: { $0.id == activeWorkspaceID }) }
    var hasConfiguredWorkspace: Bool { workspaces.contains(where: \.isConfigured) }
    var selectedChannel: Channel? { channels.first(where: { $0.id == selectedChannelID }) }
    var unreadMentionCount: Int { mentions.filter(\.unread).count }
    var unreadThreadCount: Int { inboxThreads.filter { $0.hasUnread || $0.hasUnreadMention }.count }
    var unreadMentionThreadCount: Int { inboxThreads.filter(\.hasUnreadMention).count }
    var agents: [Member] { members.filter { $0.kind == .agent } }
    var defaultCustomProvider: CustomLLMProviderConfig? { customProviders.first(where: \.isDefault) }

    func hasAPIKey(for providerID: String) -> Bool {
        customProviderKeyPresence[providerID] == true
    }

    func isCustomProviderReady(_ config: CustomLLMProviderConfig) -> Bool {
        guard config.hasValidEndpoint() else { return false }
        if config.offline || !config.preset.requiresAPIKey { return true }
        return hasAPIKey(for: config.id)
    }

    func isCLIReady(_ provider: CLIProviderKind, customProvider: CustomLLMProviderConfig? = nil) -> Bool {
        guard let status = cliStatuses.first(where: { $0.provider == provider }) else { return false }
        let effective = provider == .copilot ? (customProvider ?? defaultCustomProvider) : customProvider
        return status.isReady(
            with: effective,
            hasAPIKey: effective.map { hasAPIKey(for: $0.id) } ?? false
        )
    }

    func isRuntimeReady(_ choice: AgentRuntimeChoice, customProvider: CustomLLMProviderConfig? = nil) -> Bool {
        guard let status = cliStatuses.first(where: { $0.provider == choice.cliProvider }) else { return false }
        switch choice {
        case .copilotCLI, .claudeCLI:
            return status.isInstalled && status.isAuthenticated
        case .copilotBYOK:
            guard status.isInstalled, let provider = customProvider ?? defaultCustomProvider else { return false }
            return isCustomProviderReady(provider)
        }
    }

    var isDefaultRuntimeReady: Bool {
        isRuntimeReady(defaultRuntimeChoice)
    }

    func selectDefaultRuntimeChoice(_ choice: AgentRuntimeChoice) async {
        defaultRuntimeChoice = choice
        defaultProvider = choice.cliProvider
        switch choice {
        case .copilotCLI:
            if defaultCustomProvider != nil {
                await setDefaultCustomProvider(id: nil, syncRuntimeChoice: false)
            }
            if !AgentModelCatalog.contains(defaultModel, for: .copilotCLI) {
                defaultModel = AgentModelCatalog.defaultModel
            }
        case .claudeCLI:
            if defaultCustomProvider != nil {
                await setDefaultCustomProvider(id: nil, syncRuntimeChoice: false)
            }
            if !AgentModelCatalog.contains(defaultModel, for: .claudeCLI) {
                defaultModel = AgentModelCatalog.defaultClaudeModel
            }
        case .copilotBYOK:
            if defaultCustomProvider == nil {
                let candidate = customProviders.first(where: { isCustomProviderReady($0) }) ?? customProviders.first
                if let candidate {
                    await setDefaultCustomProvider(id: candidate.id, syncRuntimeChoice: false)
                }
            }
        }
    }

    func runtimeChoice(for config: AgentConfig) -> AgentRuntimeChoice {
        AgentRuntimeChoice.resolve(
            provider: config.provider,
            customProviderID: config.customProviderID,
            hasDefaultCustomProvider: defaultCustomProvider != nil
        )
    }

    func runtimeSummary(for config: AgentConfig) -> String {
        let choice = runtimeChoice(for: config)
        switch choice {
        case .copilotCLI:
            return "Copilot CLI · \(config.model)"
        case .claudeCLI:
            return "Claude CLI · \(config.model)"
        case .copilotBYOK:
            let trimmed = config.customProviderID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let bound = trimmed.isEmpty
                ? defaultCustomProvider
                : customProviders.first(where: { $0.id == trimmed })
            if let bound {
                let model = bound.trimmedWireModel.isEmpty ? config.model : bound.trimmedWireModel
                return "Copilot CLI + BYOK (\(bound.name)) · \(model)"
            }
            return "Copilot CLI + BYOK · \(config.model)"
        }
    }

    func customProviderBindingLabel(for customProviderID: String?) -> String {
        let trimmed = customProviderID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed == CustomLLMProviderConfig.nativeSentinel {
            return "原生 CLI 认证"
        }
        if trimmed.isEmpty {
            if let def = defaultCustomProvider {
                return "默认 BYOK：\(def.name)"
            }
            return "原生 CLI 认证"
        }
        if let found = customProviders.first(where: { $0.id == trimmed }) {
            return "BYOK：\(found.name)"
        }
        return "BYOK（已删除）"
    }

    func bootstrap() async {
        do {
            let preferred = UInt16(ProcessInfo.processInfo.environment["SFMULE_PORT"] ?? "") ?? 4175
            let port = try await server.start(preferredPort: preferred)
            serverPort = port
            await supervisor.configure(port: port, permissionMode: permissionMode)
            await mcp.setPermissionMode(permissionMode)
            await mcp.setOnMessagePosted { [supervisor] msg in
                Task { await supervisor.handleIncomingMessage(msg) }
            }
            await mcp.setOnWorktreeMilestone { [supervisor] threadID in
                Task { await supervisor.resetThreadStreak(threadID) }
            }
            await supervisor.setStateHandler { [weak self] agentID, state in
                Task { @MainActor [weak self] in self?.agentStates[agentID] = state }
            }
            await supervisor.setPermissionHandler { [weak self] agentID, request in
                await self?.presentPermission(agentID: agentID, request: request)
            }
            await supervisor.setAutoRouteHandler { [weak self] threadID, decision in
                Task { @MainActor [weak self] in self?.autoRouteByThread[threadID] = decision }
            }
            startEventSubscription()
            await refreshCustomProviders()
            workspaces = try await db.listWorkspaces()
            if let first = workspaces.first { await switchWorkspace(first.id) }
            hasBootstrapped = true
            if let pendingDeepLink {
                self.pendingDeepLink = nil
                await openDeepLink(pendingDeepLink)
            }

            Task { await self.refreshCLIStatuses() }
        } catch {
            hasBootstrapped = true
            statusBanner = String(localized: "Could not start SFMule: \(error.localizedDescription)")
        }
    }

    private func presentPermission(agentID: String, request: AgentPermissionRequest) async -> String? {
        guard !stoppingAgents.contains(agentID) else { return nil }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && !$0.isSheet }) else { return nil }
        let alert = NSAlert()
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        let name = members.first(where: { $0.id == agentID })?.displayName ?? agentID
        alert.messageText = String(localized: "\(name) requests permission")
        alert.informativeText = request.title
        alert.alertStyle = .warning
        let detail = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 150))
        detail.isEditable = false
        detail.isSelectable = true
        detail.string = request.detail.isEmpty ? request.title : request.detail
        let scroll = NSScrollView(frame: detail.frame)
        scroll.documentView = detail
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        let allow = request.options.first(where: { $0.kind == "allow_once" })
        let reject = request.options.first(where: { $0.kind == "reject_once" })
        guard let reject else { return nil }
        if allow != nil { alert.addButton(withTitle: String(localized: "Allow once")) }
        alert.addButton(withTitle: String(localized: "Deny"))
        return await withCheckedContinuation { continuation in
            permissionQueue.append(PendingPermission(
                agentID: agentID, window: window, alert: alert,
                allowID: allow?.id, rejectID: reject.id, continuation: continuation
            ))
            showNextPermission()
        }
    }

    private func showNextPermission() {
        guard activePermission == nil, !permissionQueue.isEmpty else { return }
        if permissionQueue[0].window.attachedSheet != nil {
            if permissionSheetObserver == nil {
                permissionSheetObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didEndSheetNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.showNextPermission() }
                }
            }
            return
        }
        if let observer = permissionSheetObserver {
            NotificationCenter.default.removeObserver(observer)
            permissionSheetObserver = nil
        }
        let pending = permissionQueue.removeFirst()
        activePermission = pending
        pending.alert.beginSheetModal(for: pending.window) { [weak self] response in
            guard let self else {
                pending.continuation.resume(returning: nil)
                return
            }
            self.activePermission = nil
            pending.continuation.resume(returning: response == .alertFirstButtonReturn && pending.allowID != nil
                ? pending.allowID : pending.rejectID)
            self.showNextPermission()
        }
    }

    func stopAgent(_ agentID: String) async {
        stoppingAgents.insert(agentID)
        defer { stoppingAgents.remove(agentID) }
        let cancelled = permissionQueue.filter { $0.agentID == agentID }
        permissionQueue.removeAll { $0.agentID == agentID }
        if permissionQueue.isEmpty, let observer = permissionSheetObserver {
            NotificationCenter.default.removeObserver(observer)
            permissionSheetObserver = nil
        }
        for request in cancelled { request.continuation.resume(returning: nil) }
        if let active = activePermission, active.agentID == agentID {
            active.window.endSheet(active.alert.window, returnCode: .alertSecondButtonReturn)
        }
        await supervisor.stopAgent(agentID)
    }

    func createGitWorkspace(gitURL: String, name: String, onProgress: @escaping @Sendable (GitCloneProgress) -> Void = { _ in }) async throws -> Workspace {
        guard deletingWorkspaceID == nil, !workspaceCreationInProgress else {
            throw StoreError.invalid(String(localized: "Wait for the current workspace operation to finish."))
        }
        workspaceCreationInProgress = true
        defer { workspaceCreationInProgress = false }
        let ws = try await git.createWorkspaceWithClone(gitURL: gitURL, explicitName: name, onProgress: onProgress)
        workspaces = try await db.listWorkspaces()
        pendingSetupWorkspaceID = ws.id
        return ws
    }

    func createLocalFolderWorkspace(folderPath: String, name: String) async throws -> Workspace {
        guard deletingWorkspaceID == nil, !workspaceCreationInProgress else {
            throw StoreError.invalid(String(localized: "Wait for the current workspace operation to finish."))
        }
        workspaceCreationInProgress = true
        defer { workspaceCreationInProgress = false }
        let ws = try await git.createLocalFolderWorkspace(folderPath: folderPath, explicitName: name)
        workspaces = try await db.listWorkspaces()
        pendingSetupWorkspaceID = ws.id
        return ws
    }

    func beginWorkspaceConfiguration(_ id: String) throws {
        guard deletingWorkspaceID != id, workspaces.contains(where: { $0.id == id }),
              workspaceConfigurationEdits.insert(id).inserted else {
            throw StoreError.invalid(String(localized: "The workspace does not exist or is being configured. Try again later."))
        }
    }

    func endWorkspaceConfiguration(_ id: String) {
        workspaceConfigurationEdits.remove(id)
    }

    func deleteWorkspace(_ id: String) async throws {
        guard deletingWorkspaceID == nil, !workspaceCreationInProgress, !workspaceConfigurationEdits.contains(id) else {
            throw StoreError.invalid(String(localized: "Wait for the current workspace operation to finish."))
        }
        deletingWorkspaceID = id
        defer { deletingWorkspaceID = nil }
        let removedAgents = try await db.listAgentConfigs(workspaceID: id)
        try await supervisor.deleteWorkspace(id: id)
        workspaces.removeAll { $0.id == id }
        for config in removedAgents { agentStates.removeValue(forKey: config.memberID) }
        if pendingSetupWorkspaceID == id { pendingSetupWorkspaceID = nil; dismissOnboarding() }
        if activeWorkspaceID == id || workspaces.isEmpty {
            activeWorkspaceID = nil
            selectedChannelID = nil
            selectedAgentID = nil
            openThreadRoot = nil
            setMessageHighlight(nil)
            quoteTarget = nil
            channels = []; members = []; agentConfigs = []; agentUsages = [:]; mentions = []
            channelMessages = []; threadReplies = []; channelHasMore = false; threadHasMore = false
            inboxThreads = []; inboxHasMore = false
            showAddAgent = false
            statusBanner = nil
            activeTab = .chat
            if let next = workspaces.first(where: \.isConfigured) ?? workspaces.first {
                await switchWorkspace(next.id)
            } else {
                relaunchFullOnboarding()
            }
        }
    }

    func finishWorkspaceSetup(
        workspaceID: String, presetIDs: [String], customModels: [String: String],
        plugins: [String: Set<String>], skills: [String: String],
        repositorySkills: [String: [GitHubSkill]], instructions: [String: String],
        onRepositorySkillsInstalled: (String) -> Void
    ) async throws {
        try beginWorkspaceConfiguration(workspaceID)
        defer { endWorkspaceConfiguration(workspaceID) }
        let extensions = AgentExtensions(paths: paths)
        let catalog = plugins.values.contains(where: { !$0.isEmpty })
            ? try await extensions.browsePlugins(query: "") : []
        for pid in presetIDs {
            let model = customModels[pid] ?? defaultModel
            let existing = try await db.listAgentConfigs(workspaceID: workspaceID).first(where: { $0.presetID == pid })
            let id: String
            if let existing { id = existing.memberID }
            else {
                let initialCustomProviderID: String? = switch defaultRuntimeChoice {
                case .copilotCLI, .claudeCLI:
                    CustomLLMProviderConfig.nativeSentinel
                case .copilotBYOK:
                    defaultCustomProvider?.id
                }
                let (member, _) = try await db.createAgent(
                    workspaceID: workspaceID, presetID: pid,
                    username: "", displayName: "",
                    provider: defaultRuntimeChoice.cliProvider, model: model, instruction: instructions[pid] ?? "",
                    customProviderID: initialCustomProviderID
                )
                id = member.id
            }
            let installed = extensions.installedPlugins(workspaceID: workspaceID, agentID: id)
            for name in (plugins[pid] ?? []).sorted() where !installed.contains(where: { $0.name == name }) {
                guard let plugin = catalog.first(where: { $0.id == name }) else {
                    throw StoreError.invalid(String(localized: "The plugin \(name) is not in the official catalog."))
                }
                try await extensions.installPlugin(plugin, workspaceID: workspaceID, agentID: id)
            }
            if let source = skills[pid], !source.isEmpty {
                try await extensions.importSkill(source, workspaceID: workspaceID, agentID: id)
            }
            if let selected = repositorySkills[pid], !selected.isEmpty {
                try await extensions.installRepositorySkills(selected, workspaceID: workspaceID, agentID: id)
                onRepositorySkillsInstalled(pid)
            }
        }
        pendingSetupWorkspaceID = nil
        forceOnboardingFromStep1 = false
        showCreateWorkspace = false
        await switchWorkspace(workspaceID)
    }

    func provisionWorktree(for root: ChatMessage) async throws {
        guard let ws = activeWorkspace, ws.usesWorktrees else { return }
        _ = try await git.ensureThreadWorktree(workspace: ws, channelID: root.channelID, threadID: root.id, title: root.body)
    }

    func switchWorkspace(_ workspaceID: String) async {
        guard deletingWorkspaceID != workspaceID, workspaces.contains(where: { $0.id == workspaceID }) else { return }
        if activeWorkspaceID != workspaceID {
            agentUsages = [:]
            autoRouteByThread = [:]
        }
        activeWorkspaceID = workspaceID
        openThreadRoot = nil
        setMessageHighlight(nil)
        threadReplies = []
        quoteTarget = nil
        inboxLimit = 80
        composingNewThread = false
        do {
            let loadedChannels = try await db.listChannels(workspaceID: workspaceID)
            let loadedMembers = try await db.listMembers(workspaceID: workspaceID)
            let loadedConfigs = try await db.listAgentConfigs(workspaceID: workspaceID)
            guard activeWorkspaceID == workspaceID else { return }
            channels = loadedChannels; members = loadedMembers; agentConfigs = loadedConfigs
            selectedAgentID = nil
            selectedChannelID = loadedChannels.first(where: { $0.name == "general" })?.id ?? loadedChannels.first?.id
            await refreshInbox(workspaceID: workspaceID)
            if let firstThread = inboxThreads.first {
                await openThread(firstThread.root)
            }
            await refreshAgentUsages(workspaceID: workspaceID)
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func refreshInbox(workspaceID: String? = nil) async {
        guard let wsID = workspaceID ?? activeWorkspaceID else { return }
        do {
            let page = try await db.listWorkspaceThreads(workspaceID: wsID, memberID: ChatDatabase.localHumanID, limit: inboxLimit)
            let loadedMentions = try await db.listMentions(memberID: ChatDatabase.localHumanID, workspaceID: wsID)
            guard activeWorkspaceID == wsID else { return }
            inboxThreads = page.threads
            inboxHasMore = page.hasMore
            mentions = loadedMentions
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    func loadMoreInboxThreads() async {
        inboxLimit += 60
        await refreshInbox()
    }

    func setThreadRead(_ threadID: Int64, read: Bool) async {
        guard let wsID = activeWorkspaceID else { return }
        do {
            try await db.setThreadRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID, threadID: threadID, read: read)
            await refreshInbox(workspaceID: wsID)
        } catch { statusBanner = error.localizedDescription }
    }

    func markAllThreadsRead() async {
        guard let wsID = activeWorkspaceID else { return }
        do {
            try await db.markAllThreadsRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID)
            await refreshInbox(workspaceID: wsID)
        } catch { statusBanner = error.localizedDescription }
    }

    func openThreadMarkdownInFinder(threadID: Int64) async {
        guard let wsID = activeWorkspaceID, let root = openThreadRoot ?? inboxThreads.first(where: { $0.id == threadID })?.root else { return }
        if let proj = try? await db.syncThreadDocument(workspaceID: wsID, channelID: root.channelID, threadID: threadID) {
            revealInFinder(proj.url.path)
        } else {
            revealInFinder(paths.threadMarkdownURL(wsID, threadID: threadID).path)
        }
    }

    func selectChannel(_ channelID: String) async {
        selectedChannelID = channelID
        await refreshInbox()
    }

    func startNewThread() {
        activeTab = .chat
        composingNewThread = true
        openThreadRoot = nil
        setMessageHighlight(nil)
        threadReplies = []
        quoteTarget = nil
        activeThreadChangedFileCount = 0
    }

    func inspectAgentInRightPane(_ agentID: String) {
        inspectorAgentID = agentID
        inspectorTab = .runtime
        showDiffInspector = true
    }

    func selectWorkspace(_ workspaceID: String, tab: NavTab) async {
        if activeWorkspaceID != workspaceID {
            await switchWorkspace(workspaceID)
        }
        activeTab = tab
        if tab == .agents {
            if selectedAgentID == nil || !agents.contains(where: { $0.id == selectedAgentID }) {
                selectedAgentID = agents.first?.id
            }
        }
    }

    func openAgentConfiguration(_ agentID: String, section: AgentWorkbenchSection = .activity) {
        selectedAgentID = agentID
        selectedAgentSection = section
        activeTab = .agents
    }

    func loadChannelMessages(before: Int64?) async {
        guard let chID = selectedChannelID else { return }
        do {
            let page = try await db.listMessages(channelID: chID, threadID: nil, before: before ?? Int64.max, limit: 50)
            guard selectedChannelID == chID else { return }
            if before == nil { channelMessages = page.messages }
            else { channelMessages = page.messages + channelMessages }
            channelHasMore = page.hasMore
        } catch { statusBanner = error.localizedDescription }
    }

    func openThread(_ root: ChatMessage, focusing messageID: Int64? = nil) async {
        let changed = openThreadRoot?.id != root.id
        if changed {
            threadReplies = []
            threadHasMore = false
            if activeWorkspace?.isLocalFolder != true { activeThreadChangedFileCount = 0 }
        }
        selectedChannelID = root.channelID
        composingNewThread = false
        openThreadRoot = root
        setMessageHighlight(nil)
        quoteTarget = nil
        var hadUnread = false
        let idx = inboxThreads.firstIndex(where: { $0.id == root.id })
        if let idx {
            hadUnread = inboxThreads[idx].hasUnread || inboxThreads[idx].hasUnreadMention
            inboxThreads[idx].hasUnread = false
            inboxThreads[idx].hasUnreadMention = false
        }
        await loadThreadReplies(before: nil)
        guard openThreadRoot?.id == root.id else { return }
        if let messageID { await focusMessage(messageID, in: root) }
        guard openThreadRoot?.id == root.id else { return }
        if let wsID = activeWorkspaceID {
            if hadUnread || idx == nil {
                try? await db.setThreadRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID, threadID: root.id, read: true)
            }
            if !FileManager.default.fileExists(atPath: paths.threadMarkdownURL(wsID, threadID: root.id).path) {
                Task { [db] in
                    _ = try? await db.syncThreadDocument(workspaceID: wsID, channelID: root.channelID, threadID: root.id)
                }
            }
        }
    }

    func openMentionThread(_ root: ChatMessage) async {
        guard let workspaceID = activeWorkspaceID else { return }
        do {
            let target = try await db.preferredMentionMessageID(thread: root, memberID: ChatDatabase.localHumanID)
            guard activeWorkspaceID == workspaceID else { return }
            await openThread(root, focusing: target)
        } catch { statusBanner = error.localizedDescription }
    }

    private func focusMessage(_ messageID: Int64, in root: ChatMessage) async {
        if messageID != root.id {
            while openThreadRoot?.id == root.id, threadHasMore,
                  let first = threadReplies.first?.id, messageID < first {
                await loadThreadReplies(before: first)
                guard threadReplies.first?.id != first else { break }
            }
        }
        guard openThreadRoot?.id == root.id else { return }
        if messageID == root.id || threadReplies.contains(where: { $0.id == messageID }) {
            setMessageHighlight(messageID)
        } else {
            statusBanner = String(localized: "Could not locate the message. Try again.")
        }
    }

    private func setMessageHighlight(_ messageID: Int64?) {
        highlightExpiryTask?.cancel()
        highlightedMessageID = messageID
        highlightExpiryTask = nil
        guard messageID != nil else { return }
        highlightExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.setMessageHighlight(nil)
        }
    }

    func markAllMentionsRead() async {
        guard let wsID = activeWorkspaceID else { return }
        do {
            try await db.markAllMentionsRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID)
            let loaded = try await db.listMentions(memberID: ChatDatabase.localHumanID, workspaceID: wsID)
            if activeWorkspaceID == wsID { mentions = loaded }
        } catch { statusBanner = error.localizedDescription }
    }

    func setMentionRead(_ item: MentionItem, read: Bool) async {
        guard let wsID = activeWorkspaceID else { return }
        do {
            try await db.setMentionRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID,
                                        messageID: item.message.id, read: read)
            let loaded = try await db.listMentions(memberID: ChatDatabase.localHumanID, workspaceID: wsID)
            if activeWorkspaceID == wsID { mentions = loaded }
        } catch { statusBanner = error.localizedDescription }
    }

    func updateMyDisplayName(_ name: String) async {
        guard let wsID = activeWorkspaceID else { return }
        do {
            try await db.updateLocalHumanDisplayName(name)
            members = try await db.listMembers(workspaceID: wsID)
        } catch { statusBanner = error.localizedDescription }
    }

    func copyMessageLink(_ message: ChatMessage) {
        guard let workspaceID = activeWorkspaceID else { return }
        guard let url = ChatMessageLink(workspaceID: workspaceID, message: message).url else {
            statusBanner = String(localized: "Could not create a thread link."); return
        }
        NSPasteboard.general.clearContents()
        if !NSPasteboard.general.setString(url.absoluteString, forType: .string) {
            statusBanner = String(localized: "Could not copy the message link.")
        }
    }

    func openDeepLink(_ url: URL) async {
        guard hasBootstrapped else { pendingDeepLink = url; return }
        guard let link = ChatMessageLink(url: url) else {
            statusBanner = String(localized: "The thread link is invalid or its workspace does not exist."); return
        }
        let (wsID, chID, rootID) = (link.workspaceID, link.channelID, link.threadID)
        guard
              workspaces.contains(where: { $0.id == wsID }) else {
            statusBanner = String(localized: "The thread link is invalid or its workspace does not exist."); return
        }
        if activeWorkspaceID != wsID { await switchWorkspace(wsID) }
        guard channels.contains(where: { $0.id == chID }),
              let root = try? await db.getMessage(id: rootID),
              root.channelID == chID, root.threadID == nil else {
            statusBanner = String(localized: "This thread was deleted or does not belong to this workspace."); return
        }
        activeTab = .chat
        if selectedChannelID != chID { await selectChannel(chID) }
        let messageID = link.messageID
        guard let target = try? await db.getMessage(id: messageID),
              target.channelID == chID, target.id == rootID || target.threadID == rootID else {
            statusBanner = String(localized: "This message was deleted or does not belong to this thread."); return
        }
        await openThread(root, focusing: messageID)
    }

    func loadThreadReplies(before: Int64?) async {
        guard let root = openThreadRoot else { return }
        do {
            let page = try await db.listMessages(channelID: root.channelID, threadID: root.id, before: before ?? Int64.max, limit: 50)
            guard openThreadRoot?.id == root.id else { return }
            if before == nil { threadReplies = page.messages }
            else { threadReplies = page.messages + threadReplies }
            threadHasMore = page.hasMore
        } catch { statusBanner = error.localizedDescription }
    }

    @discardableResult
    func sendMessage(body: String, threadID: Int64?, replyToID: Int64?, attachments: [MessageAttachment]) async -> Bool {
        let chID: String
        if let tid = threadID, let root = openThreadRoot, root.id == tid {
            chID = root.channelID
        } else if let current = selectedChannelID ?? channels.first?.id {
            chID = current
        } else {
            statusBanner = String(localized: "The workspace is not ready yet."); return false
        }
        do {
            let msg = try await db.postMessage(
                channelID: chID, threadID: threadID, replyToID: replyToID,
                authorID: ChatDatabase.localHumanID, body: body, attachments: attachments
            )
            quoteTarget = nil
            if threadID == nil {
                if let ws = activeWorkspace, ws.usesWorktrees {
                    Task { _ = try? await self.git.ensureThreadWorktree(workspace: ws, channelID: msg.channelID, threadID: msg.id, title: msg.body) }
                }
                await openThread(msg)
            } else if let wsID = activeWorkspaceID {
                try? await db.setThreadRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID, threadID: threadID!, read: true)
                await refreshInbox(workspaceID: wsID)
            }
            Task { await supervisor.handleIncomingMessage(msg) }
            return true
        } catch { statusBanner = error.localizedDescription; return false }
    }

    func createChannel(name: String) async {
        guard let wsID = activeWorkspaceID else { return }
        do {
            let ch = try await db.createChannel(workspaceID: wsID, name: name)
            channels = try await db.listChannels(workspaceID: wsID)
            await selectChannel(ch.id)
        } catch { statusBanner = error.localizedDescription }
    }

    @discardableResult
    func addAgent(presetID: String?, customRole: String = "", username: String, displayName: String, provider: CLIProviderKind, model: String, instruction: String, customProviderID: String? = nil) async -> String? {
        guard let wsID = activeWorkspaceID else { return nil }
        do {
            let (member, _) = try await db.createAgent(
                workspaceID: wsID, presetID: presetID, customRole: customRole, username: username,
                displayName: displayName, provider: provider, model: model, instruction: instruction,
                customProviderID: customProviderID
            )
            members = try await db.listMembers(workspaceID: wsID)
            agentConfigs = try await db.listAgentConfigs(workspaceID: wsID)
            selectedAgentID = member.id
            return member.id
        } catch { statusBanner = error.localizedDescription; return nil }
    }

    func saveAgentConfig(_ config: AgentConfig) async {
        do {
            try await db.updateAgentConfig(config)
            if let wsID = activeWorkspaceID { agentConfigs = try await db.listAgentConfigs(workspaceID: wsID) }
        } catch { statusBanner = error.localizedDescription }
    }

    func copyAttachment(from sourceURL: URL) -> MessageAttachment? {
        guard let wsID = activeWorkspaceID, deletingWorkspaceID != wsID else { return nil }
        do {
            try paths.ensureWorkspaceDirs(wsID, includeWorktrees: activeWorkspace?.usesWorktrees ?? true)
            let id = "att-\(UUID().uuidString.prefix(12).lowercased())"
            let ext = sourceURL.pathExtension.isEmpty ? "bin" : sourceURL.pathExtension.lowercased()
            let dest = paths.uploadsDir(wsID).appendingPathComponent("\(id).\(ext)")
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
            let mime = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "gif": "image/gif"][ext] ?? "application/octet-stream"
            return MessageAttachment(id: id, name: sourceURL.lastPathComponent, mimeType: mime, size: size, localPath: dest.path)
        } catch {
            statusBanner = String(localized: "Could not copy the attachment: \(error.localizedDescription)")
            return nil
        }
    }

    func relaunchFullOnboarding() {
        pendingSetupWorkspaceID = nil
        forceOnboardingFromStep1 = true
        showCreateWorkspace = true
        onboardingGeneration += 1
    }

    func dismissOnboarding() {
        forceOnboardingFromStep1 = false
        showCreateWorkspace = false
    }
    func refreshCLIStatuses() async { cliStatuses = await cliManager.checkAll() }
    func launchCLILogin(_ provider: CLIProviderKind) async { await cliManager.launchOfficialLogin(provider: provider) }
    func launchCLIInstall(_ provider: CLIProviderKind) async { await cliManager.launchOfficialInstall(provider: provider) }

    func refreshCustomProviders() async {
        do {
            let loaded = try await db.listCustomProviders()
            var presence: [String: Bool] = [:]
            for provider in loaded {
                presence[provider.id] = (try? secretStore.hasAPIKey(for: provider.id)) ?? false
            }
            customProviders = loaded
            customProviderKeyPresence = presence
            if UserDefaults.standard.string(forKey: "sfmule.defaultRuntimeChoice") == nil {
                if defaultProvider == .claude {
                    defaultRuntimeChoice = .claudeCLI
                } else if loaded.contains(where: \.isDefault) {
                    defaultRuntimeChoice = .copilotBYOK
                } else {
                    defaultRuntimeChoice = .copilotCLI
                }
            }
        } catch {
            statusBanner = "读取自定义 Provider 失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func saveCustomProvider(_ config: CustomLLMProviderConfig, apiKey: String?, clearAPIKey: Bool = false) async throws -> CustomLLMProviderConfig {
        let saved = try await db.upsertCustomProvider(config)
        if clearAPIKey {
            try secretStore.deleteAPIKey(for: saved.id)
        } else if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try secretStore.saveAPIKey(trimmed, for: saved.id)
            }
        }
        await refreshCustomProviders()
        if saved.isDefault {
            defaultRuntimeChoice = .copilotBYOK
            defaultProvider = .copilot
        }
        return saved
    }

    func setDefaultCustomProvider(id: String?, syncRuntimeChoice: Bool = true) async {
        do {
            try await db.setDefaultCustomProvider(id: id)
            await refreshCustomProviders()
            if syncRuntimeChoice {
                if let id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    defaultRuntimeChoice = .copilotBYOK
                    defaultProvider = .copilot
                } else if defaultRuntimeChoice == .copilotBYOK {
                    defaultRuntimeChoice = .copilotCLI
                    defaultProvider = .copilot
                }
            }
        } catch {
            statusBanner = "更新默认 BYOK 失败：\(error.localizedDescription)"
        }
    }

    func deleteCustomProvider(id: String) async {
        do {
            try await db.deleteCustomProvider(id: id)
            try? secretStore.deleteAPIKey(for: id)
            await refreshCustomProviders()
            if let wsID = activeWorkspaceID {
                agentConfigs = try await db.listAgentConfigs(workspaceID: wsID)
            }
        } catch {
            statusBanner = "删除自定义 Provider 失败：\(error.localizedDescription)"
        }
    }

    nonisolated struct RevealResolution: Equatable, Sendable {
        let path: String
        let fallbackNotice: String?
    }

    nonisolated static func workspaceRevealPath(
        for workspace: Workspace,
        fileManager: FileManager = .default
    ) -> String {
        if let workingDir = workspace.workingDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !workingDir.isEmpty {
            if fileManager.fileExists(atPath: workingDir) {
                return workingDir
            }
            let root = workspace.rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !root.isEmpty, fileManager.fileExists(atPath: root) {
                return root
            }
            return workingDir
        }
        return workspace.rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func threadRevealResolution(
        for root: ChatMessage,
        in workspace: Workspace,
        fileManager: FileManager = .default
    ) -> RevealResolution {
        if workspace.usesWorktrees {
            if let wt = root.worktree {
                let wtPath = wt.worktreePath.trimmingCharacters(in: .whitespacesAndNewlines)
                if !wtPath.isEmpty, fileManager.fileExists(atPath: wtPath) {
                    return RevealResolution(path: wtPath, fallbackNotice: nil)
                }
                let fallback = workspaceRevealPath(for: workspace, fileManager: fileManager)
                return RevealResolution(
                    path: fallback,
                    fallbackNotice: String(localized: "Thread worktree folder was not found on disk. Revealed workspace folder instead.")
                )
            }
            let fallback = workspaceRevealPath(for: workspace, fileManager: fileManager)
            return RevealResolution(
                path: fallback,
                fallbackNotice: String(localized: "Thread worktree has not been created yet. Revealed workspace folder instead.")
            )
        }
        return RevealResolution(path: workspaceRevealPath(for: workspace, fileManager: fileManager), fallbackNotice: nil)
    }

    func workspaceRevealPath(for workspace: Workspace, fileManager: FileManager = .default) -> String {
        Self.workspaceRevealPath(for: workspace, fileManager: fileManager)
    }

    func threadRevealPath(for root: ChatMessage, in workspace: Workspace? = nil, fileManager: FileManager = .default) -> String {
        guard let ws = workspace ?? activeWorkspace else { return "" }
        return Self.threadRevealResolution(for: root, in: ws, fileManager: fileManager).path
    }

    @discardableResult
    func revealWorkspaceInFinder(
        _ workspace: Workspace? = nil,
        fileManager: FileManager = .default,
        activate: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    ) -> Bool {
        guard let ws = workspace ?? activeWorkspace else {
            statusBanner = String(localized: "No active workspace to reveal in Finder.")
            return false
        }
        let path = Self.workspaceRevealPath(for: ws, fileManager: fileManager)
        return revealInFinder(path, fileManager: fileManager, activate: activate)
    }

    @discardableResult
    func revealThreadInFinder(
        _ root: ChatMessage,
        in workspace: Workspace? = nil,
        fileManager: FileManager = .default,
        activate: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    ) -> Bool {
        guard let ws = workspace ?? activeWorkspace else {
            statusBanner = String(localized: "No active workspace to reveal in Finder.")
            return false
        }
        let resolution = Self.threadRevealResolution(for: root, in: ws, fileManager: fileManager)
        return revealInFinder(resolution.path, fallbackNotice: resolution.fallbackNotice, fileManager: fileManager, activate: activate)
    }

    @discardableResult
    func revealInFinder(
        _ path: String,
        fallbackNotice: String? = nil,
        fileManager: FileManager = .default,
        activate: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    ) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, fileManager.fileExists(atPath: trimmed) else {
            statusBanner = trimmed.isEmpty
                ? String(localized: "Folder path is not available.")
                : String(localized: "Folder not found in Finder: \(trimmed)")
            return false
        }
        activate([URL(fileURLWithPath: trimmed)])
        if let fallbackNotice {
            statusBanner = fallbackNotice
        }
        return true
    }

    private func startEventSubscription() {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.db.subscribeEvents()
            for await event in stream {
                if Task.isCancelled { break }
                await self.applyEvent(event)
            }
        }
    }

    func inboxItem(for threadID: Int64) -> ThreadInboxItem? {
        inboxThreads.first(where: { $0.id == threadID })
    }

    func subThreads(of parentThreadID: Int64) -> [ThreadInboxItem] {
        inboxThreads
            .filter { $0.parentThreadID == parentThreadID }
            .sorted { $0.id < $1.id }
    }

    func parentThread(of threadID: Int64) -> ThreadInboxItem? {
        guard let parentID = inboxItem(for: threadID)?.parentThreadID else { return nil }
        return inboxItem(for: parentID)
    }

    func toggleThreadCompleted(_ threadID: Int64) async {
        guard let wsID = activeWorkspaceID else { return }
        let currentlyDone = inboxItem(for: threadID)?.isCompleted ?? false
        do {
            _ = try await db.setThreadCompleted(threadID: threadID, workspaceID: wsID, completed: !currentlyDone)
            await refreshInbox(workspaceID: wsID)
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    @discardableResult
    func createSubThread(parentThreadID: Int64, title: String, detail: String = "") async -> ChatMessage? {
        guard let wsID = activeWorkspaceID else { return nil }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let chID = inboxItem(for: parentThreadID)?.root.channelID
            ?? selectedChannelID
            ?? channels.first?.id
        guard let chID else { return nil }
        do {
            let root = try await db.postMessage(
                channelID: chID, threadID: nil, replyToID: nil,
                authorID: ChatDatabase.localHumanID, body: trimmedTitle
            )
            _ = try await db.setThreadParent(threadID: root.id, workspaceID: wsID, parentThreadID: parentThreadID)
            if let ws = activeWorkspace, ws.usesWorktrees {
                Task { _ = try? await self.git.ensureThreadWorktree(workspace: ws, channelID: chID, threadID: root.id, title: trimmedTitle) }
            }
            let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDetail.isEmpty {
                let reply = try await db.postMessage(
                    channelID: chID, threadID: root.id, replyToID: root.id,
                    authorID: ChatDatabase.localHumanID, body: trimmedDetail
                )
                Task { await supervisor.handleIncomingMessage(reply) }
            } else {
                Task { await supervisor.handleIncomingMessage(root) }
            }
            await refreshInbox(workspaceID: wsID)
            return root
        } catch {
            statusBanner = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func saveThreadPlan(threadID: Int64, markdown: String) async -> URL? {
        guard let wsID = activeWorkspaceID else { return nil }
        do {
            try paths.ensureWorkspaceDirs(wsID, includeWorktrees: false)
            let url = paths.threadPlanURL(wsID, threadID: threadID)
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            _ = try await db.setThreadPlanPath(threadID: threadID, workspaceID: wsID, planFilePath: url.path)
            await refreshInbox(workspaceID: wsID)
            return url
        } catch {
            statusBanner = error.localizedDescription
            return nil
        }
    }

    private func applyEvent(_ event: StoredEvent) async {
        guard event.workspaceID == nil || event.workspaceID == activeWorkspaceID else { return }
        if event.type == "message.created",
           let msg = SQLValue.decodeJSON(event.payloadJSON, as: ChatMessage?.self, fallback: nil) {
            let rootID = msg.threadID ?? msg.id
            if let tid = msg.threadID {
                if openThreadRoot?.id == tid && !threadReplies.contains(where: { $0.id == msg.id }) {
                    threadReplies.append(msg)
                }
                if let updatedRoot = try? await db.getMessage(id: tid) {
                    if openThreadRoot?.id == tid { openThreadRoot = updatedRoot }
                }
            }
            if let wsID = activeWorkspaceID {
                if activeTab == .chat && openThreadRoot?.id == rootID {
                    try? await db.setThreadRead(memberID: ChatDatabase.localHumanID, workspaceID: wsID, threadID: rootID, read: true)
                }
                await refreshInbox(workspaceID: wsID)
            }
        } else if event.type == "thread.meta_updated", let wsID = activeWorkspaceID {
            await refreshInbox(workspaceID: wsID)
        } else if event.type == "agent.usage", let wsID = event.workspaceID {
            await refreshAgentUsages(workspaceID: wsID)
        } else if event.type == "thread.worktree_updated",
                  let wt = SQLValue.decodeJSON(event.payloadJSON, as: ThreadWorktree?.self, fallback: nil) {
            if openThreadRoot?.id == wt.threadID { openThreadRoot?.worktree = wt }
            if let idx = inboxThreads.firstIndex(where: { $0.id == wt.threadID }) { inboxThreads[idx].root.worktree = wt }
            if let prURL = wt.prURL, !prURL.isEmpty {
                await supervisor.resetThreadStreak(wt.threadID)
            }
        }
    }

    private func refreshAgentUsages(workspaceID: String) async {
        do {
            let summaries = try await db.usageSummaries(workspaceID: workspaceID)
            if activeWorkspaceID == workspaceID { agentUsages = summaries }
        } catch {
            if activeWorkspaceID == workspaceID { statusBanner = String(localized: "Could not read agent usage: \(error.localizedDescription)") }
        }
    }
}
