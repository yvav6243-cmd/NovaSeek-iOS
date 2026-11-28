import Foundation
import Combine
import AppCore
import SecurityManager
import DatabaseManager
import SettingsManager
import MemoryManager
import FileProcessor
import DeepSeekImporter
import ConversationManager
import WebSearchEngine
import ModelManager
import LocalAIEngine

/// High-level reactive AI Chat Orchestrator connecting UI, Local Inference, Smart Model Router, Web Search, Files, Memory & Security (Section 16 & 20).
@MainActor
public final class ChatOrchestrator: ObservableObject {
    public let database: SQLiteDatabaseManager
    public let settings: SettingsStore
    public let lockController: AppLockAndPrivacyController
    public let networkAuditor: NetworkSecurityAuditor
    public let memoryStore: AIMemoryStore
    public let deepReader: ConversationDeepReader
    public let modelStore: ModelStore
    public let conversationStore: ConversationStore
    public let fileProcessor: LocalDocumentProcessor
    public let deepSeekImporter: DeepSeekArchiveImporter
    public let webSearchEngine: MultiProviderWebSearchEngine
    public let aiBackend: AIBackendProtocol
    public let smartRouter: SmartModelRouter

    @Published public var activityStatus: EngineActivityStatus = .idle
    @Published public var activeWorkMode: WorkMode = .chat
    @Published public var loadedModelRecord: InstalledModelRecord?
    @Published public var routingBannerText: String?
    @Published public var pendingAttachments: [FileAttachment] = []
    @Published public var liveTokensPerSecond: Double = 0
    @Published public var liveTTFTMs: Double = 0
    @Published public var deviceSnapshot: DeviceMemorySnapshot
    @Published public var toastMessage: String?

    private var activeGenerationTask: Task<Void, Never>?
    private var memoryTelemetryTimer: Timer?

    public init(
        database: SQLiteDatabaseManager = .shared,
        settings: SettingsStore? = nil,
        memoryStore: AIMemoryStore? = nil,
        modelStore: ModelStore? = nil,
        conversationStore: ConversationStore? = nil,
        fileProcessor: LocalDocumentProcessor = LocalDocumentProcessor(),
        deepSeekImporter: DeepSeekArchiveImporter? = nil,
        webSearchEngine: MultiProviderWebSearchEngine = MultiProviderWebSearchEngine(),
        aiBackend: AIBackendProtocol = LocalAICoordinator(),
        smartRouter: SmartModelRouter = SmartModelRouter()
    ) {
        self.database = database
        let resolvedSettings = settings ?? SettingsStore(database: database)
        self.settings = resolvedSettings
        self.lockController = AppLockAndPrivacyController(requireBiometricsOnLaunch: resolvedSettings.requireFaceID)
        self.networkAuditor = .shared
        self.memoryStore = memoryStore ?? AIMemoryStore(database: database)
        self.deepReader = ConversationDeepReader(database: database)
        self.modelStore = modelStore ?? ModelStore(database: database)
        self.conversationStore = conversationStore ?? ConversationStore(database: database, fileProcessor: fileProcessor)
        self.fileProcessor = fileProcessor
        self.deepSeekImporter = deepSeekImporter ?? DeepSeekArchiveImporter(database: database)
        self.webSearchEngine = webSearchEngine
        self.aiBackend = aiBackend
        self.smartRouter = smartRouter
        self.deviceSnapshot = DeviceHardwareMonitor.captureSnapshot()

        if let conv = self.conversationStore.activeConversation {
            self.activeWorkMode = conv.workMode
        }

        if let coordinator = aiBackend as? LocalAICoordinator {
            coordinator.onMemoryPressureWarning = { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.toastMessage = "Предупреждение iOS о нехватке ОЗУ: кэш очищен, генерация безопасно приостановлена."
                    self.refreshDeviceSnapshot()
                }
            }
        }

        // Automatically scan & permanently index any unindexed chats on first launch!
        triggerBackgroundDeepIndexingForAllUnindexedChats()

