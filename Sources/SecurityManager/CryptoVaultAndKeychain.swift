import Foundation
import CryptoKit
import Security
#if canImport(CommonCrypto)
import CommonCrypto
#endif
import AppCore

// MARK: - Key Material Storage Abstraction (Keychain + Hardware Secure Enclave)

public protocol KeyMaterialStoreProtocol: Sendable {
    var usesHardwareSecureEnclave: Bool { get }
    func loadOrCreateMasterKey() throws -> SymmetricKey
    func destroyAndRotateMasterKey() throws -> SymmetricKey
}

/// Production Apple Keychain + Secure Enclave Key Manager (Section 20: Encryption & Key Management).
/// Wraps the 256-bit AES-GCM Data Encryption Key using a hardware-bound P-256 key inside Secure Enclave when available,
/// and stores wrapped key material in Keychain with `WhenUnlockedThisDeviceOnly` (never synced, never plaintext on disk).
public final class AppleSecureKeyStore: KeyMaterialStoreProtocol, @unchecked Sendable {
    private let service: String
    private let wrappedDEKAccount = "com.novaseek.vault.wrapped_dek.v1"
    private let sePrivateKeyAccount = "com.novaseek.vault.se_p256_token.v1"
    private let fallbackDEKAccount = "com.novaseek.vault.keychain_dek.v1"
    private let lock = NSLock()
    private var cachedMasterKey: SymmetricKey?

    public init(service: String = "com.novaseek.iphone.security") {
        self.service = service
    }

    public var usesHardwareSecureEnclave: Bool {
        SecureEnclave.isAvailable
    }

