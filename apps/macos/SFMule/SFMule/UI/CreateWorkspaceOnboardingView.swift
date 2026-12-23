import AppKit
import SwiftUI

struct CreateWorkspaceOnboardingView: View {
    @Bindable var store: AppStore
    var canCancel: Bool = false
    var initialStep: Int = 1

    @State private var step = 1
    @State private var checkingCLI = false
    @State private var customDefaultModel = ""
    @State private var selectedDefaultModelOption = AgentModelCatalog.defaultModel

    @State private var workspaceMode: WorkspaceMode = .localFolder
    @State private var gitURL = ""
    @State private var localFolderPath = ""
    @State private var name = ""
    @State private var pendingClone = false
    @State private var progressFraction: Double?
    @State private var progressStage = ""
    @State private var cloneLogs: [String] = []
    @State private var errorMessage = ""

    @State private var createdWorkspace: Workspace?
    @State private var selectedPresets: Set<String> = RolePresets.defaultSelectedIDs
    @State private var perPresetModels: [String: String] = [:]
    @State private var perPresetPlugins: [String: Set<String>] = [:]
    @State private var perPresetSkills: [String: String] = [:]
    @State private var perPresetRepositorySkills: [String: [GitHubSkill]] = [:]
    @State private var perPresetInstructions: [String: String] = [:]
    @State private var configuringPreset: RolePreset?
    @State private var finishingAgents = false
    @State private var confirmExtensions = false
    @State private var pendingInstallProvider: CLIProviderKind?
    @State private var showBYOKEditor = false
    @State private var editingBYOKProvider: CustomLLMProviderConfig?
    @State private var copiedInstallCommandFor: CLIProviderKind?

    private var selectedCLIStatus: CLIHealthStatus? {
        store.cliStatuses.first(where: { $0.provider == store.defaultRuntimeChoice.cliProvider })
    }

    private var isSelectedCLIReady: Bool {
        store.isDefaultRuntimeReady
    }

    private var runtimeChoiceBinding: Binding<AgentRuntimeChoice> {
        Binding(
            get: { store.defaultRuntimeChoice },
            set: { next in
                Task {
                    await store.selectDefaultRuntimeChoice(next)
                    syncDefaultModelDraft()
                }
            }
        )
    }

    private func syncDefaultModelDraft() {
        let choice = store.defaultRuntimeChoice
        if AgentModelCatalog.contains(store.defaultModel, for: choice) {
            selectedDefaultModelOption = store.defaultModel
            customDefaultModel = ""
        } else {
            selectedDefaultModelOption = AgentModelCatalog.customSentinel
            customDefaultModel = store.defaultModel
        }
    }

    var body: some View {
        ZStack {
            Color(red: 0.09, green: 0.10, blue: 0.13).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image("MuleMascot")
                        .resizable().scaledToFill().frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("SFMule mascot")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Welcome to SFMule").font(.title2.bold())
                        OnboardingStepHeader(currentStep: step)
                    }
                    Spacer()
                    Button { store.showAppLogs = true } label: {
                        Label("App Logs", systemImage: "terminal")
                    }.buttonStyle(.bordered).controlSize(.small)
                }

                Divider().overlay(Color.white.opacity(0.08))