        // Pre-warm preferred local model in background so the first reply starts immediately!
        prewarmPreferredModelIfSafe()
    }

    public func prewarmPreferredModelIfSafe() {
        guard loadedModelRecord == nil,
              !modelStore.installedModels.isEmpty else { return }

        let targetRecord = modelStore.installedModels.first(where: { $0.id == settings.selectedModelID })
            ?? modelStore.installedModels.first
        guard let record = targetRecord else { return }

        let verdict = modelStore.compatibility(for: record.descriptor)
        guard case .optimal = verdict else { return }

        Task { [weak self] in
            guard let self, !self.isGenerating, self.loadedModelRecord == nil else { return }
            let url = self.modelStore.resolveLocalURL(for: record)
            if (try? await self.aiBackend.loadModel(
                record,
                modelFileURL: url,
                contextLength: self.settings.contextWindowTokens,
                gpuLayers: self.settings.gpuLayers,
                threads: DeviceHardwareMonitor.optimalInferenceThreads()
            )) != nil {
                self.loadedModelRecord = record
                self.refreshDeviceSnapshot()
            }
        }
    }

    // MARK: - Autonomous Full-Conversation Deep Reader & Forever Micro-Fact Memory

    /// Automatically reads 100% of every unindexed conversation on first launch or right after DeepSeek import,
    /// extracting hundreds/thousands of facts and tiny details permanently into encrypted SQLite.
    public func triggerBackgroundDeepIndexingForAllUnindexedChats(forceReindexConversationID: UUID? = nil) {
        let reader = self.deepReader
        let candidates = conversationStore.conversations.filter { conv in
            if conv.id == forceReindexConversationID { return true }
            return conv.messageCount > 0 && conv.deepIndexedUpToSequence < conv.messageCount
        }
        guard !candidates.isEmpty else { return }

        Task.detached(priority: .utility) { [weak self] in
            for conv in candidates {
                let force = (conv.id == forceReindexConversationID)
                let count = (try? await reader.analyzeEntireConversationIfNeeded(
                    conversationID: conv.id,
                    forceFullReindex: force,
                    onProgress: { [weak self] processed, total, factsFound in
                        guard total >= 20 else { return }
                        Task { @MainActor in
                            guard let self, !self.isGenerating else { return }
                            self.activityStatus = .indexingDeepHistory(
                                processedMessages: processed,
                                totalMessages: total,
                                factsExtracted: factsFound
                            )
                        }
                    }
                )) ?? 0

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.conversationStore.refreshActiveConversationFacts()
                    if case .indexingDeepHistory = self.activityStatus {
                        self.activityStatus = .idle
                    }
                    if force && count > 0 {
                        self.toastMessage = "Весь чат прочитан: навсегда сохранено \(count) фактов и деталей."
                    }
                }
            }
        }
    }

    public var isGenerating: Bool {
        switch activityStatus {
        case .idle, .error:
            return false
        default:
            return true
        }
    }

    public func refreshDeviceSnapshot() {
        deviceSnapshot = DeviceHardwareMonitor.captureSnapshot()
    }

    public func setWorkMode(_ mode: WorkMode) {
        activeWorkMode = mode
        if let convID = conversationStore.activeConversationID {
            conversationStore.updateConversationMode(id: convID, mode: mode)
        }
    }

    // MARK: - File Attachments (Section 10)

    public func attachFileURLs(_ urls: [URL]) {
        for url in urls {
            do {
                let attachment = try fileProcessor.processFile(at: url)
                if !pendingAttachments.contains(where: { $0.fileName == attachment.fileName && $0.byteSize == attachment.byteSize }) {
                    pendingAttachments.append(attachment)
                }
            } catch {
                activityStatus = .error(message: error.localizedDescription)
            }
        }
    }

    public func removePendingAttachment(id: UUID) {
        pendingAttachments.removeAll(where: { $0.id == id })
    }

    // MARK: - Manual Model Load & Unload (Section 5, 8, 15)

    public func loadSpecificModel(_ record: InstalledModelRecord) async throws {
        activityStatus = .loadingModel(name: record.descriptor.name, progress: 0.25)
        let url = modelStore.resolveLocalURL(for: record)
        try await aiBackend.loadModel(
            record,
            modelFileURL: url,
            contextLength: settings.contextWindowTokens,
            gpuLayers: settings.gpuLayers,
            threads: DeviceHardwareMonitor.optimalInferenceThreads()
        )
        loadedModelRecord = record
        settings.selectedModelID = record.id
        modelStore.markModelUsed(id: record.id)
        refreshDeviceSnapshot()
        activityStatus = .idle
    }

    public func unloadActiveModel() async {
        stopGeneration()
        await aiBackend.unloadModel()
        loadedModelRecord = nil
        refreshDeviceSnapshot()
        toastMessage = "Модель выгружена из оперативной памяти iPhone."
    }

    // MARK: - Primary User Prompt Execution

    public func sendUserPrompt(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return }
        guard !isGenerating else { return }

        let promptText = trimmed.isEmpty
            ? "Проанализируй прикреплённые файлы и выдели ключевые сведения."
            : trimmed

        let conv: Conversation
        if let existing = conversationStore.activeConversation {
            conv = existing
        } else {
            let defaultTitle = L10n.tr(.newChat, language: settings.language)
            conv = conversationStore.createNewConversation(title: defaultTitle, mode: activeWorkMode)
        }

        let attachmentsToSend = pendingAttachments
        pendingAttachments.removeAll()

        let userMsg = ChatMessage(
            conversationID: conv.id,
            sequenceIndex: conversationStore.activeMessages.count,
            role: .user,
            content: promptText,
            attachments: attachmentsToSend
        )
        conversationStore.appendMessage(userMsg)

        if settings.memoryEnabled && settings.autoExtractMemory {
            memoryStore.inspectUserMessageAndAutoSave(promptText, conversationID: conv.id)
        }

        launchGenerationPipeline(
            conversationID: conv.id,
            latestUserPrompt: promptText,
            latestAttachments: attachmentsToSend,
            continuationTargetMessage: nil
        )
    }

    // MARK: - Stop, Edit, Regenerate & Continue Response (Section 3 & 6)

    public func stopGeneration() {
        guard isGenerating else { return }
        activityStatus = .stopping
        aiBackend.stopGenerationImmediately()
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        database.flushWriteAheadLog()
        activityStatus = .idle
    }

    /// Regenerates an assistant message while PRESERVING all previous answers so the user can switch between `< 1 / N >` versions!
    public func regenerateAssistantMessage(_ messageID: UUID) {
        guard !isGenerating,
              let convID = conversationStore.activeConversationID,
              let idx = conversationStore.activeMessages.firstIndex(where: { $0.id == messageID }),
              conversationStore.activeMessages[idx].role == .assistant else { return }

        var existingMsg = conversationStore.activeMessages[idx]

        // Preserve any previous answer as variant[0] before creating a new variant
        if existingMsg.responseVariants.isEmpty {
            existingMsg.responseVariants = [
                MessageResponseVariant(
                    content: existingMsg.content,
                    reasoningContent: existingMsg.reasoningContent,
                    citations: existingMsg.citations,
                    searchQueriesExecuted: existingMsg.searchQueriesExecuted,
                    metrics: existingMsg.metrics,
                    createdAt: existingMsg.createdAt
                )
            ]
        }

        // Remove any messages strictly AFTER this assistant turn, keeping this message and all its saved versions!
        conversationStore.truncateMessagesFrom(conversationID: convID, sequenceIndex: existingMsg.sequenceIndex + 1)

        // Append fresh empty variant slot and select it for streaming
        let newVariant = MessageResponseVariant(content: "", createdAt: Date())
        existingMsg.responseVariants.append(newVariant)
        existingMsg.activeVariantIndex = existingMsg.responseVariants.count - 1
        existingMsg.content = ""
        existingMsg.reasoningContent = nil
        existingMsg.citations = []
        existingMsg.searchQueriesExecuted = []
        existingMsg.metrics = nil
        conversationStore.updateStreamingMessage(existingMsg, persistToDisk: true)

        guard let precedingUser = conversationStore.activeMessages.last(where: {
            $0.role == .user && $0.sequenceIndex < existingMsg.sequenceIndex
        }) else { return }

        launchGenerationPipeline(
            conversationID: convID,
            latestUserPrompt: precedingUser.content,
            latestAttachments: precedingUser.attachments,
            continuationTargetMessage: nil,
            regeneratingTargetMessage: existingMsg
        )
    }

    public func selectAssistantVariant(messageID: UUID, variantIndex: Int) {
        guard !isGenerating else { return }
        conversationStore.selectResponseVariant(messageID: messageID, variantIndex: variantIndex)
    }

    public func editUserMessage(_ messageID: UUID, updatedText: String) {
        let trimmed = updatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !isGenerating,
              let convID = conversationStore.activeConversationID,
              let idx = conversationStore.activeMessages.firstIndex(where: { $0.id == messageID }) else { return }

        let original = conversationStore.activeMessages[idx]
        conversationStore.truncateMessagesFrom(conversationID: convID, sequenceIndex: original.sequenceIndex)

        let editedUserMsg = ChatMessage(
            conversationID: convID,
            sequenceIndex: conversationStore.activeMessages.count,
            role: .user,
            content: trimmed,
            attachments: original.attachments,
            isEdited: true
        )
        conversationStore.appendMessage(editedUserMsg)

        launchGenerationPipeline(
            conversationID: convID,
            latestUserPrompt: trimmed,
            latestAttachments: original.attachments,
            continuationTargetMessage: nil
        )
    }

    public func continueAssistantMessage(_ messageID: UUID) {
        guard !isGenerating,
              let convID = conversationStore.activeConversationID,
              let targetMsg = conversationStore.activeMessages.first(where: { $0.id == messageID && $0.role == .assistant }) else { return }

        let lastUserPrompt = conversationStore.activeMessages.last(where: { $0.role == .user })?.content ?? ""
        launchGenerationPipeline(
            conversationID: convID,
            latestUserPrompt: lastUserPrompt,
            latestAttachments: [],
            continuationTargetMessage: targetMsg
        )
    }

    // MARK: - Core Streaming Pipeline

    private func launchGenerationPipeline(
        conversationID: UUID,
        latestUserPrompt: String,
        latestAttachments: [FileAttachment],
        continuationTargetMessage: ChatMessage?,
        regeneratingTargetMessage: ChatMessage? = nil
    ) {
        activeGenerationTask?.cancel()
        activityStatus = .processingContext(tokens: max(1, latestUserPrompt.count / 3))
        activeGenerationTask = Task { [weak self] in
            guard let self else { return }
            await self.runPipelineInternal(
                conversationID: conversationID,
                latestUserPrompt: latestUserPrompt,
                latestAttachments: latestAttachments,
                continuationTargetMessage: continuationTargetMessage,
                regeneratingTargetMessage: regeneratingTargetMessage
            )
        }
    }

    private func runPipelineInternal(
        conversationID: UUID,
        latestUserPrompt: String,
        latestAttachments: [FileAttachment],
        continuationTargetMessage: ChatMessage?,
        regeneratingTargetMessage: ChatMessage?
    ) async {
        do {
            // 0. Ensure 100% of this conversation's history (even a freshly imported 700-page DeepSeek chat!)
            // has been read and permanently indexed BEFORE generating the first reply!
            if let conv = conversationStore.conversations.first(where: { $0.id == conversationID }),
               conv.deepIndexedUpToSequence < max(0, conversationStore.activeMessages.count - 1) {
                _ = try? await deepReader.analyzeEntireConversationIfNeeded(
                    conversationID: conversationID,
                    forceFullReindex: false
                ) { [weak self] processed, total, factsFound in
                    Task { @MainActor in
                        self?.activityStatus = .indexingDeepHistory(
                            processedMessages: processed,
                            totalMessages: total,
                            factsExtracted: factsFound
                        )
                    }
                }
                conversationStore.refreshActiveConversationFacts()
            }

            // 1. Smart Model Routing (Section 8)
            let decision = try smartRouter.selectOptimalModel(
                prompt: latestUserPrompt,
                mode: activeWorkMode,
                attachments: latestAttachments,
                installedModels: modelStore.installedModels,
                currentlyLoadedModelID: loadedModelRecord?.id,
                preferredModelID: settings.selectedModelID,
                autoRoutingEnabled: settings.smartRouterEnabled
            )

            if decision.didSwitchFromActiveModel {
                routingBannerText = decision.explanation
            } else if let notice = decision.missingIdealCategoryNotice {
                routingBannerText = notice
            } else {
                routingBannerText = decision.explanation
            }

            // 2. Load selected model into Metal/RAM if not yet loaded
            let currentBackendModel = await aiBackend.loadedModel
            if currentBackendModel?.id != decision.selectedModel.id {
                activityStatus = .loadingModel(name: decision.selectedModel.descriptor.name, progress: 0.4)
                let modelURL = modelStore.resolveLocalURL(for: decision.selectedModel)
                try await aiBackend.loadModel(
                    decision.selectedModel,
                    modelFileURL: modelURL,
                    contextLength: settings.contextWindowTokens,
                    gpuLayers: settings.gpuLayers,
                    threads: DeviceHardwareMonitor.optimalInferenceThreads()
                )
                loadedModelRecord = decision.selectedModel
                modelStore.markModelUsed(id: decision.selectedModel.id)
                refreshDeviceSnapshot()
            }

            guard !Task.isCancelled else {
                activityStatus = .idle
                return
            }

            // 3. Autonomous or Explicit Web Search (Section 7)
            var citations: [WebCitation] = continuationTargetMessage?.citations ?? []
            var executedQueries: [String] = continuationTargetMessage?.searchQueriesExecuted ?? []
            var webContextSection: String?

            let shouldSearch = continuationTargetMessage == nil &&
                settings.webSearchEnabled &&
                (activeWorkMode == .webSearch ||
                 (settings.autonomousWebSearchEnabled && SearchIntelligence.requiresWebSearch(prompt: latestUserPrompt, mode: activeWorkMode)))

            if shouldSearch {
                let previewQuery = SearchIntelligence.distillPrivacySafeQuery(from: latestUserPrompt)
                activityStatus = .searchingWeb(query: previewQuery)
                do {
                    let searchPkg = try await webSearchEngine.searchAndReadSources(
                        forUserPrompt: latestUserPrompt,
                        language: settings.language,
                        maxSources: 5
                    ) { [weak self] count in
                        Task { @MainActor in
                            self?.activityStatus = .readingSources(count: count)
                        }
                    }
                    citations = searchPkg.citations
                    executedQueries.append(searchPkg.sanitizedQuery)
                    webContextSection = searchPkg.promptContextBlock
                } catch {
                    // Graceful offline degradation: local AI continues answering offline if internet is down!
                    toastMessage = "Веб-поиск недоступен (\(error.localizedDescription)). Ответ формируется локально офлайн."
                }
            }

            guard !Task.isCancelled else {
                activityStatus = .idle
                return
            }

            // 4. Assemble System Instruction + Local Memory + Smart Context Window
            let memoryBlock = settings.memoryEnabled
                ? memoryStore.buildMemoryPromptSection(for: latestUserPrompt)
                : nil

            let effectiveContextLimit = DeviceHardwareMonitor.recommendedContextLength(
                for: decision.selectedModel.descriptor,
                requestedContext: settings.contextWindowTokens
            )
            let modeParams = activeWorkMode.defaultParameters(base: settings.currentGenerationParameters)

            let promptTurns = conversationStore.buildPromptTurns(
                for: conversationID,
                systemInstruction: settings.defaultSystemInstruction(for: activeWorkMode),
                memorySection: memoryBlock,
                webSearchSection: webContextSection,
                maxContextTokens: effectiveContextLimit,
                reservedOutputTokens: modeParams.maxTokens,
                excludingMessageID: regeneratingTargetMessage?.id
            )

            activityStatus = .processingContext(tokens: promptTurns.reduce(0) { $0 + $1.content.count / 3 })

            // 5. Prepare or reuse streaming Assistant Message (supports Continue & Regenerate Variants!)
            var streamingMessage: ChatMessage
            if let contMsg = continuationTargetMessage {
                streamingMessage = contMsg
            } else if var regenMsg = regeneratingTargetMessage {
                regenMsg.citations = citations
                regenMsg.searchQueriesExecuted = executedQueries
                regenMsg.syncActiveVariantFromCurrentFields()
                streamingMessage = regenMsg
                conversationStore.updateStreamingMessage(streamingMessage, persistToDisk: false)
            } else {
                streamingMessage = ChatMessage(
                    conversationID: conversationID,
                    sequenceIndex: conversationStore.activeMessages.count,
                    role: .assistant,
                    content: "",
                    reasoningContent: nil,
                    citations: citations,
                    searchQueriesExecuted: executedQueries
                )
                conversationStore.appendMessage(streamingMessage)
            }

            // 6. Stream Tokens from Local AI Engine with low-overhead 20Hz UI batching so Metal runs at full speed
            let forceThink = (activeWorkMode == .reasoning && decision.selectedModel.descriptor.supportsReasoningTokens && continuationTargetMessage == nil)
            let stream = aiBackend.generateStream(
                turns: promptTurns,
                parameters: modeParams,
                forceReasoningPrefix: forceThink
            )

            var tokenCounter = 0
            let genStart = CFAbsoluteTimeGetCurrent()
            var lastUIUpdate = genStart

            for try await event in stream {
                if Task.isCancelled { break }

                switch event {
                case .promptEvaluated(_, let ttft):
                    liveTTFTMs = ttft
                    activityStatus = .generating(tokensPerSec: 0, ttftMs: ttft)

                case .reasoningToken(let chunk):
                    tokenCounter += 1
                    let existingThink = streamingMessage.reasoningContent ?? ""
                    streamingMessage.reasoningContent = existingThink + chunk
                    streamingMessage.syncActiveVariantFromCurrentFields()
                    let now = CFAbsoluteTimeGetCurrent()
                    let speed = Double(tokenCounter) / max(0.05, now - genStart)
                    liveTokensPerSecond = speed
                    if now - lastUIUpdate >= 0.05 {
                        lastUIUpdate = now
                        activityStatus = .thinking(tokensPerSec: speed)
                        conversationStore.updateStreamingMessage(streamingMessage, persistToDisk: tokenCounter % 80 == 0)
                    }

                case .answerToken(let chunk):
                    tokenCounter += 1
                    streamingMessage.content += chunk
                    streamingMessage.syncActiveVariantFromCurrentFields()
                    let now = CFAbsoluteTimeGetCurrent()
                    let speed = Double(tokenCounter) / max(0.05, now - genStart)
                    liveTokensPerSecond = speed
                    if now - lastUIUpdate >= 0.05 {
                        lastUIUpdate = now
                        activityStatus = .generating(tokensPerSec: speed, ttftMs: liveTTFTMs)
                        conversationStore.updateStreamingMessage(streamingMessage, persistToDisk: tokenCounter % 80 == 0)
                    }

                case .completed(let metrics):
                    streamingMessage.metrics = metrics
                    streamingMessage.syncActiveVariantFromCurrentFields()
                    liveTokensPerSecond = metrics.tokensPerSecond
                    liveTTFTMs = metrics.timeToFirstTokenMs
                    conversationStore.updateStreamingMessage(streamingMessage, persistToDisk: true)
                }
            }

            // Final persistence & non-blocking background fact extraction so next reply is ready immediately!
            streamingMessage.syncActiveVariantFromCurrentFields()
            conversationStore.updateStreamingMessage(streamingMessage, persistToDisk: true)
            database.flushWriteAheadLog()
            refreshDeviceSnapshot()
            activityStatus = .idle

            let readerRef = self.deepReader
            Task.detached(priority: .utility) { [weak self] in
                _ = try? await readerRef.analyzeEntireConversationIfNeeded(conversationID: conversationID)
                await MainActor.run {
                    self?.conversationStore.refreshActiveConversationFacts()
                }
            }

        } catch {
            database.flushWriteAheadLog()
            refreshDeviceSnapshot()
            activityStatus = .error(message: error.localizedDescription)
        }
    }
}