    public func loadOrCreateMasterKey() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }

        if let cached = cachedMasterKey {
            return cached
        }

        if SecureEnclave.isAvailable {
            do {
                let key = try loadOrCreateSecureEnclaveWrappedKey()
                cachedMasterKey = key
                return key
            } catch {
                // In unsigned/simulator environments without SE entitlement, fall back to Keychain-protected 256-bit key
            }
        }

        let key = try loadOrCreateDirectKeychainKey()
        cachedMasterKey = key
        return key
    }

    public func destroyAndRotateMasterKey() throws -> SymmetricKey {
        lock.lock()
        cachedMasterKey = nil
        deleteKeychainItem(account: wrappedDEKAccount)
        deleteKeychainItem(account: sePrivateKeyAccount)
        deleteKeychainItem(account: fallbackDEKAccount)
        lock.unlock()
        return try loadOrCreateMasterKey()
    }

    // MARK: - Secure Enclave ECIES Key Wrapping (P-256 ECDH + HKDF-SHA256 + AES-256-GCM)

    private func loadOrCreateSecureEnclaveWrappedKey() throws -> SymmetricKey {
        let seKey: SecureEnclave.P256.KeyAgreement.PrivateKey
        if let tokenData = try readKeychainItem(account: sePrivateKeyAccount) {
            seKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: tokenData)
        } else {
            var cfErr: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                [.privateKeyUsage],
                &cfErr
            ) else {
                throw SecurityVaultError.keychainFailure("Не удалось создать политику доступа Secure Enclave.")
            }
            let created = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            try saveKeychainItem(data: created.dataRepresentation, account: sePrivateKeyAccount)
            seKey = created
        }

        if let envelope = try readKeychainItem(account: wrappedDEKAccount) {
            return try unwrapDEKWithSecureEnclave(envelope: envelope, sePrivateKey: seKey)
        } else {
            let newDEK = SymmetricKey(size: .bits256)
            let wrappedEnvelope = try wrapDEKWithSecureEnclave(dek: newDEK, sePublicKey: seKey.publicKey)
            try saveKeychainItem(data: wrappedEnvelope, account: wrappedDEKAccount)
            return newDEK
        }
    }

    private func wrapDEKWithSecureEnclave(
        dek: SymmetricKey,
        sePublicKey: P256.KeyAgreement.PublicKey
    ) throws -> Data {
        let ephemeralPrivate = P256.KeyAgreement.PrivateKey()
        let sharedSecret = try ephemeralPrivate.sharedSecretFromKeyAgreement(with: sePublicKey)
        let wrappingKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("NovaSeek-SE-KEK-v1".utf8),
            sharedInfo: ephemeralPrivate.publicKey.x963Representation,
            outputByteCount: 32
        )
        let dekBytes = dek.withUnsafeBytes { Data($0) }
        let sealed = try AES.GCM.seal(dekBytes, using: wrappingKey)
        guard let combined = sealed.combined else {
            throw SecurityVaultError.encryptionFailed("Не удалось упаковать DEK для Secure Enclave.")
        }

        // Envelope layout: [1 byte pubKey len (65)] + [65 bytes x963 ephemeral pubKey] + [AES-GCM combined]
        let pubRep = ephemeralPrivate.publicKey.x963Representation
        var out = Data()
        out.append(UInt8(pubRep.count))
        out.append(pubRep)
        out.append(combined)
        return out
    }

    private func unwrapDEKWithSecureEnclave(
        envelope: Data,
        sePrivateKey: SecureEnclave.P256.KeyAgreement.PrivateKey
    ) throws -> SymmetricKey {
        guard envelope.count > 66 else {
            throw SecurityVaultError.decryptionFailed("Повреждён конверт ключа Secure Enclave.")
        }
        let pubLen = Int(envelope[envelope.startIndex])
        guard envelope.count > 1 + pubLen else {
            throw SecurityVaultError.decryptionFailed("Неверная длина публичного ключа ECIES.")
        }
        let pubData = envelope.subdata(in: 1..<(1 + pubLen))
        let sealedData = envelope.subdata(in: (1 + pubLen)..<envelope.count)

        let ephemeralPub = try P256.KeyAgreement.PublicKey(x963Representation: pubData)
        let sharedSecret = try sePrivateKey.sharedSecretFromKeyAgreement(with: ephemeralPub)
        let wrappingKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("NovaSeek-SE-KEK-v1".utf8),
            sharedInfo: pubData,
            outputByteCount: 32
        )
        let box = try AES.GCM.SealedBox(combined: sealedData)
        let dekData = try AES.GCM.open(box, using: wrappingKey)
        return SymmetricKey(data: dekData)
    }

    // MARK: - Keychain Direct Storage (Device-Only, Non-Synchronizable)

    private func loadOrCreateDirectKeychainKey() throws -> SymmetricKey {
        if let existing = try readKeychainItem(account: fallbackDEKAccount), existing.count == 32 {
            return SymmetricKey(data: existing)
        }
        let fresh = SymmetricKey(size: .bits256)
        let raw = fresh.withUnsafeBytes { Data($0) }
        try saveKeychainItem(data: raw, account: fallbackDEKAccount)
        return fresh
    }

    private func saveKeychainItem(data: Data, account: String) throws {
        deleteKeychainItem(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecurityVaultError.keychainFailure("Ошибка сохранения в Keychain (OSStatus \(status)).")
        }
    }

    private func readKeychainItem(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SecurityVaultError.keychainFailure("Ошибка чтения из Keychain (OSStatus \(status)).")
        }
        return data
    }

    private func deleteKeychainItem(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Deterministic injectable key store for unit & security testing (e.g. simulating missing/wrong key attacks).
public final class EphemeralMemoryKeyStore: KeyMaterialStoreProtocol, @unchecked Sendable {
    public let usesHardwareSecureEnclave: Bool = false
    private let lock = NSLock()
    private var key: SymmetricKey?

    public init(initialKey: SymmetricKey? = SymmetricKey(size: .bits256)) {
        self.key = initialKey
    }

    public func clearKeyToSimulateUnauthorizedAccess() {
        lock.lock()
        key = nil
        lock.unlock()
    }

    public func replaceWithWrongKey() {
        lock.lock()
        key = SymmetricKey(size: .bits256)
        lock.unlock()
    }

    public func loadOrCreateMasterKey() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        guard let key else {
            throw SecurityVaultError.missingEncryptionKey
        }
        return key
    }

    public func destroyAndRotateMasterKey() throws -> SymmetricKey {
        lock.lock()
        let rotated = SymmetricKey(size: .bits256)
        key = rotated
        lock.unlock()
        return rotated
    }
}

// MARK: - Security Errors

