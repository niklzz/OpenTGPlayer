import Foundation
import Security

struct TelegramDatabase {
    private static let keychainAccount = "tg.databaseKey"

    private struct Key: Codable {
        let bytes: Data
        var legacyMigrationPending: Bool
    }

    let folder: URL
    private let key: Key

    var encryptionKey: String { key.bytes.base64EncodedString() }
    var legacyMigrationPending: Bool { key.legacyMigrationPending }

    static func prepare() throws -> TelegramDatabase {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        var folder = support.appendingPathComponent("tdlib", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var protection = URLResourceValues()
        protection.isExcludedFromBackup = true
        try folder.setResourceValues(protection)
        let freshURL = URL(fileURLWithPath: folder.path, isDirectory: true)
        guard try freshURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw StorageError.backupExclusion
        }

        if let stored = try Keychain.readDeviceOnly(keychainAccount) {
            let key = try JSONDecoder().decode(Key.self, from: stored)
            guard key.bytes.count == 32 else { throw StorageError.invalidKey }
            return TelegramDatabase(folder: freshURL, key: key)
        }

        var bytes = Data(count: 32)
        let result = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw StorageError.randomKey }
        let legacy = try files.contentsOfDirectory(atPath: folder.path).contains {
            $0 == "td.binlog" || $0 == "td.binlog.new"
        }
        let key = Key(bytes: bytes, legacyMigrationPending: legacy)
        // Persist the replacement before TDLib touches the database. If interrupted after rekeying,
        // the next launch tries this same key first and can finish without the legacy key.
        try Keychain.writeDeviceOnly(JSONEncoder().encode(key), for: keychainAccount, replacing: false)
        return TelegramDatabase(folder: freshURL, key: key)
    }

    func finishMigration() throws {
        guard key.legacyMigrationPending else { return }
        var migrated = key
        migrated.legacyMigrationPending = false
        try Keychain.writeDeviceOnly(JSONEncoder().encode(migrated), for: Self.keychainAccount, replacing: true)
    }

    private enum StorageError: LocalizedError {
        case backupExclusion, invalidKey, randomKey

        var errorDescription: String? {
            switch self {
            case .backupExclusion: return "The session folder could not be excluded from backups."
            case .invalidKey: return "The database key stored in Keychain is invalid."
            case .randomKey: return "A secure database key could not be generated."
            }
        }
    }
}
