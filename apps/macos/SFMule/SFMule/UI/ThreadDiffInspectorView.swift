import SwiftUI

enum InspectorTab: String, CaseIterable {
    case plan, diff, runtime

    var title: LocalizedStringKey {
        switch self {
        case .plan: "Plan"
        case .diff: "Changes"
        case .runtime: "Activity"
        }
    }
}

struct ThreadDiffInspectorView: View {
    @Bindable var store: AppStore
    let root: ChatMessage

    @State private var snapshot: WorkspaceDiffSnapshot?
    @State private var showUntracked = false
    @State private var selectedFileID: String?
    @State private var diffLines: [RenderedDiffLine] = []
    @State private var redFlags: [String] = []
    @State private var loadingSnapshot = false
    @State private var loadingDiff = false
    @State private var buildRunning = false
    @State private var buildResult: BuildCheckResult?
    @State private var showBuildTail = false
    @State private var threadSessions: [(agent: Member, session: AgentSession)] = []
    @State private var lastScannedScopeKey = ""
    @State private var observedThreadID: Int64 = 0
    @State private var observedAgentReplyID: Int64 = 0

    private var workingScope: (dir: String, baseBranch: String)? {
        guard let ws = store.activeWorkspace else { return nil }
        if ws.usesWorktrees {
            if let wt = root.worktree, wt.status == "ready" { return (wt.worktreePath, wt.baseBranch) }
            return nil
        }
        return ws.workingDirectoryPath.map { ($0, "") }
    }

    private var planDirectory: String? {
        workingScope?.dir ?? store.activeWorkspace?.workingDirectoryPath
    }

    private var displayedFiles: [ChangedFileDiff] {
        guard let snap = snapshot else { return [] }
        return showUntracked ? snap.files : snap.trackedFiles
    }

    private var diffScopeKey: String {
        guard let scope = workingScope else { return "" }
        return "\(scope.dir)|\(scope.baseBranch)|\(root.worktree?.updatedAt.timeIntervalSince1970 ?? 0)"
    }