public enum SecurityVaultError: LocalizedError, Sendable, Equatable {
    case missingEncryptionKey
    case keychainFailure(String)
    case encryptionFailed(String)
    case decryptionFailed(String)
    case invalidBackupPasswordOrTampered
    case weakBackupPassword
    case insecureSchemeRejected(String)
    case untrustedTLSCertificate(String)
    case forbiddenExecutablePayload(String)
    case checksumMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .missingEncryptionKey:
            return "Доступ к зашифрованной базе данных отклонён: отсутствует ключ шифрования в Keychain."
        case .keychainFailure(let msg):
            return msg
        case .encryptionFailed(let msg):
            return "Ошибка шифрования AES-256-GCM: \(msg)"
        case .decryptionFailed(let msg):
            return "Не удалось расшифровать данные (неверный ключ или данные повреждены): \(msg)"
        case .invalidBackupPasswordOrTampered:
            return "Неверный пароль резервной копии или файл копии был изменён/повреждён."
        case .weakBackupPassword:
            return "Пароль для шифрования резервной копии должен содержать не менее 8 символов."
        case .insecureSchemeRejected(let url):
            return "Заблокировано небезопасное соединение (разрешён только HTTPS/TLS): \(url)"
        case .untrustedTLSCertificate(let host):
            return "Недействительный TLS-сертификат для узла \(host) — соединение прервано."
        case .forbiddenExecutablePayload(let name):
            return "Загрузка исполняемого файла «\(name)» заблокирована политикой безопасности."
        case .checksumMismatch(let exp, let act):
            return "Нарушена целостность файла (SHA-256 не совпадает: ожидался \(exp.prefix(12))…, получен \(act.prefix(12))…)."
        }
    }
}

// MARK: - Authenticated AES-256-GCM Database & Blind Search Vault

public final class DatabaseCryptoVault: Sendable {
    public static let ciphertextPrefix = "ENC1:"
    private let keyStore: KeyMaterialStoreProtocol

    public init(keyStore: KeyMaterialStoreProtocol = AppleSecureKeyStore()) {
        self.keyStore = keyStore
    }

    public var isHardwareBacked: Bool {
        keyStore.usesHardwareSecureEnclave
    }

    private func deriveSubkeys() throws -> (aesKey: SymmetricKey, hmacIndexKey: SymmetricKey) {
        let master = try keyStore.loadOrCreateMasterKey()
        let aesKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: master,
            salt: Data("NovaSeek-DB-AES256GCM-v1".utf8),
            info: Data("row-content-encryption".utf8),
            outputByteCount: 32
        )
        let hmacKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: master,
            salt: Data("NovaSeek-DB-BlindIndex-v1".utf8),
            info: Data("fts-blind-hmac".utf8),
            outputByteCount: 32
        )
        return (aesKey, hmacKey)
    }

    public func rotateKeys() throws {
        _ = try keyStore.destroyAndRotateMasterKey()
    }

    /// Encrypts sensitive UTF-8 text using AES-256-GCM bound to `aad` (table + row ID + column) so ciphertexts cannot be transplanted.
    public func encrypt(_ plaintext: String, aad: String) throws -> String {
        let (aesKey, _) = try deriveSubkeys()
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(
            Data(plaintext.utf8),
            using: aesKey,
            nonce: nonce,
            authenticating: Data(aad.utf8)
        )
        guard let combined = sealed.combined else {
            throw SecurityVaultError.encryptionFailed("Пустой блок AES-GCM.")
        }
        return Self.ciphertextPrefix + combined.base64EncodedString()
    }

    public func encryptOptional(_ plaintext: String?, aad: String) throws -> String? {
        guard let plaintext else { return nil }
        return try encrypt(plaintext, aad: aad)
    }

    /// Decrypts and verifies AES-256-GCM tag + AAD. Strictly rejects unencrypted tampering or wrong/missing keys.
    public func decrypt(_ stored: String, aad: String) throws -> String {
        let (aesKey, _) = try deriveSubkeys()
        guard stored.hasPrefix(Self.ciphertextPrefix) else {
            throw SecurityVaultError.decryptionFailed("Запись в БД не зашифрована форматом ENC1 или повреждена.")
        }
        let b64 = String(stored.dropFirst(Self.ciphertextPrefix.count))
        guard let combined = Data(base64Encoded: b64) else {
            throw SecurityVaultError.decryptionFailed("Некорректный Base64 шифротекста.")
        }
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let clearData = try AES.GCM.open(box, using: aesKey, authenticating: Data(aad.utf8))
            guard let text = String(data: clearData, encoding: .utf8) else {
                throw SecurityVaultError.decryptionFailed("Ошибка декодирования UTF-8 после расшифровки.")
            }
            return text
        } catch {
            throw SecurityVaultError.decryptionFailed(error.localizedDescription)
        }
    }

    public func decryptOptional(_ stored: String?, aad: String) throws -> String? {
        guard let stored else { return nil }
        return try decrypt(stored, aad: aad)
    }

    /// Generates keyed HMAC-SHA256 blind tokens for fast encrypted search without storing a single plaintext word on disk!
    public func computeBlindIndexTokens(for text: String) throws -> [String] {
        let (_, hmacKey) = try deriveSubkeys()
        let normalizedWords = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }

        var unique = Set<String>()
        var tokens: [String] = []
        for word in normalizedWords.prefix(250) where unique.insert(word).inserted {
            let mac = HMAC<SHA256>.authenticationCode(for: Data(word.utf8), using: hmacKey)
            // 12-byte (96-bit) hex tag prevents dictionary leakage while keeping index compact
            let token = mac.prefix(12).map { String(format: "%02x", $0) }.joined()
            tokens.append(token)
        }
        return tokens
    }
}

