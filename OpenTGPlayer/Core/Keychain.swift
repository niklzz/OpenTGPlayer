import Foundation
import Security

/// Small secrets (the Telegram API ID and hash). When a sideloaded build has no keychain access,
/// they go to a file iOS keeps encrypted until the phone is first unlocked, left out of backups.
enum Keychain {
    private static let service = "com.abn3li.telemusic"

    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private static var fallbackFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("secrets", isDirectory: true)
    }

    static func set(_ value: String?, for key: String) {
        SecItemDelete(base(key) as CFDictionary)
        let file = fallbackFolder.appendingPathComponent(key)
        try? FileManager.default.removeItem(at: file)
        // Older builds kept them in UserDefaults.
        UserDefaults.standard.removeObject(forKey: "kc." + key)
        guard let value, let data = value.data(using: .utf8) else { return }

        var item = base(key)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return }

        var folder = fallbackFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func get(_ key: String) -> String? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data, let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let data = try? Data(contentsOf: fallbackFolder.appendingPathComponent(key)) {
            return String(data: data, encoding: .utf8)
        }
        return UserDefaults.standard.string(forKey: "kc." + key)
    }

    static func readDeviceOnly(_ key: String) throws -> Data? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AccessError(status: status) }
        guard let data = result as? Data else { throw AccessError(status: errSecDecode) }
        return data
    }

    static func writeDeviceOnly(_ data: Data, for key: String, replacing: Bool) throws {
        let query = base(key)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status: OSStatus
        if replacing {
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        } else {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AccessError(status: status) }
    }

    private struct AccessError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error (\(status))."
        }
    }
}
