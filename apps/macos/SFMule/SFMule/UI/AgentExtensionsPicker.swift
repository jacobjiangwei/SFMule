import AppKit
import SwiftUI

struct AgentExtensionsPicker: View {
    private enum AddExtensionSource: String, CaseIterable, Identifiable {
        case catalog, github, custom

        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .catalog: "Plugin Catalog"
            case .github: "GitHub Repo"
            case .custom: "Local / URL"
            }
        }
    }

    let store: AppStore
    let agentID: String?
    @Binding var selectedPlugins: Set<String>
    @Binding var skillSource: String
    var repositorySkills: Binding<[GitHubSkill]>? = nil
    var onCountsChanged: ((Int, Int) -> Void)? = nil

    @State private var addSource: AddExtensionSource = .catalog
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
        VStack(alignment: .leading, spacing: 14) {
            if agentID != nil {
                AgentConfigCard(
                    icon: "sparkles",
                    title: "Installed Skills",
                    subtitle: "Role and custom skills stored in this agent’s private skills/ folder."
                ) {
                    Text("\(skills.count)")
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                } content: {
                    if skills.isEmpty {
                        Text("No skills installed yet.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(skills) { skill in
                                let isBuiltin = RolePresets.coreSkills.contains(skill.name)
                                    || RolePresets.all.contains(where: { "role-\($0.id)" == skill.name })
                                HStack {
                                    Text(skill.name).font(InterfaceTypography.secondary.monospaced())
                                    if isBuiltin {
                                        Text("Built-in")
                                            .font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Color.cyan.opacity(0.18), in: Capsule())
                                            .foregroundStyle(.cyan)
                                    }
                                    Spacer()
                                    if !isBuiltin {
                                        Button("Delete", role: .destructive) { removingSkill = skill }
                                            .buttonStyle(.bordered).controlSize(.mini).disabled(busy)
                                    }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                }

                AgentConfigCard(
                    icon: "puzzlepiece.extension",
                    title: "Installed Plugins",
                    subtitle: "Plugins enabled only for this agent."
                ) {
                    Text("\(installed.count)")
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                } content: {
                    if installed.isEmpty {
                        Text("No external plugins installed yet.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(installed) { plugin in
                                HStack {
                                    Text(plugin.name).font(InterfaceTypography.secondary.monospaced())
                                    Spacer()
                                    Button("Uninstall", role: .destructive) { removingPlugin = plugin }
                                        .buttonStyle(.bordered).controlSize(.mini).disabled(busy)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                }
            }

            AgentConfigCard(
                icon: "plus.circle",
                title: "Add Skills & Plugins",
                subtitle: "External extensions may contain instructions, tools, or hooks. Verify sources before installing."
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Extension source", selection: $addSource) {
                        ForEach(AddExtensionSource.allCases) { src in
                            Text(src.title).tag(src)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)

                    switch addSource {
                    case .catalog:
                        HStack {
                            TextField("Search official awesome-copilot plugins", text: $query)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { Task { await search() } }
                            Button("Search") { Task { await search() } }
                                .buttonStyle(.bordered).controlSize(.small).disabled(searching)
                        }
                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !catalog.isEmpty {
                            Text("Showing plugins already installed in your Copilot CLI and curated engineering plugins. Search above to browse the full catalog.")
                                .font(InterfaceTypography.metadata)
                                .foregroundStyle(.secondary)
                        }
                        if let searchError { Text(searchError).font(.caption).foregroundStyle(.secondary) }
                        if !catalog.isEmpty {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 6) {
                                    ForEach(catalog) { plugin in
                                        HStack(spacing: 8) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(plugin.name).font(InterfaceTypography.secondary.bold())
                                                    if plugin.installedInLocalCLI {
                                                        Text("In Copilot CLI")
                                                            .font(.caption2.weight(.semibold))
                                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                                            .background(Color.green.opacity(0.18), in: Capsule())
                                                            .foregroundStyle(.green)
                                                    }
                                                }
                                                Text(plugin.description).font(InterfaceTypography.metadata).foregroundStyle(.secondary).lineLimit(2)
                                            }
                                            Spacer()
                                            if agentID == nil {
                                                Toggle("Select", isOn: Binding(
                                                    get: { selectedPlugins.contains(plugin.id) },
                                                    set: { on in if on { selectedPlugins.insert(plugin.id) } else { selectedPlugins.remove(plugin.id) } }
                                                )).labelsHidden()
                                            } else {
                                                let alreadyInstalled = installed.contains(where: { $0.name == plugin.id })
                                                Button(alreadyInstalled ? "Installed" : "Install") {
                                                    pendingPlugin = plugin
                                                }
                                                .buttonStyle(.bordered).controlSize(.small)
                                                .disabled(busy || alreadyInstalled)
                                            }
                                        }
                                        .padding(8)
                                        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                                    }
                                }
                            }
                            .frame(maxHeight: 220)
                        }
                    case .github:
                        HStack {
                            Text("Browse and install skills directly from a GitHub repository.")
                                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                            Spacer()
                            Button("From GitHub repository…") { showGitHubSkills = true }
                                .buttonStyle(.borderedProminent).controlSize(.small).disabled(busy)
                        }
                        if let repositorySkills, !repositorySkills.wrappedValue.isEmpty {
                            HStack {
                                Text("Selected: \(repositorySkills.wrappedValue.map(\.name).joined(separator: ", "))")
                                    .font(.caption).lineLimit(2)
                                Spacer()
                                Button("Clear selection") { repositorySkills.wrappedValue = [] }
                                    .buttonStyle(.borderless).controlSize(.small)
                            }
                        }
                    case .custom:
                        HStack {
                            TextField("HTTPS URL for SKILL.md or a local skill file or folder", text: $skillSource)
                                .textFieldStyle(.roundedBorder)
                            Button("Choose local file…") {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = true
                                panel.canChooseDirectories = true
                                if panel.runModal() == .OK { skillSource = panel.url?.path ?? "" }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            if agentID != nil {
                                Button("Import skill") { confirmSkill = true }
                                    .buttonStyle(.borderedProminent).controlSize(.small)
                                    .disabled(busy || skillSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }

                    if !errorMessage.isEmpty { Text(errorMessage).font(.caption).foregroundStyle(.red) }
                }
            }
        }
        .task(id: agentID ?? "new") { refresh(); await search() }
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
        onCountsChanged?(skills.count, installed.count)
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