// MARK: - Password-Authenticated Encrypted Backup Format (`NSV1` + PBKDF2-HMAC-SHA256 + AES-256-GCM)

public enum EncryptedBackupCodec {
    private static let magicHeader = Data("NSV1".utf8) // 4 bytes
    private static let saltLength = 32
    private static let pbkdf2Iterations: UInt32 = 210_000

    public static func sealBackup(plaintextJSON: Data, password: String) throws -> Data {
        guard password.count >= 8 else {
            throw SecurityVaultError.weakBackupPassword
        }
        var salt = Data(count: saltLength)
        let status = salt.withUnsafeMutableBytes { buf in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, buf.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw SecurityVaultError.encryptionFailed("Не удалось сгенерировать криптографическую соль.")
        }

        let key = try deriveBackupKey(password: password, salt: salt, iterations: pbkdf2Iterations)
        let sealed = try AES.GCM.seal(plaintextJSON, using: key, authenticating: magicHeader + salt)
        guard let combined = sealed.combined else {
            throw SecurityVaultError.encryptionFailed("Не удалось запечатать резервную копию AES-256-GCM.")
        }

        var container = Data()
        container.append(magicHeader)
        container.append(salt)
        container.append(combined)
        return container
    }

    public static func openBackup(encryptedContainer: Data, password: String) throws -> Data {
        let headerLen = magicHeader.count + saltLength
        guard encryptedContainer.count > headerLen + 28 else {
            throw SecurityVaultError.invalidBackupPasswordOrTampered
        }
        let header = encryptedContainer.subdata(in: 0..<magicHeader.count)
        guard header == magicHeader else {
            throw SecurityVaultError.invalidBackupPasswordOrTampered
        }
        let salt = encryptedContainer.subdata(in: magicHeader.count..<headerLen)
        let combined = encryptedContainer.subdata(in: headerLen..<encryptedContainer.count)

        let key = try deriveBackupKey(password: password, salt: salt, iterations: pbkdf2Iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key, authenticating: magicHeader + salt)
        } catch {
            throw SecurityVaultError.invalidBackupPasswordOrTampered
        }
    }

    private static func deriveBackupKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passwordData = Data(password.utf8)
        var derivedBytes = [UInt8](repeating: 0, count: 32)

        #if canImport(CommonCrypto)
        let status: Int32 = passwordData.withUnsafeBytes { pwBuf in
            salt.withUnsafeBytes { saltBuf in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwBuf.bindMemory(to: Int8.self).baseAddress,
                    passwordData.count,
                    saltBuf.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derivedBytes,
                    32
                )
            }
        }
        guard status == kCCSuccess else {
            throw SecurityVaultError.encryptionFailed("Ошибка PBKDF2-HMAC-SHA256.")
        }
        return SymmetricKey(data: Data(derivedBytes))
        #else
        // Pure CryptoKit iterative HKDF fallback for non-Darwin environments
        var acc = SymmetricKey(data: SHA256.hash(data: passwordData + salt))
        for _ in 0..<1024 {
            acc = HKDF<SHA256>.deriveKey(inputKeyMaterial: acc, salt: salt, outputByteCount: 32)
        }
        return acc
        #endif
    }
}
