import Foundation

nonisolated struct WorktreeStatusSummary: Sendable {
    let clean: Bool
    let changedCount: Int
    let aheadCount: Int
}

nonisolated struct GitCloneProgress: Sendable {
    let stage: String
    let fraction: Double?
    let line: String
}

actor GitWorktreeManager {
    private let db: ChatDatabase
    private let paths: WorkspacePaths
    private let appLog: AppLogStore
    private var workspaceOperations: [String: Int] = [:]
    private var deletingWorkspaces: Set<String> = []

    init(db: ChatDatabase, paths: WorkspacePaths, appLog: AppLogStore) {
        self.db = db
        self.paths = paths
        self.appLog = appLog
    }

    func deleteWorkspace(id: String) async throws {
        guard workspaceOperations[id, default: 0] == 0 else {
            throw StoreError.invalid("工作区有正在执行的 Git 操作，请等操作结束后再删除")
        }
        guard deletingWorkspaces.insert(id).inserted else {
            throw StoreError.invalid("工作区正在删除")
        }
        defer { deletingWorkspaces.remove(id) }
        try await db.deleteWorkspace(id: id)
    }

    private func beginWorkspaceOperation(_ id: String) throws {
        guard !deletingWorkspaces.contains(id) else { throw StoreError.invalid("工作区正在删除") }
        workspaceOperations[id, default: 0] += 1
    }

    private func endWorkspaceOperation(_ id: String) {
        if workspaceOperations[id] == 1 { workspaceOperations.removeValue(forKey: id) }
        else { workspaceOperations[id, default: 0] -= 1 }
    }

    func deriveWorkspaceName(gitURL: String, explicitName: String?) -> (name: String, shortName: String, slug: String) {
        let explicit = explicitName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawFromURL = gitURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.git$", with: "", options: [.regularExpression, .caseInsensitive])
            .split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? "workspace"
        let name = String((explicit.isEmpty ? rawFromURL : explicit).prefix(60))
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
        let shortName = words.count >= 2
            ? "\(words[0].prefix(1))\(words[1].prefix(1))".uppercased()
            : String(name.prefix(2)).uppercased()
        let slug = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return (name, shortName, slug.isEmpty ? "repo" : String(slug.prefix(24)))
    }

    func createLocalFolderWorkspace(folderPath: String, explicitName: String?) async throws -> Workspace {
        let clean = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw StoreError.invalid("请选择一个有效的本地目录")
        }
        let expanded = (clean as NSString).expandingTildeInPath
        let folderURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw StoreError.invalid("本地目录不存在或不是文件夹：\(folderURL.path)")
        }
        let resolvedFolder = folderURL.resolvingSymlinksInPath().standardizedFileURL.path
        let managedWorkspaces = paths.workspacesDir.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedFolder == managedWorkspaces || resolvedFolder.hasPrefix(managedWorkspaces + "/") {
            throw StoreError.invalid("不能选择 SFMule 内部托管目录作为本地工作区")
        }
        let info = deriveWorkspaceName(gitURL: folderURL.path, explicitName: explicitName)
        let id = "ws-\(info.slug)-\(UUID().uuidString.prefix(6).lowercased())"
        let rootDir = paths.workspaceRoot(id)
        try paths.ensureWorkspaceDirs(id, includeWorktrees: false)
        let ws = try await db.createWorkspaceRecord(
            id: id, name: info.name, shortName: info.shortName, mode: .localFolder,
            gitURL: "", defaultBranch: "", rootPath: rootDir.path, repoPath: folderURL.path
        )
        await appLog.log("info", scope: "workspace", "Workspace「\(ws.name)」已绑定本地目录：\(folderURL.path)（单目录无 Worktree）")
        return ws
    }

    func createWorkspaceWithClone(
        gitURL: String,
        explicitName: String?,
        onProgress: @escaping @Sendable (GitCloneProgress) -> Void = { _ in }
    ) async throws -> Workspace {
        let cleanURL = gitURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanURL.hasPrefix("-") else {
            throw StoreError.invalid("请填写有效的 Git 仓库地址（HTTPS / SSH / 本地 Git 路径）")
        }
        let info = deriveWorkspaceName(gitURL: cleanURL, explicitName: explicitName)
        let id = "ws-\(info.slug)-\(UUID().uuidString.prefix(6).lowercased())"
        let rootDir = paths.workspaceRoot(id)
        let repoDir = paths.repoDir(id)
        try paths.ensureWorkspaceDirs(id)
        await appLog.log("info", scope: "git", "开始克隆仓库 \(cleanURL) → \(repoDir.path)")
        onProgress(GitCloneProgress(stage: String(localized: "Connecting to repository…"), fraction: 0.05, line: "$ git clone --progress \(cleanURL) repo"))
        let cloneRes = try await ShellRunner.runStreaming(
            executable: "git",
            arguments: ["clone", "--progress", "--", cleanURL, repoDir.path],
            extraEnv: ["GIT_TERMINAL_PROMPT": "0"],
            timeoutSeconds: 300
        ) { [appLog] line in
            let parsed = Self.parseCloneProgress(line)
            onProgress(parsed)
            Task { await appLog.log("debug", scope: "git", line) }
        }
        guard cloneRes.exitCode == 0 else {
            try? FileManager.default.removeItem(at: rootDir)
            let err = cloneRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            await appLog.log("error", scope: "git", "克隆失败（exit \(cloneRes.exitCode)）：\(err.prefix(300))")
            throw StoreError.invalid("Git Clone 失败：\(err.prefix(260))")
        }
        onProgress(GitCloneProgress(stage: String(localized: "Setting up the workspace…"), fraction: 0.96, line: String(localized: "Detecting the default branch…")))
        let branch = await detectDefaultBranch(repoDir: repoDir)
        let ws = try await db.createWorkspaceRecord(id: id, name: info.name, shortName: info.shortName, gitURL: cleanURL, defaultBranch: branch, rootPath: rootDir.path, repoPath: repoDir.path)
        await appLog.log("info", scope: "git", "Workspace「\(ws.name)」克隆完成（默认分支 \(branch)）")
        onProgress(GitCloneProgress(stage: String(localized: "Complete"), fraction: 1.0, line: String(localized: "Workspace \(ws.name) is ready (branch: \(branch))")))
        return ws
    }

    private static func parseCloneProgress(_ line: String) -> GitCloneProgress {
        let pctMatch = line.range(of: "([0-9]{1,3})%", options: .regularExpression)
        let rawPct = pctMatch.flatMap { Double(line[$0].dropLast()) }.map { min(max($0 / 100.0, 0), 1) }
        if line.contains("Counting objects") { return GitCloneProgress(stage: String(localized: "Counting objects…"), fraction: 0.12, line: line) }
        if line.contains("Compressing objects") { return GitCloneProgress(stage: String(localized: "Compressing objects…"), fraction: rawPct.map { 0.15 + $0 * 0.15 }, line: line) }
        if line.contains("Receiving objects") { return GitCloneProgress(stage: String(localized: "Downloading repository data…"), fraction: rawPct.map { 0.30 + $0 * 0.45 }, line: line) }
        if line.contains("Resolving deltas") { return GitCloneProgress(stage: String(localized: "Resolving deltas…"), fraction: rawPct.map { 0.75 + $0 * 0.12 }, line: line) }
        if line.contains("Updating files") { return GitCloneProgress(stage: String(localized: "Checking out files…"), fraction: rawPct.map { 0.87 + $0 * 0.10 }, line: line) }
        return GitCloneProgress(stage: String(localized: "Cloning repository…"), fraction: rawPct, line: line)
    }

    func submitPR(worktree: ThreadWorktree, title: String, commitMessage: String?) async throws -> ThreadWorktree {
        try beginWorkspaceOperation(worktree.workspaceID)
        defer { endWorkspaceOperation(worktree.workspaceID) }
        guard let workspace = try await db.listWorkspaces().first(where: { $0.id == worktree.workspaceID }),
              workspace.usesWorktrees else {
            throw StoreError.invalid("本地目录模式不使用 Worktree/PR，请直接在本地目录修改并验证")
        }
        guard worktree.prNumber == nil, worktree.status == "ready" else {
            throw StoreError.invalid("该 Thread 已关联 PR 或 Worktree 尚未就绪")
        }
        let st = await status(worktreePath: worktree.worktreePath, baseBranch: worktree.baseBranch)
        if !st.clean {
            _ = try await ShellRunner.run(executable: "git", arguments: ["-C", worktree.worktreePath, "add", "-A"], timeoutSeconds: 20)
            let msg = (commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? title
            let commitRes = try await ShellRunner.run(executable: "git", arguments: ["-C", worktree.worktreePath, "commit", "-m", msg], timeoutSeconds: 30)
            guard commitRes.exitCode == 0 else { throw StoreError.invalid("提交失败：\(commitRes.stderr.prefix(200))") }
        }
        guard await hasNetworkOrigin(repoPath: worktree.worktreePath) else {
            throw StoreError.invalid("本地仓库未配置远程 GitHub 地址，无需创建远程 PR；改动已提交到分支 \(worktree.branch)，获得 QA SIGN-OFF 后可由 Engineer 调用 workspace_merge_pr 合入本地 \(worktree.baseBranch) 分支。")
        }
        let pushRes = try await ShellRunner.run(executable: "git", arguments: ["-C", worktree.worktreePath, "push", "-u", "origin", worktree.branch], timeoutSeconds: 60)
        guard pushRes.exitCode == 0 else { throw StoreError.invalid("推送分支失败：\(pushRes.stderr.prefix(220))") }
        let prRes = try await ShellRunner.run(executable: "gh", arguments: ["pr", "create", "--head", worktree.branch, "--base", worktree.baseBranch, "--title", title, "--body", "Created from SFMule Thread #\(worktree.threadID)"], cwd: URL(fileURLWithPath: worktree.worktreePath), timeoutSeconds: 30)
        guard prRes.exitCode == 0 else { throw StoreError.invalid("创建 PR 失败：\(prRes.stderr.prefix(220))") }
        let url = prRes.stdout.split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let prNum = url.split(separator: "/").last.flatMap { Int($0) }
        var updated = worktree
        updated.prURL = url; updated.prNumber = prNum; updated.prState = "OPEN"; updated.updatedAt = Date()
        return try await db.upsertWorktree(updated)
    }

    func mergeSignedOffPR(worktree: ThreadWorktree, workspace: Workspace) async throws -> (ThreadWorktree, String?) {
        try beginWorkspaceOperation(workspace.id)
        defer { endWorkspaceOperation(workspace.id) }
        guard workspace.usesWorktrees else {
            throw StoreError.invalid("本地目录模式不使用 Worktree/PR 合入")
        }
        guard worktree.workspaceID == workspace.id, let repoPath = workspace.repoPath else {
            throw StoreError.invalid("当前 Thread 尚无关联仓库")
        }
        let members = try await db.listMembers(workspaceID: workspace.id)
        let qaIDs = Set(members.filter { DeliveryGateEngine.isQARole($0.role) }.map(\.id))
        let page = try await db.listMessages(channelID: worktree.channelID, threadID: worktree.threadID, limit: 200)
        guard let verdict = page.messages.last(where: { qaIDs.contains($0.authorID) }),
              DeliveryGateEngine.isSignOffText(verdict.body) else {
            throw StoreError.invalid("尚未见到 QA 在该 Thread 的有效 SIGN-OFF")
        }
        let dir = worktree.worktreePath
        let before = await status(worktreePath: dir, baseBranch: worktree.baseBranch)
        guard before.clean else { throw StoreError.invalid("合入前 Worktree 有未提交改动") }

        if let number = worktree.prNumber, worktree.prState == "OPEN" {
            let fetch = try await ShellRunner.run(executable: "git", arguments: ["-C", dir, "fetch", "origin", worktree.baseBranch], timeoutSeconds: 60)
            guard fetch.exitCode == 0 else { throw StoreError.invalid("更新基线失败：\(fetch.stderr.prefix(200))") }
            let merge = try await ShellRunner.run(executable: "git", arguments: ["-C", dir, "merge", "--no-edit", "origin/\(worktree.baseBranch)"], timeoutSeconds: 60)
            if merge.exitCode != 0 {
                let abort = try await ShellRunner.run(executable: "git", arguments: ["-C", dir, "merge", "--abort"], timeoutSeconds: 15)
                throw StoreError.invalid("合并基线失败：\(merge.stderr.prefix(200))；撤销结果 \(abort.exitCode)")
            }
            let push = try await ShellRunner.run(executable: "git", arguments: ["-C", dir, "push", "origin", worktree.branch], timeoutSeconds: 60)
            guard push.exitCode == 0 else { throw StoreError.invalid("推送更新后的功能分支失败：\(push.stderr.prefix(200))") }
            let result = try await ShellRunner.run(executable: "gh", arguments: ["pr", "merge", "\(number)", "--squash"], cwd: URL(fileURLWithPath: dir), timeoutSeconds: 90)
            guard result.exitCode == 0 else { throw StoreError.invalid("合入 PR 失败：\(result.stderr.prefix(200))") }
            let check = try await ShellRunner.run(executable: "gh", arguments: ["pr", "view", "\(number)", "--json", "state", "--jq", ".state"], cwd: URL(fileURLWithPath: dir), timeoutSeconds: 20)
            guard check.exitCode == 0, check.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "MERGED" else {
                throw StoreError.invalid("PR 合入状态尚未确认，请在 GitHub 检查后再处理")
            }
            var merged = worktree
            merged.prState = "MERGED"; merged.updatedAt = Date()
            let saved = try await db.upsertWorktree(merged)
            let sync = try await ShellRunner.run(executable: "git", arguments: ["-C", repoPath, "pull", "--ff-only", "origin", worktree.baseBranch], timeoutSeconds: 60)
            return (saved, sync.exitCode == 0 ? nil : "PR 已合入，但本地仓库同步失败：\(sync.stderr.prefix(200))")
        }

        guard worktree.prNumber == nil, worktree.prState != "MERGED" else {
            throw StoreError.invalid("当前 Thread 没有可合并的 PR")
        }
        guard !(await hasNetworkOrigin(repoPath: dir)) else {
            throw StoreError.invalid("当前 Thread 尚未创建远程 PR，请先调用 workspace_submit_pr 提交并创建 PR")
        }
        let repoStatus = try await ShellRunner.run(executable: "git", arguments: ["-C", repoPath, "status", "--porcelain"], timeoutSeconds: 15)
        guard repoStatus.exitCode == 0, repoStatus.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError.invalid("合入前主仓库有未提交改动，请先清理主仓库")
        }
        let checkout = try await ShellRunner.run(executable: "git", arguments: ["-C", repoPath, "checkout", worktree.baseBranch], timeoutSeconds: 30)
        guard checkout.exitCode == 0 else {
            throw StoreError.invalid("切换到主分支 \(worktree.baseBranch) 失败：\(checkout.stderr.prefix(200))")
        }
        let localMerge = try await ShellRunner.run(
            executable: "git",
            arguments: ["-C", repoPath, "merge", "--no-ff", worktree.branch, "-m", "Merge Thread #\(worktree.threadID): \(worktree.branch)"],
            timeoutSeconds: 60
        )
        if localMerge.exitCode != 0 {
            let abort = try await ShellRunner.run(executable: "git", arguments: ["-C", repoPath, "merge", "--abort"], timeoutSeconds: 15)
            throw StoreError.invalid("合并本地分支失败：\(localMerge.stderr.prefix(200))；撤销结果 \(abort.exitCode)")
        }
        var merged = worktree
        merged.prState = "MERGED"; merged.updatedAt = Date()
        let saved = try await db.upsertWorktree(merged)
        return (saved, nil)
    }

    private func hasNetworkOrigin(repoPath: String) async -> Bool {
        guard let res = try? await ShellRunner.run(
            executable: "git",
            arguments: ["-C", repoPath, "remote", "get-url", "origin"],
            timeoutSeconds: 10
        ), res.exitCode == 0 else { return false }
        let url = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return false }
        let lower = url.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("ssh://") || lower.hasPrefix("git://") {
            return true
        }
        if !url.hasPrefix("/"), !url.hasPrefix("~"), !lower.hasPrefix("file://"),
           let colon = url.firstIndex(of: ":"), let at = url.firstIndex(of: "@"), at < colon {
            return true
        }
        return false
    }

    func ensureThreadWorktree(workspace: Workspace, channelID: String, threadID: Int64, title: String) async throws -> ThreadWorktree? {
        guard workspace.usesWorktrees, let repoPath = workspace.repoPath, !repoPath.isEmpty else { return nil }
        try beginWorkspaceOperation(workspace.id)
        defer { endWorkspaceOperation(workspace.id) }
        if let existing = try await db.getWorktree(threadID: threadID), existing.status == "ready" { return existing }
        let repoURL = URL(fileURLWithPath: repoPath, isDirectory: true)
        let rawSlug = title.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let shortSlug = rawSlug.isEmpty ? "feature" : String(rawSlug.prefix(24))
        let folder = "t-\(threadID)-\(shortSlug)"
        let branch = "feat/\(folder)"
        let wtDir = paths.worktreesDir(workspace.id).appendingPathComponent(folder, isDirectory: true)
        _ = try? await ShellRunner.run(executable: "git", arguments: ["-C", repoURL.path, "fetch", "origin", "--prune"], timeoutSeconds: 30)
        let baseRef = await refExists(repoDir: repoURL, ref: "origin/\(workspace.defaultBranch)") ? "origin/\(workspace.defaultBranch)" : workspace.defaultBranch
        if !FileManager.default.fileExists(atPath: wtDir.path) {
            let addRes = try await ShellRunner.run(executable: "git", arguments: ["-C", repoURL.path, "worktree", "add", "-B", branch, wtDir.path, baseRef], timeoutSeconds: 45)
            guard addRes.exitCode == 0 else {
                let errWt = ThreadWorktree(
                    threadID: threadID, workspaceID: workspace.id, channelID: channelID,
                    branch: branch, baseBranch: workspace.defaultBranch, worktreePath: wtDir.path,
                    status: "error", error: addRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines),
                    prNumber: nil, prURL: nil, prState: nil, updatedAt: Date()
                )
                return try await db.upsertWorktree(errWt)
            }
        }
        let wt = ThreadWorktree(
            threadID: threadID, workspaceID: workspace.id, channelID: channelID,
            branch: branch, baseBranch: workspace.defaultBranch, worktreePath: wtDir.path,
            status: "ready", error: nil, prNumber: nil, prURL: nil, prState: nil, updatedAt: Date()
        )
        return try await db.upsertWorktree(wt)
    }

    func status(worktreePath: String, baseBranch: String) async -> WorktreeStatusSummary {
        let porcelain = (try? await ShellRunner.run(executable: "git", arguments: ["-C", worktreePath, "status", "--porcelain"], timeoutSeconds: 10))?.stdout ?? ""
        let changed = porcelain.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        let aheadStr = (try? await ShellRunner.run(executable: "git", arguments: ["-C", worktreePath, "rev-list", "--count", "origin/\(baseBranch)..HEAD"], timeoutSeconds: 10))?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
        return WorktreeStatusSummary(clean: changed == 0, changedCount: changed, aheadCount: Int(aheadStr) ?? 0)
    }

    private func detectDefaultBranch(repoDir: URL) async -> String {
        if let res = try? await ShellRunner.run(executable: "git", arguments: ["-C", repoDir.path, "symbolic-ref", "refs/remotes/origin/HEAD"], timeoutSeconds: 10),
           res.exitCode == 0,
           let last = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/").last {
            return String(last)
        }
        if let cur = try? await ShellRunner.run(executable: "git", arguments: ["-C", repoDir.path, "branch", "--show-current"], timeoutSeconds: 10),
           !cur.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return cur.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "main"
    }

    private func refExists(repoDir: URL, ref: String) async -> Bool {
        (try? await ShellRunner.run(executable: "git", arguments: ["-C", repoDir.path, "rev-parse", "--verify", ref], timeoutSeconds: 10).exitCode == 0) ?? false
    }
}
