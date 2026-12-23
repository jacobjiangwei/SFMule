import SwiftUI

struct AgentsWorkspaceView: View {
    @Bindable var store: AppStore
    @State private var selectedModelOption = AgentModelCatalog.defaultModel
    @State private var customModelDraft = ""
    @State private var instructionDraft = ""
    @State private var runtimeChoiceDraft: AgentRuntimeChoice = .copilotCLI
    @State private var customProviderDraft = ""
    @State private var showBYOKEditor = false
    @State private var enabledDraft = true
    @State private var selectedPlugins: Set<String> = []
    @State private var mcpChoices: [String] = []
    @State private var enabledMcpDraft: Set<String> = []
    @State private var disabledToolsDraft: Set<String> = []
    @State private var mcpError = ""
    @State private var skillSource = ""
    @State private var installedSkillsCount = 0
    @State private var installedPluginsCount = 0
    @State private var justSaved = false
    @State private var savedResetTask: Task<Void, Never>?

    private var selectedMember: Member? {
        guard let id = store.selectedAgentID else { return nil }
        return store.agents.first(where: { $0.id == id })
    }

    private var selectedConfig: AgentConfig? {
        selectedMember.flatMap { m in store.agentConfigs.first(where: { $0.memberID == m.id }) }
    }

    private var resolvedModelDraft: String {
        if runtimeChoiceDraft == .copilotBYOK {
            let cleanBYOK = customProviderDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenID = (cleanBYOK.isEmpty || cleanBYOK == CustomLLMProviderConfig.nativeSentinel) ? nil : cleanBYOK
            let chosenProfile = chosenID.flatMap { id in store.customProviders.first(where: { $0.id == id }) } ?? store.defaultCustomProvider
            if let wireModel = chosenProfile?.trimmedWireModel, !wireModel.isEmpty {
                return wireModel
            }
            return selectedConfig?.model ?? AgentModelCatalog.defaultModel
        }
        if selectedModelOption == AgentModelCatalog.customSentinel {
            let trimmed = customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? AgentModelCatalog.defaultModel(for: runtimeChoiceDraft) : trimmed
        }
        return selectedModelOption
    }

    var body: some View {
        if let member = selectedMember, let config = selectedConfig, let wsID = store.activeWorkspaceID {
            detailPage(member: member, config: config, wsID: wsID)
        } else {
            AgentOverviewRosterView(store: store)
        }
    }

