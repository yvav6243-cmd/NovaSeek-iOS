import SwiftUI
import UniformTypeIdentifiers
import AppCore
import DatabaseManager
import SettingsManager
import MemoryManager
import DeepSeekImporter
import ConversationManager
import ModelManager
import ChatEngine

// MARK: - Slide-Out Sidebar (Chats, Folders, Pinning, Search & Quick Tools — Section 3)

public struct ChatHistorySidebarView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @ObservedObject private var store: ConversationStore
    public let onSelectConversation: () -> Void
    public let onOpenModelManager: () -> Void
    public let onOpenDeepSeekImport: () -> Void
    public let onOpenMemory: () -> Void
    public let onOpenPrivacySecurity: () -> Void
    public let onOpenSettings: () -> Void

    @State private var showingNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var renamingConversation: Conversation?
    @State private var renameDraft = ""
    @State private var exportedShareText: ExportShareWrapper?

    public init(
        orchestrator: ChatOrchestrator,
        onSelectConversation: @escaping () -> Void,
        onOpenModelManager: @escaping () -> Void,
        onOpenDeepSeekImport: @escaping () -> Void,
        onOpenMemory: @escaping () -> Void,
        onOpenPrivacySecurity: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void
    ) {
        self.orchestrator = orchestrator
        self.store = orchestrator.conversationStore
        self.onSelectConversation = onSelectConversation
        self.onOpenModelManager = onOpenModelManager
        self.onOpenDeepSeekImport = onOpenDeepSeekImport
        self.onOpenMemory = onOpenMemory
        self.onOpenPrivacySecurity = onOpenPrivacySecurity
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        let lang = orchestrator.settings.language

        VStack(spacing: 0) {
            // Header + New Chat Button
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                    Text("NovaSeek")
                        .font(.system(size: 20, weight: .bold))
                }
                Spacer()
                Button {
                    _ = store.createNewConversation(
                        title: L10n.tr(.newChat, language: lang),
                        mode: orchestrator.activeWorkMode
                    )
                    onSelectConversation()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 18, weight: .semibold))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            // Instant FTS5 Search Field
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(L10n.tr(.searchChatsPlaceholder, language: lang), text: $store.searchQuery)
                    .font(.system(size: 14.5))
                if !store.searchQuery.isEmpty {
                    Button {
                        store.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // Folder Filter Chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        store.selectedFolderFilter = nil
                    } label: {
                        Text("Все")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(store.selectedFolderFilter == nil ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    ForEach(store.folders) { folder in
                        Button {
                            store.selectedFolderFilter = (store.selectedFolderFilter == folder.id) ? nil : folder.id
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 11))
                                Text(folder.name)
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(store.selectedFolderFilter == folder.id ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.deleteFolder(id: folder.id)
                            } label: {
                                Label(L10n.tr(.deleteChat, language: lang), systemImage: "trash")
                            }
                        }
                    }

                    Button {
                        newFolderName = ""
                        showingNewFolderAlert = true
                    } label: {
                        Label(L10n.tr(.createFolder, language: lang), systemImage: "folder.badge.plus")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 13))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 6)

            Divider()

            // Conversation List
            List {
                if !store.pinnedConversations.isEmpty {
                    Section(L10n.tr(.pinnedSection, language: lang)) {
                        ForEach(store.pinnedConversations) { conv in
                            conversationRow(conv, language: lang)
                        }
                    }
                }

                Section(L10n.tr(.recentChatsSection, language: lang)) {
                    ForEach(store.unpinnedConversations) { conv in
                        conversationRow(conv, language: lang)
                    }
                }
            }
            .listStyle(.plain)

            Divider()

            // Bottom Quick Navigation Dock
            VStack(spacing: 2) {
                sidebarNavButton(icon: "cpu", title: L10n.tr(.modelManager, language: lang), badge: "\(orchestrator.modelStore.installedModels.count)", action: onOpenModelManager)
                sidebarNavButton(icon: "tray.and.arrow.down", title: L10n.tr(.importDeepSeek, language: lang), badge: nil, action: onOpenDeepSeekImport)
                sidebarNavButton(icon: "brain", title: L10n.tr(.aiMemory, language: lang), badge: "\(orchestrator.memoryStore.memories.count)", action: onOpenMemory)
                sidebarNavButton(icon: "lock.shield", title: "Privacy & Security", badge: "AES-256", action: onOpenPrivacySecurity)
                sidebarNavButton(icon: "gearshape", title: L10n.tr(.settings, language: lang), badge: nil, action: onOpenSettings)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .alert(L10n.tr(.createFolder, language: lang), isPresented: $showingNewFolderAlert) {
            TextField("Название папки", text: $newFolderName)
            Button("Отмена", role: .cancel) {}
            Button("Создать") {
                _ = store.createFolder(name: newFolderName)
            }
        }
        .alert(L10n.tr(.renameChat, language: lang), isPresented: Binding(
            get: { renamingConversation != nil },
            set: { if !$0 { renamingConversation = nil } }
        )) {
            TextField("Название чата", text: $renameDraft)
            Button("Отмена", role: .cancel) { renamingConversation = nil }
            Button("Сохранить") {
                if let conv = renamingConversation {
                    store.renameConversation(id: conv.id, newTitle: renameDraft)
                }
                renamingConversation = nil
            }
        }
        .sheet(item: $exportedShareText) { wrapper in
            NavigationStack {
                ScrollView {
                    Text(wrapper.content)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle(wrapper.fileName)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: wrapper.content, preview: SharePreview(wrapper.fileName))
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { exportedShareText = nil }
                    }
                }
            }
        }
    }

    private func conversationRow(_ conv: Conversation, language: AppLanguage) -> some View {
        let isSelected = orchestrator.conversationStore.activeConversationID == conv.id
        return Button {
            orchestrator.conversationStore.selectConversation(conv.id)
            orchestrator.activeWorkMode = conv.workMode
            onSelectConversation()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if conv.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.accentColor)
                    }
                    if conv.origin == .deepSeekImport {
                        Text("DS")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.indigo.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.indigo)
                    }
                    Text(conv.title)
                        .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer()
                }
                if !conv.lastMessagePreview.isEmpty {
                    Text(conv.lastMessagePreview)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contextMenu {
            Button {
                orchestrator.conversationStore.togglePinConversation(id: conv.id)
            } label: {
                Label(conv.isPinned ? L10n.tr(.unpinChat, language: language) : L10n.tr(.pinChat, language: language), systemImage: "pin")
            }
            Button {
                renameDraft = conv.title
                renamingConversation = conv
            } label: {
                Label(L10n.tr(.renameChat, language: language), systemImage: "pencil")
            }
            if !orchestrator.conversationStore.folders.isEmpty {
                Menu(L10n.tr(.moveToFolder, language: language)) {
                    Button("Без папки") {
                        orchestrator.conversationStore.moveConversation(id: conv.id, toFolder: nil)
                    }
                    ForEach(orchestrator.conversationStore.folders) { folder in
                        Button(folder.name) {
                            orchestrator.conversationStore.moveConversation(id: conv.id, toFolder: folder.id)
                        }
                    }
                }
            }
            Button {
                if let md = try? orchestrator.conversationStore.exportConversationAsMarkdown(id: conv.id) {
                    exportedShareText = ExportShareWrapper(fileName: "\(conv.title).md", content: md)
                }
            } label: {
                Label(L10n.tr(.exportMarkdown, language: language), systemImage: "doc.plaintext")
            }
            Button {
                if let jsonData = try? orchestrator.conversationStore.exportConversationAsJSON(id: conv.id),
                   let str = String(data: jsonData, encoding: .utf8) {
                    exportedShareText = ExportShareWrapper(fileName: "\(conv.title).json", content: str)
                }
            } label: {
                Label(L10n.tr(.exportJSON, language: language), systemImage: "curlybraces")
            }
            Divider()
            Button(role: .destructive) {
                orchestrator.conversationStore.deleteConversation(id: conv.id)
            } label: {
                Label(L10n.tr(.deleteChat, language: language), systemImage: "trash")
            }
        }
    }

    private func sidebarNavButton(icon: String, title: String, badge: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .frame(width: 22)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 14.5, weight: .medium))
                Spacer()
                if let badge {
                    Text(badge)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ExportShareWrapper: Identifiable {
    let id = UUID()
    let fileName: String
    let content: String
}

// MARK: - Model Manager Sheet (Hardware Assessment, Resumable Downloads & Local GGUF Import — Section 5 & 15)

public struct ModelManagerSheetView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @ObservedObject public var modelStore: ModelStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedCategory: ModelCategory?
    @State private var showingLocalModelPicker = false
    @State private var alertMessage: String?

    public init(orchestrator: ChatOrchestrator) {
        self.orchestrator = orchestrator
        self.modelStore = orchestrator.modelStore
    }

    public var body: some View {
        let lang = orchestrator.settings.language
        let snap = orchestrator.deviceSnapshot

        NavigationStack {
            List {
                // Hardware & RAM Diagnostic Card
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(snap.gpuName, systemImage: "memorychip")
                                .font(.system(size: 13.5, weight: .semibold))
                            Spacer()
                            Text("Свободно ОЗУ: \(ByteCountFormatter.string(fromByteCount: snap.procAvailableMemoryBytes, countStyle: .memory))")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text("Свободно на диске: \(ByteCountFormatter.string(fromByteCount: snap.availableDiskBytes, countStyle: .file)) • Исп. приложением: \(ByteCountFormatter.string(fromByteCount: snap.appResidentMemoryBytes, countStyle: .memory))")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        if let loaded = orchestrator.loadedModelRecord {
                            HStack {
                                Text("Активна в ОЗУ: \(loaded.descriptor.name)")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.green)
                                Spacer()
                                Button(L10n.tr(.unloadModel, language: lang)) {
                                    Task { await orchestrator.unloadActiveModel() }
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .buttonStyle(.bordered)
                            }
                        }

                        Button {
                            showingLocalModelPicker = true
                        } label: {
                            Label("Импортировать локальный файл .gguf из «Файлы»", systemImage: "folder.badge.plus")
                                .font(.system(size: 13.5, weight: .medium))
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }

                // Category Filter
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            categoryChip(title: "Все", category: nil)
                            ForEach(ModelCategory.allCases) { cat in
                                categoryChip(title: L10n.categoryName(cat, language: lang), category: cat)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }

                // Models List
                let filtered = modelStore.catalog.filter { selectedCategory == nil || $0.category == selectedCategory }
                Section("Каталог моделей GGUF (без ключей и лимитов)") {
                    ForEach(filtered) { descriptor in
                        modelCardRow(descriptor, language: lang)
                    }
                }
            }
            .navigationTitle(L10n.tr(.modelManager, language: lang))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingLocalModelPicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    do {
                        _ = try modelStore.importLocalModelFile(from: first)
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                }
            }
            .alert("Уведомление", isPresented: Binding(
                get: { alertMessage != nil || modelStore.lastErrorMessage != nil },
                set: { if !$0 { alertMessage = nil; modelStore.lastErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? modelStore.lastErrorMessage ?? "")
            }
        }
    }

    private func categoryChip(title: String, category: ModelCategory?) -> some View {
        let active = selectedCategory == category
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color.primary.opacity(0.07), in: Capsule())
                .foregroundStyle(active ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func modelCardRow(_ desc: ModelDescriptor, language: AppLanguage) -> some View {
        let installedRec = modelStore.installedModels.first(where: { $0.id == desc.id })
        let downloadProg = modelStore.activeDownloads[desc.id]
        let loadedBytes = orchestrator.loadedModelRecord?.verifiedFileSize ?? 0
        let verdict = modelStore.compatibility(for: desc, loadedModelBytes: loadedBytes)
        let isCurrentlyLoaded = orchestrator.loadedModelRecord?.id == desc.id

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(desc.name)
                            .font(.system(size: 15.5, weight: .bold))
                        if desc.supportsReasoningTokens {
                            Text("R1 / Think")
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.16), in: Capsule())
                                .foregroundStyle(.indigo)
                        }
                    }
                    Text("\(desc.parameterCount) • \(desc.quantization) • \(ByteCountFormatter.string(fromByteCount: desc.fileSizeBytes, countStyle: .file)) • макс. контекст \(desc.maxContextLength / 1024)K")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                compatibilityBadge(verdict)
            }

            Text(desc.localizedSummary(for: language))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            if case .tightMemoryWarning(_, let reason) = verdict {
                Text(reason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            } else if case .incompatibleRAM(let avail, let req) = verdict {
                Text("Требуется ~\(ByteCountFormatter.string(fromByteCount: req, countStyle: .memory)) ОЗУ (доступно \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .memory))). Выберите модель меньшего размера.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            }

            // Download Progress or Action Buttons
            if let prog = downloadProg {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: prog.fractionCompleted)
                    HStack {
                        let written = ByteCountFormatter.string(fromByteCount: prog.bytesWritten, countStyle: .file)
                        let total = ByteCountFormatter.string(fromByteCount: prog.totalBytesExpected, countStyle: .file)
                        let speedMB = prog.speedBytesPerSec / (1024 * 1024)
                        Text(prog.isPaused ? "Пауза • \(written) / \(total)" : String(format: "%@ / %@ (%.1f МБ/с)", written, total, speedMB))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if prog.isPaused {
                            Button("Продолжить") {
                                try? modelStore.startDownload(desc, allowNetworkDownloads: orchestrator.settings.allowModelNetworkDownloads)
                            }
                                .font(.system(size: 12, weight: .semibold))
                        } else {
                            Button("Пауза") { modelStore.pauseDownload(modelID: desc.id) }
                                .font(.system(size: 12))
                        }
                        Button("Отмена", role: .destructive) {
                            modelStore.cancelDownload(modelID: desc.id)
                        }
                        .font(.system(size: 12))
                    }
                }
            } else if let rec = installedRec {
                HStack(spacing: 10) {
                    if isCurrentlyLoaded {
                        Label("Активна", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        Button("Выбрать и загрузить") {
                            Task {
                                do {
                                    try await orchestrator.loadSpecificModel(rec)
                                } catch {
                                    alertMessage = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!verdict.canLoad)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        Task {
                            if isCurrentlyLoaded {
                                await orchestrator.unloadActiveModel()
                            }
                            try? modelStore.deleteInstalledModel(id: rec.id)
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Button {
                    do {
                        try modelStore.startDownload(desc, allowNetworkDownloads: orchestrator.settings.allowModelNetworkDownloads)
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                } label: {
                    Label("Скачать модель (\(ByteCountFormatter.string(fromByteCount: desc.fileSizeBytes, countStyle: .file)))", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!verdict.canLoad)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func compatibilityBadge(_ verdict: ModelCompatibilityVerdict) -> some View {
        switch verdict {
        case .optimal:
            Text("Совместима")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.15), in: Capsule())
                .foregroundStyle(.green)
        case .tightMemoryWarning:
            Text("Впритык ОЗУ")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.15), in: Capsule())
                .foregroundStyle(.orange)
        case .incompatibleRAM, .insufficientDiskSpace:
            Text("Мало ресурсов")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.15), in: Capsule())
                .foregroundStyle(.red)
        }
    }
}

// MARK: - DeepSeek Chat History Import Sheet (Section 4)

public struct DeepSeekImportSheetView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @Environment(\.dismiss) private var dismiss
    @State private var showingFileImporter = false
    @State private var isImporting = false
    @State private var report: DeepSeekImportReport?
    @State private var errorMessage: String?

    public init(orchestrator: ChatOrchestrator) {
        self.orchestrator = orchestrator
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Полный перенос истории из DeepSeek", systemImage: "tray.and.arrow.down.fill")
                            .font(.system(size: 18, weight: .bold))
                        Text("Импортируйте официальный ZIP-архив или файл conversations.json из DeepSeek. Все названия чатов, цепочки рассуждений (<think>), блоки кода, таблицы и временные метки сохраняются локально на iPhone — вы сможете сразу продолжить любой старый диалог.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))

                    Button {
                        showingFileImporter = true
                    } label: {
                        HStack {
                            Spacer()
                            if isImporting {
                                ProgressView().padding(.trailing, 6)
                                Text("Импорт переписок...")
                            } else {
                                Image(systemName: "folder.fill")
                                Text("Выбрать JSON или ZIP в «Файлах»")
                            }
                            Spacer()
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isImporting)

                    if let report {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Импорт успешно завершён", systemImage: "checkmark.seal.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.green)
                            Text("Файл: \(report.sourceFileName) (\(report.detectedFormat))")
                            Text("Импортировано диалогов: \(report.importedConversations)")
                            Text("Сообщений обработано: \(report.importedMessages)")
                            if report.skippedDuplicates > 0 {
                                Text("Пропущено дубликатов: \(report.skippedDuplicates)")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(report.warnings, id: \.self) { warn in
                                Text("⚠️ \(warn)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.system(size: 14))
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.red)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding()
            }
            .navigationTitle("Импорт из DeepSeek")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.json, .zip, .plainText, .data],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                isImporting = true
                errorMessage = nil
                Task {
                    for url in urls {
                        do {
                            let rep = try await orchestrator.deepSeekImporter.importFromFileURL(url)
                            self.report = rep
                            orchestrator.conversationStore.reloadAll()
                            orchestrator.triggerBackgroundDeepIndexingForAllUnindexedChats()
                        } catch {
                            self.errorMessage = error.localizedDescription
                        }
                    }
                    isImporting = false
                }
            }
        }
    }
}

// MARK: - AI Memory Management Sheet (Section 11)

public struct AIMemorySheetView: View {
    @ObservedObject public var memoryStore: AIMemoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var newFactText = ""
    @State private var selectedCategory: MemoryCategory = .importantFact
    @State private var editingItem: MemoryItem?
    @State private var editDraft = ""

    public init(memoryStore: AIMemoryStore) {
        self.memoryStore = memoryStore
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Добавить факт или предпочтение в локальную память") {
                    Picker("Категория", selection: $selectedCategory) {
                        ForEach(MemoryCategory.allCases) { cat in
                            Text(cat.rawValue).tag(cat)
                        }
                    }
                    TextField("Например: Пишу iOS-приложения на Swift 6 и SwiftUI...", text: $newFactText, axis: .vertical)
                        .lineLimit(1...4)
                    Button("Сохранить в память") {
                        memoryStore.addMemory(category: selectedCategory, content: newFactText, isPinned: true)
                        newFactText = ""
                    }
                    .disabled(newFactText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                let items = memoryStore.searchMemories(query: searchText)
                Section("Сохранённые сведения (\(items.count))") {
                    if items.isEmpty {
                        Text("Память пока пуста. Вы можете добавить факты вручную или сказать в чате «Запомни: ...».")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.category.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                if item.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { item.isEnabled },
                                    set: { _ in memoryStore.toggleEnabled(item) }
                                ))
                                .labelsHidden()
                            }
                            Text(item.content)
                                .font(.system(size: 14.5))
                                .foregroundStyle(item.isEnabled ? .primary : .secondary)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                memoryStore.deleteMemory(id: item.id)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                            Button {
                                editDraft = item.content
                                editingItem = item
                            } label: {
                                Label("Изменить", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Поиск по памяти ИИ...")
            .navigationTitle("Локальная память ИИ")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .alert("Редактировать факт", isPresented: Binding(
                get: { editingItem != nil },
                set: { if !$0 { editingItem = nil } }
            )) {
                TextField("Текст факта", text: $editDraft)
                Button("Отмена", role: .cancel) { editingItem = nil }
                Button("Сохранить") {
                    if var item = editingItem {
                        item.content = editDraft
                        memoryStore.updateMemory(item)
                    }
                    editingItem = nil
                }
            }
        }
    }
}

// MARK: - Settings, Generation Hyperparameters, Backup & Privacy Sheet (Section 12, 13, 14)

public struct SettingsSheetView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @ObservedObject public var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var showingRestoreImporter = false
    @State private var showingWipeConfirmation = false
    @State private var backupJSONString: String?
    @State private var statusBanner: String?

    public init(orchestrator: ChatOrchestrator) {
        self.orchestrator = orchestrator
        self.settings = orchestrator.settings
    }

    public var body: some View {
        let lang = settings.language

        NavigationStack {
            Form {
                Section(L10n.tr(.interfaceLanguageTitle, language: lang)) {
                    Picker(L10n.tr(.interfaceLanguageTitle, language: lang), selection: $settings.language) {
                        ForEach(AppLanguage.allCases) { l in
                            Text(l.displayName).tag(l)
                        }
                    }
                    Picker(L10n.tr(.themeTitle, language: lang), selection: $settings.theme) {
                        Text("Системная").tag(AppTheme.system)
                        Text("Светлая").tag(AppTheme.light)
                        Text("Тёмная").tag(AppTheme.dark)
                    }
                }

                Section("Умный маршрутизатор и Интернет") {
                    Toggle("Smart Model Router (автовыбор модели)", isOn: $settings.smartRouterEnabled)
                    Toggle("Разрешить доступ к Веб-поиску", isOn: $settings.webSearchEnabled)
                    Toggle("Автоматически определять нужду в поиске", isOn: $settings.autonomousWebSearchEnabled)
                        .disabled(!settings.webSearchEnabled)
                    Text(L10n.tr(.privacySearchNotice, language: lang))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Section("Память ИИ") {
                    Toggle("Использовать локальную память", isOn: $settings.memoryEnabled)
                    Toggle("Автоматически запоминать важные факты", isOn: $settings.autoExtractMemory)
                        .disabled(!settings.memoryEnabled)
                }

                Section("Параметры генерации и контекста") {
                    VStack(alignment: .leading) {
                        Text("\(L10n.tr(.temperatureTitle, language: lang)): \(String(format: "%.2f", settings.temperature))")
                        Slider(value: $settings.temperature, in: 0.0...1.5, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("\(L10n.tr(.topPTitle, language: lang)): \(String(format: "%.2f", settings.topP))")
                        Slider(value: $settings.topP, in: 0.1...1.0, step: 0.05)
                    }
                    Stepper("\(L10n.tr(.maxTokensTitle, language: lang)): \(settings.maxResponseTokens)", value: $settings.maxResponseTokens, in: 256...8192, step: 256)
                    Picker(L10n.tr(.contextSizeTitle, language: lang), selection: $settings.contextWindowTokens) {
                        Text("2 048 токенов (экономия ОЗУ)").tag(2048)
                        Text("4 096 токенов (стандарт)").tag(4096)
                        Text("8 192 токена (длинный контекст)").tag(8192)
                        Text("16 384 токена (iPhone 8 ГБ+)").tag(16384)
                    }
                }

                Section(L10n.tr(.systemPromptTitle, language: lang)) {
                    TextField("Дополнительные инструкции для ассистента...", text: $settings.customSystemPrompt, axis: .vertical)
                        .lineLimit(3...8)
                }

                Section("Резервное копирование и данные (100% локально)") {
                    Button {
                        if let data = try? orchestrator.database.exportFullBackupData(),
                           let str = String(data: data, encoding: .utf8) {
                            backupJSONString = str
                        }
                    } label: {
                        Label(L10n.tr(.backupData, language: lang), systemImage: "externaldrive.badge.plus")
                    }

                    if let backupJSONString {
                        ShareLink(
                            item: backupJSONString,
                            preview: SharePreview("novaseek_backup.json")
                        ) {
                            Label("Сохранить резервную копию в Файлы", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        showingRestoreImporter = true
                    } label: {
                        Label(L10n.tr(.restoreData, language: lang), systemImage: "arrow.counterclockwise.icloud")
                    }

                    Button("Сбросить настройки по умолчанию") {
                        settings.resetToDefaults()
                    }

                    Button(role: .destructive) {
                        showingWipeConfirmation = true
                    } label: {
                        Label(L10n.tr(.wipeAllData, language: lang), systemImage: "trash.fill")
                    }

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle(L10n.tr(.settings, language: lang))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingRestoreImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        try? orchestrator.database.restoreFullBackup(from: data)
                        orchestrator.conversationStore.reloadAll()
                        orchestrator.memoryStore.reload()
                        statusBanner = "Резервная копия успешно восстановлена."
                    }
                }
            }
            .confirmationDialog(
                "Удалить все переписки, папки и память с этого iPhone?",
                isPresented: $showingWipeConfirmation,
                titleVisibility: .visible
            ) {
                Button("Удалить все переписки и память", role: .destructive) {
                    try? orchestrator.database.wipeAllUserData(preserveInstalledModels: true)
                    orchestrator.conversationStore.reloadAll()
                    orchestrator.memoryStore.reload()
                    statusBanner = "Все пользовательские данные удалены."
                }
                Button("Отмена", role: .cancel) {}
            }
        }
    }
}
