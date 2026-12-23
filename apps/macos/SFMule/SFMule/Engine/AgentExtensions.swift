import Foundation

nonisolated struct MarketplacePlugin: Codable, Identifiable, Sendable {
    let name: String
    let description: String
    let marketplace: String
    var installedInLocalCLI: Bool = false
    var id: String { "\(name)@\(marketplace)" }

    enum CodingKeys: String, CodingKey {
        case name, description, marketplace
    }
}

nonisolated struct InstalledExtension: Identifiable, Sendable {
    let name: String
    let path: URL
    var id: String { path.path }
}

actor AgentExtensions {
    private let paths: WorkspacePaths

    nonisolated static let curatedPluginNames: [String] = [
        "pr-review",
        "github-security",
        "testing-automation",
        "project-planning",
        "security-best-practices",
        "typescript",
        "ios-swift-master",
        "preview-lab",
        "git-worktree-explorer",
        "microsoft-docs",
        "azure",
        "microsoft-foundry",
        "devops-oncall",
        "cloud-architecture-designer",
        "ai-ready",
    ]

    init(paths: WorkspacePaths) { self.paths = paths }

    nonisolated private func home(_ workspaceID: String, _ agentID: String) -> URL {
        paths.agentHomeDir(workspaceID, agentID: agentID)
    }

    nonisolated private func cliHome(_ workspaceID: String, _ agentID: String) -> URL {
        home(workspaceID, agentID).appendingPathComponent("copilot", isDirectory: true)
    }

    nonisolated private static func localCopilotInstalledPluginPath(name: String, marketplace: String) -> URL? {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".copilot/installed-plugins/\(marketplace)/\(name)", isDirectory: true)
        guard FileManager.default.fileExists(atPath: base.path) else { return nil }
        return base
    }

    nonisolated static func localInstalledPluginIDs() -> Set<String> {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".copilot/installed-plugins", isDirectory: true)
        let fm = FileManager.default
        let marketplaces = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var ids = Set<String>()
        for marketplace in marketplaces {
            let plugins = (try? fm.contentsOfDirectory(at: marketplace, includingPropertiesForKeys: nil)) ?? []
            for plugin in plugins where !plugin.lastPathComponent.hasPrefix(".") {
                ids.insert("\(plugin.lastPathComponent)@\(marketplace.lastPathComponent)")
            }
        }
        return ids
    }

    nonisolated static func filterAndRankPlugins(
        _ entries: [MarketplacePlugin],
        query: String,
        localInstalledIDs: Set<String>
    ) -> [MarketplacePlugin] {
        let decorated = entries.map { item -> MarketplacePlugin in
            var copy = item
            copy.installedInLocalCLI = localInstalledIDs.contains(item.id)
            return copy
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty {
            let curatedRank = Dictionary(uniqueKeysWithValues: curatedPluginNames.enumerated().map { ($0.element, $0.offset) })
            let local = decorated
                .filter(\.installedInLocalCLI)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            let curated = decorated
                .filter { !$0.installedInLocalCLI && curatedRank[$0.name] != nil }
                .sorted { (curatedRank[$0.name] ?? Int.max) < (curatedRank[$1.name] ?? Int.max) }
            let combined = local + curated
            return combined.isEmpty ? Array(decorated.prefix(20)) : combined
        }
        return decorated
            .filter { $0.name.localizedCaseInsensitiveContains(term) || $0.description.localizedCaseInsensitiveContains(term) }
            .sorted { a, b in
                if a.installedInLocalCLI != b.installedInLocalCLI { return a.installedInLocalCLI }
                let aName = a.name.localizedCaseInsensitiveContains(term)
                let bName = b.name.localizedCaseInsensitiveContains(term)
                if aName != bName { return aName }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    func browsePlugins(query: String) async throws -> [MarketplacePlugin] {
        guard let cli = ShellRunner.findBinary("copilot") else { throw StoreError.invalid("未安装 Copilot CLI") }
        let output = try await ShellRunner.runStreaming(
            executable: cli, arguments: ["plugin", "marketplace", "browse", "awesome-copilot", "--json"],
            timeoutSeconds: 30, onLine: { _ in }
        )
        guard output.exitCode == 0 else { throw StoreError.invalid(output.stderr) }
        let entries = try JSONDecoder().decode([MarketplacePlugin].self, from: Data(output.stdout.utf8))
        return Self.filterAndRankPlugins(entries, query: query, localInstalledIDs: Self.localInstalledPluginIDs())
    }

    func availableMCPServers(workspaceID: String, agentID: String) async throws -> [String] {
        guard let cli = ShellRunner.findBinary("copilot") else { throw StoreError.invalid("未安装 Copilot CLI") }
        var args: [String] = []
        for plugin in installedPlugins(workspaceID: workspaceID, agentID: agentID) {
            args += ["--plugin-dir", plugin.path.path]
        }
        args += ["mcp", "list", "--json"]
        let output = try await ShellRunner.runStreaming(
            executable: cli, arguments: args,
            extraEnv: ["COPILOT_PLUGIN_DIR_ONLY": "true"], timeoutSeconds: 30, onLine: { _ in }
        )
        guard output.exitCode == 0 else {
            throw StoreError.invalid(output.stderr.isEmpty ? "无法读取 MCP 服务列表" : output.stderr)
        }
        let object = try JSONSerialization.jsonObject(with: Data(output.stdout.utf8))
        guard let root = object as? [String: Any], let servers = root["mcpServers"] as? [String: Any] else {
            throw StoreError.invalid("CLI 返回的 MCP 服务列表格式无效")
        }
        return servers.keys.filter { $0.caseInsensitiveCompare("sfmule") != .orderedSame }.sorted()
    }

    func mcpArguments(workspaceID: String, agentID: String, enabled: [String]) async throws -> [String] {
        let available = try await availableMCPServers(workspaceID: workspaceID, agentID: agentID)
        let selected = Set(enabled)
        guard selected.isSubset(of: Set(available)) else {
            throw StoreError.invalid("已启用的 MCP 服务不在本机 CLI 配置中，请在 Agent 配置中重新选择")
        }
        return available.flatMap { name in
            [selected.contains(name) ? "--enable-mcp-server" : "--disable-mcp-server", name]
        }
    }

    nonisolated func installedPlugins(workspaceID: String, agentID: String) -> [InstalledExtension] {
        let root = cliHome(workspaceID, agentID).appendingPathComponent("installed-plugins", isDirectory: true)
        let fm = FileManager.default
        let marketplaces = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return marketplaces.flatMap { marketplace in
            ((try? fm.contentsOfDirectory(at: marketplace, includingPropertiesForKeys: nil)) ?? [])
                .filter {
                    fm.fileExists(atPath: $0.appendingPathComponent(".claude-plugin/plugin.json").path)
                        || fm.fileExists(atPath: $0.appendingPathComponent("plugin.json").path)
                }
                .map { InstalledExtension(name: "\($0.lastPathComponent)@\(marketplace.lastPathComponent)", path: $0) }
        }
    }

    nonisolated func installedSkills(workspaceID: String, agentID: String) -> [InstalledExtension] {
        let fm = FileManager.default
        let roots = [
            home(workspaceID, agentID).appendingPathComponent("skills"),
            cliHome(workspaceID, agentID).appendingPathComponent("skills"),
        ]
        return roots.flatMap { root in
            ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
                .filter { fm.fileExists(atPath: $0.appendingPathComponent("SKILL.md").path) }
                .map { InstalledExtension(name: $0.lastPathComponent, path: $0) }
        }
    }

    func installPlugin(_ plugin: MarketplacePlugin, workspaceID: String, agentID: String) async throws {
        let catalog = try await browsePlugins(query: plugin.name)
        guard catalog.contains(where: { $0.id == plugin.id }), plugin.marketplace == "awesome-copilot" else {
            throw StoreError.invalid("该插件不在官方 marketplace 中")
        }
        let isolated = cliHome(workspaceID, agentID)
        try FileManager.default.createDirectory(at: isolated, withIntermediateDirectories: true)
        if let localSource = Self.localCopilotInstalledPluginPath(name: plugin.name, marketplace: plugin.marketplace) {
            let dest = isolated
                .appendingPathComponent("installed-plugins/\(plugin.marketplace)/\(plugin.name)", isDirectory: true)
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: localSource, to: dest)
            if installedPlugins(workspaceID: workspaceID, agentID: agentID).contains(where: { $0.name == plugin.id }) {
                return
            }
            try? fm.removeItem(at: dest)
        }
        guard let cli = ShellRunner.findBinary("copilot") else { throw StoreError.invalid("未安装 Copilot CLI") }
        let result = try await ShellRunner.runStreaming(
            executable: cli, arguments: ["plugin", "install", plugin.id],
            extraEnv: ["COPILOT_HOME": isolated.path], timeoutSeconds: 180, onLine: { _ in }
        )
        guard result.exitCode == 0 else { throw StoreError.invalid(result.stderr.isEmpty ? result.stdout : result.stderr) }
        guard installedPlugins(workspaceID: workspaceID, agentID: agentID).contains(where: { $0.name == plugin.id }) else {
            throw StoreError.invalid("CLI 未返回可供此 Agent 加载的插件目录")
        }
    }

    func uninstallPlugin(_ plugin: InstalledExtension, workspaceID: String, agentID: String) async throws {
        guard installedPlugins(workspaceID: workspaceID, agentID: agentID).contains(where: { $0.id == plugin.id }) else {
            throw StoreError.invalid("插件不属于当前 Agent")
        }
        guard let cli = ShellRunner.findBinary("copilot") else { throw StoreError.invalid("未安装 Copilot CLI") }
        let result = try await ShellRunner.runStreaming(
            executable: cli, arguments: ["plugin", "uninstall", plugin.name],
            extraEnv: ["COPILOT_HOME": cliHome(workspaceID, agentID).path], timeoutSeconds: 60, onLine: { _ in }
        )
        guard result.exitCode == 0 else { throw StoreError.invalid(result.stderr.isEmpty ? result.stdout : result.stderr) }
    }

    func importSkill(_ source: String, workspaceID: String, agentID: String) async throws {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw StoreError.invalid("请输入 HTTPS SKILL.md 地址或本地文件/目录") }
        guard let cli = ShellRunner.findBinary("copilot") else { throw StoreError.invalid("未安装 Copilot CLI") }
        let isolated = cliHome(workspaceID, agentID)
        try FileManager.default.createDirectory(at: isolated, withIntermediateDirectories: true)
        if value.hasPrefix("https://") {
            guard URL(string: value)?.lastPathComponent == "SKILL.md" else { throw StoreError.invalid("URL 必须指向 HTTPS SKILL.md 文件") }
        } else {
            let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.invalid("找不到本地 Skill 文件或目录") }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                let fm = FileManager.default
                let skillsDestRoot = home(workspaceID, agentID).appendingPathComponent("skills", isDirectory: true)
                try fm.createDirectory(at: skillsDestRoot, withIntermediateDirectories: true)

                if fm.fileExists(atPath: url.appendingPathComponent("SKILL.md").path) {
                    guard SkillRepositoryContents.isValidName(url.lastPathComponent) else {
                        throw StoreError.invalid("目录需使用有效 Skill 名称，并包含 SKILL.md")
                    }
                    let destination = skillsDestRoot.appendingPathComponent(url.lastPathComponent)
                    guard !fm.fileExists(atPath: destination.path) else {
                        throw StoreError.invalid("该 Agent 已有同名 Skill，未覆盖现有内容")
                    }
                    try fm.copyItem(at: url, to: destination)
                    return
                }

                // Batch-import all valid skills inside a directory (e.g. a repo or .github/skills/ with 74+ skills) without any count cap.
                let discovered = try SkillRepositoryContents.discoverLocalSkillDirectories(under: url)
                guard !discovered.isEmpty else {
                    throw StoreError.invalid("所选目录及其子目录中未找到包含 SKILL.md 的 Skill")
                }
                var imported = 0
                for skillDir in discovered {
                    let destination = skillsDestRoot.appendingPathComponent(skillDir.lastPathComponent)
                    if fm.fileExists(atPath: destination.path) { continue }
                    try fm.copyItem(at: skillDir, to: destination)
                    imported += 1
                }
                guard imported > 0 else {
                    throw StoreError.invalid("所选目录中的 \(discovered.count) 个 Skill 均已存在，未重复导入")
                }
                return
            }
        }
        let result = try await ShellRunner.runStreaming(
            executable: cli, arguments: ["skill", "add", value],
            extraEnv: ["COPILOT_HOME": isolated.path], timeoutSeconds: 120, onLine: { _ in }
        )
        guard result.exitCode == 0 else { throw StoreError.invalid(result.stderr.isEmpty ? result.stdout : result.stderr) }
    }

    func installRepositorySkills(_ skills: [GitHubSkill], workspaceID: String, agentID: String) async throws {
        guard let first = skills.first else { return }
        guard skills.allSatisfy({ $0.repository == first.repository && $0.commit == first.commit && SkillRepositoryContents.isValidName($0.name) }),
              Set(skills.map(\.name)).count == skills.count else {
            throw StoreError.invalid("请从同一次仓库检查中选择名称各不相同的 Skill")
        }
        let agentHome = home(workspaceID, agentID)
        let destination = agentHome.appendingPathComponent("skills", isDirectory: true)
        let copilotSkills = cliHome(workspaceID, agentID).appendingPathComponent("skills", isDirectory: true)
        try Self.checkSkillCollisions(skills, roots: [destination, copilotSkills])
        try await GitHubSkillRepository().withCheckout(first.repository, revision: first.commit) { checkout, commit in
            let fm = FileManager.default
            try Self.checkSkillCollisions(skills, roots: [destination, copilotSkills])
            for skill in skills {
                let checked = try SkillRepositoryContents.verify(
                    root: checkout, path: skill.path, repository: first.repository, commit: commit
                )
                guard checked == skill else { throw StoreError.invalid("Skill 内容与检查结果不一致，请重新检查仓库") }
            }

            let staging = agentHome.appendingPathComponent(".skill-install-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: staging) }
            for skill in skills {
                let source = checkout.appendingPathComponent(skill.path).deletingLastPathComponent()
                try fm.copyItem(at: source, to: staging.appendingPathComponent(skill.name))
            }
            var installed: [URL] = []
            do {
                for skill in skills {
                    let target = destination.appendingPathComponent(skill.name)
                    try fm.moveItem(at: staging.appendingPathComponent(skill.name), to: target)
                    installed.append(target)
                }
            } catch {
                let installationError = error
                for url in installed {
                    do { try fm.removeItem(at: url) }
                    catch {
                        throw StoreError.invalid("安装失败：\(installationError.localizedDescription)；无法撤回 \(url.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
                throw installationError
            }
        }
    }

    nonisolated private static func checkSkillCollisions(_ skills: [GitHubSkill], roots: [URL]) throws {
        for skill in skills where roots.contains(where: {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(skill.name).path)
        }) {
            throw StoreError.invalid("此 Agent 已有同名 Skill「\(skill.name)」，未覆盖")
        }
    }

    nonisolated func removeSkill(_ skill: InstalledExtension, workspaceID: String, agentID: String) throws {
        guard installedSkills(workspaceID: workspaceID, agentID: agentID).contains(where: { $0.id == skill.id }) else {
            throw StoreError.invalid("Skill 不属于当前 Agent")
        }
        let presetSkills = RolePresets.coreSkills + RolePresets.all.map { "role-\($0.id)" }
        guard !presetSkills.contains(skill.name) else { throw StoreError.invalid("内置角色 Skill 不可删除") }
        try FileManager.default.removeItem(at: skill.path)
    }
}
