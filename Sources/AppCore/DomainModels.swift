import Foundation

// MARK: - Language & Interface Theme

public enum AppLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case russian = "ru"
    case kazakh = "kk"
    case english = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .russian: return "Русский"
        case .kazakh: return "Қазақша"
        case .english: return "English"
        }
    }
}

public enum AppTheme: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }
}

// MARK: - Work Modes (Section 9)

public enum WorkMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case chat
    case reasoning
    case coding
    case writing
    case webSearch

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .reasoning: return "brain.head.profile"
        case .coding: return "chevron.left.forwardslash.chevron.right"
        case .writing: return "pencil.and.outline"
        case .webSearch: return "globe"
        }
    }

    public func defaultParameters(base: GenerationParameters) -> GenerationParameters {
        var params = base
        switch self {
        case .chat:
            params.temperature = 0.7
            params.topP = 0.9
            params.repeatPenalty = 1.1
        case .reasoning:
            // DeepSeek-R1 recommended temperature is 0.6 with topP 0.95 for stable chain-of-thought
            params.temperature = 0.6
            params.topP = 0.95
            params.repeatPenalty = 1.05
            params.maxTokens = max(params.maxTokens, 3072)
        case .coding:
            params.temperature = 0.2
            params.topP = 0.9
            params.repeatPenalty = 1.05
            params.maxTokens = max(params.maxTokens, 2048)
        case .writing:
            params.temperature = 0.82
            params.topP = 0.94
            params.repeatPenalty = 1.15
            params.maxTokens = max(params.maxTokens, 2048)
        case .webSearch:
            params.temperature = 0.45
            params.topP = 0.9
            params.repeatPenalty = 1.08
        }
        return params
    }
}

// MARK: - Model Definitions & Categories (Section 5 & 8)

public enum ModelCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case fast
    case general
    case reasoning
    case coding
    case textAnalysis

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .fast: return "bolt.fill"
        case .general: return "sparkles"
        case .reasoning: return "brain"
        case .coding: return "terminal.fill"
        case .textAnalysis: return "doc.text.magnifyingglass"
        }
    }
}

public enum ModelFormat: String, Codable, Sendable {
    case gguf
    case coreML
}

public enum ChatTemplateStyle: String, Codable, Sendable {
    case chatML          // Qwen2.5, Qwen3, SmolLM2
    case deepSeekR1      // DeepSeek-R1 Distill (<｜User｜> ... <｜Assistant｜><think>)
    case llama3          // Llama 3.2
    case gemma           // Gemma 2 / 3
    case phi             // Phi-3 / Phi-4-mini
}

public struct ModelDescriptor: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var author: String
    public var summaryRU: String
    public var summaryKK: String
    public var summaryEN: String
    public var category: ModelCategory
    public var format: ModelFormat
    public var quantization: String
    public var parameterCount: String
    public var downloadURL: URL
    public var fileSizeBytes: Int64
    public var minimumRAMBytes: Int64
    public var recommendedRAMBytes: Int64
    public var maxContextLength: Int
    public var defaultContextLength: Int
    public var supportsReasoningTokens: Bool
    public var templateStyle: ChatTemplateStyle
    public var languages: [String]
    public var sha256: String?
    public var localFileName: String

    public init(
        id: String,
        name: String,
        author: String,
        summaryRU: String,
        summaryKK: String,
        summaryEN: String,
        category: ModelCategory,
        format: ModelFormat = .gguf,
        quantization: String,
        parameterCount: String,
        downloadURL: URL,
        fileSizeBytes: Int64,
        minimumRAMBytes: Int64,
        recommendedRAMBytes: Int64,
        maxContextLength: Int,
        defaultContextLength: Int,
        supportsReasoningTokens: Bool,
        templateStyle: ChatTemplateStyle,
        languages: [String] = ["ru", "kk", "en"],
        sha256: String? = nil,
        localFileName: String
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.summaryRU = summaryRU
        self.summaryKK = summaryKK
        self.summaryEN = summaryEN
        self.category = category
        self.format = format
        self.quantization = quantization
        self.parameterCount = parameterCount
        self.downloadURL = downloadURL
        self.fileSizeBytes = fileSizeBytes
        self.minimumRAMBytes = minimumRAMBytes
        self.recommendedRAMBytes = recommendedRAMBytes
        self.maxContextLength = maxContextLength
        self.defaultContextLength = defaultContextLength
        self.supportsReasoningTokens = supportsReasoningTokens
        self.templateStyle = templateStyle
        self.languages = languages
        self.sha256 = sha256
        self.localFileName = localFileName
    }

    public func localizedSummary(for language: AppLanguage) -> String {
        switch language {
        case .russian: return summaryRU
        case .kazakh: return summaryKK
        case .english: return summaryEN
        }
    }
}

