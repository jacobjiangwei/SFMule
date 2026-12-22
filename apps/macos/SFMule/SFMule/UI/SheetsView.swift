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
    @State private var provider: CLIProviderKind = .copilot
    @State private var customProviderID = ""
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
        selectedModelOption == AgentModelCatalog.customSentinel
            ? (customModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AgentModelCatalog.defaultModel : customModel.trimmingCharacters(in: .whitespacesAndNewlines))
            : selectedModelOption
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("添加新 Agent").font(.title3.bold())
                Spacer()
                HStack(spacing: 12) {
                    stepPill(1, "1. 选择角色")
                    stepPill(2, "2. 身份与指令")
                    stepPill(3, "3. Skills 确认")
                }
            }
            Divider()

            if step == 1 {
                HStack {
                    Text("优先从内置 6 大角色预设库挑选，或切换自定义填写任意角色。").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $usePreset) {
                        Text("角色库预设").tag(true)
                        Text("自定义角色").tag(false)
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
                    TextField("角色名称（必填，例如 DevOps / Security Reviewer）", text: $customRole).textFieldStyle(.roundedBorder)
                }
            } else if step == 2 {
                Text("全部为选填——留空将自动沿用所选角色（\(selectedPreset?.roleLabel ?? customRole)）的默认显示名、唯一 @username 与系统指令。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    TextField("显示名（留空取默认）", text: $displayName).textFieldStyle(.roundedBorder)
                    TextField("@username（留空自动生成）", text: $username).textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 10) {
                    Picker("CLI 引擎", selection: $provider) {
                        ForEach(CLIProviderKind.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    Picker("模型", selection: $selectedModelOption) {
                        ForEach(AgentModelCatalog.copilotOptions) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                        Divider()
                        Text("自定义模型 ID…").tag(AgentModelCatalog.customSentinel)
                    }
                }
                CustomLLMProviderBindingPicker(store: store, selection: $customProviderID)
                if selectedModelOption == AgentModelCatalog.customSentinel {
                    TextField("输入自定义模型 ID", text: $customModel).textFieldStyle(.roundedBorder)
                }
                TextField("自定义系统指令（留空自动使用该角色的完整协作 SOP）", text: $instruction, axis: .vertical)
                    .lineLimit(3...5).textFieldStyle(.roundedBorder)
            } else {
                let skills = selectedPreset?.defaultSkills ?? RolePresets.coreSkills
                VStack(alignment: .leading, spacing: 8) {
                    Text("将自动注入的基础与角色 Skills：").font(.callout.weight(.medium))
                    HStack(spacing: 6) {
                        ForEach(skills, id: \.self) { slug in
                            Text(slug).font(.caption.monospaced()).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.cyan.opacity(0.18), in: Capsule())
                        }
                    }
                    Text("Agent 将获得独立目录 agents/<id>/{AGENT.md, skills/, logs/agent.jsonl}，通过内置本机 MCP 与 WebSocket 读写群聊并在需求不清时 @you 寻求澄清。")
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
                if step > 1 { Button("上一步") { errorMessage = ""; step -= 1 } }
                Spacer()
                Button("取消") { dismiss() }
                if step < 3 {
                    Button("下一步") { advance() }.buttonStyle(.borderedProminent)
                } else {
                    Button("创建 Agent") {
                        if selectedPlugins.isEmpty && skillSource.isEmpty && repositorySkills.isEmpty {
                            Task { await createAgent() }
                        } else { confirmExtensions = true }
                    }.buttonStyle(.borderedProminent).disabled(creating)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear {
            provider = store.defaultProvider
            if AgentModelCatalog.contains(store.defaultModel) {
                selectedModelOption = store.defaultModel
            } else {
                selectedModelOption = AgentModelCatalog.customSentinel
                customModel = store.defaultModel
            }
        }
        .confirmationDialog("创建 Agent 并安装选中的外部 Skill/Plugin？仅此 Agent 加载；请确认已核对来源及其执行能力。", isPresented: $confirmExtensions) {
            Button("确认创建并安装") { Task { await createAgent() } }
        }
    }

    private func createAgent() async {
        guard let workspaceID = store.activeWorkspaceID else { errorMessage = "请先选择工作区"; return }
        creating = true
        defer { creating = false }
        guard let id = await store.addAgent(
            presetID: usePreset ? presetID : nil, customRole: customRole,
            username: username, displayName: displayName,
            provider: provider, model: resolvedModel, instruction: instruction,
            customProviderID: customProviderID.isEmpty ? nil : customProviderID
        ) else { errorMessage = store.statusBanner ?? "创建 Agent 失败"; return }
        let extensions = AgentExtensions(paths: store.paths)
        do {
            try store.beginWorkspaceConfiguration(workspaceID)
            defer { store.endWorkspaceConfiguration(workspaceID) }
            if !selectedPlugins.isEmpty {
                let catalog = try await extensions.browsePlugins(query: "")
                for name in selectedPlugins.sorted() {
                    guard let plugin = catalog.first(where: { $0.id == name }) else {
                        throw StoreError.invalid("所选插件 \(name) 已不在官方目录中")
                    }
                    try await extensions.installPlugin(plugin, workspaceID: workspaceID, agentID: id)
                }
            }
            if !skillSource.isEmpty {
                try await extensions.importSkill(skillSource, workspaceID: workspaceID, agentID: id)
            }
            try await extensions.installRepositorySkills(repositorySkills, workspaceID: workspaceID, agentID: id)
        } catch {
            store.statusBanner = "Agent 已创建，但扩展安装失败：\(error.localizedDescription)。请在 Agent 详情页重试。"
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
            errorMessage = "不选预设时，请先填写角色名称"
            return
        }
        if step == 2 {
            let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^@", with: "", options: .regularExpression)
            if !trimmed.isEmpty && trimmed.range(of: "^[a-zA-Z][a-zA-Z0-9_-]*$", options: .regularExpression) == nil {
                errorMessage = "@username 须以英文字母开头，仅限字母、数字、_ 和 -"
                return
            }
        }
        step += 1
    }
}
