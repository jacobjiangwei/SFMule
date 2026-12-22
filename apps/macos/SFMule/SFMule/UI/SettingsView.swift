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
                        .accessibilityLabel("SFMule 吉祥物")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SFMule").font(.headline)
                        Text("像可靠的小骡子一样，陪你和 coding agents 一起搬运创意。")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CLI 引擎与官方登录").font(.headline)
                        Text("支持 GitHub Copilot CLI 与 Claude Code CLI。官方登录走本机 OAuth；未安装时可点击同意后在终端执行官方安装命令。")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(checking ? "检测中…" : "重新检测") {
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

                ForEach(store.cliStatuses) { status in
                    let cliReady = store.isCLIReady(status.provider)
                    let readyViaBYOK = status.isInstalled && !status.isAuthenticated && cliReady
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: status.isInstalled ? (cliReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "xmark.circle.fill")
                            .foregroundStyle(status.isInstalled ? (cliReady ? .green : .orange) : .red)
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
                            if readyViaBYOK, let def = store.defaultCustomProvider {
                                Text("已通过默认 BYOK「\(def.name)」就绪（可免官方 OAuth）。")
                                    .font(InterfaceTypography.secondary).foregroundStyle(.green)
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
                            Button(status.isAuthenticated ? "重新登录" : "启动官方登录") {
                                Task { await store.launchCLILogin(status.provider) }
                            }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        } else {
                            Button("终端安装…") {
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
                            Text("自定义 LLM Provider（BYOK）").font(.headline)
                            Text("支持 DeepSeek、OpenRouter、Ollama、OpenAI、Anthropic、Azure、Google Gemini 及自定义端点。API Key 仅存 macOS Keychain。")
                                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            editingProvider = nil
                            showProviderEditor = true
                        } label: {
                            Label("添加 Provider", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }

                    if store.customProviders.isEmpty {
                        Text("尚未配置自定义 LLM Provider。添加后可设为全局默认，或在单个 Agent 的「配置与指令」页单独绑定。")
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
                    Text("我的显示名").font(.headline)
                    TextField("显示名", text: $myDisplayName).textFieldStyle(.roundedBorder)
                    Button("保存") { Task { await store.updateMyDisplayName(myDisplayName) } }
                        .disabled(myDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("默认执行权限策略").font(.headline)
                    Picker("权限策略", selection: $store.permissionMode) {
                        ForEach(PermissionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    Text("安全确认模式在 Copilot ACP 下逐项弹窗批准、在 Claude CLI 下仅放行 SFMule MCP；全放行模式跳过逐项询问。")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("默认引擎、模型与引导").font(.headline)
                    Picker("默认 CLI 引擎", selection: $store.defaultProvider) {
                        ForEach(CLIProviderKind.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    Picker("优先模型", selection: $store.defaultModel) {
                        ForEach(AgentModelCatalog.copilotOptions) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                    HStack {
                        Text("随时从第 1 步重新检查命令行、配置 BYOK、选择优先模型并初始化工作区（保留已有工作区）。")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        Spacer()
                        Button("重新运行 Onboarding") {
                            store.relaunchFullOnboarding()
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("本机服务与数据目录").font(.headline)
                    Text("MCP 写入桥接：http://127.0.0.1:\(store.serverPort)/mcp").font(InterfaceTypography.code)
                    Text("线程共享原文：每个工作区下的 threads/T-<id>.md（只读投影）").font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                    HStack {
                        Text("数据目录：\(store.paths.baseURL.path)").font(InterfaceTypography.code).lineLimit(1)
                        Spacer()
                        Button("在 Finder 打开") { store.revealInFinder(store.paths.baseURL.path) }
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