public enum ModelCompatibilityVerdict: Equatable, Sendable {
    case optimal(estimatedAvailableRAM: Int64)
    case tightMemoryWarning(estimatedAvailableRAM: Int64, reason: String)
    case incompatibleRAM(estimatedAvailableRAM: Int64, requiredRAM: Int64)
    case insufficientDiskSpace(availableDisk: Int64, requiredDisk: Int64)

    public var canLoad: Bool {
        switch self {
        case .optimal, .tightMemoryWarning:
            return true
        case .incompatibleRAM, .insufficientDiskSpace:
            return false
        }
    }
}

public struct InstalledModelRecord: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var descriptor: ModelDescriptor
    public var localRelativePath: String
    public var installedAt: Date
    public var lastUsedAt: Date?
    public var verifiedFileSize: Int64

    public init(
        id: String,
        descriptor: ModelDescriptor,
        localRelativePath: String,
        installedAt: Date = Date(),
        lastUsedAt: Date? = nil,
        verifiedFileSize: Int64
    ) {
        self.id = id
        self.descriptor = descriptor
        self.localRelativePath = localRelativePath
        self.installedAt = installedAt
        self.lastUsedAt = lastUsedAt
        self.verifiedFileSize = verifiedFileSize
    }
}

// MARK: - Conversations, Folders, Messages, Sources & Attachments

public struct ChatFolder: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var iconName: String
    public var colorHex: String
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "folder.fill",
        colorHex: String = "#2D6BFF",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public enum ConversationOrigin: String, Codable, Sendable {
    case native
    case deepSeekImport
    case markdownImport
}

public struct Conversation: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var externalID: String?
    public var title: String
    public var folderID: UUID?
    public var isPinned: Bool
    public var workMode: WorkMode
    public var preferredModelID: String?
    public var customSystemPrompt: String?
    public var rollingSummary: String?
    public var summarizedUpToSequence: Int
    public var deepIndexedUpToSequence: Int
    public var permanentFactCount: Int
    public var origin: ConversationOrigin
    public var messageCount: Int
    public var lastMessagePreview: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        externalID: String? = nil,
        title: String,
        folderID: UUID? = nil,
        isPinned: Bool = false,
        workMode: WorkMode = .chat,
        preferredModelID: String? = nil,
        customSystemPrompt: String? = nil,
        rollingSummary: String? = nil,
        summarizedUpToSequence: Int = 0,
        deepIndexedUpToSequence: Int = 0,
        permanentFactCount: Int = 0,
        origin: ConversationOrigin = .native,
        messageCount: Int = 0,
        lastMessagePreview: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.externalID = externalID
        self.title = title
        self.folderID = folderID
        self.isPinned = isPinned
        self.workMode = workMode
        self.preferredModelID = preferredModelID
        self.customSystemPrompt = customSystemPrompt
        self.rollingSummary = rollingSummary
        self.summarizedUpToSequence = summarizedUpToSequence
        self.deepIndexedUpToSequence = deepIndexedUpToSequence
        self.permanentFactCount = permanentFactCount
        self.origin = origin
        self.messageCount = messageCount
        self.lastMessagePreview = lastMessagePreview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum MessageRole: String, Codable, Sendable {
    case system
    case user
    case assistant
}

