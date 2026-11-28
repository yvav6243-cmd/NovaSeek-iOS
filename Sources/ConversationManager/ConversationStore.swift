import Foundation
import Combine
import AppCore
import DatabaseManager
import MemoryManager
import FileProcessor

/// Manages conversations, folders, pinning, search, Markdown/JSON export, and intelligent context window compaction (Section 3, 4, 12, 13).
@MainActor
public final class ConversationStore: ObservableObject {
    private let db: SQLiteDatabaseManager
    private let fileProcessor: LocalDocumentProcessor

    @Published public private(set) var folders: [ChatFolder] = []
    @Published public private(set) var conversations: [Conversation] = []
    @Published public var activeConversationID: UUID?
    @Published public private(set) var activeMessages: [ChatMessage] = []
    @Published public private(set) var activeConversationFacts: [ConversationFact] = []
    @Published public private(set) var activeConversationChapters: [ConversationChapter] = []
    @Published public var searchQuery: String = ""
    @Published public var selectedFolderFilter: UUID?

    public init(
        database: SQLiteDatabaseManager = .shared,
        fileProcessor: LocalDocumentProcessor = LocalDocumentProcessor()
    ) {
        self.db = database
        self.fileProcessor = fileProcessor
        reloadAll()
    }

    public var activeConversation: Conversation? {
        guard let id = activeConversationID else { return nil }
        return conversations.first(where: { $0.id == id })
    }

    public func reloadAll() {
        folders = (try? db.fetchFolders()) ?? []
        conversations = (try? db.fetchConversations()) ?? []

        if let activeID = activeConversationID {
            if conversations.contains(where: { $0.id == activeID }) {
                activeMessages = (try? db.fetchMessages(for: activeID)) ?? []
                activeConversationFacts = (try? db.fetchConversationFacts(for: activeID)) ?? []
                activeConversationChapters = (try? db.fetchConversationChapters(for: activeID)) ?? []
            } else {
                activeConversationID = conversations.first?.id
                activeMessages = activeConversationID.flatMap { try? db.fetchMessages(for: $0) } ?? []
                activeConversationFacts = activeConversationID.flatMap { try? db.fetchConversationFacts(for: $0) } ?? []
                activeConversationChapters = activeConversationID.flatMap { try? db.fetchConversationChapters(for: $0) } ?? []
            }
        } else if let first = conversations.first {
            activeConversationID = first.id
            activeMessages = (try? db.fetchMessages(for: first.id)) ?? []
            activeConversationFacts = (try? db.fetchConversationFacts(for: first.id)) ?? []
            activeConversationChapters = (try? db.fetchConversationChapters(for: first.id)) ?? []
        }
    }

    public var filteredConversations: [Conversation] {
        var result = conversations
        if let folderID = selectedFolderFilter {
            result = result.filter { $0.folderID == folderID }
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            let matchedIDs = (try? db.searchConversationIDs(query: q)) ?? []
            result = result.filter { matchedIDs.contains($0.id) || $0.title.localizedCaseInsensitiveContains(q) }
        }
        return result
    }

    public var pinnedConversations: [Conversation] {
        filteredConversations.filter(\.isPinned)
    }

    public var unpinnedConversations: [Conversation] {
        filteredConversations.filter { !$0.isPinned }
    }

    // MARK: - Conversation & Folder Actions

    @discardableResult
    public func createNewConversation(
        title: String = "Новый чат",
        mode: WorkMode = .chat,
        folderID: UUID? = nil
    ) -> Conversation {
        let conv = Conversation(
            title: title,
            folderID: folderID ?? selectedFolderFilter,
            workMode: mode
        )
        try? db.saveConversation(conv)
        conversations.insert(conv, at: 0)
        selectConversation(conv.id)
        return conv
    }

    public func selectConversation(_ id: UUID) {
        activeConversationID = id
        activeMessages = (try? db.fetchMessages(for: id)) ?? []
        activeConversationFacts = (try? db.fetchConversationFacts(for: id)) ?? []
        activeConversationChapters = (try? db.fetchConversationChapters(for: id)) ?? []
    }

    public func refreshActiveConversationFacts() {
        conversations = (try? db.fetchConversations()) ?? conversations
        guard let id = activeConversationID else { return }
        activeConversationFacts = (try? db.fetchConversationFacts(for: id)) ?? []
        activeConversationChapters = (try? db.fetchConversationChapters(for: id)) ?? []
    }

