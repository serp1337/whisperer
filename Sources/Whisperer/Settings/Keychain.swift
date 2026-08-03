import Foundation
import Security

/// Thin wrapper over a generic-password keychain item used to store the OpenAI API key.
enum Keychain {
    private static let service = "com.serp1337.whisperer"
    private static let account = "openai-api-key"
    private static let historyKeyAccount = "history-encryption-key"

    // MARK: - History encryption key

    /// Returns the AES key used for the transcript history, creating it on first use.
    /// Keeping it here rather than beside the history file is the whole point: the
    /// keychain ACL binds it to this signed app, so another process cannot read the
    /// history even though the file sits in the user's own Application Support.
    static func historyEncryptionKey() -> Data? {
        if let existing = readData(account: historyKeyAccount) { return existing }

        var bytes = Data(count: 32)
        let created = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base) == errSecSuccess
        }
        guard created, writeData(bytes, account: historyKeyAccount) else { return nil }
        return bytes
    }

    static func deleteHistoryEncryptionKey() {
        delete(account: historyKeyAccount)
    }

    // MARK: - API key

    static func readAPIKey() -> String? {
        guard let data = readData(account: account),
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty
        else { return nil }
        return key
    }

    // MARK: - Generic item access

    private static func readData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              !data.isEmpty
        else { return nil }
        return data
    }

    @discardableResult
    private static func writeData(_ data: Data, account: String, description: String? = nil) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            // `WhenUnlockedThisDeviceOnly` is the strictest setting that still works here:
            // secrets are only read while the user is dictating, i.e. at an unlocked Mac,
            // and `ThisDeviceOnly` keeps them out of iCloud Keychain and out of encrypted
            // backups restored onto another machine.
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            insert[kSecAttrSynchronizable as String] = false
            if let description { insert[kSecAttrDescription as String] = description }
            return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    private static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    @discardableResult
    static func writeAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return deleteAPIKey() }
        return writeData(Data(trimmed.utf8), account: account, description: "OpenAI API key")
    }

    @discardableResult
    static func deleteAPIKey() -> Bool {
        delete(account: account)
    }
}
