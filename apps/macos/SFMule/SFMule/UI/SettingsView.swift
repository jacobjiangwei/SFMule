import SwiftUI

struct SettingsView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var myDisplayName = ""
    @State private var pendingInstallProvider: CLIProviderKind?
    @State private var copiedInstallCommandFor: CLIProviderKind?
    @State private var showProviderEditor = false
    @State private var editingProvider: CustomLLMProviderConfig?
    @State private var pendingDeleteProvider: CustomLLMProviderConfig?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image("MuleMascot")
                        .resizable().scaledToFill().frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .accessibilityLabel("SFMule mascot")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SFMule").font(.headline)
                        Text("A steady little mule for working with coding agents.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CLI and sign-in").font(.headline)
                        Text("Choose one of three runtimes: official Copilot CLI, official Claude CLI, or Copilot CLI + BYOK (DeepSeek, OpenRouter, Ollama, etc.).")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(checking ? "Checking…" : "Check again") {
                        checking = true
                        Task {
                            await store.refreshCLIStatuses()
                            await store.refreshCustomProviders()
                            checking = false
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(checking)
                }

                Picker("Default runtime", selection: Binding(
                    get: { store.defaultRuntimeChoice },
                    set: { next in Task { await store.selectDefaultRuntimeChoice(next) } }
                )) {
                    ForEach(AgentRuntimeChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)

                ForEach(store.cliStatuses) { status in
                    let isSelectedCLI = status.provider == store.defaultRuntimeChoice.cliProvider
                    let isBYOKSelected = store.defaultRuntimeChoice == .copilotBYOK && status.provider == .copilot
                    let cliReady = isBYOKSelected ? status.isInstalled : (status.isInstalled && status.isAuthenticated)
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: status.isInstalled ? (cliReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "xmark.circle.fill")
                            .foregroundStyle(status.isInstalled ? (cliReady ? .green : .orange) : .red)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(status.provider.displayName).font(.callout.weight(.semibold))
                                if isSelectedCLI {
                                    Text(isBYOKSelected ? "BYOK 承载引擎" : "当前启用")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.28), in: Capsule())
                                }
                                if let ver = status.version {
                                    Text(ver).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            if let bin = status.binaryPath {
                                Text(bin).font(InterfaceTypography.code).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if isBYOKSelected, status.isInstalled {
                                Text(store.defaultCustomProvider.map { "通过 BYOK「\($0.name)」运行（无需 GitHub 登录）。" } ?? "已安装，请在下方选择或添加一个 BYOK 配置。")
                                    .font(InterfaceTypography.secondary).foregroundStyle(store.defaultCustomProvider != nil ? .green : .orange)
                            } else {
                                Text(status.authDetail).font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                            }
                            if !status.isInstalled {
                                HStack(spacing: 6) {
                                    Text(status.installCommand)
                                        .font(InterfaceTypography.code)
                                        .foregroundStyle(.cyan)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                    Button(copiedInstallCommandFor == status.provider ? "已复制" : "复制") {
                                        CLIClipboard.copy(status.installCommand)
                                        copiedInstallCommandFor = status.provider
                                    }
                                    .buttonStyle(.borderless).controlSize(.mini)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        if status.isInstalled {
                            if status.isAuthenticated {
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
                            } else if isBYOKSelected {
                                HStack(spacing: 6) {
                                    Label("BYOK ready", systemImage: "checkmark.seal.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 9).padding(.vertical, 4)
                                        .background(Color.green.opacity(0.14), in: Capsule())
                                    Button("Sign in with CLI") {
                                        Task { await store.launchCLILogin(status.provider) }
                                    }
                                    .buttonStyle(.bordered).controlSize(.small)
                                }
                            } else {
                                Button("Open CLI sign-in") {
                                    Task { await store.launchCLILogin(status.provider) }
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                            }
                        } else {
                            Button("Install in Terminal…") {
                                pendingInstallProvider = status.provider
                            }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Copilot CLI + BYOK 配置").font(.headline)
                            Text("用于「Copilot CLI + BYOK」模式：支持 DeepSeek、OpenRouter、Ollama、OpenAI、Anthropic、Azure、Google Gemini 等。API Key 仅存 macOS Keychain。")
                                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            editingProvider = nil
                            showProviderEditor = true
                        } label: {
                            Label("添加 BYOK", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }

                    if store.customProviders.isEmpty {
                        Text("尚未配置 BYOK。添加后选择上方「Copilot CLI + BYOK」即可全局启用，或在单个 Agent 配置页单独绑定。")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        ForEach(store.customProviders) { provider in
                            let hasKey = store.hasAPIKey(for: provider.id)
                            let ready = store.isCustomProviderReady(provider)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text(provider.name).font(.callout.weight(.semibold))
                                    Text(provider.preset.displayName)
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.purple.opacity(0.24), in: Capsule())
                                    Text(provider.type.displayName)
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.white.opacity(0.1), in: Capsule())
                                    if provider.isDefault {
                                        Text("全局默认")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Color.green.opacity(0.24), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                    Spacer()
                                    Label(
                                        provider.offline || !provider.preset.requiresAPIKey
                                            ? "本地离线"
                                            : (hasKey ? "Keychain 已存" : "缺少 API Key"),
                                        systemImage: ready ? "key.fill" : "exclamationmark.triangle.fill"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(ready ? .green : .orange)
                                }
                                HStack(spacing: 8) {
                                    Text(provider.trimmedBaseURL)
                                        .font(InterfaceTypography.code)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if !provider.trimmedWireModel.isEmpty {
                                        Text("· \(provider.trimmedWireModel)")
                                            .font(InterfaceTypography.code)
                                            .foregroundStyle(.cyan)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if provider.isDefault {
                                        Button("取消默认") {
                                            Task { await store.setDefaultCustomProvider(id: nil) }
                                        }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                    } else {
                                        Button("设为默认") {
                                            Task { await store.setDefaultCustomProvider(id: provider.id) }
                                        }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                    }
                                    Button("编辑") {
                                        editingProvider = provider
                                        showProviderEditor = true
                                    }
                                    .buttonStyle(.bordered).controlSize(.mini)
                                    Button("删除", role: .destructive) {
                                        pendingDeleteProvider = provider
                                    }
                                    .buttonStyle(.bordered).controlSize(.mini)
                                }
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }

                Divider()

                WorkspaceManagementSection(store: store) { dismiss() }

                Divider()

                HStack {
                    Text("My display name").font(.headline)
                    TextField("Display name", text: $myDisplayName).textFieldStyle(.roundedBorder)
                    Button("Save") { Task { await store.updateMyDisplayName(myDisplayName) } }
                        .disabled(myDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Default permission policy").font(.headline)
                    Picker("Permission policy", selection: $store.permissionMode) {
                        ForEach(PermissionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    Text("Ask mode uses Copilot ACP to confirm each action and restricts Claude CLI to SFMule MCP. Allow all skips per-action prompts.")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Default model and setup").font(.headline)
                    if store.defaultRuntimeChoice == .copilotBYOK {
                        Text(store.defaultCustomProvider.map { "当前使用 Copilot CLI + BYOK：\($0.name)（\($0.trimmedWireModel.isEmpty ? store.defaultModel : $0.trimmedWireModel)）" }
                             ?? "当前使用 Copilot CLI + BYOK，请在上方选择或添加一个 BYOK 配置。")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    } else {
                        Picker("Preferred model", selection: $store.defaultModel) {
                            ForEach(AgentModelCatalog.options(for: store.defaultRuntimeChoice)) { opt in
                                Text(opt.label).tag(opt.id)
                            }
                        }
                    }
                    HStack {
                        Text("Run setup again to check the CLI, configure BYOK, choose a model, and create a workspace. Existing workspaces are kept.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        Spacer()
                        Button("Run setup again") {
                            store.relaunchFullOnboarding()
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Local service and data folder").font(.headline)
                    Text("MCP bridge: http://127.0.0.1:\(store.serverPort)/mcp").font(InterfaceTypography.code)
                    Text("Shared read-only transcripts: threads/T-<id>.md in each workspace").font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                    HStack {
                        Text("Data folder: \(store.paths.baseURL.path)").font(InterfaceTypography.code).lineLimit(1)
                        Spacer()
                        Button("Open in Finder") { store.revealInFinder(store.paths.baseURL.path) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 680, height: 580)
        .sheet(isPresented: $showProviderEditor) {
            CustomLLMProviderEditorSheet(store: store, existing: editingProvider)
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
            Text("SFMule 将打开 macOS 终端并执行官方安装命令：\n\(provider.installCommand)\n\n安装完成后请返回点击「重新检测」。")
        }
        .alert(
            pendingDeleteProvider.map { "删除自定义 Provider「\($0.name)」？" } ?? "",
            isPresented: Binding(
                get: { pendingDeleteProvider != nil },
                set: { if !$0 { pendingDeleteProvider = nil } }
            ),
            presenting: pendingDeleteProvider
        ) { provider in
            Button("删除并清除 Keychain 凭据", role: .destructive) {
                pendingDeleteProvider = nil
                Task { await store.deleteCustomProvider(id: provider.id) }
            }
            Button("取消", role: .cancel) { pendingDeleteProvider = nil }
        } message: { _ in
            Text("绑定此 Provider 的 Agent 将自动恢复为跟随全局默认设置，同时从 macOS Keychain 删除对应 API Key。")
        }
        .task {
            myDisplayName = store.members.first(where: { $0.id == ChatDatabase.localHumanID })?.displayName ?? ""
            await store.refreshCLIStatuses()
            await store.refreshCustomProviders()
        }
    }
}
