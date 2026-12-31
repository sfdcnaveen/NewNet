import CryptoKit
import Darwin
import Foundation
import Security
import os

/// Actor-isolated credential manager backed by the macOS Data Protection Keychain (`SecItem*`).
///
/// When running in an ad-hoc / unentitled build (where macOS returns `errSecMissingEntitlement`),
/// falls back to an AES-256-GCM vault inside Application Support encrypted with a per-install
/// cryptographically random 256-bit master key and atomic `0o600` file creation.
actor KeychainManager {
    static let shared = KeychainManager()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "NewNet",
        category: "KeychainManager"
    )

    private enum BackendMode {
        case unknown
        case dataProtectionKeychain
        case encryptedFileVault
    }

    private enum KeychainAttemptResult<Value> {
        case succeeded(Value)
        case missingEntitlement
        case failed(OSStatus)
    }

    private let service: String
    private let sanitizedService: String
    private let storageDirectoryURL: URL?
    private let legacyVaultURL: URL?
    private let vaultFileURL: URL?
    private let masterKeyFileURL: URL?
    private let forceEncryptedFallback: Bool

    private var backendMode: BackendMode
    private var cachedMasterKey: SymmetricKey?
    private var hasCheckedLegacyMigration = false

    init(
        service: String = "com.newnet.app",
        storageDirectory: URL? = nil,
        forceEncryptedFallback: Bool = false
    ) {
        self.service = service
        let sanitized = service.replacingOccurrences(of: "/", with: "-")
        self.sanitizedService = sanitized
        self.forceEncryptedFallback = forceEncryptedFallback
        self.backendMode = forceEncryptedFallback ? .encryptedFileVault : .unknown

        let resolvedDirectory: URL?
        if let storageDirectory {
            resolvedDirectory = storageDirectory
        } else if let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) {
            resolvedDirectory = appSupport.appendingPathComponent("NewNet", isDirectory: true)
        } else {
            resolvedDirectory = nil
        }

        self.storageDirectoryURL = resolvedDirectory
        if let resolvedDirectory {
            self.legacyVaultURL = resolvedDirectory.appendingPathComponent("vault-\(sanitized).dat")
            self.vaultFileURL = resolvedDirectory.appendingPathComponent("vault-v2-\(sanitized).dat")
            self.masterKeyFileURL = resolvedDirectory.appendingPathComponent(".vault-key-\(sanitized)")
        } else {
            self.legacyVaultURL = nil
            self.vaultFileURL = nil
            self.masterKeyFileURL = nil
        }
    }

    @discardableResult
    func save(key: String, value: String) -> Bool {
        migrateLegacyVaultIfNeeded()

        switch backendMode {
        case .unknown, .dataProtectionKeychain:
            switch saveToDataProtectionKeychain(key: key, value: value) {
            case .succeeded:
                backendMode = .dataProtectionKeychain
                _ = deleteFromEncryptedFileVaultIfPresent(key: key)
                return true
            case .missingEntitlement:
                backendMode = .encryptedFileVault
                return saveToEncryptedFileVault(key: key, value: value)
            case .failed:
                return false
            }
        case .encryptedFileVault:
            return saveToEncryptedFileVault(key: key, value: value)
        }
    }

    func get(key: String) -> String? {
        migrateLegacyVaultIfNeeded()

        switch backendMode {
        case .unknown:
            switch readFromDataProtectionKeychain(key: key) {
            case .succeeded(let value):
                // Ad-hoc / unentitled builds can receive errSecItemNotFound (-25300)
                // on Data Protection Keychain reads instead of errSecMissingEntitlement (-34018).
                // Keep `.unknown` until Keychain actually returns an item or `save` succeeds,
                // and always fall through to the encrypted file vault when Keychain has no match.
                if let value {
                    backendMode = .dataProtectionKeychain
                    return value
                }
                return getFromEncryptedFileVault(key: key)
            case .missingEntitlement:
                backendMode = .encryptedFileVault
                return getFromEncryptedFileVault(key: key)
            case .failed:
                return getFromEncryptedFileVault(key: key)
            }
        case .dataProtectionKeychain:
            switch readFromDataProtectionKeychain(key: key) {
            case .succeeded(let value):
                return value ?? getFromEncryptedFileVault(key: key)
            case .missingEntitlement:
                backendMode = .encryptedFileVault
                return getFromEncryptedFileVault(key: key)
            case .failed:
                return getFromEncryptedFileVault(key: key)
            }
        case .encryptedFileVault:
            return getFromEncryptedFileVault(key: key)
        }
    }

    @discardableResult
    func delete(key: String) -> Bool {
        migrateLegacyVaultIfNeeded()

        switch backendMode {
        case .unknown:
            switch deleteFromDataProtectionKeychain(key: key) {
            case .succeeded:
                return deleteFromEncryptedFileVaultIfPresent(key: key)
            case .missingEntitlement:
                backendMode = .encryptedFileVault
                return deleteFromEncryptedFileVaultIfPresent(key: key)
            case .failed:
                return false
            }
        case .dataProtectionKeychain:
            switch deleteFromDataProtectionKeychain(key: key) {
            case .succeeded:
                return deleteFromEncryptedFileVaultIfPresent(key: key)
            case .missingEntitlement:
                backendMode = .encryptedFileVault
                return deleteFromEncryptedFileVaultIfPresent(key: key)
            case .failed:
                return false
            }
        case .encryptedFileVault:
            return deleteFromEncryptedFileVault(key: key)
        }
    }

    // MARK: - Apple Data Protection Keychain (`SecItem*`)

    private func baseKeychainQuery(for key: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecUseDataProtectionKeychain: true
        ]
    }

    private func saveToDataProtectionKeychain(key: String, value: String) -> KeychainAttemptResult<Void> {
        let data = Data(value.utf8)
        var addQuery = baseKeychainQuery(for: key)
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        switch addStatus {
        case errSecSuccess:
            return .succeeded(())
        case errSecDuplicateItem:
            let updates: [CFString: Any] = [
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(
                baseKeychainQuery(for: key) as CFDictionary,
                updates as CFDictionary
            )
            switch updateStatus {
            case errSecSuccess:
                return .succeeded(())
            case errSecMissingEntitlement:
                return .missingEntitlement
            case errSecInteractionNotAllowed:
                Self.logger.warning("Keychain interaction not allowed while updating \(key, privacy: .public)")
                return .failed(updateStatus)
            default:
                Self.logger.error("SecItemUpdate failed with OSStatus \(updateStatus)")
                return .failed(updateStatus)
            }
        case errSecMissingEntitlement:
            return .missingEntitlement
        case errSecInteractionNotAllowed:
            Self.logger.warning("Keychain interaction not allowed while saving \(key, privacy: .public)")
            return .failed(addStatus)
        default:
            Self.logger.error("SecItemAdd failed with OSStatus \(addStatus)")
            return .failed(addStatus)
        }
    }

    private func readFromDataProtectionKeychain(key: String) -> KeychainAttemptResult<String?> {
        var query = baseKeychainQuery(for: key)
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecReturnData] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let string = String(data: data, encoding: .utf8) else {
                return .succeeded(nil)
            }
            return .succeeded(string)
        case errSecItemNotFound:
            return .succeeded(nil)
        case errSecMissingEntitlement:
            return .missingEntitlement
        case errSecInteractionNotAllowed:
            Self.logger.warning("Keychain interaction not allowed while reading \(key, privacy: .public)")
            return .failed(status)
        default:
            Self.logger.error("SecItemCopyMatching failed with OSStatus \(status)")
            return .failed(status)
        }
    }

    private func deleteFromDataProtectionKeychain(key: String) -> KeychainAttemptResult<Void> {
        let status = SecItemDelete(baseKeychainQuery(for: key) as CFDictionary)
        switch status {
        case errSecSuccess, errSecItemNotFound:
            return .succeeded(())
        case errSecMissingEntitlement:
            return .missingEntitlement
        case errSecInteractionNotAllowed:
            Self.logger.warning("Keychain interaction not allowed while deleting \(key, privacy: .public)")
            return .failed(status)
        default:
            Self.logger.error("SecItemDelete failed with OSStatus \(status)")
            return .failed(status)
        }
    }

    // MARK: - Hardened Cryptographic Vault Fallback (Unentitled / Ad-Hoc Builds)

    private enum VaultLoadResult {
        case missingVault
        case loaded([String: String])
        case unreadableOrCorrupt
    }

    private func saveToEncryptedFileVault(key: String, value: String) -> Bool {
        switch loadEncryptedDictionary() {
        case .missingVault:
            return persistEncryptedDictionary([key: value])
        case .loaded(var dict):
            dict[key] = value
            return persistEncryptedDictionary(dict)
        case .unreadableOrCorrupt:
            Self.logger.error("Refusing to overwrite unreadable encrypted vault during save")
            return false
        }
    }

    private func getFromEncryptedFileVault(key: String) -> String? {
        guard case .loaded(let dict) = loadEncryptedDictionary() else {
            return nil
        }
        return dict[key]
    }

    private func deleteFromEncryptedFileVault(key: String) -> Bool {
        switch loadEncryptedDictionary() {
        case .missingVault:
            return true
        case .loaded(var dict):
            dict.removeValue(forKey: key)
            return persistEncryptedDictionary(dict)
        case .unreadableOrCorrupt:
            Self.logger.error("Refusing to overwrite unreadable encrypted vault during delete")
            return false
        }
    }

    private func deleteFromEncryptedFileVaultIfPresent(key: String) -> Bool {
        guard let vaultFileURL,
              FileManager.default.fileExists(atPath: vaultFileURL.path(percentEncoded: false)) else {
            return true
        }
        return deleteFromEncryptedFileVault(key: key)
    }

    private func loadExistingMasterKey() -> SymmetricKey? {
        if let cachedMasterKey {
            return cachedMasterKey
        }
        guard let masterKeyFileURL,
              let existingData = try? Data(contentsOf: masterKeyFileURL),
              existingData.count == 32 else {
            return nil
        }
        let key = SymmetricKey(data: existingData)
        cachedMasterKey = key
        return key
    }

    private func loadOrCreateRandomMasterKey() -> SymmetricKey? {
        if let existing = loadExistingMasterKey() {
            return existing
        }
        guard let storageDirectoryURL, let masterKeyFileURL else {
            return nil
        }
        // Never overwrite an existing master key file if it was present but unreadable/corrupt.
        if FileManager.default.fileExists(atPath: masterKeyFileURL.path(percentEncoded: false)) {
            Self.logger.error("Existing vault master key file is unreadable or invalid; refusing to replace it")
            return nil
        }

        do {
            try ensureOwnerOnlyStorageDirectory(at: storageDirectoryURL)
            let newKey = SymmetricKey(size: .bits256)
            let rawKey = newKey.withUnsafeBytes { Data($0) }
            try Self.writeAtomicallyOwnerOnly(rawKey, to: masterKeyFileURL)
            cachedMasterKey = newKey
            return newKey
        } catch {
            Self.logger.error("Failed to create random vault key: \(error.localizedDescription)")
            return nil
        }
    }

    private func loadEncryptedDictionary() -> VaultLoadResult {
        guard let vaultFileURL,
              FileManager.default.fileExists(atPath: vaultFileURL.path(percentEncoded: false)) else {
            return .missingVault
        }
        guard let masterKey = loadExistingMasterKey(),
              let data = try? Data(contentsOf: vaultFileURL) else {
            Self.logger.error("Encrypted vault exists on disk but key or ciphertext could not be read")
            return .unreadableOrCorrupt
        }

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: data)
            let decryptedData = try AES.GCM.open(sealedBox, using: masterKey)
            let decoded = try JSONDecoder().decode([String: String].self, from: decryptedData)
            return .loaded(decoded)
        } catch {
            Self.logger.error("Encrypted vault decryption/decoding failed: \(error.localizedDescription)")
            return .unreadableOrCorrupt
        }
    }

    private func persistEncryptedDictionary(_ dict: [String: String]) -> Bool {
        guard let storageDirectoryURL,
              let vaultFileURL,
              let masterKey = loadOrCreateRandomMasterKey() else {
            return false
        }

        do {
            try ensureOwnerOnlyStorageDirectory(at: storageDirectoryURL)
            let jsonData = try JSONEncoder().encode(dict)
            let sealedBox = try AES.GCM.seal(jsonData, using: masterKey)
            guard let combined = sealedBox.combined else { return false }
            try Self.writeAtomicallyOwnerOnly(combined, to: vaultFileURL)
            return true
        } catch {
            Self.logger.error("Failed to persist encrypted vault: \(error.localizedDescription)")
            return false
        }
    }

    private func ensureOwnerOnlyStorageDirectory(at directoryURL: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path(percentEncoded: false)
        )
    }

    // MARK: - Legacy Vault Migration

    private func migrateLegacyVaultIfNeeded() {
        guard !hasCheckedLegacyMigration else { return }
        hasCheckedLegacyMigration = true

        guard let legacyVaultURL else { return }
        let legacyPath = legacyVaultURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: legacyPath),
              let legacyData = try? Data(contentsOf: legacyVaultURL) else {
            return
        }

        let legacySeed = "\(NSUserName())-NewNet-Storage-\(sanitizedService)"
        let legacyKey = SymmetricKey(data: SHA256.hash(data: Data(legacySeed.utf8)))
        guard let sealedBox = try? AES.GCM.SealedBox(combined: legacyData),
              let decryptedData = try? AES.GCM.open(sealedBox, using: legacyKey),
              let entries = try? JSONDecoder().decode([String: String].self, from: decryptedData) else {
            return
        }

        var migratedAll = true
        for (entryKey, entryValue) in entries {
            let saved: Bool
            if forceEncryptedFallback {
                saved = saveToEncryptedFileVault(key: entryKey, value: entryValue)
            } else {
                switch saveToDataProtectionKeychain(key: entryKey, value: entryValue) {
                case .succeeded:
                    backendMode = .dataProtectionKeychain
                    saved = true
                case .missingEntitlement:
                    backendMode = .encryptedFileVault
                    saved = saveToEncryptedFileVault(key: entryKey, value: entryValue)
                case .failed:
                    saved = false
                }
            }
            if !saved {
                migratedAll = false
            }
        }

        if migratedAll {
            try? FileManager.default.removeItem(at: legacyVaultURL)
        }
    }

    private nonisolated static func writeAtomicallyOwnerOnly(_ data: Data, to destinationURL: URL) throws {
        let directory = destinationURL.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        let tempPath = tempURL.path(percentEncoded: false)
        let destPath = destinationURL.path(percentEncoded: false)

        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var wroteAll = false
        defer {
            Darwin.close(fd)
            if !wroteAll {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                offset += written
                remaining -= written
            }
        }

        guard Darwin.rename(tempPath, destPath) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        wroteAll = true
    }
}