public struct WebCitation: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var index: Int
    public var title: String
    public var url: URL
    public var domain: String
    public var snippet: String
    public var extractedExcerpt: String?
    public var fetchedAt: Date

    public init(
        id: UUID = UUID(),
        index: Int,
        title: String,
        url: URL,
        domain: String,
        snippet: String,
        extractedExcerpt: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.url = url
        self.domain = domain
        self.snippet = snippet
        self.extractedExcerpt = extractedExcerpt
        self.fetchedAt = fetchedAt
    }
}

public struct FileAttachment: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var fileName: String
    public var fileExtension: String
    public var mimeType: String
    public var byteSize: Int64
    public var extractedText: String
    public var structureSummary: String
    public var estimatedTokens: Int
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        fileName: String,
        fileExtension: String,
        mimeType: String,
        byteSize: Int64,
        extractedText: String,
        structureSummary: String,
        estimatedTokens: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.fileExtension = fileExtension
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.extractedText = extractedText
        self.structureSummary = structureSummary
        self.estimatedTokens = estimatedTokens
        self.createdAt = createdAt
    }
}

public struct GenerationMetrics: Codable, Hashable, Sendable {
    public var modelID: String
    public var modelName: String
    public var timeToFirstTokenMs: Double
    public var tokensPerSecond: Double
    public var promptTokens: Int
    public var completionTokens: Int
    public var reasoningDurationSeconds: Double?
    public var memoryUsedBytes: Int64
    public var wasStoppedByUser: Bool

    public init(
        modelID: String,
        modelName: String,
        timeToFirstTokenMs: Double,
        tokensPerSecond: Double,
        promptTokens: Int,
        completionTokens: Int,
        reasoningDurationSeconds: Double? = nil,
        memoryUsedBytes: Int64 = 0,
        wasStoppedByUser: Bool = false
    ) {
        self.modelID = modelID
        self.modelName = modelName
        self.timeToFirstTokenMs = timeToFirstTokenMs
        self.tokensPerSecond = tokensPerSecond
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.reasoningDurationSeconds = reasoningDurationSeconds
        self.memoryUsedBytes = memoryUsedBytes
        self.wasStoppedByUser = wasStoppedByUser
    }
}

public struct MessageResponseVariant: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var content: String
    public var reasoningContent: String?
    public var citations: [WebCitation]
    public var searchQueriesExecuted: [String]
    public var metrics: GenerationMetrics?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        content: String,
        reasoningContent: String? = nil,
        citations: [WebCitation] = [],
        searchQueriesExecuted: [String] = [],
        metrics: GenerationMetrics? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.content = content
        self.reasoningContent = reasoningContent
        self.citations = citations
        self.searchQueriesExecuted = searchQueriesExecuted
        self.metrics = metrics
        self.createdAt = createdAt
    }
}

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var conversationID: UUID
    public var externalMessageID: String?
    public var sequenceIndex: Int
    public var role: MessageRole
    public var content: String
    public var reasoningContent: String?
    public var citations: [WebCitation]
    public var attachments: [FileAttachment]
    public var searchQueriesExecuted: [String]
    public var metrics: GenerationMetrics?
    public var responseVariants: [MessageResponseVariant]
    public var activeVariantIndex: Int
    public var createdAt: Date
    public var isEdited: Bool

    public init(
        id: UUID = UUID(),
        conversationID: UUID,
        externalMessageID: String? = nil,
        sequenceIndex: Int,
        role: MessageRole,
        content: String,
        reasoningContent: String? = nil,
        citations: [WebCitation] = [],
        attachments: [FileAttachment] = [],
        searchQueriesExecuted: [String] = [],
        metrics: GenerationMetrics? = nil,
        responseVariants: [MessageResponseVariant] = [],
        activeVariantIndex: Int = 0,
        createdAt: Date = Date(),
        isEdited: Bool = false
    ) {
        self.id = id
        self.conversationID = conversationID
        self.externalMessageID = externalMessageID
        self.sequenceIndex = sequenceIndex
        self.role = role
        self.content = content
        self.reasoningContent = reasoningContent
        self.citations = citations
        self.attachments = attachments
        self.searchQueriesExecuted = searchQueriesExecuted
        self.metrics = metrics
        self.responseVariants = responseVariants
        self.activeVariantIndex = activeVariantIndex
        self.createdAt = createdAt
        self.isEdited = isEdited
    }

    public var totalVariantsCount: Int {
        max(1, responseVariants.count)
    }

    /// Synchronizes the active variant entry with the message's top-level content/reasoning/metrics.
    public mutating func syncActiveVariantFromCurrentFields() {
        guard !responseVariants.isEmpty,
              activeVariantIndex >= 0,
              activeVariantIndex < responseVariants.count else { return }
        responseVariants[activeVariantIndex].content = content
        responseVariants[activeVariantIndex].reasoningContent = reasoningContent
        responseVariants[activeVariantIndex].citations = citations
        responseVariants[activeVariantIndex].searchQueriesExecuted = searchQueriesExecuted
        responseVariants[activeVariantIndex].metrics = metrics
    }

    /// Switches active response variant (e.g., `< 1 / 3 >`) and updates top-level fields used by context and UI.
    public mutating func applyVariant(at index: Int) {
        guard index >= 0, index < responseVariants.count else { return }
        let chosen = responseVariants[index]
        activeVariantIndex = index
        content = chosen.content
        reasoningContent = chosen.reasoningContent
        citations = chosen.citations
        searchQueriesExecuted = chosen.searchQueriesExecuted
        metrics = chosen.metrics
    }
}

