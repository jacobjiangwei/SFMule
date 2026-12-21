import AppKit
import SwiftUI

struct AgentExtensionsPicker: View {
    let store: AppStore
    let agentID: String?
    @Binding var selectedPlugins: Set<String>
    @Binding var skillSource: String
    var repositorySkills: Binding<[GitHubSkill]>? = nil

    @State private var catalog: [MarketplacePlugin] = []
    @State private var installed: [InstalledExtension] = []
    @State private var skills: [InstalledExtension] = []
    @State private var query = ""
    @State private var searching = false
    @State private var searchError: String?
    @State private var errorMessage = ""
    @State private var busy = false
    @State private var pendingPlugin: MarketplacePlugin?
    @State private var removingPlugin: InstalledExtension?
    @State private var removingSkill: InstalledExtension?
    @State private var confirmSkill = false
    @State private var showGitHubSkills = false

    private var manager: AgentExtensions { AgentExtensions(paths: store.paths) }
    private var workspaceID: String? { store.activeWorkspaceID }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Skill 与 Plugin · 当前 Agent 独立安装").font(.callout.bold())
            Text("内置角色 Skill 将自动写入此 Agent 的独立目录。外部扩展可能包含指令、工具或可执行钩子；安装前请核对来源。")
                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            if agentID != nil {
                ForEach(skills) { skill in
                    HStack {
                        Text(skill.name).font(.caption.monospaced())
                        Spacer()
                        if !RolePresets.coreSkills.contains(skill.name),
                           !RolePresets.all.contains(where: { "role-\($0.id)" == skill.name }) {
                            Button("删除") { removingSkill = skill }.disabled(busy)
                        }
                    }
                }
                ForEach(installed) { plugin in
                    HStack {
                        Text(plugin.name).font(.caption.monospaced())
                        Spacer()
                        Button("卸载") { removingPlugin = plugin }.disabled(busy)
                    }
                }
            }
            HStack {
                TextField("搜索官方 awesome-copilot Plugin", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button("搜索") { Task { await search() } }.disabled(searching)
            }
            if let searchError { Text(searchError).font(.caption).foregroundStyle(.secondary) }
            if !catalog.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(catalog.prefix(30)) { plugin in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(plugin.name).font(InterfaceTypography.secondary.bold())
                                    Text(plugin.description).font(InterfaceTypography.metadata).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                if agentID == nil {
                                    Toggle("选择", isOn: Binding(
                                        get: { selectedPlugins.contains(plugin.id) },
                                        set: { on in if on { selectedPlugins.insert(plugin.id) } else { selectedPlugins.remove(plugin.id) } }
                                    )).labelsHidden()
                                } else {
                                    Button(installed.contains(where: { $0.name == plugin.id }) ? "已安装" : "安装") {
                                        pendingPlugin = plugin
                                    }
                                    .disabled(busy || installed.contains(where: { $0.name == plugin.id }))
                                }
                            }.padding(5)
                        }
                    }
                }.frame(maxHeight: 160)
            }
            HStack {
                Text("导入 Skill").font(.caption.weight(.semibold))
                Spacer()
                Button("从 GitHub 仓库…") { showGitHubSkills = true }.disabled(busy)
            }
            if let repositorySkills, !repositorySkills.wrappedValue.isEmpty {
                HStack {
                    Text("已选 \(repositorySkills.wrappedValue.map(\.name).joined(separator: "、"))")
                        .font(.caption).lineLimit(2)
                    Spacer()
                    Button("移除选择") { repositorySkills.wrappedValue = [] }
                }
            }
            HStack {
                TextField("HTTPS SKILL.md 地址或本地 Skill 文件/目录", text: $skillSource)
                    .textFieldStyle(.roundedBorder)
                Button("选本地…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK { skillSource = panel.url?.path ?? "" }
                }
                if agentID != nil {
                    Button("导入 Skill") { confirmSkill = true }
                        .disabled(busy || skillSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if !errorMessage.isEmpty { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .task { refresh(); await search() }
        .sheet(isPresented: $showGitHubSkills) {
            let targetWorkspaceID = workspaceID
            GitHubSkillPicker(installNow: agentID != nil) { skills in
                if let repositorySkills {
                    repositorySkills.wrappedValue = skills
                } else {
                    guard let targetWorkspaceID, targetWorkspaceID == workspaceID, let agentID,
                          store.agentConfigs.contains(where: { $0.memberID == agentID }) else {
                        throw StoreError.invalid("当前 Agent 或工作区已改变，请重新打开配置")
                    }
                    try store.beginWorkspaceConfiguration(targetWorkspaceID)
                    defer { store.endWorkspaceConfiguration(targetWorkspaceID) }
                    try await manager.installRepositorySkills(skills, workspaceID: targetWorkspaceID, agentID: agentID)
                    refresh()
                }
            }
        }
        .confirmationDialog("安装来自 \(pendingPlugin?.marketplace ?? "") 的 \(pendingPlugin?.name ?? "")？仅此 Agent 加载；插件可能包含工具和钩子。", isPresented: Binding(
            get: { pendingPlugin != nil }, set: { if !$0 { pendingPlugin = nil } }
        )) {
            Button("确认安装") {
                guard let plugin = pendingPlugin else { return }
                pendingPlugin = nil
                Task { await install(plugin) }
            }
        }
        .confirmationDialog("导入外部 Skill？请先核对来源与 SKILL.md 中的指令。仅此 Agent 加载。", isPresented: $confirmSkill) {
            Button("确认导入") { Task { await importSkill() } }
        }
        .confirmationDialog("卸载 \(removingPlugin?.name ?? "")？仅从当前 Agent 移除。", isPresented: Binding(
            get: { removingPlugin != nil }, set: { if !$0 { removingPlugin = nil } }
        )) {
            Button("卸载", role: .destructive) {
                guard let plugin = removingPlugin else { return }
                removingPlugin = nil
                Task { await uninstall(plugin) }
            }
        }
        .confirmationDialog("删除 \(removingSkill?.name ?? "")？仅从当前 Agent 移除。", isPresented: Binding(
            get: { removingSkill != nil }, set: { if !$0 { removingSkill = nil } }
        )) {
            Button("删除", role: .destructive) {
                guard let skill = removingSkill, let workspaceID, let agentID else { return }
                removingSkill = nil
                do {
                    try manager.removeSkill(skill, workspaceID: workspaceID, agentID: agentID)
                    refresh(); errorMessage = ""
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }

    private func search() async {
        searching = true
        defer { searching = false }
        do { catalog = try await manager.browsePlugins(query: query); searchError = nil }
        catch { searchError = "Plugin 目录无法读取：\(error.localizedDescription)" }
    }

    private func refresh() {
        guard let workspaceID, store.deletingWorkspaceID != workspaceID, let agentID else { return }
        if let member = store.members.first(where: { $0.id == agentID }),
           let config = store.agentConfigs.first(where: { $0.memberID == agentID }) {
            do {
                try store.paths.ensureAgentHome(workspaceID, member: member, instruction: config.systemInstruction, presetID: config.presetID)
            } catch { errorMessage = error.localizedDescription }
        }
        installed = manager.installedPlugins(workspaceID: workspaceID, agentID: agentID)
        skills = manager.installedSkills(workspaceID: workspaceID, agentID: agentID)
    }

    private func uninstall(_ plugin: InstalledExtension) async {
        guard let workspaceID, let agentID else { return }
        busy = true
        defer { busy = false }
        do {
            try store.beginWorkspaceConfiguration(workspaceID)
            defer { store.endWorkspaceConfiguration(workspaceID) }
            try await manager.uninstallPlugin(plugin, workspaceID: workspaceID, agentID: agentID)
            refresh(); errorMessage = ""
        } catch { errorMessage = error.localizedDescription }
    }

    private func install(_ plugin: MarketplacePlugin) async {
        guard let workspaceID, let agentID else { return }
        busy = true
        defer { busy = false }
        do {
            try store.beginWorkspaceConfiguration(workspaceID)
            defer { store.endWorkspaceConfiguration(workspaceID) }
            try await manager.installPlugin(plugin, workspaceID: workspaceID, agentID: agentID)
            refresh(); errorMessage = ""
        } catch { errorMessage = error.localizedDescription }
    }

    private func importSkill() async {
        guard let workspaceID, let agentID else { return }
        busy = true
        defer { busy = false }
        do {
            try store.beginWorkspaceConfiguration(workspaceID)
            defer { store.endWorkspaceConfiguration(workspaceID) }
            try await manager.importSkill(skillSource, workspaceID: workspaceID, agentID: agentID)
            skillSource = ""; refresh(); errorMessage = ""
        } catch { errorMessage = error.localizedDescription }
    }
}
