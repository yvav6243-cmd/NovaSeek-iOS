import Foundation
import CryptoKit
import Security
import Combine
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif
import AppCore

// MARK: - Face ID, Passcode Fallback & App Switcher Privacy Shield (Section 20)

public enum AutoLockTimeout: Int, Codable, CaseIterable, Identifiable, Sendable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    public var id: Int { rawValue }

    public func title(for language: AppLanguage) -> String {
        switch (self, language) {
        case (.immediately, .russian): return "Мгновенно"
        case (.oneMinute, .russian): return "Через 1 минуту"
        case (.fiveMinutes, .russian): return "Через 5 минут"
        case (.fifteenMinutes, .russian): return "Через 15 минут"
        case (.immediately, .kazakh): return "Бірден"
        case (.oneMinute, .kazakh): return "1 минуттан соң"
        case (.fiveMinutes, .kazakh): return "5 минуттан соң"
        case (.fifteenMinutes, .kazakh): return "15 минуттан соң"
        case (.immediately, .english): return "Immediately"
        case (.oneMinute, .english): return "After 1 minute"
        case (.fiveMinutes, .english): return "After 5 minutes"
        case (.fifteenMinutes, .english): return "After 15 minutes"
        }
    }
}

@MainActor
public final class AppLockAndPrivacyController: ObservableObject {
    @Published public var isLocked: Bool
    @Published public var isObscuredInAppSwitcher: Bool = false
    @Published public var biometricTypeDescription: String = "Face ID"
    @Published public var lastAuthError: String?

    private var enteredBackgroundAt: Date?

    public init(requireBiometricsOnLaunch: Bool = false) {
        self.isLocked = requireBiometricsOnLaunch
        refreshBiometricCapability()
    }

    public func refreshBiometricCapability() {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var err: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        switch context.biometryType {
        case .faceID:
            biometricTypeDescription = "Face ID"
        case .touchID:
            biometricTypeDescription = "Touch ID"
        case .opticID:
            biometricTypeDescription = "Optic ID"
        default:
            biometricTypeDescription = "Код-пароль iPhone"
        }
        #endif
    }

    /// Transitions app lock & multitasking privacy shield cleanly across iOS scene phases.
    public func handleSceneTransition(
        isActive: Bool,
        isBackground: Bool,
        requireFaceID: Bool,
        hideInAppSwitcher: Bool,
        timeout: AutoLockTimeout
    ) {
        if isActive {
            isObscuredInAppSwitcher = false
            if requireFaceID, let bgDate = enteredBackgroundAt {
                let elapsed = Date().timeIntervalSince(bgDate)
                if elapsed >= Double(timeout.rawValue) {
                    isLocked = true
                }
            }
            enteredBackgroundAt = nil
        } else if isBackground {
            if hideInAppSwitcher || requireFaceID {
                isObscuredInAppSwitcher = true
            }
            if enteredBackgroundAt == nil {
                enteredBackgroundAt = Date()
            }
            if requireFaceID && timeout == .immediately {
                isLocked = true
            }
        } else {
            // .inactive (e.g. swiping up into iOS App Switcher or Notification Center)
            if hideInAppSwitcher || requireFaceID {
                isObscuredInAppSwitcher = true
            }
        }
    }

    public func lockImmediately() {
        isLocked = true
    }

    /// Evaluates Face ID with optional fallback to the iPhone device passcode.
    public func authenticateUser(allowPasscodeFallback: Bool) async -> Bool {
        lastAuthError = nil
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedCancelTitle = "Отмена"
        if !allowPasscodeFallback {
            context.localizedFallbackTitle = ""
        }

        let policy: LAPolicy = allowPasscodeFallback
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics

        var authError: NSError?
        guard context.canEvaluatePolicy(policy, error: &authError) else {
            // If biometrics not enrolled and fallback allowed, evaluate deviceOwnerAuthentication
            if !allowPasscodeFallback, context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) {
                lastAuthError = "Face ID не настроен на устройстве. Включите резервный код-пароль iPhone."
                return false
            }
            lastAuthError = authError?.localizedDescription ?? "Биометрическая защита недоступна на этом устройстве."
            return false
        }

        do {
            let reason = "Подтвердите личность для доступа к зашифрованным перепискам NovaSeek"
            let success = try await context.evaluatePolicy(policy, localizedReason: reason)
            if success {
                isLocked = false
                isObscuredInAppSwitcher = false
            }
            return success
        } catch {
            lastAuthError = error.localizedDescription
            return false
        }
        #else
        isLocked = false
        return true
        #endif
    }
}

// MARK: - iOS File Data Protection & Backup Exclusion Enforcer

public enum iOSDataProtectionEnforcer {
    /// Applies hardware-backed iOS Data Protection (`completeUntilFirstUserAuthentication`) and backup exclusion to sensitive files.
    public static func hardenDirectoryAndContents(
        at directoryURL: URL,
        allowSystemBackup: Bool
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        applyAttributes(to: directoryURL, allowSystemBackup: allowSystemBackup)

        if let enumerator = fm.enumerator(at: directoryURL, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator {
                applyAttributes(to: fileURL, allowSystemBackup: allowSystemBackup)
            }
        }
    }

