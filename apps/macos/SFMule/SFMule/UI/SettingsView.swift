import SwiftUI

struct SettingsView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var myDisplayName = ""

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
                        Text("为不同 Agent 配置各自的本机命令行工具，登录通过官方 OAuth 完成，SFMule 不保存凭据。")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(checking ? "检测中…" : "重新检测") {
                        checking = true
                        Task { await store.refreshCLIStatuses(); checking = false }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(checking)
                }

                ForEach(store.cliStatuses) { status in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: status.isInstalled ? (status.isAuthenticated ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "xmark.circle.fill")
                            .foregroundStyle(status.isInstalled ? (status.isAuthenticated ? .green : .orange) : .red)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(status.provider.displayName).font(.callout.weight(.semibold))
                                if let ver = status.version {
                                    Text(ver).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let bin = status.binaryPath {
                                Text(bin).font(InterfaceTypography.code).foregroundStyle(.secondary)
                            }
                            Text(status.authDetail).font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("启动官方登录") {
                            Task { await store.launchCLILogin(status.provider) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!status.isInstalled)
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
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
                    Text("安全确认模式通过 Copilot ACP 在原生窗口逐项请求批准（仅允许本次或拒绝）；全放行模式向 CLI 传入 --allow-all，不再逐项询问。")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("默认模型与引导").font(.headline)
                    Picker("优先模型", selection: $store.defaultModel) {
                        ForEach(AgentModelCatalog.copilotOptions) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                    HStack {
                        Text("随时从第 1 步重新检查命令行、选择优先模型并初始化工作区（保留已有工作区）。")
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
        .frame(width: 600, height: 470)
        .task {
            myDisplayName = store.members.first(where: { $0.id == ChatDatabase.localHumanID })?.displayName ?? ""
            await store.refreshCLIStatuses()
        }
    }
}