    private var latestAgentReplyID: Int64 {
        store.threadReplies.last(where: { $0.authorID != ChatDatabase.localHumanID })?.id ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $store.inspectorTab) {
                    ForEach(InspectorTab.allCases, id: \.self) { tab in
                        if tab == .diff && !displayedFiles.isEmpty {
                            Text("Changes (\(displayedFiles.count))").tag(tab)
                        } else {
                            Text(tab.title).tag(tab)
                        }
                    }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button { Task { await refreshAll() } } label: {
                    Image(systemName: "arrow.clockwise").font(.callout)
                }
                .buttonStyle(.borderless).help("Refresh plan, changes, and activity").disabled(loadingSnapshot)
                Button { store.showDiffInspector = false } label: {
                    Image(systemName: "sidebar.right").font(.callout)
                }
                .buttonStyle(.borderless).help("Hide inspector")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            switch store.inspectorTab {
            case .plan:
                ThreadPlanInspectorView(store: store, root: root, workingDirectory: planDirectory)
                    .id("plan-\(root.id)")
            case .diff:
                diffBody
            case .runtime:
                runtimeBody
            }
        }
        .background(Color(red: 0.09, green: 0.10, blue: 0.13))
        .onChange(of: root.id) { _, _ in
            showUntracked = false
        }
        .onChange(of: showUntracked) { _, _ in
            syncDisplayedSelection()
        }
        .task(id: diffScopeKey) {
            guard diffScopeKey != lastScannedScopeKey else { return }
            await refreshDiff(force: false)
        }
        .task(id: "\(root.id)-\(latestAgentReplyID)") {
            if observedThreadID != root.id {
                observedThreadID = root.id
                observedAgentReplyID = latestAgentReplyID
                return
            }
            guard latestAgentReplyID > observedAgentReplyID else { return }
            observedAgentReplyID = latestAgentReplyID
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await refreshDiff(force: true)
        }
        .task(id: "\(root.id)-\(store.inspectorTab.rawValue)") {
            guard store.inspectorTab == .runtime else { return }
            await refreshSessions()
        }
    }

    private func diffScopeBadge(_ snap: WorkspaceDiffSnapshot) -> String {
        if let pr = root.worktree?.prNumber {
            let base = snap.baseBranch.isEmpty ? "main" : snap.baseBranch
            return "PR #\(pr) · \(snap.branch) → \(base)"
        }
        if snap.mode == .prBranch {
            let base = snap.baseBranch.isEmpty ? "main" : snap.baseBranch
            return "\(snap.branch) → \(base)"
        }
        let branchName = snap.branch.isEmpty ? "HEAD" : snap.branch
        return "git diff · \(branchName)"
    }

    @ViewBuilder
    private var diffBody: some View {
        if let scope = workingScope {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if let snap = snapshot, snap.isGitRepository {
                        let shown = displayedFiles
                        let adds = showUntracked ? snap.totalAdditions : snap.trackedAdditions
                        let dels = showUntracked ? snap.totalDeletions : snap.trackedDeletions
                        Text(diffScopeBadge(snap))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                        Text("+\(adds)").font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.green)
                        Text("-\(dels)").font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.red)
                        if !snap.untrackedFiles.isEmpty {
                            Button(showUntracked ? "Hide untracked" : "+\(snap.untrackedFiles.count) untracked") {
                                showUntracked.toggle()
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(showUntracked ? .orange : .secondary)
                        }
                        let _ = shown
                    } else {
                        Text("This folder is not a Git repository").font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(buildRunning ? "Building…" : "Check build") {
                        Task { await runBuildCheck(dir: scope.dir) }
                    }
                    .buttonStyle(.bordered).controlSize(.small).disabled(buildRunning)
                    Button("Finder") { store.revealInFinder(scope.dir) }
                        .buttonStyle(.borderless).font(InterfaceTypography.metadata)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.white.opacity(0.03))

                if let res = buildResult {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: res.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(res.passed ? .green : .red)
                            Text(res.summary).font(InterfaceTypography.metadata).lineLimit(2)
                            Spacer()
                            if !res.outputTail.isEmpty {
                                Button(showBuildTail ? "Hide output" : "Output") { showBuildTail.toggle() }
                                    .buttonStyle(.borderless).font(InterfaceTypography.metadata)
                            }
                        }
                        if showBuildTail && !res.outputTail.isEmpty {
                            ScrollView {
                                Text(verbatim: res.outputTail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 110)
                            .padding(6).background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background((res.passed ? Color.green : Color.red).opacity(0.10))
                }

                if !redFlags.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Warnings (\(redFlags.count))", systemImage: "exclamationmark.triangle.fill")
                            .font(InterfaceTypography.metadata.weight(.semibold)).foregroundStyle(.orange)
                        ForEach(Array(redFlags.prefix(3).enumerated()), id: \.offset) { _, flag in
                            Text("• \(flag)").font(.system(size: 11)).foregroundStyle(.orange.opacity(0.9)).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.orange.opacity(0.10))
                }

                Divider().overlay(Color.white.opacity(0.08))

                if loadingSnapshot && snapshot == nil {
                    ProgressView("Scanning changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !displayedFiles.isEmpty {
                    let files = displayedFiles
                    VSplitView {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(files) { file in
                                    let active = selectedFileID == file.id
                                    Button {
                                        selectedFileID = file.id
                                        Task { await loadFileDiff(file, scope: scope) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Text(file.status.rawValue)
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(file.status == .deleted ? .red : (file.status == .modified ? .orange : .green))
                                                .frame(width: 14)
                                            Text(file.path)
                                                .font(InterfaceTypography.secondary.monospaced())
                                                .lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            if file.isUIFile {
                                                Text("UI").font(.system(size: 9, weight: .bold))
                                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                                    .background(Color.purple.opacity(0.25), in: Capsule())
                                            }
                                            Text("+\(file.additions)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.green)
                                            Text("-\(file.deletions)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.red)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(active ? Color.blue.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(6)
                        }
                        .frame(minHeight: 110, idealHeight: 165, maxHeight: 260)

                        if let file = files.first(where: { $0.id == selectedFileID }) ?? files.first {
                            DiffFileDetailView(directory: scope.dir, file: file, lines: diffLines, loading: loadingDiff)
                                .frame(minHeight: 180)
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal")
                            .font(.system(size: 28)).foregroundStyle(.secondary)
                        Text(snapshot?.mode == .prBranch ? "No PR or branch changes yet" : "Clean working tree (no git diff)")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        if let untrackedCount = snapshot?.untrackedFiles.count, untrackedCount > 0, !showUntracked {
                            Button("Show \(untrackedCount) untracked files") {
                                showUntracked = true
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        } else {
                            Text("Tracked edits and PR diffs appear here as code changes.")
                                .font(InterfaceTypography.metadata).foregroundStyle(.secondary.opacity(0.8))
                                .multilineTextAlignment(.center).padding(.horizontal, 20)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 26)).foregroundStyle(.secondary)
                Text(store.activeWorkspace?.usesWorktrees == true
                     ? "No branch changes for this thread yet"
                     : "This workspace has no local folder or Git repository.")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var runtimeBody: some View {
        if let wsID = store.activeWorkspaceID, !threadSessions.isEmpty {
            let active = threadSessions.first(where: { $0.agent.id == store.inspectorAgentID }) ?? threadSessions[0]
            VStack(spacing: 0) {
                if threadSessions.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(threadSessions, id: \.session.id) { item in
                                let selected = item.agent.id == active.agent.id
                                Button {
                                    store.inspectorAgentID = item.agent.id
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(item.session.status == .running ? Color.green : Color.secondary.opacity(0.5))
                                            .frame(width: 6, height: 6)
                                        Text(item.agent.displayName).font(InterfaceTypography.metadata.weight(.semibold))
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(selected ? Color.blue.opacity(0.32) : Color.white.opacity(0.06), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    Divider().overlay(Color.white.opacity(0.08))
                }
                AgentSessionLogView(
                    store: store,
                    workspaceID: wsID,
                    agentID: active.agent.id,
                    sessionID: active.session.id,
                    sessionStatus: active.session.status,
                    compact: true
                )
                .id("\(active.agent.id)-\(active.session.id)")
                .padding(10)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "cpu").font(.system(size: 28)).foregroundStyle(.secondary)
                Text("No agent activity in this thread yet.").font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func syncDisplayedSelection() {
        guard let scope = workingScope else { return }
        let files = displayedFiles
        store.activeThreadChangedFileCount = files.count
        if selectedFileID == nil || !files.contains(where: { $0.id == selectedFileID }) {
            selectedFileID = files.first?.id
        }
        if let file = files.first(where: { $0.id == selectedFileID }) {
            Task { await loadFileDiff(file, scope: scope, resolvedDiffRef: snapshot?.resolvedDiffRef) }
        } else {
            diffLines = []
        }
    }

    private func refreshAll() async {
        await refreshDiff(force: true)
        if store.inspectorTab == .runtime { await refreshSessions() }
    }

    private func refreshDiff(force: Bool) async {
        let key = diffScopeKey
        if !force && key == lastScannedScopeKey && snapshot != nil { return }
        loadingSnapshot = true
        defer { loadingSnapshot = false }
        if let scope = workingScope {
            let snap = await WorkspaceDiffEngine.inspect(directory: scope.dir, baseBranch: scope.baseBranch)
            guard !Task.isCancelled else { return }
            snapshot = snap
            lastScannedScopeKey = key
            let files = showUntracked ? snap.files : snap.trackedFiles
            store.activeThreadChangedFileCount = files.count
            redFlags = files.isEmpty ? [] : await DeliveryGateEngine.scanDiffRedFlags(
                directory: scope.dir, files: files, baseBranch: scope.baseBranch, resolvedDiffRef: snap.resolvedDiffRef
            )
            if selectedFileID == nil || !files.contains(where: { $0.id == selectedFileID }) {
                selectedFileID = files.first?.id
            }
            if let file = files.first(where: { $0.id == selectedFileID }) {
                await loadFileDiff(file, scope: scope, resolvedDiffRef: snap.resolvedDiffRef)
            } else {
                diffLines = []
            }
        } else {
            snapshot = nil; diffLines = []; redFlags = []; lastScannedScopeKey = ""; store.activeThreadChangedFileCount = 0
        }
    }

    private func refreshSessions() async {
        guard let wsID = store.activeWorkspaceID else { threadSessions = []; return }
        var pairs: [(Member, AgentSession)] = []
        for agent in store.agents {
            let sessions = (try? await store.logStore.sessions(workspaceID: wsID, agentID: agent.id)) ?? []
            if let match = sessions.first(where: { $0.threadID == root.id }) {
                pairs.append((agent, match))
            }
        }
        threadSessions = pairs.sorted { $0.1.updatedAt > $1.1.updatedAt }
    }

    private func loadFileDiff(_ file: ChangedFileDiff, scope: (dir: String, baseBranch: String), resolvedDiffRef: String? = nil) async {
        loadingDiff = true
        defer { loadingDiff = false }
        let ref = resolvedDiffRef ?? snapshot?.resolvedDiffRef
        let rawLines = await WorkspaceDiffEngine.fileDiffLines(directory: scope.dir, file: file, baseBranch: scope.baseBranch, resolvedDiffRef: ref)
        guard !Task.isCancelled else { return }
        let lang = URL(fileURLWithPath: file.path).pathExtension.lowercased()
        let rendered = await Task.detached(priority: .userInitiated) {
            rawLines.map { line -> RenderedDiffLine in
                if line.kind == .hunkHeader || line.kind == .meta {
                    return RenderedDiffLine(line: line, attributed: nil)
                }
                return RenderedDiffLine(line: line, attributed: CodeSyntaxHighlighter.highlight(line.text, language: lang))
            }
        }.value
        guard !Task.isCancelled else { return }
        diffLines = rendered
    }

    private func runBuildCheck(dir: String) async {
        buildRunning = true
        defer { buildRunning = false }
        buildResult = await DeliveryGateEngine.runBuildCheck(directory: dir)
        if buildResult?.passed == false { showBuildTail = true }
    }
}
