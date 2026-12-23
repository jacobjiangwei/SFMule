import SwiftUI

struct AgentConfigCard<HeaderTrailing: View, Content: View>: View {
    let icon: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    @ViewBuilder let headerTrailing: HeaderTrailing
    @ViewBuilder let content: Content

    init(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        @ViewBuilder headerTrailing: () -> HeaderTrailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.headerTrailing = headerTrailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.semibold))
                    if let subtitle {
                        Text(subtitle)
                            .font(InterfaceTypography.metadata)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                headerTrailing
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.08)))
    }
}

struct AgentRuntimeConfigSection: View {
    let store: AppStore
    let member: Member
    let config: AgentConfig
    @Binding var runtimeChoiceDraft: AgentRuntimeChoice
    @Binding var customProviderDraft: String
    @Binding var selectedModelOption: String
    @Binding var customModelDraft: String
    let enabledToolsCount: Int
    let enabledMCPCount: Int
    let installedSkillsCount: Int
    let installedPluginsCount: Int
    let onAddBYOK: () -> Void
    let onJumpSection: (AgentWorkbenchSection) -> Void

    var body: some View {
        let cliReady = store.isCLIReady(runtimeChoiceDraft.cliProvider)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AgentConfigCard(
                    icon: "cpu",
                    title: "Runtime & Model",
                    subtitle: "Choose official Copilot CLI, official Claude CLI, or Copilot CLI + BYOK."
                ) {
                    Label(cliReady ? "CLI ready" : "CLI setup needed",
                          systemImage: cliReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(cliReady ? .green : .orange)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background((cliReady ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                } content: {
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
                                    Button("添加…", action: onAddBYOK)
                                        .buttonStyle(.bordered).controlSize(.small)
                                }
                            }
                        } else {
                            LabeledContent("Model") {
                                Picker("Model", selection: $selectedModelOption) {
                                    ForEach(AgentModelCatalog.options(for: runtimeChoiceDraft)) { opt in
                                        Text(opt.label).tag(opt.id)
                                    }
                                    Divider()
                                    Text("Custom model ID…").tag(AgentModelCatalog.customSentinel)
                                }
                                .labelsHidden()
                                .frame(maxWidth: 320)
                            }

                            if selectedModelOption == AgentModelCatalog.customSentinel {
                                LabeledContent("Custom model ID") {
                                    TextField("e.g. claude-sonnet-4-20250514 / deepseek-chat", text: $customModelDraft)
                                        .textFieldStyle(.roundedBorder)
                                        .font(InterfaceTypography.code)
                                        .frame(maxWidth: 320)
                                }
                            }
                        }
                    }
                }

                AgentConfigCard(
                    icon: "square.grid.2x2",
                    title: "Capability Shortcuts",
                    subtitle: "Jump directly to this agent’s prompt, skills, tools, or runtime logs."
                ) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                        shortcutTile(
                            icon: "text.alignleft",
                            tint: .indigo,
                            title: "Prompt & Role",
                            detail: config.systemInstruction.isEmpty ? String(localized: "Using role default") : String(localized: "\(config.systemInstruction.count) chars configured")
                        ) { onJumpSection(.instructions) }

                        shortcutTile(
                            icon: "puzzlepiece.extension",
                            tint: .purple,
                            title: "Skills & Plugins",
                            detail: String(localized: "\(installedSkillsCount) skills · \(installedPluginsCount) plugins")
                        ) { onJumpSection(.extensions) }

                        shortcutTile(
                            icon: "wrench.and.screwdriver",
                            tint: .mint,
                            title: "Tools & MCP",
                            detail: String(localized: "\(enabledToolsCount)/\(AgentToolCatalog.builtins.count) tools · \(enabledMCPCount + 1) MCP")
                        ) { onJumpSection(.tools) }

                        shortcutTile(
                            icon: "waveform.path.ecg",
                            tint: .cyan,
                            title: "Activity & Usage",
                            detail: String(localized: "Live logs and token usage")
                        ) { onJumpSection(.activity) }
                    }
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func shortcutTile(
        icon: String,
        tint: Color,
        title: LocalizedStringKey,
        detail: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(InterfaceTypography.secondary.weight(.semibold))
                    Text(detail).font(InterfaceTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.08)))
        }
        .buttonStyle(InteractiveRowStyle(baseOpacity: 0.04, cornerRadius: 9))
    }
}

