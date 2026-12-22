import SwiftUI

private enum AgentDetailTab: CaseIterable {
    case logs, usage, config

    var title: LocalizedStringKey {
        switch self {
        case .logs: "Live activity"
        case .usage: "Usage"
        case .config: "Configuration"
        }
    }
}

struct AgentsWorkspaceView: View {
    @Bindable var store: AppStore
    @State private var detailTab: AgentDetailTab = .logs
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

    private var selectedMember: Member? {
        guard let id = store.selectedAgentID else { return nil }
        return store.agents.first(where: { $0.id == id })
    }

    private var selectedConfig: AgentConfig? {
        selectedMember.flatMap { m in store.agentConfigs.first(where: { $0.memberID == m.id }) }
    }

    var body: some View {
        if let member = selectedMember, let config = selectedConfig, let wsID = store.activeWorkspaceID {
            detailPage(member: member, config: config, wsID: wsID)
        } else {
            rosterPage
        }
    }

    private var rosterPage: some View {
        let totalTokens = store.agentUsages.values.reduce(0) { $0 + $1.totalTokens }
        let records = store.agentUsages.values.reduce(0) { $0 + $1.recordCount }
        let totalCredits = store.agentUsages.values.reduce(0.0) { $0 + $1.credits }
        let unknownCredits = store.agentUsages.values.reduce(0) { $0 + $1.unknownCreditRecords }
        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agents (\(store.agents.count))").font(.headline)
                    Text(records == 0 ? "No usage reported yet. Select an agent for its activity and details."
                        : "Recorded: \(UsageFormat.tokens(totalTokens)) tokens · \(UsageFormat.reportedCredits(totalCredits, records: records, unknown: unknownCredits)) credits")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.showAddAgent = true } label: {
                    Label("Add Agent", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            if store.agents.isEmpty {
                VStack(spacing: 10) {
                    Text("No agents in this workspace").font(.headline)
                    Button("Add your first agent") { store.showAddAgent = true }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.agents) { agent in
                            let cfg = store.agentConfigs.first(where: { $0.memberID == agent.id })
                            let live = store.agentStates[agent.id] ?? AgentLiveState()
                            let usage = store.agentUsages[agent.id] ?? AgentUsageSummary()
                            Button {
                                detailTab = .logs
                                store.selectedAgentID = agent.id
                            } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(alignment: .top, spacing: 12) {
                                        ZStack(alignment: .bottomTrailing) {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(Color.purple.opacity(0.55)).frame(width: 40, height: 40)
                                            Text(String(agent.displayName.prefix(1)).uppercased())
                                                .font(.headline).foregroundStyle(.white)
                                            Circle().fill(statusColor(live.status)).frame(width: 10, height: 10)
                                                .overlay(Circle().stroke(Color(red: 0.10, green: 0.11, blue: 0.13), lineWidth: 2))
                                                .offset(x: 2, y: 2)
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(agent.displayName).font(InterfaceTypography.primary.weight(.semibold))
                                                Text(agent.role).font(InterfaceTypography.metadata).padding(.horizontal, 6).padding(.vertical, 1)
                                                    .background(Color.purple.opacity(0.24), in: Capsule())
                                            }
                                            Text("@\(agent.username)\(cfg.map { " · \(store.runtimeSummary(for: $0))" } ?? "")")
                                                .font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                            Text(live.status == .working ? live.activity : agent.bio)
                                                .font(InterfaceTypography.secondary).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }
                                    HStack(spacing: 10) {
                                        usageChip("Tokens", UsageFormat.reportedTokens(usage.totalTokens, usage), .cyan)
                                        usageChip("Cache", UsageFormat.reportedTokens(usage.cacheReadTokens, usage), .mint)
                                        usageChip("Credits", UsageFormat.reportedCredits(usage), .orange)
                                        usageChip(String(localized: "Calls"), UsageFormat.reportedCalls(usage), .secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.07)))
                            }
                            .buttonStyle(InteractiveRowStyle(baseOpacity: 0.05, cornerRadius: 10))
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func detailPage(member: Member, config: AgentConfig, wsID: String) -> some View {
        let live = store.agentStates[member.id] ?? AgentLiveState()
        let usage = store.agentUsages[member.id] ?? AgentUsageSummary()
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button { store.selectedAgentID = nil } label: {
                        Label("All agents", systemImage: "chevron.left")
                    }.buttonStyle(.bordered).controlSize(.small).fixedSize()
                    Spacer(minLength: 8)
                    Button("Folder") {
                        store.revealInFinder(store.paths.agentHomeDir(wsID, agentID: member.id).path)
                    }.buttonStyle(.bordered).controlSize(.small).fixedSize()
                    if live.status == .working {
                        Button("Stop turn", role: .destructive) {
                            Task { await store.stopAgent(member.id) }
                        }.buttonStyle(.bordered).controlSize(.small).fixedSize()
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        agentIdentity(member)
                        Spacer(minLength: 0)
                        quickModelPicker(config)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) {
                        agentIdentity(member)
                        quickModelPicker(config)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        activityLabel(live)
                        usageLabel(usage)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) {
                        activityLabel(live)
                        usageLabel(usage)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            HStack {
                Picker("Agent details", selection: $detailTab) {
                    ForEach(AgentDetailTab.allCases, id: \.self) { t in Text(t.title).tag(t) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 300)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 8)

            Group {
                switch detailTab {
                case .logs:
                    AgentFileLogView(store: store, workspaceID: wsID, agentID: member.id)
                        .id("\(wsID):\(member.id)")
                case .usage:
                    AgentUsagePanelView(store: store, workspaceID: wsID, agentID: member.id)
                        .id(member.id)
                case .config:
                    configPane(config: config)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
        .onAppear { syncDraft(config) }
        .onChange(of: config) { _, next in syncDraft(next) }
        .task(id: member.id) { await refreshMCPServers(workspaceID: wsID, agentID: member.id) }
        .sheet(isPresented: $showBYOKEditor) {
            CustomLLMProviderEditorSheet(store: store, existing: nil) { saved in
                customProviderDraft = saved.id
            }
        }
    }

    private func agentIdentity(_ member: Member) -> some View {
        HStack(spacing: 7) {
            Text(member.displayName).font(.headline).lineLimit(1).layoutPriority(1)
                .help(member.displayName)
            Text(member.role).font(InterfaceTypography.metadata).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.purple.opacity(0.25), in: Capsule()).help(member.role)
            Text("@\(member.username)").font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).help("@\(member.username)")
        }
    }

    @ViewBuilder
    private func quickModelPicker(_ config: AgentConfig) -> some View {
        let choice = store.runtimeChoice(for: config)
        if choice == .copilotBYOK {
            Text(store.runtimeSummary(for: config))
                .font(InterfaceTypography.metadata.monospaced())
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.cyan.opacity(0.14), in: Capsule())
                .foregroundStyle(.cyan)
                .lineLimit(1)
        } else {
            let options = AgentModelCatalog.options(for: choice)
            Picker("Model", selection: $selectedModelOption) {
                ForEach(options) { opt in Text(opt.id).tag(opt.id) }
                if !AgentModelCatalog.contains(config.model, for: choice) {
                    Text(config.model).tag(AgentModelCatalog.customSentinel)
                }
            }
            .labelsHidden().frame(width: 165)
            .onChange(of: selectedModelOption) { _, next in
                guard next != AgentModelCatalog.customSentinel, next != config.model else { return }
                var updated = config; updated.model = next
                Task { await store.saveAgentConfig(updated) }
            }
        }
    }

    private func activityLabel(_ live: AgentLiveState) -> some View {
        Label(live.activity, systemImage: "circle.fill")
            .font(InterfaceTypography.secondary).foregroundStyle(statusColor(live.status)).lineLimit(1).help(live.activity)
    }

    private func usageLabel(_ usage: AgentUsageSummary) -> some View {
        Text(usage.recordCount == 0 ? "No usage reported yet"
            : "In \(UsageFormat.tokens(usage.inputTokens)) / Out \(UsageFormat.tokens(usage.outputTokens)) · Credits \(UsageFormat.reportedCredits(usage)) · Calls \(UsageFormat.reportedCalls(usage))")
            .font(InterfaceTypography.secondary.monospaced()).foregroundStyle(.secondary).lineLimit(1)
    }

    private func configPane(config: AgentConfig) -> some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Runtime") {
                Picker("Runtime", selection: $runtimeChoiceDraft) {
                    ForEach(AgentRuntimeChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                .onChange(of: runtimeChoiceDraft) { _, next in
                    if next == .copilotBYOK {
                        if customProviderDraft == CustomLLMProviderConfig.nativeSentinel {
                            customProviderDraft = store.defaultCustomProvider?.id ?? store.customProviders.first?.id ?? ""
                        }
                    } else if !AgentModelCatalog.contains(selectedModelOption, for: next) && selectedModelOption != AgentModelCatalog.customSentinel {
                        selectedModelOption = AgentModelCatalog.defaultModel(for: next)
                    }
                }
            }
            if runtimeChoiceDraft == .copilotBYOK {
                LabeledContent("BYOK Profile") {
                    HStack(spacing: 8) {
                        CustomLLMProviderBindingPicker(store: store, selection: $customProviderDraft)
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        Button("添加…") { showBYOKEditor = true }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            } else {
                LabeledContent("Model") {
                    Picker("Model", selection: $selectedModelOption) {
                        ForEach(AgentModelCatalog.options(for: runtimeChoiceDraft)) { opt in Text(opt.label).tag(opt.id) }
                        Divider()
                        Text("Custom model ID…").tag(AgentModelCatalog.customSentinel)
                    }.labelsHidden().frame(maxWidth: 280)
                }
            }
            HStack(spacing: 12) {
                Toggle("Enabled", isOn: $enabledDraft).toggleStyle(.switch).fixedSize()
                Spacer()
                Button("Save configuration") {
                    var updated = config
                    updated.provider = runtimeChoiceDraft.cliProvider
                    switch runtimeChoiceDraft {
                    case .copilotCLI, .claudeCLI:
                        updated.customProviderID = CustomLLMProviderConfig.nativeSentinel
                        updated.model = selectedModelOption == AgentModelCatalog.customSentinel
                            ? (customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                               ? AgentModelCatalog.defaultModel(for: runtimeChoiceDraft)
                               : customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines))
                            : selectedModelOption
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
                    Task { await store.saveAgentConfig(updated) }
                }.buttonStyle(.borderedProminent).controlSize(.small).fixedSize()
            }
            if runtimeChoiceDraft != .copilotBYOK && selectedModelOption == AgentModelCatalog.customSentinel {
                TextField("Enter a custom model ID", text: $customModelDraft).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
            }
            Text("System instructions").font(InterfaceTypography.secondary.weight(.semibold)).foregroundStyle(.secondary)
            TextEditor(text: $instructionDraft)
                .font(InterfaceTypography.primary).scrollContentBackground(.hidden).padding(8)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .frame(height: 130)
            AgentExtensionsPicker(
                store: store, agentID: config.memberID,
                selectedPlugins: $selectedPlugins, skillSource: $skillSource
            )
            HStack {
                Text("MCP servers for this agent").font(.callout.bold())
                Spacer()
                Button("Refresh list") {
                    if let wsID = store.activeWorkspaceID {
                        Task { await refreshMCPServers(workspaceID: wsID, agentID: config.memberID) }
                    }
                }.buttonStyle(.borderless)
            }
            Text("Only selected MCP servers are enabled; the SFMule bridge is always available. Saved changes apply on the next turn.")
                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            ForEach(mcpChoices, id: \.self) { name in
                Toggle(name, isOn: Binding(
                    get: { enabledMcpDraft.contains(name) },
                    set: { on in
                        if on { enabledMcpDraft.insert(name) }
                        else { enabledMcpDraft.remove(name) }
                    }
                )).toggleStyle(.switch).font(InterfaceTypography.secondary)
            }
            if !mcpError.isEmpty { Text(mcpError).font(.caption).foregroundStyle(.red) }
            Text("CLI tools for this agent").font(.callout.bold())
            Text("The model cannot see disabled tools. Enabled tools still require approval in Ask mode.")
                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            ForEach(AgentToolCatalog.builtins, id: \.id) { tool in
                Toggle("\(tool.label)（\(tool.id)）", isOn: Binding(
                    get: { !disabledToolsDraft.contains(tool.id) },
                    set: { on in
                        if on { disabledToolsDraft.remove(tool.id) }
                        else { disabledToolsDraft.insert(tool.id) }
                    }
                )).toggleStyle(.switch).font(InterfaceTypography.secondary)
            }
            Spacer()
        }
        }
    }

    private func usageChip(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(InterfaceTypography.secondary.monospaced().bold()).foregroundStyle(color)
            Text(label).font(InterfaceTypography.metadata).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func syncDraft(_ config: AgentConfig) {
        let choice = store.runtimeChoice(for: config)
        runtimeChoiceDraft = choice
        let rawCustom = config.customProviderID ?? ""
        customProviderDraft = rawCustom == CustomLLMProviderConfig.nativeSentinel ? "" : rawCustom
        if AgentModelCatalog.contains(config.model, for: choice) {
            selectedModelOption = config.model; customModelDraft = ""
        } else {
            selectedModelOption = AgentModelCatalog.customSentinel; customModelDraft = config.model
        }
        instructionDraft = config.systemInstruction
        enabledMcpDraft = Set(config.enabledMcpServers)
        disabledToolsDraft = Set(config.disabledTools)
        enabledDraft = config.enabled
    }

    private func refreshMCPServers(workspaceID: String, agentID: String) async {
        do {
            mcpChoices = try await AgentExtensions(paths: store.paths).availableMCPServers(
                workspaceID: workspaceID, agentID: agentID
            )
            mcpError = ""
        } catch { mcpError = error.localizedDescription }
    }
}
