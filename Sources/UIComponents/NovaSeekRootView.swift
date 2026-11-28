import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
import AppCore
import SecurityManager
import SettingsManager
import ConversationManager
import ModelManager
import ChatEngine

// MARK: - Main DeepSeek-Inspired iPhone Root View (Section 3, 13, 15, 20)

public struct NovaSeekRootView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @ObservedObject private var settings: SettingsStore
    @ObservedObject private var lockController: AppLockAndPrivacyController
    @ObservedObject private var conversationStore: ConversationStore
    @ObservedObject private var modelStore: ModelStore

    @State private var isSidebarOpen = false
    @State private var composerText = ""
    @State private var activeModal: ActiveModalSheet?
    @State private var activeWebCitation: WebCitation?
    @State private var showingAttachmentPicker = false
    @State private var copiedFeedbackVisible = false
    @Environment(\.scenePhase) private var scenePhase

    private enum ActiveModalSheet: String, Identifiable {
        case modelManager
        case deepSeekImport
        case aiMemory
        case chatChronicle
        case privacySecurity
        case settings
        var id: String { rawValue }
    }

    public init(orchestrator: ChatOrchestrator) {
        self.orchestrator = orchestrator
        self.settings = orchestrator.settings
        self.lockController = orchestrator.lockController
        self.conversationStore = orchestrator.conversationStore
        self.modelStore = orchestrator.modelStore
    }

    public var body: some View {
        let lang = settings.language

        ZStack(alignment: .leading) {
            // Primary Chat Navigation Area
            NavigationStack {
                VStack(spacing: 0) {
                    if let banner = orchestrator.routingBannerText {
                        HStack(spacing: 6) {
                            Image(systemName: "cpu")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.accentColor)
                            Text(banner)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                orchestrator.routingBannerText = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.03))
                    }

                    chatMessagesScrollArea(language: lang)

                    BottomChatComposerView(
                        orchestrator: orchestrator,
                        inputText: $composerText,
                        onTapAttachFile: { showingAttachmentPicker = true },
                        onTapImportDeepSeek: { activeModal = .deepSeekImport }
                    )
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                isSidebarOpen.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }

                    ToolbarItem(placement: .principal) {
                        modelSelectorPill(language: lang)
                    }

                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 12) {
                            if conversationStore.activeConversation != nil {
                                Button {
                                    activeModal = .chatChronicle
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "brain.head.profile")
                                            .font(.system(size: 15, weight: .semibold))
                                        if conversationStore.activeConversationFacts.count > 0 {
                                            Text("\(conversationStore.activeConversationFacts.count)")
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        }
                                    }
                                    .foregroundStyle(Color.accentColor)
                                }
                                .accessibilityLabel("Память этого чата")
                            }

                            Button {
                                _ = conversationStore.createNewConversation(
                                    title: L10n.tr(.newChat, language: lang),
                                    mode: orchestrator.activeWorkMode
                                )
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                            .keyboardShortcut("n", modifiers: [.command])
                        }
                    }
                }
            }
            .disabled(isSidebarOpen)

            // Scrim Overlay when Sidebar is open
            if isSidebarOpen {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            isSidebarOpen = false
                        }
                    }
            }

            // Slide-Out Chat History Drawer
            if isSidebarOpen {
                ChatHistorySidebarView(
                    orchestrator: orchestrator,
                    onSelectConversation: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            isSidebarOpen = false
                        }
                    },
                    onOpenModelManager: {
                        isSidebarOpen = false
                        activeModal = .modelManager
                    },
                    onOpenDeepSeekImport: {
                        isSidebarOpen = false
                        activeModal = .deepSeekImport
                    },
                    onOpenMemory: {
                        isSidebarOpen = false
                        activeModal = .aiMemory
                    },
                    onOpenPrivacySecurity: {
                        isSidebarOpen = false
                        activeModal = .privacySecurity
                    },
                    onOpenSettings: {
                        isSidebarOpen = false
                        activeModal = .settings
                    }
                )
                .frame(width: 308)
                .background(.regularMaterial)
                .transition(.move(edge: .leading))
                .zIndex(10)
            }

            // App Switcher Multitasking Privacy Curtain (Section 20)
            if lockController.isObscuredInAppSwitcher && !lockController.isLocked {
                AppSwitcherPrivacyCurtainView()
                    .zIndex(40)
            }

            // Mandatory Face ID / Passcode Lock Screen (Section 20)
            if lockController.isLocked {
                FaceIDLockShieldView(
                    lockController: lockController,
                    allowPasscodeFallback: settings.allowPasscodeFallback
                )
                .zIndex(50)
            }

            // Floating Toast Notification
            if copiedFeedbackVisible || orchestrator.toastMessage != nil {
                VStack {
                    Text(orchestrator.toastMessage ?? L10n.tr(.copiedToast, language: lang))
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThickMaterial, in: Capsule())
                        .shadow(radius: 8)
                        .padding(.top, 56)
                    Spacer()
                }
                .zIndex(20)
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                        copiedFeedbackVisible = false
                        orchestrator.toastMessage = nil
                    }
                }
            }

            // Hidden External Hardware Keyboard Shortcuts (Section 13)
            keyboardShortcutsOverlay
        }
        .preferredColorScheme(resolvedColorScheme)
        .sheet(item: $activeModal) { modal in
            switch modal {
            case .modelManager:
                ModelManagerSheetView(orchestrator: orchestrator)
            case .deepSeekImport:
                DeepSeekImportSheetView(orchestrator: orchestrator)
            case .aiMemory:
                AIMemorySheetView(memoryStore: orchestrator.memoryStore)
            case .chatChronicle:
                ConversationChronicleSheetView(orchestrator: orchestrator)
            case .privacySecurity:
                PrivacySecuritySheetView(orchestrator: orchestrator)
            case .settings:
                SettingsSheetView(orchestrator: orchestrator)
            }
        }
        .sheet(item: $activeWebCitation) { cite in
            SourceWebReaderSheet(citation: cite)
        }
        .fileImporter(
            isPresented: $showingAttachmentPicker,
            allowedContentTypes: [.pdf, .plainText, .json, .commaSeparatedText, .sourceCode, .data, .item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                orchestrator.attachFileURLs(urls)
            }
        }
        // Drag & Drop support for documents, code, GGUF models, and DeepSeek JSON/ZIP archives (Section 4 & 10)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedProviders(providers)
            return true
        }
        // Share Sheet / Open-In URL handler (Section 4)
        .onOpenURL { incomingURL in
            handleIncomingExternalFile(incomingURL)
        }
        // Crash, Background Persistence, App Switcher Privacy & Auto-Lock Safeguard (Section 15 & 20)
        .onChange(of: scenePhase) { _, newPhase in
            lockController.handleSceneTransition(
                isActive: newPhase == .active,
                isBackground: newPhase == .background,
                requireFaceID: settings.requireFaceID,
                hideInAppSwitcher: settings.hideContentInAppSwitcher,
                timeout: settings.autoLockTimeout
            )
            if newPhase == .background || newPhase == .inactive {
                orchestrator.database.flushWriteAheadLog()
            } else if newPhase == .active {
                orchestrator.refreshDeviceSnapshot()
                consumeSharedInboxIfPresent()
            }
        }
    }

    // MARK: - Top Model Selector Pill

    private func modelSelectorPill(language: AppLanguage) -> some View {
        Menu {
            Toggle(L10n.tr(.autoRouter, language: language), isOn: $settings.smartRouterEnabled)
            Divider()
            if modelStore.installedModels.isEmpty {
                Button("Скачать первую модель...") {
                    activeModal = .modelManager
                }
            } else {
                ForEach(modelStore.installedModels) { rec in
                    Button {
                        orchestrator.settings.smartRouterEnabled = false
                        Task { try? await orchestrator.loadSpecificModel(rec) }
                    } label: {
                        HStack {
                            Text(rec.descriptor.name)
                            if orchestrator.loadedModelRecord?.id == rec.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if orchestrator.loadedModelRecord != nil {
                    Divider()
                    Button(role: .destructive) {
                        Task { await orchestrator.unloadActiveModel() }
                    } label: {
                        Label(L10n.tr(.unloadModel, language: language), systemImage: "eject")
                    }
                }
            }
            Divider()
            Button {
                activeModal = .modelManager
            } label: {
                Label(L10n.tr(.modelManager, language: language), systemImage: "cpu")
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(orchestrator.loadedModelRecord != nil ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(currentModelHeaderTitle(language: language))
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }

    private func currentModelHeaderTitle(language: AppLanguage) -> String {
        if let loaded = orchestrator.loadedModelRecord {
            return settings.smartRouterEnabled ? "Auto • \(loaded.descriptor.name)" : loaded.descriptor.name
        }
        if modelStore.installedModels.isEmpty {
            return "Выбрать модель"
        }
        return settings.smartRouterEnabled ? L10n.tr(.autoRouter, language: language) : (modelStore.installedModels.first?.descriptor.name ?? "NovaSeek")
    }

    // MARK: - Center Messages Stream & Welcome Empty State

    private func chatMessagesScrollArea(language: AppLanguage) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                if conversationStore.activeMessages.isEmpty {
                    welcomeHeroView(language: language)
                        .padding(.top, 44)
                        .padding(.horizontal, 20)
                } else {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(conversationStore.activeMessages) { msg in
                            let isStreamingThis = orchestrator.isGenerating && msg.id == conversationStore.activeMessages.last?.id && msg.role == .assistant
                            MessageRowView(
                                message: msg,
                                language: language,
                                isActivelyStreamingThisMessage: isStreamingThis,
                                onEditUserPrompt: { updated in
                                    orchestrator.editUserMessage(msg.id, updatedText: updated)
                                },
                                onRegenerate: {
                                    orchestrator.regenerateAssistantMessage(msg.id)
                                },
                                onContinueAnswer: {
                                    orchestrator.continueAssistantMessage(msg.id)
                                },
                                onOpenCitation: { cite in
                                    activeWebCitation = cite
                                },
                                onCopied: {
                                    copiedFeedbackVisible = true
                                }
                            )
                            .id(msg.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: conversationStore.activeMessages.count) { _, _ in
                if let lastID = conversationStore.activeMessages.last?.id {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func welcomeHeroView(language: AppLanguage) -> some View {
        VStack(spacing: 22) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.16, green: 0.40, blue: 0.98), Color(red: 0.36, green: 0.24, blue: 0.94)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 68, height: 68)
                    .shadow(color: .blue.opacity(0.28), radius: 14, y: 6)
                Image(systemName: "sparkles")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 6) {
                Text(L10n.tr(.appName, language: language))
                    .font(.system(size: 27, weight: .bold))
                Text(L10n.tr(.appTagline, language: language))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(L10n.tr(.offlineReadyBadge, language: language))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.11), in: Capsule())
                    .padding(.top, 4)
            }

            if modelStore.installedModels.isEmpty {
                VStack(spacing: 10) {
                    Text(L10n.tr(.noModelInstalledTitle, language: language))
                        .font(.system(size: 16, weight: .bold))
                    Text(L10n.tr(.noModelInstalledSubtitle, language: language))
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        activeModal = .modelManager
                    } label: {
                        Label(L10n.tr(.modelManager, language: language), systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 14.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(16)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            }

            // Quick Starter Cards
            VStack(spacing: 10) {
                quickActionRow(
                    icon: "tray.and.arrow.down.fill",
                    title: "Импортировать историю чатов из DeepSeek",
                    subtitle: "Поддержка JSON и ZIP с сохранением рассуждений и кода"
                ) {
                    activeModal = .deepSeekImport
                }

                quickActionRow(
                    icon: "brain.head.profile",
                    title: "Режим глубокого рассуждения (Reasoning)",
                    subtitle: "Математика, логика, архитектура кода шаг за шагом"
                ) {
                    orchestrator.setWorkMode(.reasoning)
                    composerText = "Реши задачу шаг за шагом и проверь ответ: "
                }

                quickActionRow(
                    icon: "globe",
                    title: "Актуальный поиск в интернете с источниками",
                    subtitle: "Приватный запрос без отправки истории переписки"
                ) {
                    orchestrator.setWorkMode(.webSearch)
                    composerText = "Какие сейчас лучшие открытые AI-модели для запуска на смартфоне?"
                }
            }
        }
    }

    private func quickActionRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers & Drop/Open Handlers

    private var resolvedColorScheme: ColorScheme? {
        switch settings.theme {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var keyboardShortcutsOverlay: some View {
        Group {
            Button("") { isSidebarOpen.toggle() }
                .keyboardShortcut("k", modifiers: [.command])
            Button("") { orchestrator.stopGeneration() }
                .keyboardShortcut(".", modifiers: [.command])
            Button("") { activeModal = .settings }
                .keyboardShortcut(",", modifiers: [.command])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL? = {
                    if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
                    return item as? URL
                }()
                guard let url else { return }
                Task { @MainActor in
                    handleIncomingExternalFile(url)
                }
            }
        }
    }

    private func handleIncomingExternalFile(_ url: URL) {
        if url.scheme?.lowercased() == "novaseek" {
            if url.host == "shared-inbox" {
                consumeSharedInboxIfPresent()
            } else if url.host == "shared-pasteboard" {
                consumeSharedPasteboardIfPresent(url: url)
            }
            return
        }
        let ext = url.pathExtension.lowercased()
        if ext == "gguf" || ext == "mlmodelc" {
            if let _ = try? modelStore.importLocalModelFile(from: url) {
                orchestrator.toastMessage = "Модель «\(url.lastPathComponent)» успешно импортирована!"
            }
        } else if ext == "zip" || url.lastPathComponent.lowercased().contains("conversations") {
            Task {
                if let rep = try? await orchestrator.deepSeekImporter.importFromFileURL(url) {
                    conversationStore.reloadAll()
                    orchestrator.triggerBackgroundDeepIndexingForAllUnindexedChats()
                    orchestrator.toastMessage = "Импортировано чатов DeepSeek: \(rep.importedConversations) • Изучение деталей запущено"
                }
            }
        } else {
            orchestrator.attachFileURLs([url])
        }
    }

    private func consumeSharedInboxIfPresent() {
        guard let inbox = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.novaseek.shared")?
            .appendingPathComponent("SharedInbox", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil),
              !files.isEmpty else { return }

        for fileURL in files {
            let tempDest = FileManager.default.temporaryDirectory.appendingPathComponent(fileURL.lastPathComponent)
            try? FileManager.default.removeItem(at: tempDest)
            if (try? FileManager.default.moveItem(at: fileURL, to: tempDest)) != nil {
                handleIncomingExternalFile(tempDest)
            }
        }
    }

    private func consumeSharedPasteboardIfPresent(url: URL) {
        #if canImport(UIKit)
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let name = comps?.queryItems?.first(where: { $0.name == "name" })?.value ?? "shared_export.json"
        guard let data = UIPasteboard.general.data(forPasteboardType: "com.novaseek.shared.payload"),
              !data.isEmpty else { return }
        UIPasteboard.general.setData(Data(), forPasteboardType: "com.novaseek.shared.payload")
        let tempDest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if (try? data.write(to: tempDest, options: [.atomic])) != nil {
            handleIncomingExternalFile(tempDest)
        }
        #endif
    }
}
