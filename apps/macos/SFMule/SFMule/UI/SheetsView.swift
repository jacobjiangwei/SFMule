import SwiftUI

struct AddAgentWizardView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var step = 1
    @State private var usePreset = true
    @State private var presetID = "pm"
    @State private var customRole = ""
    @State private var displayName = ""
    @State private var username = ""
    @State private var runtimeChoice: AgentRuntimeChoice = .copilotCLI
    @State private var customProviderID = ""
    @State private var showBYOKEditor = false
    @State private var selectedModelOption = AgentModelCatalog.defaultModel
    @State private var customModel = ""
    @State private var instruction = ""
    @State private var errorMessage = ""
    @State private var selectedPlugins: Set<String> = []
    @State private var skillSource = ""
    @State private var repositorySkills: [GitHubSkill] = []
    @State private var confirmExtensions = false
    @State private var creating = false

    private var selectedPreset: RolePreset? { usePreset ? RolePresets.find(presetID) : nil }
    private var resolvedModel: String {
        if runtimeChoice == .copilotBYOK {
            let chosen = customProviderID.isEmpty
                ? store.defaultCustomProvider
                : store.customProviders.first(where: { $0.id == customProviderID })
            if let wire = chosen?.trimmedWireModel, !wire.isEmpty { return wire }
        }
        return selectedModelOption == AgentModelCatalog.customSentinel
            ? (customModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
               ? AgentModelCatalog.defaultModel(for: runtimeChoice)
               : customModel.trimmingCharacters(in: .whitespacesAndNewlines))
            : selectedModelOption
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Add an agent").font(.title3.bold())
                Spacer()
                HStack(spacing: 12) {
                    stepPill(1, String(localized: "1. Role"))
                    stepPill(2, String(localized: "2. Identity and instructions"))
                    stepPill(3, String(localized: "3. Skills"))
                }
            }
            Divider()

            if step == 1 {
                HStack {
                    Text("Choose a built-in role or define your own.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $usePreset) {
                        Text("Preset role").tag(true)
                        Text("Custom role").tag(false)
                    }.pickerStyle(.segmented).frame(width: 190)
                }
                if usePreset {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(RolePresets.all) { preset in
                            let chosen = presetID == preset.id
                            Button { presetID = preset.id } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(preset.defaultDisplayName).font(.callout.bold())
                                        Spacer()
                                        Text(preset.roleLabel).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.25), in: Capsule())
                                    }
                                    Text(preset.bio).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(chosen ? Color.accentColor : Color.white.opacity(0.1)))
                            }
                            .buttonStyle(InteractiveRowStyle(selected: chosen, baseOpacity: 0.05,
                                                             selectedColor: .accentColor, selectedOpacity: 0.22, cornerRadius: 8))
                        }
                    }
                } else {
                    TextField("Role name (required, e.g. DevOps or Security Reviewer)", text: $customRole).textFieldStyle(.roundedBorder)
                }
            } else if step == 2 {
                Text("These fields are optional. Leave them blank to use the default display name, @username, and instructions for \(selectedPreset?.roleLabel ?? customRole).")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    TextField("Display name (optional)", text: $displayName).textFieldStyle(.roundedBorder)
                    TextField("@username (generated if blank)", text: $username).textFieldStyle(.roundedBorder)
                }
                Picker("Runtime", selection: $runtimeChoice) {
                    ForEach(AgentRuntimeChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: runtimeChoice) { _, next in
                    if next == .copilotBYOK {
                        if customProviderID.isEmpty || customProviderID == CustomLLMProviderConfig.nativeSentinel {
                            customProviderID = store.defaultCustomProvider?.id ?? store.customProviders.first?.id ?? ""
                        }
                    } else if !AgentModelCatalog.contains(selectedModelOption, for: next) && selectedModelOption != AgentModelCatalog.customSentinel {
                        selectedModelOption = AgentModelCatalog.defaultModel(for: next)
                    }
                }
                if runtimeChoice == .copilotBYOK {
                    HStack(spacing: 8) {
                        CustomLLMProviderBindingPicker(store: store, selection: $customProviderID)
                        Button("添加 BYOK…") { showBYOKEditor = true }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                } else {
                    Picker("Model", selection: $selectedModelOption) {
                        ForEach(AgentModelCatalog.options(for: runtimeChoice)) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                        Divider()
                        Text("Custom model ID…").tag(AgentModelCatalog.customSentinel)
                    }
                    if selectedModelOption == AgentModelCatalog.customSentinel {
                        TextField("Enter a custom model ID", text: $customModel).textFieldStyle(.roundedBorder)
                    }
                }
                TextField("System instructions (leave blank to use the role defaults)", text: $instruction, axis: .vertical)
                    .lineLimit(3...5).textFieldStyle(.roundedBorder)
            } else {
                let skills = selectedPreset?.defaultSkills ?? RolePresets.coreSkills
                VStack(alignment: .leading, spacing: 8) {
                    Text("Built-in and role-specific skills:").font(.callout.weight(.medium))
                    HStack(spacing: 6) {
                        ForEach(skills, id: \.self) { slug in
                            Text(slug).font(.caption.monospaced()).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.cyan.opacity(0.18), in: Capsule())
                        }
                    }
                    Text("Agents get a private folder at agents/<id>/{AGENT.md, skills/, logs/agent.jsonl}. They can use the local MCP bridge to reply and mention @you when they need input.")
                        .font(.caption).foregroundStyle(.secondary)
                    AgentExtensionsPicker(
                        store: store, agentID: nil,
                        selectedPlugins: $selectedPlugins, skillSource: $skillSource,
                        repositorySkills: $repositorySkills
                    )
                }
            }

            if !errorMessage.isEmpty { Text(errorMessage).font(.caption).foregroundStyle(.red) }

            HStack {
                if step > 1 { Button("Back") { errorMessage = ""; step -= 1 } }
                Spacer()
                Button("Cancel") { dismiss() }
                if step < 3 {
                    Button("Next") { advance() }.buttonStyle(.borderedProminent)
                } else {
                    Button("Create agent") {
                        if selectedPlugins.isEmpty && skillSource.isEmpty && repositorySkills.isEmpty {
                            Task { await createAgent() }
                        } else { confirmExtensions = true }
                    }.buttonStyle(.borderedProminent).disabled(creating)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .sheet(isPresented: $showBYOKEditor) {
            CustomLLMProviderEditorSheet(store: store, existing: nil) { saved in
                customProviderID = saved.id
            }
        }
        .onAppear {
            runtimeChoice = store.defaultRuntimeChoice
            if runtimeChoice == .copilotBYOK {
                customProviderID = store.defaultCustomProvider?.id ?? store.customProviders.first?.id ?? ""
            }
            if AgentModelCatalog.contains(store.defaultModel, for: runtimeChoice) {
                selectedModelOption = store.defaultModel
            } else {
                selectedModelOption = AgentModelCatalog.customSentinel
                customModel = store.defaultModel
            }
        }
        .confirmationDialog("Create the agent and install the selected external skills and plugins? They apply only to this agent. Check their sources and what they can run first.", isPresented: $confirmExtensions) {
            Button("Create and install") { Task { await createAgent() } }
        }
    }

    private func createAgent() async {
        guard let workspaceID = store.activeWorkspaceID else { errorMessage = String(localized: "Choose a workspace first."); return }
        creating = true
        defer { creating = false }
        let boundCustomProviderID: String? = switch runtimeChoice {
        case .copilotCLI, .claudeCLI:
            CustomLLMProviderConfig.nativeSentinel
        case .copilotBYOK:
            customProviderID.isEmpty ? nil : customProviderID
        }
        guard let id = await store.addAgent(
            presetID: usePreset ? presetID : nil, customRole: customRole,
            username: username, displayName: displayName,
            provider: runtimeChoice.cliProvider, model: resolvedModel, instruction: instruction,
            customProviderID: boundCustomProviderID
        ) else { errorMessage = store.statusBanner ?? String(localized: "Could not create the agent."); return }
        let extensions = AgentExtensions(paths: store.paths)
        do {
            try store.beginWorkspaceConfiguration(workspaceID)
            defer { store.endWorkspaceConfiguration(workspaceID) }
            if !selectedPlugins.isEmpty {
                let catalog = try await extensions.browsePlugins(query: "")
                for name in selectedPlugins.sorted() {
                    guard let plugin = catalog.first(where: { $0.id == name }) else {
                        throw StoreError.invalid(String(localized: "The plugin \(name) is no longer in the official catalog."))
                    }
                    try await extensions.installPlugin(plugin, workspaceID: workspaceID, agentID: id)
                }
            }
            if !skillSource.isEmpty {
                try await extensions.importSkill(skillSource, workspaceID: workspaceID, agentID: id)
            }
            try await extensions.installRepositorySkills(repositorySkills, workspaceID: workspaceID, agentID: id)
        } catch {
            store.statusBanner = String(localized: "The agent was created, but an extension could not be installed: \(error.localizedDescription). Retry from the agent details.")
        }
        dismiss()
    }

    private func stepPill(_ n: Int, _ title: String) -> some View {
        Text(title)
            .font(.caption.weight(step == n ? .bold : .regular))
            .foregroundStyle(step == n ? .white : (step > n ? .green : .secondary))
    }

    private func advance() {
        errorMessage = ""
        if step == 1 && !usePreset && customRole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = String(localized: "Enter a role name if you are not using a preset.")
            return
        }
        if step == 2 {
            let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^@", with: "", options: .regularExpression)
            if !trimmed.isEmpty && trimmed.range(of: "^[a-zA-Z][a-zA-Z0-9_-]*$", options: .regularExpression) == nil {
                errorMessage = String(localized: "The @username must start with an English letter and contain only letters, numbers, underscores, and hyphens.")
                return
            }
        }
        step += 1
    }
}
