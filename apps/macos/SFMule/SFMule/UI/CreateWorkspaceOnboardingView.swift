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

    @State private var workspaceMode: WorkspaceMode = .gitWorktree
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

    private var selectedCLIStatus: CLIHealthStatus? {
        store.cliStatuses.first(where: { $0.provider == store.defaultProvider })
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
        .preferredColorScheme(.dark)
        .onAppear {
            step = initialStep
            if AgentModelCatalog.contains(store.defaultModel) {
                selectedDefaultModelOption = store.defaultModel
            } else {
                selectedDefaultModelOption = AgentModelCatalog.customSentinel
                customDefaultModel = store.defaultModel
            }
            if let wsID = store.pendingSetupWorkspaceID {
                createdWorkspace = store.workspaces.first(where: { $0.id == wsID })
            }
        }
        .task { await refreshCLI() }
    }

    private var step1CLICheck: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Step 1: Check your CLI and sign-in").font(.headline)
                    Text("SFMule uses your local CLI, such as Copilot CLI. It does not bundle Node.js. Sign in through the CLI to get started.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(checkingCLI ? "Checking…" : "Check again") { Task { await refreshCLI() } }
                    .buttonStyle(.bordered).controlSize(.small).disabled(checkingCLI)
            }

            ForEach(store.cliStatuses) { status in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: status.isInstalled ? (status.isAuthenticated ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "xmark.circle.fill")
                        .foregroundStyle(status.isInstalled ? (status.isAuthenticated ? .green : .orange) : .red)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(status.provider.displayName).font(.callout.weight(.semibold))
                            if let ver = status.version { Text(ver).font(.caption).foregroundStyle(.secondary) }
                            if !status.provider.isSupportedInV1 {
                                Text("Coming later").font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Color.white.opacity(0.1), in: Capsule())
                            }
                        }
                        if let bin = status.binaryPath {
                            Text(bin).font(InterfaceTypography.code).foregroundStyle(.secondary)
                        }
                        Text(status.authDetail).font(.caption).foregroundStyle(.secondary)
                        if !status.isInstalled && status.provider == .copilot {
                            Text("Install with: brew install --cask copilot-cli").font(InterfaceTypography.code).foregroundStyle(.cyan)
                        }
                    }
                    Spacer()
                    if status.isInstalled {
                        Button(status.isAuthenticated ? "Sign in again" : "Sign in with CLI") {
                            Task { await store.launchCLILogin(status.provider) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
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
    }

    private var step2ModelPreference: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Step 2: Choose a CLI and model").font(.headline)
            Text("New workspaces and agents use this default model. You can change the model for any agent later.")
                .font(.caption).foregroundStyle(.secondary)

            Picker("Default CLI", selection: $store.defaultProvider) {
                ForEach(CLIProviderKind.allCases) { p in
                    Text(p.isSupportedInV1 ? p.displayName : String(localized: "\(p.displayName) (coming later)")).tag(p)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Preferred model").font(.callout.weight(.medium))
                Picker("", selection: $selectedDefaultModelOption) {
                    ForEach(AgentModelCatalog.copilotOptions) { opt in Text(opt.label).tag(opt.id) }
                    Divider()
                    Text("Custom model ID…").tag(AgentModelCatalog.customSentinel)
                }
                .labelsHidden()
                .onChange(of: selectedDefaultModelOption) { _, next in
                    if next != AgentModelCatalog.customSentinel { store.defaultModel = next }
                }

                if selectedDefaultModelOption == AgentModelCatalog.customSentinel {
                    TextField("Enter a custom model ID (e.g. gemini-4-neon)", text: $customDefaultModel)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: customDefaultModel) { _, val in
                            let clean = val.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty { store.defaultModel = clean }
                        }
                }
            }
        }
    }

    private var step3CreateWorkspace: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Step 3: Create a workspace").font(.headline)
            Picker("Workspace mode", selection: $workspaceMode) {
                ForEach(WorkspaceMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .disabled(pendingClone)
            .onChange(of: workspaceMode) { _, _ in errorMessage = "" }

            if workspaceMode == .gitWorktree {
                Text("SFMule clones the repository into a managed folder. Each new thread gets its own Git worktree and branch, with support for creating and merging pull requests.")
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
                Text("Work directly in one local folder. SFMule does not clone it, create worktrees or pull requests, or commit and push automatically. All threads share the folder.")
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Step 4: Add agents to \(createdWorkspace?.name ?? String(localized: "this workspace"))").font(.headline)
            Text("Select the agents to start with. They use \(store.defaultModel) unless you pick another model. You can add or remove agents later.")
                .font(.caption).foregroundStyle(.secondary)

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
                                    let isCore = RolePresets.defaultSelectedIDs.contains(preset.id)
                                    Text(isCore ? "Core" : "Optional")
                                        .font(InterfaceTypography.metadata)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background((isCore ? Color.mint : Color.gray).opacity(0.18), in: Capsule())
                                        .foregroundStyle(isCore ? Color.mint : Color.secondary)
                                }
                                Text(preset.bio).font(InterfaceTypography.secondary).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if checked {
                                Button("Instructions / Extensions") { configuringPreset = preset }
                                    .buttonStyle(.bordered).controlSize(.small)
                                Picker("", selection: Binding(
                                    get: { perPresetModels[preset.id] ?? store.defaultModel },
                                    set: { perPresetModels[preset.id] = $0 }
                                )) {
                                    ForEach(AgentModelCatalog.copilotOptions) { opt in Text(opt.id).tag(opt.id) }
                                }
                                .labelsHidden().frame(width: 155)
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
                let ready = selectedCLIStatus?.isInstalled == true && selectedCLIStatus?.isAuthenticated == true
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