// MARK: - AI Long-Term Memory & Per-Conversation Permanent Micro-Facts (Section 11 & Deep History)

public enum ConversationFactKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case characterAndAppearance = "character"    // Имя, внешность, глаза, одежда, голос, возраст, шрамы
    case relationshipAndEmotion = "relationship" // Отношения, чувства, родство, доверие, конфликты
    case smallDetailAndItem     = "item_detail"  // Мелкие детали, предметы, подарки, инвентарь, привычки
    case promiseAndSecret       = "secret"       // Обещания, клятвы, тайны, ранения, слабости
    case locationAndSetting     = "location"     // Места, комнаты, города, обстановка
    case plotEvent              = "event"        // Поворотные и локальные события сюжета
    case worldLoreAndRule       = "lore"         // Правила мира, магия/технологии, канон
    case dateAndNumber          = "number_date"  // Даты, числа, коды, сроки, суммы

    public var id: String { rawValue }

    public var displayTitleRU: String {
        switch self {
        case .characterAndAppearance: return "Персонажи и внешность"
        case .relationshipAndEmotion: return "Отношения и чувства"
        case .smallDetailAndItem:     return "Мелкие детали и предметы"
        case .promiseAndSecret:       return "Тайны, обещания и состояние"
        case .locationAndSetting:     return "Локации и обстановка"
        case .plotEvent:              return "События истории"
        case .worldLoreAndRule:       return "Правила мира и канон"
        case .dateAndNumber:          return "Даты, числа и мелочи"
        }
    }

    public var iconName: String {
        switch self {
        case .characterAndAppearance: return "person.text.rectangle"
        case .relationshipAndEmotion: return "heart.text.square"
        case .smallDetailAndItem:     return "sparkles.rectangle.stack"
        case .promiseAndSecret:       return "key.fill"
        case .locationAndSetting:     return "map.fill"
        case .plotEvent:              return "bookmark.fill"
        case .worldLoreAndRule:       return "globe.desk.fill"
        case .dateAndNumber:          return "calendar.badge.clock"
        }
    }
}