    public func addManualConversationFact(
        conversationID: UUID,
        kind: ConversationFactKind,
        subject: String,
        detail: String,
        isPinnedCore: Bool = true
    ) {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let subj = subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.displayTitleRU : subject
        let stems = MorphologyStemmer.extractStems(from: subj + " " + trimmed)
        let fact = ConversationFact(
            conversationID: conversationID,
            kind: kind,
            subject: subj,
            detail: trimmed,
            stemKeywords: stems,
            importance: isPinnedCore ? 10 : 8,
            isPinnedCore: isPinnedCore,
            sourceSequenceIndex: activeMessages.count,
            estimatedPageNumber: max(1, (activeMessages.reduce(0) { $0 + $1.content.count } / 2100) + 1)
        )
        try? db.saveConversationFactsAndChapters(
            conversationID: conversationID,
            facts: [fact],
            chapters: [],
            indexedUpToSequence: activeMessages.count,
            replaceExisting: false
        )
        refreshActiveConversationFacts()
    }

    public func deleteConversationFact(id: UUID, conversationID: UUID) {
        try? db.deleteConversationFact(id: id, conversationID: conversationID)
        refreshActiveConversationFacts()
    }

    public func renameConversation(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var conv = conversations.first(where: { $0.id == id }) else { return }
        conv.title = trimmed
        conv.updatedAt = Date()
        try? db.saveConversation(conv)
        reloadAll()
    }

    public func togglePinConversation(id: UUID) {
        guard var conv = conversations.first(where: { $0.id == id }) else { return }
        conv.isPinned.toggle()
        try? db.saveConversation(conv)
        reloadAll()
    }

    public func moveConversation(id: UUID, toFolder folderID: UUID?) {
        guard var conv = conversations.first(where: { $0.id == id }) else { return }
        conv.folderID = folderID
        try? db.saveConversation(conv)
        reloadAll()
    }

    public func updateConversationMode(id: UUID, mode: WorkMode) {
        guard var conv = conversations.first(where: { $0.id == id }) else { return }
        conv.workMode = mode
        try? db.saveConversation(conv)
        if let idx = conversations.firstIndex(where: { $0.id == id }) {
            conversations[idx] = conv
        }
    }

    public func deleteConversation(id: UUID) {
        try? db.deleteConversation(id: id)
        reloadAll()
    }

