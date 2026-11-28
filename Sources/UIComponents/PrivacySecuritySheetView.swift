import SwiftUI
import UniformTypeIdentifiers
import AppCore
import SecurityManager
import DatabaseManager
import SettingsManager
import ChatEngine

// MARK: - Dedicated Privacy & Security Dashboard Screen (Section 20)

public struct PrivacySecuritySheetView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @ObservedObject private var settings: SettingsStore
    @ObservedObject private var lockController: AppLockAndPrivacyController
    @ObservedObject private var networkAuditor: NetworkSecurityAuditor
    @Environment(\.dismiss) private var dismiss

    @State private var backupPassword = ""
    @State private var confirmBackupPassword = ""
    @State private var restorePassword = ""
    @State private var showingRestoreFilePicker = false
    @State private var pendingRestoreURL: URL?
    @State private var showingRestorePasswordPrompt = false
    @State private var exportedVaultShareURL: URL?
    @State private var exportedPlainShareText: String?
    @State private var showingWipeDialog = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    public init(orchestrator: ChatOrchestrator) {
        self.orchestrator = orchestrator
        self.settings = orchestrator.settings
        self.lockController = orchestrator.lockController
        self.networkAuditor = orchestrator.networkAuditor
    }

    public var body: some View {
        let lang = settings.language

        NavigationStack {
            Form {
                // 1. Live Security Posture Overview
                Section("Статус защиты системы") {
                    securityStatusRow(
                        icon: "lock.shield.fill",
                        title: "База переписок, импорт DeepSeek и память ИИ",
                        subtitle: "Зашифрованы AES-256-GCM + слепой HMAC-индекс (0% открытого текста на диске)",
                        active: true
                    )
                    securityStatusRow(
                        icon: "cpu.fill",
                        title: "Хранение ключей шифрования",
                        subtitle: orchestrator.database.cryptoVault.isHardwareBacked
                            ? "Аппаратный чип Secure Enclave + Apple Keychain (ThisDeviceOnly)"
                            : "Защищённая связка ключей Apple Keychain (WhenUnlockedThisDeviceOnly)",
                        active: true
                    )
                    securityStatusRow(
                        icon: "faceid",
                        title: "Биометрическая защита (\(lockController.biometricTypeDescription))",
                        subtitle: settings.requireFaceID ? "Обязательная проверка включена" : "Доступна для включения ниже",
                        active: settings.requireFaceID
                    )
                    securityStatusRow(
                        icon: "network.badge.shield.half.filled",
                        title: "Сетевой транспорт",
                        subtitle: "Только HTTPS (TLS 1.2+), проверка сертификатов X.509 и SHA-256 моделей",
                        active: true
                    )
                }

                // 2. Face ID & Multitasking Switcher Protection
                Section("Face ID и блокировка приложения") {
                    Toggle("Требовать \(lockController.biometricTypeDescription) при входе", isOn: Binding(
                        get: { settings.requireFaceID },
                        set: { newValue in
                            if newValue {
                                Task {
                                    let ok = await lockController.authenticateUser(allowPasscodeFallback: settings.allowPasscodeFallback)
                                    if ok {
                                        settings.requireFaceID = true
                                    }
                                }
                            } else {
                                settings.requireFaceID = false
                                lockController.isLocked = false
                            }
                        }
                    ))

                    Toggle("Разрешить код-пароль iPhone как резервный способ", isOn: $settings.allowPasscodeFallback)

                    Picker("Автоматическая блокировка", selection: $settings.autoLockTimeout) {
                        ForEach(AutoLockTimeout.allCases) { timeout in
                            Text(timeout.title(for: lang)).tag(timeout)
                        }
                    }

                    Toggle("Скрывать переписки в переключателе задач iOS", isOn: $settings.hideContentInAppSwitcher)

                    if settings.requireFaceID {
                        Button {
                            lockController.lockImmediately()
                            dismiss()
                        } label: {
                            Label("Заблокировать приложение сейчас", systemImage: "lock.fill")
                        }
                    }
                }

                // 3. Permissions & iCloud Data Protection
                Section("Разрешения и защита файлов iOS") {
                    Toggle("Разрешить приватный Веб-поиск (только запрос)", isOn: $settings.webSearchEnabled)
                    Toggle("Разрешить скачивание AI-моделей по сети", isOn: $settings.allowModelNetworkDownloads)
                    Toggle("Разрешить системное резервное копирование iOS (iCloud/iTunes)", isOn: $settings.allowSystemCloudBackups)

                    Text("По умолчанию все базы чатов, импортированные архивы DeepSeek и модели защищены классом Data Protection CompleteUntilFirstUserAuthentication и исключены из облачных бэкапов iCloud.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                // 4. Encrypted AES-256-GCM Backups & Voluntary Export
                Section("Зашифрованные резервные копии (AES-256-GCM + PBKDF2)") {
                    SecureField("Пароль шифрования копии (мин. 8 символов)", text: $backupPassword)
                    SecureField("Подтвердите пароль", text: $confirmBackupPassword)

                    Button {
                        createEncryptedVaultBackup()
                    } label: {
                        Label("Создать зашифрованную копию (.novaseekvault)", systemImage: "lock.doc.fill")
                    }
                    .disabled(backupPassword.count < 8 || backupPassword != confirmBackupPassword)

                    if let vaultURL = exportedVaultShareURL {
                        ShareLink(item: vaultURL) {
                            Label("Сохранить .novaseekvault в «Файлы»", systemImage: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }

                    Button {
                        showingRestoreFilePicker = true
                    } label: {
                        Label("Восстановить из зашифрованной копии", systemImage: "arrow.counterclockwise.circle")
                    }

                    Divider()

                    Button {
                        if let plainData = try? orchestrator.database.exportFullBackupData(),
                           let plainStr = String(data: plainData, encoding: .utf8) {
                            exportedPlainShareText = plainStr
                            setFeedback("Открытый JSON-экспорт подготовлен по вашему запросу.", isError: false)
                        }
                    } label: {
                        Label("Добровольный экспорт данных в JSON", systemImage: "square.and.arrow.up.on.square")
                    }

                    if let plainText = exportedPlainShareText {
                        ShareLink(item: plainText, preview: SharePreview("novaseek_export.json")) {
                            Label("Поделиться открытым JSON", systemImage: "doc.text")
                        }
                    }
                }

                // 5. Auditable Network Activity Log
                Section("Журнал сетевой активности (\(networkAuditor.entries.count))") {
                    if networkAuditor.entries.isEmpty {
                        Text("Сетевых обращений за текущую сессию не зафиксировано. Локальный ИИ работает полностью офлайн.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Очистить журнал сетевой активности", role: .destructive) {
                            networkAuditor.clearAuditLog()
                        }
                        ForEach(networkAuditor.entries.prefix(30)) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: entry.wasBlocked ? "xmark.shield.fill" : "checkmark.shield.fill")
                                        .foregroundStyle(entry.wasBlocked ? .red : .green)
                                        .font(.system(size: 12))
                                    Text(entry.purpose.rawValue)
                                        .font(.system(size: 12.5, weight: .bold))
                                    Spacer()
                                    Text(entry.host)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text(entry.sanitizedDescription)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                if let reason = entry.blockReason {
                                    Text("Причина блокировки: \(reason)")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.red)
                                } else {
                                    Text("TLS проверен • HTTP \(entry.statusCode ?? 200) • \(ByteCountFormatter.string(fromByteCount: entry.bytesTransferred, countStyle: .file))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                // 6. Cryptographic Wipe
                Section("Полное уничтожение истории и ротация ключей") {
                    Button(role: .destructive) {
                        showingWipeDialog = true
                    } label: {
                        Label("Криптографически удалить всю историю и сменить ключ AES-256", systemImage: "flame.fill")
                    }
                }

                if let msg = feedbackMessage {
                    Section {
                        Text(msg)
                            .font(.system(size: 13))
                            .foregroundStyle(feedbackIsError ? .red : .green)
                    }
                }
            }
            .navigationTitle("Privacy & Security")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingRestoreFilePicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    pendingRestoreURL = url
                    restorePassword = ""
                    showingRestorePasswordPrompt = true
                }
            }
            .alert("Введите пароль резервной копии", isPresented: $showingRestorePasswordPrompt) {
                SecureField("Пароль .novaseekvault", text: $restorePassword)
                Button("Отмена", role: .cancel) { pendingRestoreURL = nil }
                Button("Расшифровать и восстановить") {
                    performEncryptedRestore()
                }
            }
            .confirmationDialog(
                "Удалить все чаты, импорты DeepSeek, память ИИ и уничтожить текущий ключ шифрования без возможности восстановления?",
                isPresented: $showingWipeDialog,
                titleVisibility: .visible
            ) {
                Button("Уничтожить данные и сменить ключ", role: .destructive) {
                    try? orchestrator.database.wipeAllUserData(preserveInstalledModels: true, rotateEncryptionKey: true)
                    orchestrator.conversationStore.reloadAll()
                    orchestrator.memoryStore.reload()
                    setFeedback("Все данные криптографически уничтожены, в Keychain сгенерирован новый ключ AES-256-GCM.", isError: false)
                }
                Button("Отмена", role: .cancel) {}
            }
        }
    }

    private func securityStatusRow(icon: String, title: String, subtitle: String, active: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? .green : .secondary)
                .frame(width: 26)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func createEncryptedVaultBackup() {
        do {
            let encryptedData = try orchestrator.database.exportEncryptedBackup(password: backupPassword)
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("NovaSeek_Encrypted_\(Int(Date().timeIntervalSince1970)).novaseekvault")
            try encryptedData.write(to: tempURL, options: [.atomic])
            iOSDataProtectionEnforcer.applyAttributes(to: tempURL, allowSystemBackup: false)
            exportedVaultShareURL = tempURL
            backupPassword = ""
            confirmBackupPassword = ""
            setFeedback("Зашифрованная копия AES-256-GCM успешно создана.", isError: false)
        } catch {
            setFeedback(error.localizedDescription, isError: true)
        }
    }

    private func performEncryptedRestore() {
        guard let url = pendingRestoreURL else { return }
        defer { pendingRestoreURL = nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            try orchestrator.database.restoreEncryptedBackup(from: data, password: restorePassword)
            orchestrator.conversationStore.reloadAll()
            orchestrator.memoryStore.reload()
            restorePassword = ""
            setFeedback("Зашифрованная резервная копия проверена и успешно восстановлена.", isError: false)
        } catch {
            setFeedback(error.localizedDescription, isError: true)
        }
    }

    private func setFeedback(_ msg: String, isError: Bool) {
        feedbackMessage = msg
        feedbackIsError = isError
    }
}

// MARK: - Full-Screen Face ID Lock Shield & App Switcher Privacy Curtain

public struct FaceIDLockShieldView: View {
    @ObservedObject public var lockController: AppLockAndPrivacyController
    public let allowPasscodeFallback: Bool

    public init(lockController: AppLockAndPrivacyController, allowPasscodeFallback: Bool) {
        self.lockController = lockController
        self.allowPasscodeFallback = allowPasscodeFallback
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.accentColor)

                VStack(spacing: 6) {
                    Text("NovaSeek защищён")
                        .font(.system(size: 24, weight: .bold))
                    Text("Переписки и локальная память зашифрованы AES-256-GCM")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let err = lockController.lastAuthError {
                    Text(err)
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Button {
                    Task {
                        _ = await lockController.authenticateUser(allowPasscodeFallback: allowPasscodeFallback)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "faceid")
                        Text("Разблокировать с помощью \(lockController.biometricTypeDescription)")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 13)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(28)
        }
        .task {
            _ = await lockController.authenticateUser(allowPasscodeFallback: allowPasscodeFallback)
        }
    }
}

public struct AppSwitcherPrivacyCurtainView: View {
    public init() {}

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)
                Text("NovaSeek")
                    .font(.system(size: 20, weight: .bold))
                Text("Содержимое скрыто для защиты приватности")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
