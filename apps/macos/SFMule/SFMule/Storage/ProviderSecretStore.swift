import Foundation
import Security

nonisolated enum ProviderSecretStoreError: LocalizedError, Sendable {
    case invalidProviderID
    case invalidSecretEncoding
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidProviderID:
            return "Provider ID 不能为空"
        case .invalidSecretEncoding:
            return "无法解码 Keychain 中的凭据数据"
        case .keychain(let status):
            let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
            return "macOS Keychain 访问失败：\(message)"
        }
    }
}

/// Stores custom LLM provider API keys in macOS Keychain (never in SQLite, logs, or UserDefaults).
nonisolated struct ProviderSecretStore: Sendable {
    static let defaultService = "com.hangzhouxulianinformationtechnologycoltd.SFMule.llm-provider"

    let service: String

    init(service: String = Self.defaultService) {
        self.service = service
    }

    func saveAPIKey(_ apiKey: String, for providerID: String) throws {
        let account = try normalizedAccount(providerID)
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteAPIKey(for: account)
            return
        }
        guard let secretData = trimmed.data(using: .utf8) else {
            throw ProviderSecretStoreError.invalidSecretEncoding
        }

        let query = baseQuery(account: account)
        let updateAttributes: [String: Any] = [
            kSecValueData as String: secretData,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw ProviderSecretStoreError.keychain(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = secretData
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecAttrLabel as String] = "SFMule LLM Provider (\(account))"
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw ProviderSecretStoreError.keychain(addStatus)
        }
    }

    func loadAPIKey(for providerID: String) throws -> String? {
        let account = try normalizedAccount(providerID)
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw ProviderSecretStoreError.keychain(status)
        }
        guard let data = result as? Data,
              let decoded = String(data: data, encoding: .utf8) else {
            throw ProviderSecretStoreError.invalidSecretEncoding
        }
        return decoded
    }

    func hasAPIKey(for providerID: String) throws -> Bool {
        let account = try normalizedAccount(providerID)
        var query = baseQuery(account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return false
        }
        guard status == errSecSuccess else {
            throw ProviderSecretStoreError.keychain(status)
        }
        return true
    }

    func deleteAPIKey(for providerID: String) throws {
        let account = try normalizedAccount(providerID)
        let query = baseQuery(account: account)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProviderSecretStoreError.keychain(status)
        }
    }

    func resolveProvider(_ config: CustomLLMProviderConfig?) throws -> ResolvedCustomLLMProvider? {
        guard let config else { return nil }
        let key = try loadAPIKey(for: config.id)
        return ResolvedCustomLLMProvider(config: config, apiKey: key)
    }

    private func normalizedAccount(_ providerID: String) throws -> String {
        let trimmed = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProviderSecretStoreError.invalidProviderID }
        return trimmed
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
