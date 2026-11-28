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

// MARK: - Clean Minimalist DeepSeek-Inspired iPhone Root View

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
            NavigationStack {
                VStack(spacing: 0) {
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
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                isSidebarOpen.toggle()
                            }
                        } label: {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 17, weight: .medium))
                        }
                    }

                    ToolbarItem(placement: .principal) {
                        cleanModelTitleMenu(language: lang)
                    }

                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            _ = conversationStore.createNewConversation(
                                title: L10n.tr(.newChat, language: lang),
                                mode: orchestrator.activeWorkMode
                            )
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 17, weight: .medium))
                        }
                        .keyboardShortcut("n", modifiers: [.command])
                    }
                }
            }
            .disabled(isSidebarOpen)

            if isSidebarOpen {
                Color.black.opacity(0.30)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.9)) {
                            isSidebarOpen = false
                        }
                    }

                ChatHistorySidebarView(
                    orchestrator: orchestrator,
                    onSelectConversation: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.9)) {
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
                .frame(width: 300)
                .background(.regularMaterial)
                .transition(.move(edge: .leading))
                .zIndex(10)
            }

            if lockController.isObscuredInAppSwitcher && !lockController.isLocked {
                AppSwitcherPrivacyCurtainView()
                    .zIndex(40)
            }

            if lockController.isLocked {
                FaceIDLockShieldView(
                    lockController: lockController,
                    allowPasscodeFallback: settings.allowPasscodeFallback
                )
                .zIndex(50)
            }

            if copiedFeedbackVisible || orchestrator.toastMessage != nil {
                VStack {
                    Text(orchestrator.toastMessage ?? L10n.tr(.copiedToast, language: lang))
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.ultraThickMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 6)
                        .padding(.top, 54)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .zIndex(20)
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                        copiedFeedbackVisible = false
                        orchestrator.toastMessage = nil
                    }
                }
            }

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
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedProviders(providers)
            return true
        }
        .onOpenURL { incomingURL in
            handleIncomingExternalFile(incomingURL)
        }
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

    // MARK: - Clean Centered Header Menu (Model + Chat Memory Chronicle)

    private func cleanModelTitleMenu(language: AppLanguage) -> some View {
        Menu {
            if conversationStore.activeConversation != nil {
                Button {
                    activeModal = .chatChronicle
                } label: {
                    Label(
                        "Память этого чата (\(conversationStore.activeConversationFacts.count))",
                        systemImage: "brain.head.profile"
                    )
                }
                Divider()
            }

            Toggle(L10n.tr(.autoRouter, language: language), isOn: $settings.smartRouterEnabled)
            Divider()

            if modelStore.installedModels.isEmpty {
                Button("Скачать модель…") {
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
            HStack(spacing: 4) {
                Text(currentHeaderTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var currentHeaderTitle: String {
        if let loaded = orchestrator.loadedModelRecord {
            return loaded.descriptor.name
        }
        if let firstInstalled = modelStore.installedModels.first {
            return firstInstalled.descriptor.name
        }
        return "NovaSeek"
    }

    // MARK: - Chat Stream & Airy Minimal Welcome View

    private func chatMessagesScrollArea(language: AppLanguage) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                if conversationStore.activeMessages.isEmpty {
                    minimalWelcomeView(language: langOrFallback(language))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 96)
                        .padding(.horizontal, 28)
                } else {
                    LazyVStack(alignment: .leading, spacing: 22) {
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
                                onSelectVariant: { newIdx in
                                    orchestrator.selectAssistantVariant(messageID: msg.id, variantIndex: newIdx)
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
                    .padding(.vertical, 14)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: conversationStore.activeMessages.count) { _, _ in
                if let lastID = conversationStore.activeMessages.last?.id {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func langOrFallback(_ l: AppLanguage) -> AppLanguage { l }

    private func minimalWelcomeView(language: AppLanguage) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 56, height: 56)
                .background(Color.accentColor.opacity(0.10), in: Circle())

            Text(language == .english ? "How can I help?" : (language == .kazakh ? "Қалай көмектесемін?" : "Чем помочь?"))
                .font(.system(size: 24, weight: .semibold))

            if modelStore.installedModels.isEmpty {
                Button {
                    activeModal = .modelManager
                } label: {
                    Label("Установить локальную модель", systemImage: "arrow.down.circle")
                        .font(.system(size: 14.5, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Capsule())
            } else {
                HStack(spacing: 10) {
                    Button {
                        activeModal = .deepSeekImport
                    } label: {
                        Label("Импорт DeepSeek", systemImage: "tray.and.arrow.down")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        orchestrator.setWorkMode(.writing)
                    } label: {
                        Label("Режим RP / Тексты", systemImage: "pencil.and.outline")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers & Share Sheet / Open-In Handlers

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
                orchestrator.toastMessage = "Модель «\(url.lastPathComponent)» импортирована"
            }
        } else if ext == "zip" || url.lastPathComponent.lowercased().contains("conversations") {
            Task {
                if let rep = try? await orchestrator.deepSeekImporter.importFromFileURL(url) {
                    conversationStore.reloadAll()
                    orchestrator.triggerBackgroundDeepIndexingForAllUnindexedChats()
                    orchestrator.toastMessage = "Импортировано чатов: \(rep.importedConversations)"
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