    public static func applyAttributes(to url: URL, allowSystemBackup: Bool) {
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = !allowSystemBackup
        var mutableURL = url
        try? mutableURL.setResourceValues(rv)
    }
}

// MARK: - Auditable Network Security Gatekeeper, Strict TLS & SHA-256 Model Verifier

public enum NetworkRequestPurpose: String, Codable, Sendable {
    case webSearch = "Web Search"
    case webPageRead = "Чтение веб-страницы"
    case modelDownload = "Загрузка AI-модели"
}

public struct NetworkAuditEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let purpose: NetworkRequestPurpose
    public let host: String
    public let sanitizedDescription: String
    public let tlsVerified: Bool
    public let statusCode: Int?
    public let bytesTransferred: Int64
    public let wasBlocked: Bool
    public let blockReason: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        purpose: NetworkRequestPurpose,
        host: String,
        sanitizedDescription: String,
        tlsVerified: Bool,
        statusCode: Int? = nil,
        bytesTransferred: Int64 = 0,
        wasBlocked: Bool = false,
        blockReason: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.purpose = purpose
        self.host = host
        self.sanitizedDescription = sanitizedDescription
        self.tlsVerified = tlsVerified
        self.statusCode = statusCode
        self.bytesTransferred = bytesTransferred
        self.wasBlocked = wasBlocked
        self.blockReason = blockReason
    }
}

/// Thread-safe network activity log allowing the user to inspect every outgoing connection in Privacy & Security.
/// Never logs private chat histories or document contents!
public final class NetworkSecurityAuditor: ObservableObject, @unchecked Sendable {
    public static let shared = NetworkSecurityAuditor()

    private let lock = NSLock()
    @Published public private(set) var entries: [NetworkAuditEntry] = []

    private static let forbiddenExecutableExtensions: Set<String> = [
        "exe", "msi", "bat", "cmd", "sh", "command", "dylib", "so", "dll",
        "pkg", "dmg", "app", "ipa", "apk", "deb", "rpm", "scr", "vbs", "jar"
    ]

    public init() {}

    /// Strictly validates HTTPS scheme and blocks executable/unknown binary downloads before any socket opens.
    public func validateOutgoingURL(_ url: URL, purpose: NetworkRequestPurpose) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
            record(NetworkAuditEntry(
                purpose: purpose,
                host: url.host ?? "unknown",
                sanitizedDescription: "Заблокирован незашифрованный протокол (\(url.scheme ?? "none"))",
                tlsVerified: false,
                wasBlocked: true,
                blockReason: "Требуется HTTPS (TLS 1.2+)"
            ))
            throw SecurityVaultError.insecureSchemeRejected(url.absoluteString)
        }

        let ext = url.pathExtension.lowercased()
        if Self.forbiddenExecutableExtensions.contains(ext) {
            record(NetworkAuditEntry(
                purpose: purpose,
                host: url.host ?? "unknown",
                sanitizedDescription: "Попытка загрузки исполняемого файла .\(ext)",
                tlsVerified: false,
                wasBlocked: true,
                blockReason: "Исполняемые файлы запрещены"
            ))
            throw SecurityVaultError.forbiddenExecutablePayload(url.lastPathComponent)
        }
    }

    public func recordCompletedRequest(
        purpose: NetworkRequestPurpose,
        url: URL,
        sanitizedSummary: String,
        statusCode: Int?,
        bytes: Int64,
        tlsVerified: Bool = true
    ) {
        record(NetworkAuditEntry(
            purpose: purpose,
            host: url.host ?? "unknown",
            sanitizedDescription: sanitizedSummary,
            tlsVerified: tlsVerified,
            statusCode: statusCode,
            bytesTransferred: bytes,
            wasBlocked: false
        ))
    }

    public func clearAuditLog() {
        lock.lock()
        let empty: [NetworkAuditEntry] = []
        lock.unlock()
        if Thread.isMainThread {
            entries = empty
        } else {
            DispatchQueue.main.async { self.entries = empty }
        }
    }

    private func record(_ entry: NetworkAuditEntry) {
        lock.lock()
        var current = entries
        current.insert(entry, at: 0)
        if current.count > 200 {
            current.removeLast(current.count - 200)
        }
        lock.unlock()

        if Thread.isMainThread {
            self.entries = current
        } else {
            DispatchQueue.main.async {
                self.entries = current
            }
        }
    }

    /// Computes streaming SHA-256 digest in 1 MB chunks without loading multi-GB GGUF models into memory.
    public static func computeFileSHA256(at url: URL, expectedHex: String? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            guard let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty else {
                return false
            }
            hasher.update(data: chunk)
            return true
        }) {}

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if let expected = expectedHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expected.isEmpty,
           expected != digest {
            throw SecurityVaultError.checksumMismatch(expected: expected, actual: digest)
        }
        return digest
    }
}

/// Strict TLS X.509 Certificate Validation Delegate for URLSession.
public final class StrictTLSSessionDelegate: NSObject, URLSessionDelegate, Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        var cfError: CFError?
        let isValid = SecTrustEvaluateWithError(serverTrust, &cfError)
        if isValid {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
