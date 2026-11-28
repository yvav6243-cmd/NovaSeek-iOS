import Foundation
import Combine
import AppCore
import DatabaseManager

/// Local long-term AI Memory system (Section 11).
/// Stores user facts, preferences, projects, and key takeaways in SQLite, completely independent of the LLM context window.
@MainActor
public final class AIMemoryStore: ObservableObject {
    private let db: SQLiteDatabaseManager

    @Published public private(set) var memories: [MemoryItem] = []

    public init(database: SQLiteDatabaseManager = .shared) {
        self.db = database
        reload()
    }

    public func reload() {
        memories = (try? db.fetchMemories()) ?? []
    }

    public func addMemory(
        category: MemoryCategory,
        content: String,
        isPinned: Bool = false,
        sourceConversationID: UUID? = nil
    ) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Deduplicate semantically identical facts
        let normalizedNew = trimmed.lowercased()
        if memories.contains(where: { $0.content.lowercased() == normalizedNew }) {
            return
        }

        let item = MemoryItem(
            category: category,
            content: trimmed,
            keywords: Self.extractKeywords(from: trimmed),
            sourceConversationID: sourceConversationID,
            isEnabled: true,
            isPinned: isPinned
        )
        try? db.saveMemory(item)
        reload()
    }

    public func updateMemory(_ item: MemoryItem) {
        var updated = item
        updated.keywords = Self.extractKeywords(from: item.content)
        updated.updatedAt = Date()
        try? db.saveMemory(updated)
        reload()
    }

    public func toggleEnabled(_ item: MemoryItem) {
        var copy = item
        copy.isEnabled.toggle()
        updateMemory(copy)
    }

    public func togglePinned(_ item: MemoryItem) {
        var copy = item
        copy.isPinned.toggle()
        updateMemory(copy)
    }

    public func deleteMemory(id: UUID) {
        try? db.deleteMemory(id: id)
        reload()
    }

    public func searchMemories(query: String) -> [MemoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return memories }
        return memories.filter {
            $0.content.lowercased().contains(q) ||
            $0.keywords.contains(where: { $0.contains(q) })
        }
    }

    /// Selects only pinned and contextually relevant memories so we enrich personalization without overflowing the model's context window.
    public func retrieveRelevantMemories(for prompt: String, maxItems: Int = 8) -> [MemoryItem] {
        let active = memories.filter(\.isEnabled)
        guard !active.isEmpty else { return [] }

        let promptTokens = Set(Self.extractKeywords(from: prompt))
        var scored: [(MemoryItem, Double)] = []

        for item in active {
            var score = 0.0
            if item.isPinned {
                score += 10.0
            }
            if item.category == .userProfile || item.category == .communicationStyle {
                score += 3.5
            }
            let itemTokens = Set(item.keywords)
            let overlap = promptTokens.intersection(itemTokens).count
            score += Double(overlap) * 2.5

            if score > 0 {
                scored.append((item, score))
            }
        }

        scored.sort { lhs, rhs in
            if abs(lhs.1 - rhs.1) > 0.01 { return lhs.1 > rhs.1 }
            return lhs.0.updatedAt > rhs.0.updatedAt
        }

        return Array(scored.prefix(maxItems).map(\.0))
    }

    /// Formats relevant memories into a compact system-prompt block.
    public func buildMemoryPromptSection(for prompt: String, maxItems: Int = 8) -> String? {
        let selected = retrieveRelevantMemories(for: prompt, maxItems: maxItems)
        guard !selected.isEmpty else { return nil }
        let bullets = selected.map { "- [\($0.category.rawValue)] \($0.content)" }.joined(separator: "\n")
        return """
        Долговременная локальная память о пользователе (учитывай естественно, не цитируя дословно без необходимости):
        \(bullets)
        """
    }

    /// Local zero-latency fact extractor supporting Russian, Kazakh, and English user statements.
    public func inspectUserMessageAndAutoSave(_ message: String, conversationID: UUID) {
        let lines = message
            .components(separatedBy: CharacterSet(charactersIn: "\n.!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 6 && $0.count <= 260 }

        let patterns: [(prefixes: [String], category: MemoryCategory, pin: Bool)] = [
            (["запомни:", "запомни, что", "важно запомнить:", "есіңде сақта:", "remember that", "remember:"], .importantFact, true),
            (["меня зовут ", "моё имя ", "мое имя ", "менің атым ", "my name is ", "я живу в ", "я из города "], .userProfile, true),
            (["я работаю ", "моя профессия", "я разработчик", "я пишу на ", "мой стек", "i work as ", "my tech stack"], .technicalStack, false),
            (["я предпочитаю ", "мне нравится когда ", "отвечай мне ", "не используй ", "i prefer ", "always reply "], .preference, false),
            (["мой проект ", "мы делаем проект ", "наш продукт ", "i am building ", "working on project "], .project, false)
        ]

        for sentence in lines {
            let lower = sentence.lowercased()
            // Skip questions
            if lower.hasPrefix("как ") || lower.hasPrefix("почему ") || lower.hasPrefix("что ") || lower.hasSuffix("?") {
                continue
            }
            for rule in patterns {
                if rule.prefixes.contains(where: { lower.hasPrefix($0) || lower.contains($0) }) {
                    addMemory(
                        category: rule.category,
                        content: sentence,
                        isPinned: rule.pin,
                        sourceConversationID: conversationID
                    )
                    break
                }
            }
        }
    }

    public static func extractKeywords(from text: String) -> [String] {
        let stopWords: Set<String> = [
            "это", "как", "так", "и", "в", "над", "к", "до", "не", "на", "но", "за", "то", "с", "ли",
            "а", "во", "от", "со", "для", "о", "же", "ну", "вы", "бы", "что", "кто", "он", "она", "я",
            "мне", "мой", "моя", "мои", "the", "and", "for", "with", "that", "this", "from", "have",
            "мен", "сен", "бұл", "және", "үшін", "менде"
        ]
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
    }
}