                switch step {
                case 1: step1CLICheck
                case 2: step2ModelPreference
                case 3: step3CreateWorkspace
                default: step4ConfigureAgents
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage).font(.callout).foregroundStyle(.red)
                }

                Divider().overlay(Color.white.opacity(0.08))
                footerBar
            }
            .padding(26)
            .frame(maxWidth: step == 4 ? 720 : 680)
            .background(Color(red: 0.13, green: 0.14, blue: 0.18), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.1)))
            .padding(28)
        }
        .sheet(item: $configuringPreset) { preset in
            VStack(alignment: .leading, spacing: 12) {
                Text("Extensions for @\(preset.defaultUsername)").font(.headline)
                Text("Role instructions").font(.caption.weight(.semibold))
                TextEditor(text: Binding(
                    get: { perPresetInstructions[preset.id] ?? preset.systemInstruction },
                    set: { perPresetInstructions[preset.id] = $0 }
                ))
                .frame(height: 110)
                AgentExtensionsPicker(
                    store: store, agentID: nil,
                    selectedPlugins: Binding(
                        get: { perPresetPlugins[preset.id] ?? [] },
                        set: { perPresetPlugins[preset.id] = $0 }
                    ),
                    skillSource: Binding(
                        get: { perPresetSkills[preset.id] ?? "" },
                        set: { perPresetSkills[preset.id] = $0 }
                    ),
                    repositorySkills: Binding(
                        get: { perPresetRepositorySkills[preset.id] ?? [] },
                        set: { perPresetRepositorySkills[preset.id] = $0 }
                    )
                )
                Button("Done") { configuringPreset = nil }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(22).frame(width: 580)
        }
        .confirmationDialog("Install the selected plugins and import external skills? They apply only to the corresponding agent and may contain tools or executable hooks. Verify the sources first.", isPresented: $confirmExtensions) {
            Button("Confirm and finish setup") { Task { await finishAll() } }
        }
        .alert(
            pendingInstallProvider.map { "同意在终端安装 \($0.displayName)？" } ?? "",
            isPresented: Binding(
                get: { pendingInstallProvider != nil },
                set: { if !$0 { pendingInstallProvider = nil } }
            ),
            presenting: pendingInstallProvider
        ) { provider in
            Button("同意并在终端安装") {
                pendingInstallProvider = nil
                Task { await store.launchCLIInstall(provider) }
            }
            Button("复制安装命令") {
                CLIClipboard.copy(provider.installCommand)
                copiedInstallCommandFor = provider
                pendingInstallProvider = nil
            }
            Button("取消", role: .cancel) { pendingInstallProvider = nil }
        } message: { provider in
            Text("SFMule 将打开 macOS 终端并执行官方安装命令：\n\(provider.installCommand)\n\n安装完成后请返回本页点击「重新检测」。")
        }
        .sheet(isPresented: $showBYOKEditor) {
            CustomLLMProviderEditorSheet(
                store: store,
                existing: editingBYOKProvider,
                defaultToGlobalDefault: true
            )
        }
        .preferredColorScheme(.dark)
        .onAppear {
            step = initialStep
            syncDefaultModelDraft()
            if let wsID = store.pendingSetupWorkspaceID {
                createdWorkspace = store.workspaces.first(where: { $0.id == wsID })
            }
        }
        .task {
            await store.refreshCustomProviders()
            await refreshCLI()
            syncDefaultModelDraft()
        }
    }

    private var step1CLICheck: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Step 1: Check your CLI and sign-in").font(.headline)
                        Text("Choose one runtime: official Copilot CLI, official Claude CLI, or Copilot CLI + BYOK (DeepSeek, OpenRouter, Ollama, etc.).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(checkingCLI ? "Checking…" : "Check again") {
                        Task {
                            await store.refreshCustomProviders()
                            await refreshCLI()
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small).disabled(checkingCLI)
                }

                Picker("Runtime", selection: runtimeChoiceBinding) {
                    ForEach(AgentRuntimeChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)

                if let status = selectedCLIStatus {
                    let isBYOKMode = store.defaultRuntimeChoice == .copilotBYOK
                    let cliCardReady = isBYOKMode ? status.isInstalled : (status.isInstalled && status.isAuthenticated)
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: status.isInstalled ? (cliCardReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "xmark.circle.fill")
                            .foregroundStyle(status.isInstalled ? (cliCardReady ? .green : .orange) : .red)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(status.provider.displayName).font(.callout.weight(.semibold))
                                if let ver = status.version {
                                    Text(ver).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            if let bin = status.binaryPath {
                                Text(bin).font(InterfaceTypography.code).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if isBYOKMode {
                                Text(status.isInstalled
                                     ? "Copilot CLI 已就绪（BYOK 模式无需 GitHub 登录，下方配置模型端点与 API Key 即可）。"
                                     : "Copilot CLI + BYOK 需要先安装 Copilot CLI 作为本地执行引擎（无需 GitHub 登录）。")
                                    .font(.caption)
                                    .foregroundStyle(status.isInstalled ? .green : .orange)
                            } else {
                                Text(status.authDetail).font(.caption).foregroundStyle(.secondary)
                            }
                            if !status.isInstalled {
                                HStack(spacing: 6) {
                                    Text(status.installCommand)
                                        .font(InterfaceTypography.code)
                                        .foregroundStyle(.cyan)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                    Button(copiedInstallCommandFor == status.provider ? "Copied" : "Copy") {
                                        CLIClipboard.copy(status.installCommand)
                                        copiedInstallCommandFor = status.provider
                                    }
                                    .buttonStyle(.borderless).controlSize(.mini)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        if !status.isInstalled {
                            Button("Install in Terminal…") {
                                pendingInstallProvider = status.provider
                            }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        } else if isBYOKMode {
                            Label("BYOK ready", systemImage: "checkmark.seal.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        } else if status.isAuthenticated {
                            HStack(spacing: 6) {
                                Label("Signed in", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                                Menu {
                                    Button("Switch account in Terminal…") {
                                        Task { await store.launchCLILogin(status.provider) }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .help("Account options")
                            }
                        } else {
                            Button("Sign in with CLI") {
                                Task { await store.launchCLILogin(status.provider) }
                            }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.45)))
                }

                if store.defaultRuntimeChoice == .copilotBYOK {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("BYOK 模型配置（DeepSeek / OpenRouter / Ollama 等）").font(.callout.weight(.semibold))
                                Text("由 Copilot CLI 转发至你自己的端点与模型；API Key 仅存 macOS Keychain。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("添加 BYOK…") {
                                editingBYOKProvider = nil
                                showBYOKEditor = true
                            }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        }

                        if store.customProviders.isEmpty {
                            Text("尚未添加 BYOK 配置。点击右上角「添加 BYOK…」填写 DeepSeek / Ollama 等端点和 API Key。")
                                .font(.caption).foregroundStyle(.orange)
                        } else {
                            Picker("当前 BYOK 配置", selection: Binding(
                                get: { store.defaultCustomProvider?.id ?? "" },
                                set: { next in
                                    Task { await store.setDefaultCustomProvider(id: next.isEmpty ? nil : next, syncRuntimeChoice: false) }
                                }
                            )) {
                                if store.defaultCustomProvider == nil {
                                    Text("请选择一个 BYOK 配置…").tag("")
                                }
                                ForEach(store.customProviders) { provider in
                                    let readyText = store.isCustomProviderReady(provider) ? "已就绪" : "缺少 API Key"
                                    Text("\(provider.name) · \(provider.trimmedWireModel.isEmpty ? provider.preset.displayName : provider.trimmedWireModel)（\(readyText)）").tag(provider.id)
                                }
                            }

                            if let def = store.defaultCustomProvider {
                                HStack(spacing: 8) {
                                    let ready = store.isCustomProviderReady(def)
                                    Image(systemName: ready ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(ready ? .green : .orange)
                                    Text(ready
                                         ? "已就绪：\(def.name)（\(def.trimmedBaseURL)）"
                                         : "所选 BYOK「\(def.name)」尚未保存 Keychain API Key，请先编辑补填。")
                                        .font(.caption)
                                        .foregroundStyle(ready ? .green : .orange)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("编辑") {
                                        editingBYOKProvider = def
                                        showBYOKEditor = true
                                    }
                                    .buttonStyle(.borderless).controlSize(.small)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                }

                Picker("Default permission policy", selection: $store.permissionMode) {
                    ForEach(PermissionMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.segmented)
            }
            .padding(.trailing, 4)
        }
        .frame(maxHeight: 420)
    }

    private var step2ModelPreference: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Step 2: Choose a CLI and model").font(.headline)
            Text("New workspaces and agents use this default runtime and model. You can change them for any agent later.")
                .font(.caption).foregroundStyle(.secondary)

            Picker("Runtime", selection: runtimeChoiceBinding) {
                ForEach(AgentRuntimeChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.segmented)

            if store.defaultRuntimeChoice == .copilotBYOK {
                VStack(alignment: .leading, spacing: 10) {
                    if let def = store.defaultCustomProvider {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles").foregroundStyle(.cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("当前 BYOK：\(def.name)（\(def.preset.displayName)）")
                                    .font(.callout.weight(.semibold))
                                Text("Base URL：\(def.trimmedBaseURL) · Model：\(def.trimmedWireModel.isEmpty ? store.defaultModel : def.trimmedWireModel)")
                                    .font(InterfaceTypography.code).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("编辑 BYOK") {
                                editingBYOKProvider = def
                                showBYOKEditor = true
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                        .padding(10)
                        .background(Color.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        HStack {
                            Text("尚未选择 BYOK 配置，请添加或选择一个配置（如 DeepSeek / Ollama）。")
                                .font(.caption).foregroundStyle(.orange)
                            Spacer()
                            Button("添加 BYOK…") {
                                editingBYOKProvider = nil
                                showBYOKEditor = true
                            }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Preferred model").font(.callout.weight(.medium))
                    Picker("", selection: $selectedDefaultModelOption) {
                        ForEach(AgentModelCatalog.options(for: store.defaultRuntimeChoice)) { opt in Text(opt.label).tag(opt.id) }
                        Divider()
                        Text("Custom model ID…").tag(AgentModelCatalog.customSentinel)
                    }
                    .labelsHidden()
                    .onChange(of: selectedDefaultModelOption) { _, next in
                        if next != AgentModelCatalog.customSentinel { store.defaultModel = next }
                    }

                    if selectedDefaultModelOption == AgentModelCatalog.customSentinel {
                        TextField("Enter a custom model ID (e.g. claude-sonnet-4-20250514)", text: $customDefaultModel)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: customDefaultModel) { _, val in
                                let clean = val.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !clean.isEmpty { store.defaultModel = clean }
                            }
                    }
                }
            }
        }
    }

    private var isLocalGitPathInput: Bool {
        let trimmed = gitURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.lowercased().hasPrefix("file://")
    }

    private var step3CreateWorkspace: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Step 3: Create a workspace").font(.headline)
            Text("Do you want agents to edit directly in your local folder, or create separate Git branches per thread?")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Workspace mode", selection: $workspaceMode) {
                ForEach(WorkspaceMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .disabled(pendingClone)
            .onChange(of: workspaceMode) { _, _ in errorMessage = "" }

            if workspaceMode == .gitWorktree {
                Text("SFMule clones the repository into a managed folder and creates a separate Git branch and worktree for each thread, with PR creation and merge.")
                    .font(.caption).foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Git repository address (required)").font(.callout.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("HTTPS, SSH, or local Git repository path", text: $gitURL)
                            .textFieldStyle(.roundedBorder).disabled(pendingClone)
                        Button("Choose local repo…") { pickLocalRepo() }
                            .buttonStyle(.bordered).disabled(pendingClone)
                    }
                }

                if isLocalGitPathInput {
                    HStack(spacing: 8) {
                        Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                        Text("Tip: For local repositories, Local folder mode lets agents edit directly on your current branch (such as main) so you can run and verify changes immediately without extra branches or PRs.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Use local folder") {
                            localFolderPath = gitURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            workspaceMode = .localFolder
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Workspace name (optional)").font(.callout.weight(.medium))
                    TextField("Defaults to the repository name", text: $name)
                        .textFieldStyle(.roundedBorder).disabled(pendingClone)
                }

                Text("Workspace layout: \(store.paths.workspacesDir.path)/<id>/{repo, worktrees, agents, artifacts}")
                    .font(InterfaceTypography.code).foregroundStyle(.secondary)

                if pendingClone || !cloneLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(progressStage.isEmpty ? String(localized: "Preparing to clone…") : progressStage).font(.caption.weight(.semibold))
                            Spacer()
                            if let pct = progressFraction {
                                Text("\(Int(pct * 100))%").font(.caption.monospaced()).foregroundStyle(.cyan)
                            }
                        }
                        if let pct = progressFraction {
                            ProgressView(value: pct, total: 1.0).progressViewStyle(.linear)
                        } else if pendingClone {
                            ProgressView().progressViewStyle(.linear)
                        }
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(cloneLogs.enumerated()), id: \.offset) { idx, line in
                                        Text(line).font(InterfaceTypography.code).foregroundStyle(.white.opacity(0.84))
                                            .frame(maxWidth: .infinity, alignment: .leading).id(idx)
                                    }
                                }
                                .padding(8)
                            }
                            .frame(height: 110)
                            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                            .onChange(of: cloneLogs.count) { _, count in
                                if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                            }
                        }
                    }
                }
            } else {
                Text("Default for local development: work directly in your project folder (e.g. on main) so you can run and verify changes right away. SFMule does not clone it, create branches/worktrees/PRs, or commit and push automatically.")
                    .font(.caption).foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Local project folder (required)").font(.callout.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("Choose or enter a local folder (e.g. ~/projects/my-app)", text: $localFolderPath)
                            .textFieldStyle(.roundedBorder).disabled(pendingClone)
                        Button("Choose local folder…") { pickLocalFolder() }
                            .buttonStyle(.bordered).disabled(pendingClone)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Workspace name (optional)").font(.callout.weight(.medium))
                    TextField("Defaults to the folder name", text: $name)
                        .textFieldStyle(.roundedBorder).disabled(pendingClone)
                }

                Text("SFMule stores chats, agent settings, and attachments in \(store.paths.workspacesDir.path)/<id>/. Deleting this workspace does not move or delete your local folder.")
                    .font(InterfaceTypography.code).foregroundStyle(.secondary)
            }
        }
    }

    private var step4ConfigureAgents: some View {
        let allSelected = selectedPresets.count == RolePresets.all.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Step 4: Add agents to \(createdWorkspace?.name ?? String(localized: "this workspace"))").font(.headline)
                    Text("All agents are selected by default and use \(store.defaultModel). You can uncheck any role or change settings later.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(allSelected ? "Deselect all" : "Select all") {
                    selectedPresets = allSelected ? [] : Set(RolePresets.all.map(\.id))
                }
                .buttonStyle(.bordered).controlSize(.small)
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(RolePresets.all) { preset in
                        let checked = selectedPresets.contains(preset.id)
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { checked },
                                set: { on in if on { selectedPresets.insert(preset.id) } else { selectedPresets.remove(preset.id) } }
                            ))
                            .labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(preset.defaultDisplayName).font(.callout.weight(.semibold))
                                    Text("@\(preset.defaultUsername)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    Text(preset.roleLabel).font(InterfaceTypography.metadata).padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.purple.opacity(0.25), in: Capsule())
                                    let isCore = RolePresets.coreRoleIDs.contains(preset.id)
                                    Text(isCore ? "Core" : "Specialist")
                                        .font(InterfaceTypography.metadata)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background((isCore ? Color.mint : Color.blue).opacity(0.18), in: Capsule())
                                        .foregroundStyle(isCore ? Color.mint : Color.blue)
                                }
                                Text(preset.bio).font(InterfaceTypography.secondary).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if checked {
                                Button("Instructions / Extensions") { configuringPreset = preset }
                                    .buttonStyle(.bordered).controlSize(.small)
                                if store.defaultRuntimeChoice == .copilotBYOK, let def = store.defaultCustomProvider {
                                    Text(def.trimmedWireModel.isEmpty ? def.name : def.trimmedWireModel)
                                        .font(InterfaceTypography.code)
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                                        .foregroundStyle(.cyan)
                                        .lineLimit(1)
                                } else {
                                    let modelOptions = AgentModelCatalog.options(for: store.defaultRuntimeChoice)
                                    Picker("", selection: Binding(
                                        get: { perPresetModels[preset.id] ?? store.defaultModel },
                                        set: { perPresetModels[preset.id] = $0 }
                                    )) {
                                        ForEach(modelOptions) { opt in Text(opt.id).tag(opt.id) }
                                    }
                                    .labelsHidden().frame(width: 155)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.white.opacity(checked ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(maxHeight: 285)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if step > initialStep && step < 4 {
                Button("Back") { errorMessage = ""; step -= 1 }.buttonStyle(.bordered).disabled(pendingClone)
            }
            if canCancel && step < 4 {
                Button("Cancel") { store.dismissOnboarding() }.buttonStyle(.bordered).disabled(pendingClone)
            }
            Spacer()
            switch step {
            case 1:
                let ready = isSelectedCLIReady
                if !ready {
                    Button("Skip for now") { errorMessage = ""; step = 2 }.buttonStyle(.bordered)
                }
                Button("Next: Choose a model") { errorMessage = ""; step = 2 }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready)
            case 2:
                Button("Next: Create workspace") { errorMessage = ""; step = 3 }
                    .buttonStyle(.borderedProminent)
            case 3:
                if workspaceMode == .gitWorktree {
                    Button {
                        Task { await runCloneStep() }
                    } label: {
                        HStack(spacing: 8) {
                            if pendingClone { ProgressView().controlSize(.small) }
                            Text(pendingClone ? "Cloning…" : "Clone and choose agents")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pendingClone || gitURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button {
                        Task { await runLocalFolderStep() }
                    } label: {
                        HStack(spacing: 8) {
                            if pendingClone { ProgressView().controlSize(.small) }
                            Text(pendingClone ? "Creating…" : "Create and choose agents")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pendingClone || localFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            default:
                Button(finishingAgents ? "Finishing setup…" : "Open workspace (\(selectedPresets.count) selected)") {
                    if selectedPresets.contains(where: {
                        !(perPresetPlugins[$0] ?? []).isEmpty || !(perPresetSkills[$0] ?? "").isEmpty
                            || !(perPresetRepositorySkills[$0] ?? []).isEmpty
                    }) {
                        confirmExtensions = true
                    } else { Task { await finishAll() } }
                }
                .buttonStyle(.borderedProminent)
                .disabled(finishingAgents)
            }
        }
    }

    private func refreshCLI() async {
        checkingCLI = true
        await store.refreshCLIStatuses()
        checkingCLI = false
    }

    private func pickLocalRepo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { gitURL = url.path }
    }

    private func pickLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { localFolderPath = url.path }
    }

    private func runLocalFolderStep() async {
        pendingClone = true; errorMessage = ""
        do {
            let ws = try await store.createLocalFolderWorkspace(folderPath: localFolderPath, name: name)
            createdWorkspace = ws
            step = 4
        } catch {
            errorMessage = error.localizedDescription
        }
        pendingClone = false
    }

    private func runCloneStep() async {
        pendingClone = true; errorMessage = ""; progressFraction = 0.02; progressStage = String(localized: "Preparing repository clone…"); cloneLogs = []
        do {
            let ws = try await store.createGitWorkspace(gitURL: gitURL, name: name) { progress in
                Task { @MainActor in
                    progressStage = progress.stage
                    if let f = progress.fraction { progressFraction = max(progressFraction ?? 0, f) }
                    cloneLogs.append(progress.line)
                    if cloneLogs.count > 200 { cloneLogs.removeFirst(cloneLogs.count - 200) }
                }
            }
            createdWorkspace = ws
            step = 4
        } catch {
            errorMessage = error.localizedDescription
            progressStage = String(localized: "Clone failed")
        }
        pendingClone = false
    }

    private func finishAll() async {
        guard let wsID = createdWorkspace?.id ?? store.pendingSetupWorkspaceID else { return }
        finishingAgents = true
        let ordered = RolePresets.all.map(\.id).filter { selectedPresets.contains($0) }
        do {
            try await store.finishWorkspaceSetup(
                workspaceID: wsID, presetIDs: ordered, customModels: perPresetModels,
                plugins: perPresetPlugins, skills: perPresetSkills,
                repositorySkills: perPresetRepositorySkills, instructions: perPresetInstructions
            ) { presetID in
                perPresetRepositorySkills.removeValue(forKey: presetID)
            }
        } catch { errorMessage = error.localizedDescription }
        finishingAgents = false
    }
}