/// A permanent fact or micro-detail extracted from a specific conversation and remembered forever in that chat.
public struct ConversationFact: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var conversationID: UUID
    public var kind: ConversationFactKind
    public var subject: String
    public var detail: String
    public var stemKeywords: [String]
    public var importance: Int          // 1..10 (9..10 = core canon always active; 1..8 = recalled dynamically by context)
    public var isPinnedCore: Bool
    public var sourceSequenceIndex: Int // Exact message index where this detail appeared
    public var estimatedPageNumber: Int
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        conversationID: UUID,
        kind: ConversationFactKind,
        subject: String,
        detail: String,
        stemKeywords: [String],
        importance: Int = 6,
        isPinnedCore: Bool = false,
        sourceSequenceIndex: Int,
        estimatedPageNumber: Int = 1,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.conversationID = conversationID
        self.kind = kind
        self.subject = subject
        self.detail = detail
        self.stemKeywords = stemKeywords
        self.importance = importance
        self.isPinnedCore = isPinnedCore
        self.sourceSequenceIndex = sourceSequenceIndex
        self.estimatedPageNumber = estimatedPageNumber
        self.createdAt = createdAt
    }
}

/// An indexed episodic chapter covering ~12–16 messages (~3–4 pages) of a multi-hundred-page conversation.
public struct ConversationChapter: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var conversationID: UUID
    public var chapterIndex: Int
    public var startSequence: Int
    public var endSequence: Int
    public var startPage: Int
    public var endPage: Int
    public var entities: [String]
    public var synopsis: String
    public var stemKeywords: [String]

    public init(
        id: UUID = UUID(),
        conversationID: UUID,
        chapterIndex: Int,
        startSequence: Int,
        endSequence: Int,
        startPage: Int,
        endPage: Int,
        entities: [String],
        synopsis: String,
        stemKeywords: [String]
    ) {
        self.id = id
        self.conversationID = conversationID
        self.chapterIndex = chapterIndex
        self.startSequence = startSequence
        self.endSequence = endSequence
        self.startPage = startPage
        self.endPage = endPage
        self.entities = entities
        self.synopsis = synopsis
        self.stemKeywords = stemKeywords
    }
}

public enum MemoryCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case userProfile
    case preference
    case project
    case technicalStack
    case importantFact
    case communicationStyle

    public var id: String { rawValue }
}

public struct MemoryItem: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var category: MemoryCategory
    public var content: String
    public var keywords: [String]
    public var sourceConversationID: UUID?
    public var isEnabled: Bool
    public var isPinned: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        category: MemoryCategory,
        content: String,
        keywords: [String] = [],
        sourceConversationID: UUID? = nil,
        isEnabled: Bool = true,
        isPinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.content = content
        self.keywords = keywords
        self.sourceConversationID = sourceConversationID
        self.isEnabled = isEnabled
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Generation Parameters & Telemetry

public struct GenerationParameters: Codable, Equatable, Sendable {
    public var temperature: Float
    public var topP: Float
    public var topK: Int32
    public var repeatPenalty: Float
    public var maxTokens: Int
    public var contextLength: Int
    public var gpuLayers: Int32
    public var cpuThreads: Int
    public var seed: UInt32?

    public init(
        temperature: Float = 0.7,
        topP: Float = 0.9,
        topK: Int32 = 40,
        repeatPenalty: Float = 1.1,
        maxTokens: Int = 2048,
        contextLength: Int = 4096,
        gpuLayers: Int32 = 99,
        cpuThreads: Int = 4,
        seed: UInt32? = nil
    ) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.repeatPenalty = repeatPenalty
        self.maxTokens = maxTokens
        self.contextLength = contextLength
        self.gpuLayers = gpuLayers
        self.cpuThreads = cpuThreads
        self.seed = seed
    }
}

public enum EngineActivityStatus: Equatable, Sendable {
    case idle
    case loadingModel(name: String, progress: Double)
    case indexingDeepHistory(processedMessages: Int, totalMessages: Int, factsExtracted: Int)
    case routingModel(selectedName: String, reason: String)
    case searchingWeb(query: String)
    case readingSources(count: Int)
    case processingContext(tokens: Int)
    case thinking(tokensPerSec: Double)
    case generating(tokensPerSec: Double, ttftMs: Double)
    case stopping
    case error(message: String)
}
