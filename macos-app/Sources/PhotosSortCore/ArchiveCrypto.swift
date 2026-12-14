import CommonCrypto
import CryptoKit
import Foundation
import IOKit
import Security

public enum ArchiveEncryptionMode: String, Sendable, Codable, Hashable {
    case deviceKeychain = "device-keychain-v1"
    case deviceHardware = "device-hardware-v1"
    case passphrasePBKDF2 = "passphrase-pbkdf2-v1"
}

public struct EncryptedArchiveEnvelope: Sendable, Codable {
    public static let expectedMagic = "CHRONOSORT_ENCRYPTED_ARCHIVE"
    public static let currentVersion = 1

    public let magic: String
    public let version: Int
    public let keyMode: ArchiveEncryptionMode
    public let saltBase64: String
    public let iterations: Int?
    public let combinedBoxBase64: String

    public init(
        magic: String = Self.expectedMagic,
        version: Int = Self.currentVersion,
        keyMode: ArchiveEncryptionMode,
        saltBase64: String,
        iterations: Int? = nil,
        combinedBoxBase64: String
    ) {
        self.magic = magic
        self.version = version
        self.keyMode = keyMode
        self.saltBase64 = saltBase64
        self.iterations = iterations
        self.combinedBoxBase64 = combinedBoxBase64
    }
}

public protocol ArchiveCryptoProvider: Sendable {
    func encryptForLocalDevice(_ plaintext: Data) throws -> Data
    func decryptFromLocalDevice(_ encryptedData: Data) throws -> Data
    func encryptWithPassphrase(_ plaintext: Data, passphrase: String) throws -> Data
    func decryptWithPassphrase(_ encryptedData: Data, passphrase: String) throws -> Data
    func inspectEnvelope(_ data: Data) -> EncryptedArchiveEnvelope?
}

/// Process-wide cache for legacy Keychain master key lookups so a single "Allow"
/// works for the entire session and a "Deny"/Cancel never causes repeated popups.
private final class KeychainSessionCache: @unchecked Sendable {
    static let shared = KeychainSessionCache()

    private let lock = NSLock()
    private var cachedMasterKey: Data?
    private var deniedInSession: Bool = false

    func getCachedKey() -> (key: Data?, denied: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (cachedMasterKey, deniedInSession)
    }

    func storeKey(_ key: Data) {
        lock.lock()
        defer { lock.unlock() }
        cachedMasterKey = key
        deniedInSession = false
    }

    func markDenied() {
        lock.lock()
        defer { lock.unlock() }
        deniedInSession = true
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        cachedMasterKey = nil
        deniedInSession = false
    }
}

/// Encrypts local archives with AES-256-GCM bound to the current Mac (Hardware UUID + HKDF-SHA256)
/// without triggering repeated macOS Keychain prompts on ad-hoc signed builds.
/// Still supports decrypting legacy `.deviceKeychain` archives with single-prompt session caching.
/// Exported archives use PBKDF2-HMAC-SHA256 + AES-256-GCM with a user-chosen passphrase.
public struct SystemArchiveCryptoProvider: ArchiveCryptoProvider {
    private static let keychainService = "com.opensource.chronosort.archive-master-key"
    private static let keychainAccount = "local-device-v1"
    private static let hardwareDomainSalt = Data("ChronoSort.LocalDeviceArchive.v1".utf8)
    private static let pbkdf2Iterations: Int = 150_000
    public static let minimumPassphraseLength: Int = 6

    private let useKeychain: Bool
    private let preferKeychainForEncryption: Bool
    private let overrideHardwareUUID: String?

    public init(
        useKeychain: Bool = true,
        preferKeychainForEncryption: Bool = false,
        overrideHardwareUUID: String? = nil
    ) {
        self.useKeychain = useKeychain
        self.preferKeychainForEncryption = preferKeychainForEncryption
        self.overrideHardwareUUID = overrideHardwareUUID
    }

    public func inspectEnvelope(_ data: Data) -> EncryptedArchiveEnvelope? {
        guard let envelope = try? JSONDecoder().decode(EncryptedArchiveEnvelope.self, from: data),
              envelope.magic == EncryptedArchiveEnvelope.expectedMagic else {
            return nil
        }
        return envelope
    }

    public func encryptForLocalDevice(_ plaintext: Data) throws -> Data {
        let salt = try randomBytes(count: 32)
        let hardwareUUID = resolveHardwareUUID()
        let (keyMode, key): (ArchiveEncryptionMode, SymmetricKey)

        if useKeychain && preferKeychainForEncryption, let masterKey = loadOrCreateKeychainMasterKey() {
            keyMode = .deviceKeychain
            key = deriveDeviceKey(masterSecret: masterKey, hardwareUUID: hardwareUUID, salt: salt)
        } else {
            keyMode = .deviceHardware
            key = deriveHardwareOnlyKey(hardwareUUID: hardwareUUID, salt: salt)
        }

        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw PhotosSortError.archiveCorrupted("无法生成加密密文数据")
        }

