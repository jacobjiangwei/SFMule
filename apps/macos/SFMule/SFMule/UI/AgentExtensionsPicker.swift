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
            Text("Skills and plugins for this agent").font(.callout.bold())
            Text("Built-in role skills go in this agent’s own folder. External extensions may contain instructions, tools, or executable hooks. Verify the source before installing.")
                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            if agentID != nil {
                ForEach(skills) { skill in
                    HStack {
                        Text(skill.name).font(.caption.monospaced())
                        Spacer()
                        if !RolePresets.coreSkills.contains(skill.name),
                           !RolePresets.all.contains(where: { "role-\($0.id)" == skill.name }) {
                            Button("Delete") { removingSkill = skill }.disabled(busy)
                        }
                    }
                }
                ForEach(installed) { plugin in
                    HStack {
                        Text(plugin.name).font(.caption.monospaced())
                        Spacer()
                        Button("Uninstall") { removingPlugin = plugin }.disabled(busy)
                    }
                }
            }
            HStack {
                TextField("Search official awesome-copilot plugins", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button("Search") { Task { await search() } }.disabled(searching)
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
                                    Toggle("Select", isOn: Binding(
                                        get: { selectedPlugins.contains(plugin.id) },
                                        set: { on in if on { selectedPlugins.insert(plugin.id) } else { selectedPlugins.remove(plugin.id) } }
                                    )).labelsHidden()
                                } else {
                                    Button(installed.contains(where: { $0.name == plugin.id }) ? "Installed" : "Install") {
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
                Text("Import skill").font(.caption.weight(.semibold))
                Spacer()
                Button("From GitHub repository…") { showGitHubSkills = true }.disabled(busy)
            }
            if let repositorySkills, !repositorySkills.wrappedValue.isEmpty {
                HStack {
                    Text("Selected: \(repositorySkills.wrappedValue.map(\.name).joined(separator: ", "))")
                        .font(.caption).lineLimit(2)
                    Spacer()
                    Button("Clear selection") { repositorySkills.wrappedValue = [] }
                }
            }
            HStack {
                TextField("HTTPS URL for SKILL.md or a local skill file or folder", text: $skillSource)
                    .textFieldStyle(.roundedBorder)
                Button("Choose local file…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK { skillSource = panel.url?.path ?? "" }
                }
                if agentID != nil {
                    Button("Import skill") { confirmSkill = true }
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
                        throw StoreError.invalid(String(localized: "The agent or workspace changed. Reopen configuration."))
                    }
                    try store.beginWorkspaceConfiguration(targetWorkspaceID)
                    defer { store.endWorkspaceConfiguration(targetWorkspaceID) }
                    try await manager.installRepositorySkills(skills, workspaceID: targetWorkspaceID, agentID: agentID)
                    refresh()
                }
            }
        }
        .confirmationDialog("Install the plugin from \(pendingPlugin?.marketplace ?? "") named \(pendingPlugin?.name ?? "")? It applies only to this agent and may contain tools and hooks.", isPresented: Binding(
            get: { pendingPlugin != nil }, set: { if !$0 { pendingPlugin = nil } }
        )) {
            Button("Confirm install") {
                guard let plugin = pendingPlugin else { return }
                pendingPlugin = nil
                Task { await install(plugin) }
            }
        }
        .confirmationDialog("Import an external skill? Verify the source and instructions in SKILL.md first. It applies only to this agent.", isPresented: $confirmSkill) {
            Button("Confirm import") { Task { await importSkill() } }
        }
        .confirmationDialog("Uninstall \(removingPlugin?.name ?? "") from this agent only?", isPresented: Binding(
            get: { removingPlugin != nil }, set: { if !$0 { removingPlugin = nil } }
        )) {
            Button("Uninstall", role: .destructive) {
                guard let plugin = removingPlugin else { return }
                removingPlugin = nil
                Task { await uninstall(plugin) }
            }
        }
        .confirmationDialog("Delete \(removingSkill?.name ?? "") from this agent only?", isPresented: Binding(
            get: { removingSkill != nil }, set: { if !$0 { removingSkill = nil } }
        )) {
            Button("Delete", role: .destructive) {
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
        catch { searchError = String(localized: "Could not load the plugin catalog: \(error.localizedDescription)") }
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
