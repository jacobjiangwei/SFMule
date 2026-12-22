import Foundation

nonisolated enum CopilotBYOKEnvironment {
    static let redactedPlaceholder = "<redacted>"

    static let managedKeys: Set<String> = [
        "COPILOT_PROVIDER_TYPE",
        "COPILOT_PROVIDER_BASE_URL",
        "COPILOT_PROVIDER_API_KEY",
        "COPILOT_PROVIDER_API_KEY_COMMAND",
        "COPILOT_PROVIDER_BEARER_TOKEN",
        "COPILOT_PROVIDER_WIRE_API",
        "COPILOT_PROVIDER_WIRE_MODEL",
        "COPILOT_PROVIDER_MODEL_ID",
        "COPILOT_PROVIDER_HEADERS",
        "COPILOT_OFFLINE",
    ]

    static func resolvedModel(for request: AgentTurnRequest) -> String {
        resolvedModel(configuredModel: request.config.model, provider: request.customProvider)
    }

    static func resolvedModel(configuredModel: String, provider: ResolvedCustomLLMProvider?) -> String {
        let trimmedConfigured = configuredModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let provider else {
            return trimmedConfigured.isEmpty ? AgentModelCatalog.defaultModel : trimmedConfigured
        }
        let wireModel = provider.config.trimmedWireModel
        if !wireModel.isEmpty {
            return wireModel
        }
        if !trimmedConfigured.isEmpty, trimmedConfigured.caseInsensitiveCompare("auto") != .orderedSame {
            return trimmedConfigured
        }
        let presetDefault = provider.config.preset.defaultWireModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !presetDefault.isEmpty {
            return presetDefault
        }
        return trimmedConfigured.isEmpty ? AgentModelCatalog.defaultModel : trimmedConfigured
    }

    static func environmentVariables(
        for provider: ResolvedCustomLLMProvider,
        configuredModel: String = ""
    ) throws -> [String: String] {
        let config = provider.config
        guard config.hasValidEndpoint() else {
            throw StoreError.invalid("自定义模型提供商「\(config.name)」缺少有效的 HTTP(S) Base URL。")
        }

        var env: [String: String] = [
            "COPILOT_PROVIDER_TYPE": config.type.rawValue,
            "COPILOT_PROVIDER_BASE_URL": config.trimmedBaseURL,
        ]

        if let apiKey = provider.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            env["COPILOT_PROVIDER_API_KEY"] = apiKey
        }

        if let wireAPI = config.wireAPI, config.type != .google {
            env["COPILOT_PROVIDER_WIRE_API"] = wireAPI.rawValue
        }

        let model = resolvedModel(configuredModel: configuredModel, provider: provider)
        if !model.isEmpty {
            env["COPILOT_PROVIDER_WIRE_MODEL"] = model
        }

        if let formattedHeaders = formatHeaders(config.headers) {
            env["COPILOT_PROVIDER_HEADERS"] = formattedHeaders
        }

        if config.offline {
            env["COPILOT_OFFLINE"] = "true"
        }

        return env
    }

    static func processEnvironment(
        for request: AgentTurnRequest,
        base: [String: String]? = nil
    ) throws -> [String: String] {
        var env = base ?? ShellRunner.enrichedEnvironment()
        for key in managedKeys {
            env.removeValue(forKey: key)
        }
        env["COPILOT_PLUGIN_DIR_ONLY"] = "true"
        env["COPILOT_SKILLS_DIRS"] = [
            request.agentHomeDirectory.appendingPathComponent("skills").path,
            request.agentHomeDirectory.appendingPathComponent("copilot/skills").path,
        ].joined(separator: ",")

        if let provider = request.customProvider {
            let byokEnv = try environmentVariables(for: provider, configuredModel: request.config.model)
            for (key, value) in byokEnv {
                env[key] = value
            }
        }
        return env
    }

    static func formatHeaders(_ headers: [String: String]) -> String? {
        let lines = headers
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .compactMap { rawKey, rawValue -> String? in
                let key = sanitizeHeaderField(rawKey)
                guard !key.isEmpty else { return nil }
                let value = sanitizeHeaderField(rawValue)
                return "\(key): \(value)"
            }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    static func redact(_ text: String, provider: ResolvedCustomLLMProvider?) -> String {
        guard !text.isEmpty, let provider else { return text }
        let secrets = sensitiveValues(for: provider)
        guard !secrets.isEmpty else { return text }
        var output = text
        for secret in secrets {
            output = output.replacingOccurrences(of: secret, with: redactedPlaceholder)
        }
        return output
    }

    static func redact(_ record: AgentLogRecord, provider: ResolvedCustomLLMProvider?) -> AgentLogRecord {
        guard provider != nil else { return record }
        let redactedSummary = redact(record.summary, provider: provider)
        let redactedDetail = record.detail.map { redact($0, provider: provider) }
        guard redactedSummary != record.summary || redactedDetail != record.detail else {
            return record
        }
        return AgentLogRecord(
            id: record.id,
            timestamp: record.timestamp,
            level: record.level,
            category: record.category,
            eventType: record.eventType,
            threadID: record.threadID,
            summary: redactedSummary,
            detail: redactedDetail,
            sessionID: record.sessionID,
            turnID: record.turnID,
            fileOffset: record.fileOffset
        )
    }

    private static func sanitizeHeaderField(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sensitiveValues(for provider: ResolvedCustomLLMProvider) -> [String] {
        var values: [String] = []
        if let apiKey = provider.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            values.append(apiKey)
        }
        for (rawKey, rawValue) in provider.config.headers {
            let lowerKey = rawKey.lowercased()
            let isSensitiveHeader = lowerKey.contains("authorization")
                || lowerKey.contains("api-key")
                || lowerKey.contains("apikey")
                || lowerKey.contains("token")
                || lowerKey.contains("secret")
            if isSensitiveHeader {
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.count >= 6 {
                    values.append(value)
                }
            }
        }
        return Array(Set(values)).sorted { $0.count > $1.count }
    }
}