        let envelope = EncryptedArchiveEnvelope(
            keyMode: keyMode,
            saltBase64: salt.base64EncodedString(),
            iterations: nil,
            combinedBoxBase64: combined.base64EncodedString()
        )
        return try JSONEncoder().encode(envelope)
    }

    public func decryptFromLocalDevice(_ encryptedData: Data) throws -> Data {
        guard let envelope = inspectEnvelope(encryptedData) else {
            throw PhotosSortError.archiveCorrupted("不是有效的加密存档信封")
        }
        guard let salt = Data(base64Encoded: envelope.saltBase64),
              let combined = Data(base64Encoded: envelope.combinedBoxBase64) else {
            throw PhotosSortError.archiveCorrupted("加密存档字段已损坏")
        }

        let hardwareUUID = resolveHardwareUUID()
        let key: SymmetricKey

        switch envelope.keyMode {
        case .deviceKeychain:
            guard useKeychain, let masterKey = loadKeychainMasterKey() else {
                throw PhotosSortError.archiveBoundToAnotherDevice
            }
            key = deriveDeviceKey(masterSecret: masterKey, hardwareUUID: hardwareUUID, salt: salt)
        case .deviceHardware:
            key = deriveHardwareOnlyKey(hardwareUUID: hardwareUUID, salt: salt)
        case .passphrasePBKDF2:
            throw PhotosSortError.archivePassphraseRequired
        }

        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw PhotosSortError.archiveBoundToAnotherDevice
        }
    }

    public func encryptWithPassphrase(_ plaintext: Data, passphrase: String) throws -> Data {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minimumPassphraseLength else {
            throw PhotosSortError.archivePassphraseTooShort(Self.minimumPassphraseLength)
        }
        let salt = try randomBytes(count: 32)
        let key = try derivePBKDF2Key(
            passphrase: trimmed,
            salt: salt,
            iterations: Self.pbkdf2Iterations
        )
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw PhotosSortError.archiveCorrupted("无法生成口令加密密文")
        }

        let envelope = EncryptedArchiveEnvelope(
            keyMode: .passphrasePBKDF2,
            saltBase64: salt.base64EncodedString(),
            iterations: Self.pbkdf2Iterations,
            combinedBoxBase64: combined.base64EncodedString()
        )
        return try JSONEncoder().encode(envelope)
    }

    public func decryptWithPassphrase(_ encryptedData: Data, passphrase: String) throws -> Data {
        guard let envelope = inspectEnvelope(encryptedData) else {
            throw PhotosSortError.archiveCorrupted("不是有效的加密存档文件")
        }
        guard envelope.keyMode == .passphrasePBKDF2 else {
            return try decryptFromLocalDevice(encryptedData)
        }
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PhotosSortError.archivePassphraseRequired
        }
        guard let salt = Data(base64Encoded: envelope.saltBase64),
              let combined = Data(base64Encoded: envelope.combinedBoxBase64) else {
            throw PhotosSortError.archiveCorrupted("加密存档字段已损坏")
        }
        let iterations = max(10_000, envelope.iterations ?? Self.pbkdf2Iterations)
        let key = try derivePBKDF2Key(passphrase: trimmed, salt: salt, iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw PhotosSortError.archiveDecryptionFailed
        }
    }

    // MARK: - Key Derivation & Device Binding

    private func deriveDeviceKey(masterSecret: Data, hardwareUUID: String, salt: Data) -> SymmetricKey {
        var input = Data()
        input.append(masterSecret)
        input.append(Data(hardwareUUID.utf8))
        let ikm = SymmetricKey(data: input)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Self.hardwareDomainSalt,
            outputByteCount: 32
        )
    }

    private func deriveHardwareOnlyKey(hardwareUUID: String, salt: Data) -> SymmetricKey {
        var input = Data()
        input.append(Data(hardwareUUID.utf8))
        input.append(Self.hardwareDomainSalt)
        let ikm = SymmetricKey(data: input)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data("ChronoSort.HardwareBound.v1".utf8),
            outputByteCount: 32
        )
    }

    private func derivePBKDF2Key(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passwordData = Data(passphrase.utf8)
        var derived = Data(count: 32)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw PhotosSortError.archiveCorrupted("密钥派生失败（code \(status)）")
        }
        return SymmetricKey(data: derived)
    }

    private func randomBytes(count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw PhotosSortError.archiveCorrupted("生成随机盐失败（code \(status)）")
        }
        return bytes
    }

    private func resolveHardwareUUID() -> String {
        if let overrideHardwareUUID, !overrideHardwareUUID.isEmpty {
            return overrideHardwareUUID
        }
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPlatformExpertDevice")
        )
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let uuidProp = IORegistryEntryCreateCFProperty(
                service,
                kIOPlatformUUIDKey as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String, !uuidProp.isEmpty {
                return uuidProp
            }
        }
        return Host.current().localizedName ?? "local-mac-fallback"
    }

    // MARK: - Legacy Keychain Support (Cached per session, never loops on Deny)

    private func loadKeychainMasterKey() -> Data? {
        let cached = KeychainSessionCache.shared.getCachedKey()
        if let key = cached.key {
            return key
        }
        if cached.denied {
            return nil
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            KeychainSessionCache.shared.storeKey(data)
            return data
        }
        if status == errSecAuthFailed || status == errSecUserCanceled || status == errSecInteractionNotAllowed {
            KeychainSessionCache.shared.markDenied()
        }
        return nil
    }

    private func loadOrCreateKeychainMasterKey() -> Data? {
        if let existing = loadKeychainMasterKey() {
            return existing
        }
        if KeychainSessionCache.shared.getCachedKey().denied {
            return nil
        }
        guard let newKey = try? randomBytes(count: 32) else { return nil }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecValueData as String: newKey
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess {
            KeychainSessionCache.shared.storeKey(newKey)
            return newKey
        }
        if status == errSecAuthFailed || status == errSecUserCanceled || status == errSecInteractionNotAllowed {
            KeychainSessionCache.shared.markDenied()
        }
        return nil
    }
}