    @discardableResult
    public func createFolder(name: String, colorHex: String = "#2D6BFF") -> ChatFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folder = ChatFolder(name: trimmed, colorHex: colorHex, sortOrder: folders.count)
        try? db.saveFolder(folder)
        reloadAll()
        return folder
    }

    public func deleteFolder(id: UUID) {
        if selectedFolderFilter == id {
            selectedFolderFilter = nil
        }
        try? db.deleteFolder(id: id)
        reloadAll()
    }

    // MARK: - Message Mutation & Streaming Persistence

    public func appendMessage(_ message: ChatMessage) {
        try? db.saveMessage(message, updateConversationMetadata: true)
        if message.conversationID == activeConversationID {
            activeMessages.append(message)
        }
        // Auto-title conversation from first user prompt if untitled
        if message.role == .user,
           message.sequenceIndex == 0,
           var conv = conversations.first(where: { $0.id == message.conversationID }),
           (conv.title == "Новый чат" || conv.title == "New Chat" || conv.title == "Жаңа сұхбат") {
            let cleanTitle = message.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty {
                conv.title = String(cleanTitle.prefix(52)) + (cleanTitle.count > 52 ? "…" : "")
                try? db.saveConversation(conv)
            }
        }
        conversations = (try? db.fetchConversations()) ?? conversations
    }

    public func updateStreamingMessage(_ message: ChatMessage, persistToDisk: Bool) {
        if message.conversationID == activeConversationID,
           let idx = activeMessages.firstIndex(where: { $0.id == message.id }) {
            activeMessages[idx] = message
        }
        if persistToDisk {
            try? db.saveMessage(message, updateConversationMetadata: true)
            conversations = (try? db.fetchConversations()) ?? conversations
        }
    }

    /// Switches an assistant message between saved regenerated variants (`< 1 / N >`) and persists the user's preferred version.
    public func selectResponseVariant(messageID: UUID, variantIndex: Int) {
        guard let idx = activeMessages.firstIndex(where: { $0.id == messageID }) else { return }
        var msg = activeMessages[idx]
        guard variantIndex >= 0, variantIndex < msg.responseVariants.count else { return }
        msg.applyVariant(at: variantIndex)
        activeMessages[idx] = msg
        try? db.saveMessage(msg, updateConversationMetadata: true)
        conversations = (try? db.fetchConversations()) ?? conversations
    }

    /// Truncates from `sequenceIndex` onward so editing a user prompt cleanly branches from that turn.
    public func truncateMessagesFrom(conversationID: UUID, sequenceIndex: Int) {
        try? db.deleteMessagesFromSequence(conversationID: conversationID, fromSequenceInclusive: sequenceIndex)
        if conversationID == activeConversationID {
            activeMessages = (try? db.fetchMessages(for: conversationID)) ?? []
        }
        conversations = (try? db.fetchConversations()) ?? conversations
    }

    // MARK: - Intelligent Non-Destructive Context Window Manager (Section 4 & 13)

    /// Builds `PromptTurn` list fitting within `maxContextTokens` while keeping 100% of original messages intact in SQLite.
    /// Seamlessly handles long imported DeepSeek threads by combining initial topic anchor + rolling summary + recent verbatim turns.
    public func buildPromptTurns(
        for conversationID: UUID,
        systemInstruction: String,
        memorySection: String?,
        webSearchSection: String?,
        maxContextTokens: Int,
        reservedOutputTokens: Int,
        excludingMessageID: UUID? = nil
    ) -> [PromptTurn] {
        var messages = (conversationID == activeConversationID)
            ? activeMessages
            : ((try? db.fetchMessages(for: conversationID)) ?? [])
        if let excludingMessageID {
            messages.removeAll(where: { $0.id == excludingMessageID })
        }

        let availableInputTokens = max(640, maxContextTokens - min(reservedOutputTokens, maxContextTokens / 2) - 96)
        let availableChars = availableInputTokens * 3

        var systemParts = [systemInstruction]
        if let memorySection, !memorySection.isEmpty {
            systemParts.append(memorySection)
        }
        if let webSearchSection, !webSearchSection.isEmpty {
            systemParts.append(webSearchSection)
        }
        let fullSystemPrompt = systemParts.joined(separator: "\n\n")

        var usedChars = fullSystemPrompt.count
        var selectedRecentTurns: [PromptTurn] = []

        // Collect all attachments across the latest user message (and earlier if room allows)
        let latestQuery = messages.last(where: { $0.role == .user })?.content ?? ""

        // Reserve ~24% of input budget for Permanent Chat Facts + Recalled Old Chapters, ~76% for recent verbatim scene
        let recentSceneLimitChars = Int(Double(availableChars) * 0.72)

        // Walk backward from newest message to preserve exact recent dialogue continuity
        var earliestIncludedIndex = messages.count
        for idx in stride(from: messages.count - 1, through: 0, by: -1) {
            let msg = messages[idx]
            guard msg.role == .user || msg.role == .assistant else { continue }

            var turnText = msg.content
            if !msg.attachments.isEmpty {
                let docBudget = max(600, (availableChars - usedChars) / 2)
                if let docBlock = fileProcessor.buildAttachmentPromptBlock(
                    attachments: msg.attachments,
                    query: latestQuery,
                    maxCharacterBudget: docBudget
                ) {
                    turnText = "\(docBlock)\n\nЗапрос пользователя:\n\(msg.content)"
                }
            }

            if idx == messages.count - 1 && usedChars + turnText.count > availableChars {
                let remaining = max(500, availableChars - usedChars)
                turnText = String(turnText.suffix(remaining))
            } else if usedChars + turnText.count > recentSceneLimitChars {
                break
            }

            usedChars += turnText.count
            selectedRecentTurns.append(PromptTurn(role: msg.role, content: turnText))
            earliestIncludedIndex = idx
        }

        selectedRecentTurns.reverse()

        // Inject Permanent Per-Conversation Memory (Core Canon + Contextual Micro-Details + Recalled Past Chapters!)
        var finalSystemPrompt = fullSystemPrompt
        let activeSceneContext = messages.suffix(4).map(\.content).joined(separator: " ")
        let factAndChapterBudget = max(650, availableChars - usedChars)

        if let deepMemoryBlock = buildConversationPermanentMemoryBlock(
            conversationID: conversationID,
            activeSceneText: activeSceneContext,
            earliestVerbatimSeq: earliestIncludedIndex,
            allMessages: messages,
            maxChars: factAndChapterBudget
        ) {
            finalSystemPrompt += "\n\n" + deepMemoryBlock
            usedChars += deepMemoryBlock.count
        } else if earliestIncludedIndex > 0 {
            let omittedSlice = Array(messages[0..<earliestIncludedIndex])
            let summaryBlock = buildOrUpdateRollingSummary(
                conversationID: conversationID,
                omittedMessages: omittedSlice,
                maxSummaryChars: max(450, availableChars - usedChars)
            )
            finalSystemPrompt += "\n\n" + summaryBlock
        }

        var turns = [PromptTurn(role: .system, content: finalSystemPrompt)]
        turns.append(contentsOf: selectedRecentTurns)
        return turns
    }

    /// Retrieves both Permanent Core Canon AND dozens of stem-matched Micro-Details + Past Chapters from 700+ pages!
    private func buildConversationPermanentMemoryBlock(
        conversationID: UUID,
        activeSceneText: String,
        earliestVerbatimSeq: Int,
        allMessages: [ChatMessage],
        maxChars: Int
    ) -> String? {
        let facts = (conversationID == activeConversationID && !activeConversationFacts.isEmpty)
            ? activeConversationFacts
            : ((try? db.fetchConversationFacts(for: conversationID)) ?? [])
        let chapters = (conversationID == activeConversationID && !activeConversationChapters.isEmpty)
            ? activeConversationChapters
            : ((try? db.fetchConversationChapters(for: conversationID)) ?? [])

        guard !facts.isEmpty || !chapters.isEmpty else { return nil }

        let sceneStems = Set(MorphologyStemmer.extractStems(from: activeSceneText, maxStems: 60))
        var lines: [String] = []
        var currentLen = 0

        func tryAppend(_ line: String) -> Bool {
            if currentLen + line.count + 2 > maxChars { return false }
            lines.append(line)
            currentLen += line.count + 1
            return true
        }

        _ = tryAppend("ВЕЧНАЯ ПАМЯТЬ И МЕЛКИЕ ДЕТАЛИ ЭТОГО ЧАТА (строго учитывай все детали, внешность, предметы, обещания и прошлые события):")

        // 1. Pinned Core Canon (Character sheets, core rules, opening premises) — kept crisp for fast TTFT
        let coreFacts = facts.filter { $0.isPinnedCore || $0.importance >= 9 }.prefix(14)
        var includedFactIDs = Set<UUID>()
        if !coreFacts.isEmpty {
            _ = tryAppend("[Базовый канон и персонажи]:")
            for f in coreFacts {
                if tryAppend("• [Стр. \(f.estimatedPageNumber)] \(f.detail)") {
                    includedFactIDs.insert(f.id)
                }
            }
        }

        // 2. Dynamic Micro-Fact Recall across ALL hundreds/thousands of stored facts
        var scoredMicroFacts: [(ConversationFact, Double)] = []
        for fact in facts where !includedFactIDs.contains(fact.id) {
            let overlap = fact.stemKeywords.reduce(0) { $0 + (sceneStems.contains($1) ? 1 : 0) }
            let subjectStem = MorphologyStemmer.stemSingleWord(fact.subject.lowercased())
            let subjectHit = sceneStems.contains(subjectStem) ? 2.5 : 0.0
            let outsideWindowBonus = fact.sourceSequenceIndex < earliestVerbatimSeq ? 1.5 : 0.2
            let score = Double(overlap) * 3.2 + subjectHit + Double(fact.importance) * 0.35 + outsideWindowBonus
            if overlap > 0 || subjectHit > 0 || (earliestVerbatimSeq > 0 && fact.importance >= 8) {
                scoredMicroFacts.append((fact, score))
            }
        }
        scoredMicroFacts.sort { $0.1 > $1.1 }

        let topMicroFacts = scoredMicroFacts.prefix(28).map(\.0).sorted { $0.sourceSequenceIndex < $1.sourceSequenceIndex }
        if !topMicroFacts.isEmpty {
            _ = tryAppend("[Вспомненные детали, предметы, отношения и мелочи по текущей сцене]:")
            for mf in topMicroFacts {
                if !tryAppend("• [Стр. \(mf.estimatedPageNumber), \(mf.subject)] \(mf.detail)") {
                    break
                }
            }
        }

        // 3. Episodic Chapter & Exact Scene Recall from omitted earlier pages
        if earliestVerbatimSeq > 0 && !chapters.isEmpty {
            let earlierChapters = chapters.filter { $0.endSequence < earliestVerbatimSeq }
            let scoredChapters = earlierChapters.map { chap -> (ConversationChapter, Int) in
                let hits = chap.stemKeywords.reduce(0) { $0 + (sceneStems.contains($1) ? 1 : 0) }
                return (chap, hits)
            }.sorted { $0.1 > $1.1 }

            let relevantChaps = scoredChapters.filter { $0.1 > 0 }.prefix(3).map(\.0)
            if !relevantChaps.isEmpty {
                _ = tryAppend("[Связанные прошлые сцены из истории чата]:")
                for chap in relevantChaps.sorted(by: { $0.chapterIndex < $1.chapterIndex }) {
                    let line = "• [Глава \(chap.chapterIndex + 1), стр. \(chap.startPage)–\(chap.endPage)]: \(chap.synopsis)"
                    if !tryAppend(line) { break }
                }
            }
        }

        return lines.count > 1 ? lines.joined(separator: "\n") : nil
    }

    private func buildOrUpdateRollingSummary(
        conversationID: UUID,
        omittedMessages: [ChatMessage],
        maxSummaryChars: Int
    ) -> String {
        guard !omittedMessages.isEmpty else { return "" }

        if let conv = conversations.first(where: { $0.id == conversationID }),
           let cached = conv.rollingSummary,
           conv.summarizedUpToSequence == omittedMessages.count,
           !cached.isEmpty {
            return String(cached.prefix(maxSummaryChars))
        }

        var lines: [String] = []
        lines.append("Сводка предыдущей истории этого диалога (\(omittedMessages.count) более ранних сообщений):")

        if let firstUser = omittedMessages.first(where: { $0.role == .user }) {
            let anchor = firstUser.content.replacingOccurrences(of: "\n", with: " ")
            lines.append("- Изначальная тема диалога: \(anchor.prefix(240))")
        }

        // Extract key user milestones & code/technical topics from omitted history
        let userTurns = omittedMessages.filter { $0.role == .user }
        let strideStep = max(1, userTurns.count / 5)
        for i in stride(from: 0, to: userTurns.count, by: strideStep) {
            let snippet = userTurns[i].content.replacingOccurrences(of: "\n", with: " ").prefix(160)
            lines.append("- Ранее обсуждалось: \(snippet)")
        }

        if let lastAssistant = omittedMessages.last(where: { $0.role == .assistant }) {
            let snippet = lastAssistant.content.replacingOccurrences(of: "\n", with: " ").prefix(220)
            lines.append("- Последний зафиксированный вывод до текущей ветки: \(snippet)")
        }

        let summary = String(lines.joined(separator: "\n").prefix(maxSummaryChars))

        if var conv = conversations.first(where: { $0.id == conversationID }) {
            conv.rollingSummary = summary
            conv.summarizedUpToSequence = omittedMessages.count
            try? db.saveConversation(conv)
            if let idx = conversations.firstIndex(where: { $0.id == conversationID }) {
                conversations[idx] = conv
            }
        }
        return summary
    }

    // MARK: - Conversation Export (Markdown & JSON — Section 12 & 13)

    public func exportConversationAsMarkdown(id: UUID) throws -> String {
        guard let conv = try db.fetchConversation(id: id) else {
            throw NovaSeekError.databaseError("Диалог не найден.")
        }
        let msgs = try db.fetchMessages(for: id)
        let formatter = ISO8601DateFormatter()

        var md = "# \(conv.title)\n\n"
        md += "_Экспортировано из NovaSeek • \(formatter.string(from: Date()))_\n\n---\n\n"

        for msg in msgs {
            let roleTitle: String
            switch msg.role {
            case .user: roleTitle = "Пользователь"
            case .assistant: roleTitle = "NovaSeek"
            case .system: roleTitle = "Система"
            }
            md += "## \(roleTitle)\n\n"
            if let think = msg.reasoningContent, !think.isEmpty {
                md += "<details><summary>Ход рассуждений</summary>\n\n\(think)\n\n</details>\n\n"
            }
            md += "\(msg.content)\n\n"
            if !msg.citations.isEmpty {
                md += "**Источники:**\n"
                for c in msg.citations {
                    md += "- [\(c.index)] [\(c.title)](\(c.url.absoluteString))\n"
                }
                md += "\n"
            }
            md += "---\n\n"
        }
        return md
    }

    public func exportConversationAsJSON(id: UUID) throws -> Data {
        guard let conv = try db.fetchConversation(id: id) else {
            throw NovaSeekError.databaseError("Диалог не найден.")
        }
        let msgs = try db.fetchMessages(for: id)
        struct ExportBundle: Codable {
            let conversation: Conversation
            let messages: [ChatMessage]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(ExportBundle(conversation: conv, messages: msgs))
    }
}