struct AgentInstructionsConfigSection: View {
    let member: Member
    let preset: RolePreset?
    @Binding var instructionDraft: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AgentConfigCard(
                    icon: "person.text.rectangle",
                    title: "Role Summary",
                    subtitle: "How teammates and auto-routing recognize this agent."
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(member.displayName).font(.callout.weight(.semibold))
                            Text(member.role)
                                .font(InterfaceTypography.metadata)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.purple.opacity(0.24), in: Capsule())
                            Text("@\(member.username)")
                                .font(InterfaceTypography.metadata.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        if !member.bio.isEmpty {
                            Text(member.bio)
                                .font(InterfaceTypography.secondary)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                AgentConfigCard(
                    icon: "text.alignleft",
                    title: "System Instructions",
                    subtitle: "Saved instructions are written to AGENT.md and applied on the next turn."
                ) {
                    if let preset, instructionDraft != preset.systemInstruction {
                        Button("Reset to preset default") {
                            instructionDraft = preset.systemInstruction
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                } content: {
                    TextEditor(text: $instructionDraft)
                        .font(InterfaceTypography.primary)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08)))
                        .frame(minHeight: 260)
                }
            }
            .padding(.bottom, 16)
        }
    }
}

struct AgentToolsAndMCPConfigSection: View {
    let mcpChoices: [String]
    let mcpError: String
    @Binding var enabledMcpDraft: Set<String>
    @Binding var disabledToolsDraft: Set<String>
    let onRefreshMCP: () -> Void

    private static let toolIcons: [String: String] = [
        "view": "doc.text",
        "edit": "pencil",
        "create": "doc.badge.plus",
        "glob": "folder.badge.questionmark",
        "grep": "magnifyingglass",
        "bash": "terminal",
        "skill": "sparkles",
    ]

    var body: some View {
        let allToolsEnabled = disabledToolsDraft.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AgentConfigCard(
                    icon: "wrench.and.screwdriver",
                    title: "Built-in CLI Tools",
                    subtitle: "Disabled tools are hidden from the model. Enabled tools follow your workspace permission mode."
                ) {
                    Button(allToolsEnabled ? "Disable all" : "Enable all") {
                        if allToolsEnabled {
                            disabledToolsDraft = Set(AgentToolCatalog.builtins.map(\.id))
                        } else {
                            disabledToolsDraft = []
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                } content: {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                        ForEach(AgentToolCatalog.builtins, id: \.id) { tool in
                            let isOn = !disabledToolsDraft.contains(tool.id)
                            HStack(spacing: 8) {
                                Image(systemName: Self.toolIcons[tool.id] ?? "wrench")
                                    .font(.caption)
                                    .foregroundStyle(isOn ? Color.cyan : .secondary)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(tool.label).font(InterfaceTypography.secondary.weight(.medium))
                                    Text(tool.id).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Toggle("", isOn: Binding(
                                    get: { isOn },
                                    set: { on in
                                        if on { disabledToolsDraft.remove(tool.id) }
                                        else { disabledToolsDraft.insert(tool.id) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Color.white.opacity(isOn ? 0.05 : 0.02), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.06)))
                        }
                    }
                }

                AgentConfigCard(
                    icon: "network",
                    title: "MCP Servers",
                    subtitle: "The local SFMule bridge is always active. Toggle any extra MCP servers discovered on this Mac."
                ) {
                    Button("Refresh list", action: onRefreshMCP)
                        .buttonStyle(.bordered).controlSize(.small)
                } content: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.caption)
                            Text("sfmule (local workspace bridge)")
                                .font(InterfaceTypography.secondary.weight(.medium))
                            Spacer()
                            Text("Always on")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                        if mcpChoices.isEmpty {
                            Text("No additional MCP servers were found in local CLI config.")
                                .font(InterfaceTypography.secondary)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(mcpChoices, id: \.self) { name in
                                HStack {
                                    Text(name).font(InterfaceTypography.secondary.monospaced())
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { enabledMcpDraft.contains(name) },
                                        set: { on in
                                            if on { enabledMcpDraft.insert(name) }
                                            else { enabledMcpDraft.remove(name) }
                                        }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }

                        if !mcpError.isEmpty {
                            Text(mcpError).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            }
            .padding(.bottom, 16)
        }
    }
}
