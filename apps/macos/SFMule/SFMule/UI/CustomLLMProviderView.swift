import AppKit
import SwiftUI

struct CustomLLMProviderEditorSheet: View {
    @Bindable var store: AppStore
    let existing: CustomLLMProviderConfig?
    var defaultToGlobalDefault: Bool = false
    var onSaved: ((CustomLLMProviderConfig) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var preset: CustomLLMProviderPreset = .deepseek
    @State private var name: String = CustomLLMProviderPreset.deepseek.displayName
    @State private var type: CustomLLMProviderType = CustomLLMProviderPreset.deepseek.defaultType
    @State private var baseURL: String = CustomLLMProviderPreset.deepseek.defaultBaseURL
    @State private var wireAPISelection: String = CustomLLMWireAPI.completions.rawValue
    @State private var wireModel: String = CustomLLMProviderPreset.deepseek.defaultWireModel
    @State private var headersText: String = ""
    @State private var offline: Bool = false
    @State private var isDefault: Bool = false
    @State private var apiKeyDraft: String = ""
    @State private var clearExistingKey: Bool = false
    @State private var saving: Bool = false
    @State private var errorMessage: String = ""

    private var isEditing: Bool { existing != nil }
    private var hadExistingKey: Bool {
        guard let existing else { return false }
        return store.hasAPIKey(for: existing.id) && !clearExistingKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditing ? "编辑 BYOK 配置（Copilot CLI + BYOK）" : "添加 BYOK 配置（Copilot CLI + BYOK）")
                        .font(.title3.bold())
                    Text("由 Copilot CLI 承载执行并转发到你的模型端点（如 DeepSeek、OpenRouter、Ollama）。API Key 仅存 macOS Keychain。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("预设模板") {
                        Picker("预设模板", selection: $preset) {
                            ForEach(CustomLLMProviderPreset.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                        .onChange(of: preset) { _, next in
                            if !isEditing {
                                applyPresetDefaults(next)
                            }
                        }
                    }

                    LabeledContent("配置名称") {
                        TextField("例如 DeepSeek / Local Ollama", text: $name)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320)
                    }

                    LabeledContent("协议类型") {
                        Picker("协议类型", selection: $type) {
                            ForEach(CustomLLMProviderType.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                    }

                    LabeledContent("Base URL") {
                        TextField("https://api.deepseek.com/v1", text: $baseURL)
                            .textFieldStyle(.roundedBorder)
                            .font(InterfaceTypography.code)
                            .frame(maxWidth: 320)
                    }

                    LabeledContent("Wire Model") {
                        TextField("例如 deepseek-chat / claude-sonnet-4-20250514", text: $wireModel)
                            .textFieldStyle(.roundedBorder)
                            .font(InterfaceTypography.code)
                            .frame(maxWidth: 320)
                    }

                    if type == .openai || type == .azure {
                        LabeledContent("Wire API") {
                            Picker("Wire API", selection: $wireAPISelection) {
                                Text("自动（默认）").tag("")
                                ForEach(CustomLLMWireAPI.allCases) { api in
                                    Text(api.rawValue).tag(api.rawValue)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 320)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("API Key（Keychain）").font(.callout.weight(.medium))
                            Spacer()
                            if hadExistingKey {
                                Label("已保存在 Keychain", systemImage: "key.fill")
                                    .font(.caption).foregroundStyle(.green)
                                Button("清除 Key", role: .destructive) {
                                    clearExistingKey = true
                                    apiKeyDraft = ""
                                }
                                .buttonStyle(.borderless).controlSize(.small)
                            } else if offline || !preset.requiresAPIKey {
                                Text("本地离线预设无需 API Key").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        SecureField(
                            hadExistingKey ? "留空保持现有 Keychain 凭据不变，或输入新 Key 覆盖" : "输入 API Key（仅存 macOS Keychain）",
                            text: $apiKeyDraft
                        )
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: apiKeyDraft) { _, next in
                            if !next.isEmpty { clearExistingKey = false }
                        }
                    }

                    HStack(spacing: 18) {
                        Toggle("本地离线模式（Offline）", isOn: $offline).toggleStyle(.switch)
                        Toggle("设为全局默认 BYOK", isOn: $isDefault).toggleStyle(.switch)
                    }
                    .font(.callout)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("自定义请求头（选填，每行一条 Key: Value）")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        TextEditor(text: $headersText)
                            .font(InterfaceTypography.code)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            .frame(height: 68)
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: 380)

            if !errorMessage.isEmpty {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }

            Divider()

            HStack {
                if !isEditing {
                    Button("恢复预设默认值") { applyPresetDefaults(preset) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                Button(saving ? "保存中…" : "保存") {
                    Task { await save() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { loadInitialState() }
    }

    private func loadInitialState() {
        if let existing {
            preset = existing.preset
            name = existing.name
            type = existing.type
            baseURL = existing.baseURL
            wireAPISelection = existing.wireAPI?.rawValue ?? ""
            wireModel = existing.wireModel
            headersText = existing.headers.keys.sorted().map { "\($0): \(existing.headers[$0] ?? "")" }.joined(separator: "\n")
            offline = existing.offline
            isDefault = existing.isDefault
        } else {
            applyPresetDefaults(.deepseek)
            isDefault = defaultToGlobalDefault || store.customProviders.isEmpty
        }
    }

    private func applyPresetDefaults(_ p: CustomLLMProviderPreset) {
        name = p.displayName
        type = p.defaultType
        baseURL = p.defaultBaseURL
        wireAPISelection = p.defaultWireAPI?.rawValue ?? ""
        wireModel = p.defaultWireModel
        offline = p.defaultOffline
    }

    private func parseHeaders() throws -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in headersText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else {
                throw StoreError.invalid("请求头格式须为 Key: Value（出错行：\(line)）")
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                throw StoreError.invalid("请求头名称不能为空（出错行：\(line)）")
            }
            result[key] = value
        }
        return result
    }

    private func save() async {
        errorMessage = ""
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMessage = "请填写配置名称"
            return
        }
        let parsedHeaders: [String: String]
        do {
            parsedHeaders = try parseHeaders()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let wireAPI = CustomLLMWireAPI(rawValue: wireAPISelection)
        let config = CustomLLMProviderConfig(
            id: existing?.id ?? "provider-\(UUID().uuidString.lowercased())",
            name: cleanName,
            preset: preset,
            type: type,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            wireAPI: (type == .openai || type == .azure) ? wireAPI : nil,
            wireModel: wireModel.trimmingCharacters(in: .whitespacesAndNewlines),
            headers: parsedHeaders,
            offline: offline,
            isDefault: isDefault,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date()
        )
        guard config.hasValidEndpoint() else {
            errorMessage = "请输入有效的 http:// 或 https:// Base URL"
            return
        }

        saving = true
        defer { saving = false }
        do {
            let saved = try await store.saveCustomProvider(
                config,
                apiKey: apiKeyDraft,
                clearAPIKey: clearExistingKey
            )
            apiKeyDraft = ""
            onSaved?(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CustomLLMProviderBindingPicker: View {
    @Bindable var store: AppStore
    @Binding var selection: String

    private var globalDefaultLabel: String {
        if let def = store.defaultCustomProvider {
            return "默认 BYOK（\(def.name)）"
        }
        return "尚未设置默认 BYOK"
    }

    private var isSelectionMissing: Bool {
        !selection.isEmpty
            && selection != CustomLLMProviderConfig.nativeSentinel
            && !store.customProviders.contains(where: { $0.id == selection })
    }

    var body: some View {
        Picker("BYOK Profile", selection: $selection) {
            Text(globalDefaultLabel).tag("")
            if !store.customProviders.isEmpty {
                Divider()
                ForEach(store.customProviders) { provider in
                    let modelNote = provider.trimmedWireModel.isEmpty ? provider.preset.displayName : provider.trimmedWireModel
                    Text("\(provider.name)（\(modelNote)）").tag(provider.id)
                }
            }
            if isSelectionMissing {
                Divider()
                Text("已删除的 Profile（\(selection)）").tag(selection)
            }
        }
    }
}

enum CLIClipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
