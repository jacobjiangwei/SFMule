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
                        .accessibilityLabel("SFMule 吉祥物")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("欢迎使用 SFMule").font(.title2.bold())
                        OnboardingStepHeader(currentStep: step)
                    }
                    Spacer()
                    Button { store.showAppLogs = true } label: {
                        Label("App 日志", systemImage: "terminal")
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
            .frame(maxWidth: 680)
            .background(Color(red: 0.13, green: 0.14, blue: 0.18), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.1)))
            .padding(28)
        }
        .sheet(item: $configuringPreset) { preset in
            VStack(alignment: .leading, spacing: 12) {
                Text("@\(preset.defaultUsername) 的扩展").font(.headline)
                Text("角色指令").font(.caption.weight(.semibold))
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
                Button("完成选择") { configuringPreset = nil }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(22).frame(width: 580)
        }
        .confirmationDialog("从官方目录安装所选 Plugin 并导入外部 Skill？扩展仅供对应 Agent 使用，可能包含工具或可执行钩子。请先核对来源。", isPresented: $confirmExtensions) {
            Button("确认并完成配置") { Task { await finishAll() } }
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
                    Text("第一步：检测本机命令行与登录状态").font(.headline)
                    Text("SFMule 直接托管你本机的 CLI 工具（如 Copilot CLI），无需内置 Node.js。未登录时请先完成官方登录。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(checkingCLI ? "检测中…" : "重新检测") { Task { await refreshCLI() } }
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
                                Text("下阶段启用").font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Color.white.opacity(0.1), in: Capsule())
                            }
                        }
                        if let bin = status.binaryPath {
                            Text(bin).font(InterfaceTypography.code).foregroundStyle(.secondary)
                        }
                        Text(status.authDetail).font(.caption).foregroundStyle(.secondary)
                        if !status.isInstalled && status.provider == .copilot {
                            Text("安装命令：brew install --cask copilot-cli").font(InterfaceTypography.code).foregroundStyle(.cyan)
                        }
                    }
                    Spacer()
                    if status.isInstalled {
                        Button(status.isAuthenticated ? "重新登录" : "引导官方登录") {
                            Task { await store.launchCLILogin(status.provider) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }

            Picker("默认执行权限策略", selection: $store.permissionMode) {
                ForEach(PermissionMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var step2ModelPreference: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("第二步：选择优先使用的 CLI 引擎与默认模型").font(.headline)
            Text("这里选好的模型会作为后续新建工作区和 Agent 的默认模型，每个 Agent 也可以随时单独改配。")
                .font(.caption).foregroundStyle(.secondary)

            Picker("默认 CLI 引擎", selection: $store.defaultProvider) {
                ForEach(CLIProviderKind.allCases) { p in
                    Text(p.isSupportedInV1 ? p.displayName : "\(p.displayName)（下阶段启用）").tag(p)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("优先模型").font(.callout.weight(.medium))
                Picker("", selection: $selectedDefaultModelOption) {
                    ForEach(AgentModelCatalog.copilotOptions) { opt in Text(opt.label).tag(opt.id) }
                    Divider()
                    Text("自定义模型 ID…").tag(AgentModelCatalog.customSentinel)
                }
                .labelsHidden()
                .onChange(of: selectedDefaultModelOption) { _, next in
                    if next != AgentModelCatalog.customSentinel { store.defaultModel = next }
                }

                if selectedDefaultModelOption == AgentModelCatalog.customSentinel {
                    TextField("输入自定义模型 ID（如 gemini-4-neon）", text: $customDefaultModel)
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
            Text("第三步：创建 Workspace").font(.headline)
            Picker("工作区模式", selection: $workspaceMode) {
                ForEach(WorkspaceMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .disabled(pendingClone)
            .onChange(of: workspaceMode) { _, _ in errorMessage = "" }

            if workspaceMode == .gitWorktree {
                Text("系统将自动 git clone 到受管目录，并为每条新 Thread 自动创建独立 Worktree 与分支，支持提交与合入 PR。")
                    .font(.caption).foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Git 仓库地址（必填）").font(.callout.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("https://github.com/owner/repo.git 或 git@github.com:owner/repo.git 或本地路径", text: $gitURL)
                            .textFieldStyle(.roundedBorder).disabled(pendingClone)
                        Button("选本地仓库…") { pickLocalRepo() }
                            .buttonStyle(.bordered).disabled(pendingClone)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Workspace 名称（选填）").font(.callout.weight(.medium))
                    TextField("留空自动使用仓库名称", text: $name)
                        .textFieldStyle(.roundedBorder).disabled(pendingClone)
                }

                Text("目录结构：\(store.paths.workspacesDir.path)/<id>/{repo, worktrees, agents, artifacts}")
                    .font(InterfaceTypography.code).foregroundStyle(.secondary)

                if pendingClone || !cloneLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(progressStage.isEmpty ? "正在准备克隆…" : progressStage).font(.caption.weight(.semibold))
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
                Text("始终直接使用你选择的单一本机目录开发，不克隆、不创建 Worktree/PR，也不自动 git commit/push；多 Thread 并发时共享该目录。")
                    .font(.caption).foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("本地项目目录（必填）").font(.callout.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("选择或输入本机项目目录（例如 ~/projects/my-app）", text: $localFolderPath)
                            .textFieldStyle(.roundedBorder).disabled(pendingClone)
                        Button("选择本地目录…") { pickLocalFolder() }
                            .buttonStyle(.bordered).disabled(pendingClone)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Workspace 名称（选填）").font(.callout.weight(.medium))
                    TextField("留空自动使用目录名称", text: $name)
                        .textFieldStyle(.roundedBorder).disabled(pendingClone)
                }

                Text("安全说明：SFMule 仅在 \(store.paths.workspacesDir.path)/<id>/ 保存聊天、Agent 配置与附件；删除工作区不会删除或移动你的本机目录。")
                    .font(InterfaceTypography.code).foregroundStyle(.secondary)
            }
        }
    }

    private var step4ConfigureAgents: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("第四步：为「\(createdWorkspace?.name ?? "当前工作区")」配置首批 Agent").font(.headline)
            Text("勾选要立即加入群聊的角色（默认使用你刚才选好的 \(store.defaultModel)，也可为单个角色另选模型；进入聊天后随时可增删）。")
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
                                    Text(isCore ? "默认核心" : "按需可选")
                                        .font(InterfaceTypography.metadata)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background((isCore ? Color.mint : Color.gray).opacity(0.18), in: Capsule())
                                        .foregroundStyle(isCore ? Color.mint : Color.secondary)
                                }
                                Text(preset.bio).font(InterfaceTypography.secondary).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if checked {
                                Button("指令 / 扩展") { configuringPreset = preset }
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
            .frame(maxHeight: 260)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if step > initialStep && step < 4 {
                Button("上一步") { errorMessage = ""; step -= 1 }.buttonStyle(.bordered).disabled(pendingClone)
            }
            if canCancel && step < 4 {
                Button("取消") { store.dismissOnboarding() }.buttonStyle(.bordered).disabled(pendingClone)
            }
            Spacer()
            switch step {
            case 1:
                let ready = selectedCLIStatus?.isInstalled == true && selectedCLIStatus?.isAuthenticated == true
                if !ready {
                    Button("暂时跳过继续") { errorMessage = ""; step = 2 }.buttonStyle(.bordered)
                }
                Button("下一步：选择模型") { errorMessage = ""; step = 2 }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready)
            case 2:
                Button("下一步：创建工作区") { errorMessage = ""; step = 3 }
                    .buttonStyle(.borderedProminent)
            case 3:
                if workspaceMode == .gitWorktree {
                    Button {
                        Task { await runCloneStep() }
                    } label: {
                        HStack(spacing: 8) {
                            if pendingClone { ProgressView().controlSize(.small) }
                            Text(pendingClone ? "正在 Clone…" : "克隆并进入下一步：配置 Agent")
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
                            Text(pendingClone ? "正在创建…" : "创建并进入下一步：配置 Agent")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pendingClone || localFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            default:
                Button(finishingAgents ? "正在初始化…" : "完成并进入聊天（已选 \(selectedPresets.count) 个 Agent）") {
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
        pendingClone = true; errorMessage = ""; progressFraction = 0.02; progressStage = "准备克隆仓库…"; cloneLogs = []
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
            progressStage = "克隆失败"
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