    private func detailPage(member: Member, config: AgentConfig, wsID: String) -> some View {
        let live = store.agentStates[member.id] ?? AgentLiveState()
        let category = AgentRoleCategory.category(for: member, config: config)
        let dirty = dirtySections(for: config)
        let hasUnsaved = !dirty.isEmpty || enabledDraft != config.enabled
        let showSaveBar = hasUnsaved
            || store.selectedAgentSection == .runtime
            || store.selectedAgentSection == .instructions
            || store.selectedAgentSection == .tools

        return VStack(spacing: 0) {
            AgentDetailHeaderView(
                member: member,
                category: category,
                live: live,
                enabledDraft: $enabledDraft,
                onOpenFolder: {
                    store.revealInFinder(store.paths.agentHomeDir(wsID, agentID: member.id).path)
                },
                onStopTurn: {
                    Task { await store.stopAgent(member.id) }
                }
            )
            Divider().overlay(Color.white.opacity(0.08))

            AgentDetailSectionTabsView(
                selection: $store.selectedAgentSection,
                dirtySections: dirty
            )
            Divider().overlay(Color.white.opacity(0.08))

            Group {
                switch store.selectedAgentSection {
                case .runtime:
                    AgentRuntimeConfigSection(
                        store: store,
                        member: member,
                        config: config,
                        runtimeChoiceDraft: $runtimeChoiceDraft,
                        customProviderDraft: $customProviderDraft,
                        selectedModelOption: $selectedModelOption,
                        customModelDraft: $customModelDraft,
                        enabledToolsCount: AgentToolCatalog.builtins.count - disabledToolsDraft.count,
                        enabledMCPCount: enabledMcpDraft.count,
                        installedSkillsCount: installedSkillsCount,
                        installedPluginsCount: installedPluginsCount,
                        onAddBYOK: { showBYOKEditor = true },
                        onJumpSection: { store.selectedAgentSection = $0 }
                    )
                case .instructions:
                    AgentInstructionsConfigSection(
                        member: member,
                        preset: RolePresets.find(config.presetID),
                        instructionDraft: $instructionDraft
                    )
                case .extensions:
                    ScrollView {
                        AgentExtensionsPicker(
                            store: store,
                            agentID: config.memberID,
                            selectedPlugins: $selectedPlugins,
                            skillSource: $skillSource,
                            onCountsChanged: { skills, plugins in
                                installedSkillsCount = skills
                                installedPluginsCount = plugins
                            }
                        )
                        .padding(.bottom, 16)
                    }
                case .tools:
                    AgentToolsAndMCPConfigSection(
                        mcpChoices: mcpChoices,
                        mcpError: mcpError,
                        enabledMcpDraft: $enabledMcpDraft,
                        disabledToolsDraft: $disabledToolsDraft,
                        onRefreshMCP: {
                            Task { await refreshMCPServers(workspaceID: wsID, agentID: config.memberID) }
                        }
                    )
                case .activity:
                    AgentActivityUsageView(store: store, workspaceID: wsID, agentID: member.id)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if showSaveBar {
                AgentConfigSaveBarView(
                    hasUnsavedChanges: hasUnsaved,
                    justSaved: justSaved,
                    onReset: { syncDraft(config) },
                    onSave: { saveConfig(config) }
                )
            }
        }
        .onAppear { syncDraft(config) }
        .onChange(of: member.id) { _, _ in
            justSaved = false
            syncDraft(config)
        }
        .onChange(of: config) { _, next in syncDraft(next) }
        .task(id: "\(wsID):\(member.id)") {
            refreshExtensionCounts(workspaceID: wsID, agentID: member.id)
            await refreshMCPServers(workspaceID: wsID, agentID: member.id)
        }
        .sheet(isPresented: $showBYOKEditor) {
            CustomLLMProviderEditorSheet(store: store, existing: nil) { saved in
                customProviderDraft = saved.id
            }
        }
    }

    private func dirtySections(for config: AgentConfig) -> Set<AgentWorkbenchSection> {
        var dirty: Set<AgentWorkbenchSection> = []
        let savedChoice = store.runtimeChoice(for: config)
        let savedBYOK = (config.customProviderID ?? "") == CustomLLMProviderConfig.nativeSentinel ? "" : (config.customProviderID ?? "")
        let draftBYOK = customProviderDraft == CustomLLMProviderConfig.nativeSentinel ? "" : customProviderDraft
        if runtimeChoiceDraft != savedChoice
            || (runtimeChoiceDraft == .copilotBYOK && draftBYOK != savedBYOK)
            || (runtimeChoiceDraft != .copilotBYOK && resolvedModelDraft != config.model) {
            dirty.insert(.runtime)
        }
        if instructionDraft != config.systemInstruction {
            dirty.insert(.instructions)
        }
        if enabledMcpDraft.sorted() != config.enabledMcpServers.sorted()
            || disabledToolsDraft.sorted() != config.disabledTools.sorted() {
            dirty.insert(.tools)
        }
        return dirty
    }

    private func saveConfig(_ config: AgentConfig) {
        var updated = config
        updated.provider = runtimeChoiceDraft.cliProvider
        switch runtimeChoiceDraft {
        case .copilotCLI, .claudeCLI:
            updated.customProviderID = CustomLLMProviderConfig.nativeSentinel
            updated.model = resolvedModelDraft
        case .copilotBYOK:
            let cleanBYOK = customProviderDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.customProviderID = (cleanBYOK.isEmpty || cleanBYOK == CustomLLMProviderConfig.nativeSentinel) ? nil : cleanBYOK
            let chosenProfile = updated.customProviderID.flatMap { id in store.customProviders.first(where: { $0.id == id }) } ?? store.defaultCustomProvider
            if let wireModel = chosenProfile?.trimmedWireModel, !wireModel.isEmpty {
                updated.model = wireModel
            }
        }
        updated.systemInstruction = instructionDraft
        updated.enabledMcpServers = enabledMcpDraft.sorted()
        updated.disabledTools = disabledToolsDraft.sorted()
        updated.enabled = enabledDraft
        Task {
            await store.saveAgentConfig(updated)
            justSaved = true
            savedResetTask?.cancel()
            savedResetTask = Task {
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { justSaved = false }
            }
        }
    }

    private func syncDraft(_ config: AgentConfig) {
        let choice = store.runtimeChoice(for: config)
        runtimeChoiceDraft = choice
        let rawCustom = config.customProviderID ?? ""
        customProviderDraft = rawCustom == CustomLLMProviderConfig.nativeSentinel ? "" : rawCustom
        if AgentModelCatalog.contains(config.model, for: choice) {
            selectedModelOption = config.model
            customModelDraft = ""
        } else {
            selectedModelOption = AgentModelCatalog.customSentinel
            customModelDraft = config.model
        }
        instructionDraft = config.systemInstruction
        enabledMcpDraft = Set(config.enabledMcpServers)
        disabledToolsDraft = Set(config.disabledTools)
        enabledDraft = config.enabled
    }

    private func refreshExtensionCounts(workspaceID: String, agentID: String) {
        let manager = AgentExtensions(paths: store.paths)
        installedSkillsCount = manager.installedSkills(workspaceID: workspaceID, agentID: agentID).count
        installedPluginsCount = manager.installedPlugins(workspaceID: workspaceID, agentID: agentID).count
    }

    private func refreshMCPServers(workspaceID: String, agentID: String) async {
        do {
            mcpChoices = try await AgentExtensions(paths: store.paths).availableMCPServers(
                workspaceID: workspaceID, agentID: agentID
            )
            mcpError = ""
        } catch {
            mcpError = error.localizedDescription
        }
    }
}
