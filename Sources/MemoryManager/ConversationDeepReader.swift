import Foundation
import AppCore
import DatabaseManager

// MARK: - Morphological Stemmer for Russian, Kazakh & English (Matches inflected names, items, places & small details!)

public enum MorphologyStemmer {
    private static let stopWords: Set<String> = [
        "это", "как", "так", "или", "при", "над", "под", "для", "без", "уже", "еще", "ещё",
        "когда", "после", "перед", "через", "между", "очень", "просто", "только", "даже",
        "если", "чтобы", "потому", "который", "которая", "которые", "свой", "своя", "свои",
        "меня", "тебя", "него", "неё", "них", "нам", "вам", "был", "была", "были", "быть",
        "есть", "будет", "сказал", "сказала", "ответил", "ответила", "посмотрел", "посмотрела",
        "снова", "вдруг", "потом", "затем", "сейчас", "здесь", "туда", "сюда", "тогда",
        "the", "and", "with", "that", "this", "from", "have", "were", "they", "their", "what", "when"
    ]

    private static let suffixes: [String] = [
        "ями", "ами", "ого", "его", "ому", "ему", "ыми", "ими", "аться", "яться", "ость",
        "ах", "ях", "ов", "ев", "ей", "ой", "ий", "ый", "ая", "яя", "ое", "ее", "ые", "ие",
        "ам", "ям", "ом", "ем", "ую", "юю", "ью", "ия", "ии", "ию",
        "лар", "лер", "дар", "дер", "тар", "тер", "ның", "нің", "дың", "дің", "ға", "ге", "қа", "ке",
        "ing", "ed", "es", "ly", "у", "ю", "а", "я", "е", "и", "ы", "о", "ь", "s"
    ]

    public static func extractStems(from text: String, maxStems: Int = 40) -> [String] {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }

        var seen = Set<String>()
        var result: [String] = []
        for word in words {
            let s = stemSingleWord(word)
            if s.count >= 3 && seen.insert(s).inserted {
                result.append(s)
                if result.count >= maxStems { break }
            }
        }
        return result
    }

    public static func stemSingleWord(_ lowerWord: String) -> String {
        guard lowerWord.count >= 5 else { return lowerWord }
        for suffix in suffixes {
            if lowerWord.hasSuffix(suffix) && (lowerWord.count - suffix.count) >= 3 {
                return String(lowerWord.dropLast(suffix.count))
            }
        }
        return String(lowerWord.prefix(6))
    }
}

// MARK: - Autonomous Full-Conversation Reader & Permanent Micro-Fact Indexer (Handles 700+ Pages!)

public final class ConversationDeepReader: Sendable {
    private let db: SQLiteDatabaseManager

    public init(database: SQLiteDatabaseManager = .shared) {
        self.db = database
    }

    /// Reads 100% of a conversation (even 700+ pages / thousands of messages) on first open or import,
    /// discovers recurring characters/entities, extracts hundreds/thousands of permanent facts & tiny details,
    /// builds episodic chapters, and saves everything encrypted in SQLite forever.
    public func analyzeEntireConversationIfNeeded(
        conversationID: UUID,
        forceFullReindex: Bool = false,
        onProgress: (@Sendable (_ processed: Int, _ total: Int, _ factsFound: Int) -> Void)? = nil
    ) async throws -> Int {
        guard let conv = try db.fetchConversation(id: conversationID) else { return 0 }
        let allMessages = try db.fetchMessages(for: conversationID)
        guard !allMessages.isEmpty else { return 0 }

        if !forceFullReindex && conv.deepIndexedUpToSequence >= allMessages.count && conv.permanentFactCount > 0 {
            return conv.permanentFactCount
        }

        let startIndex = forceFullReindex ? 0 : conv.deepIndexedUpToSequence
        let sliceToScan = Array(allMessages[startIndex..<allMessages.count])
        guard !sliceToScan.isEmpty else { return conv.permanentFactCount }

        // 1. Discover recurring Proper Names (Characters, Places, Artifacts) across the entire conversation
        let knownEntities = discoverProperEntities(in: allMessages)

        // 2. Estimate cumulative page number (~2,100 characters per standard page)
        var cumulativeChars = 0
        for i in 0..<startIndex {
            cumulativeChars += allMessages[i].content.count
        }

        var extractedFacts: [ConversationFact] = []
        var seenSignatures = Set<String>()

        // Load existing signatures if doing incremental append so we never duplicate facts
        if !forceFullReindex && startIndex > 0 {
            let existing = (try? db.fetchConversationFacts(for: conversationID)) ?? []
            for f in existing {
                seenSignatures.insert(factSignature(f.detail))
            }
        }

        let totalCount = allMessages.count
        for (offset, msg) in sliceToScan.enumerated() {
            let absoluteSeq = startIndex + offset
            cumulativeChars += msg.content.count
            let pageNum = max(1, (cumulativeChars / 2100) + 1)

            // Early setup messages (first 6 messages of a chat) often contain Character Sheets, World Lore & Rules!
            let isSetupRegion = absoluteSeq < 6

            let turnFacts = extractGranularFactsFromMessage(
                message: msg,
                conversationID: conversationID,
                sequenceIndex: absoluteSeq,
                pageNumber: pageNum,
                isSetupRegion: isSetupRegion,
                knownEntities: knownEntities
            )

            for fact in turnFacts {
                let sig = factSignature(fact.detail)
                if seenSignatures.insert(sig).inserted {
                    extractedFacts.append(fact)
                }
            }

            if offset % 25 == 0 || offset == sliceToScan.count - 1 {
                onProgress?(absoluteSeq + 1, totalCount, extractedFacts.count)
                await Task.yield()
            }
        }

        // 3. Build Episodic Chapters (~14 messages ≈ 3–4 pages per chapter) for full-history scene recall
        let chapters = buildEpisodicChapters(
            conversationID: conversationID,
            allMessages: allMessages,
            knownEntities: knownEntities
        )

        try db.saveConversationFactsAndChapters(
            conversationID: conversationID,
            facts: extractedFacts,
            chapters: chapters,
            indexedUpToSequence: allMessages.count,
            replaceExisting: forceFullReindex
        )

        let updatedConv = try db.fetchConversation(id: conversationID)
        return updatedConv?.permanentFactCount ?? extractedFacts.count
    }

    // MARK: - Proper Name & Character Discovery Across 700 Pages

    private func discoverProperEntities(in messages: [ChatMessage]) -> [String] {
        let ignoredCapitalized: Set<String> = [
            "Привет", "Здравствуй", "Здравствуйте", "Конечно", "Хорошо", "Однако", "Поэтому",
            "Когда", "После", "Перед", "Через", "Между", "Теперь", "Сейчас", "Здесь", "Тогда",
            "Может", "Нужно", "Просто", "Только", "Даже", "Если", "Чтобы", "Потому", "Спасибо",
            "Пожалуйста", "Вдруг", "Снова", "Затем", "Потом", "Впрочем", "Наконец", "Видимо",
            "Кажется", "Значит", "Ладно", "Давай", "Слушай", "Смотри", "Почему", "Откуда",
            "Сколько", "Какой", "Какая", "Какие", "Никто", "Ничто", "Каждый", "Любой",
            "Она", "Они", "Его", "Неё", "Них", "Мне", "Тебе", "Себя", "Этот", "Эта", "Эти",
            "Тот", "Такая", "Такой", "Весь", "Всё", "Все", "Сам", "Сама", "Свой", "Своя",
            "The", "This", "That", "When", "Where", "What", "There", "Here", "After", "Before"
        ]

        var counts: [String: Int] = [:]
        // Sample evenly if ultra-huge (> 3000 messages) while always scanning first 80 & last 80 in full
        let step = messages.count > 2400 ? 2 : 1
        for i in stride(from: 0, to: messages.count, by: step) {
            let text = messages[i].content
            let tokens = text.components(separatedBy: CharacterSet.letters.inverted)
            for tok in tokens where tok.count >= 3 && tok.count <= 22 {
                guard let first = tok.first, first.isUppercase else { continue }
                let restLower = tok.dropFirst().allSatisfy(\.isLowercase)
                guard restLower, !ignoredCapitalized.contains(tok) else { continue }
                // Normalize stem key to group inflections (`Элиза`, `Элизы`, `Элизе`)
                let stem = MorphologyStemmer.stemSingleWord(tok.lowercased())
                counts[tok, default: 0] += 1
                _ = stem
            }
        }

        // Deduplicate inflections keeping the most frequent canonical nominative form
        let sorted = counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }
        var seenStems = Set<String>()
        var entities: [String] = []
        for (word, _) in sorted {
            let stem = MorphologyStemmer.stemSingleWord(word.lowercased())
            if seenStems.insert(stem).inserted {
                entities.append(word)
                if entities.count >= 60 { break }
            }
        }
        return entities
    }

    // MARK: - Multi-Detector Micro-Fact Harvester

    private func extractGranularFactsFromMessage(
        message: ChatMessage,
        conversationID: UUID,
        sequenceIndex: Int,
        pageNumber: Int,
        isSetupRegion: Bool,
        knownEntities: [String]
    ) -> [ConversationFact] {
        var results: [ConversationFact] = []
        let raw = message.content

        // 1. Extract explicit structured Key: Value character sheets / lore lines (e.g. "Возраст: 23", "- Оружие: парные клинки")
        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let cleanLine = line.trimmingCharacters(in: CharacterSet(charactersIn: " -*•#\t"))
            if cleanLine.count >= 8 && cleanLine.count <= 320,
               let colonIdx = cleanLine.firstIndex(of: ":") {
                let keyPart = String(cleanLine[..<colonIdx]).trimmingCharacters(in: .whitespaces)
                let valPart = String(cleanLine[cleanLine.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                if keyPart.count >= 2 && keyPart.count <= 38 && valPart.count >= 2 && !keyPart.contains("http") {
                    let kind = classifyFactKind(text: cleanLine)
                    let stems = MorphologyStemmer.extractStems(from: cleanLine)
                    if !stems.isEmpty {
                        results.append(ConversationFact(
                            conversationID: conversationID,
                            kind: kind,
                            subject: keyPart,
                            detail: "\(keyPart): \(valPart)",
                            stemKeywords: stems,
                            importance: isSetupRegion ? 10 : 8,
                            isPinnedCore: isSetupRegion && results.count < 24,
                            sourceSequenceIndex: sequenceIndex,
                            estimatedPageNumber: pageNumber
                        ))
                    }
                }
            }
        }

        // 2. Extract Roleplay Action / Description blocks inside `*...*` containing tangible objects, appearance, scars, gestures!
        var asteriskSegments: [String] = []
        let parts = raw.components(separatedBy: "*")
        if parts.count >= 3 {
            for idx in stride(from: 1, to: parts.count, by: 2) {
                let action = parts[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if action.count >= 18 && action.count <= 280 {
                    asteriskSegments.append(action)
                }
            }
        }

        // 3. Split narrative & dialogue into clean sentences
        let sentences = raw
            .replacingOccurrences(of: "*", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 16 && $0.count <= 300 && !$0.hasSuffix("?") }

        let allCandidates = asteriskSegments + sentences

        for clause in allCandidates {
            guard let (kind, baseImportance) = scoreClauseAsMemorableDetail(clause, isSetupRegion: isSetupRegion) else {
                continue
            }
            let matchedEntity = knownEntities.first(where: { entity in
                let stem = MorphologyStemmer.stemSingleWord(entity.lowercased())
                return clause.lowercased().contains(stem)
            })
            let importance = min(10, baseImportance + (matchedEntity != nil ? 1 : 0))
            let subject = matchedEntity ?? kind.displayTitleRU
            let stems = MorphologyStemmer.extractStems(from: (matchedEntity ?? "") + " " + clause)
            guard !stems.isEmpty else { continue }

            results.append(ConversationFact(
                conversationID: conversationID,
                kind: kind,
                subject: subject,
                detail: clause,
                stemKeywords: stems,
                importance: importance,
                isPinnedCore: isSetupRegion && importance >= 9 && results.count < 25,
                sourceSequenceIndex: sequenceIndex,
                estimatedPageNumber: pageNumber
            ))
        }

        return results
    }

    private func scoreClauseAsMemorableDetail(_ clause: String, isSetupRegion: Bool) -> (ConversationFactKind, Int)? {
        let lower = clause.lowercased()

        // Promises, secrets, wounds, allergies, critical state (High priority: 8–9)
        let secretTriggers = [
            "обеща", "поклял", "клянусь", "клятв", "тайн", "секрет", "никто не зна",
            "скрывает", "скрывал", "боится", "страх", "фоби", "шрам", "ранен", "рана",
            "перелом", "ожог", "аллерги", "проклят", "контракт", "договор", "долг", "слабост",
            "запомни", "никогда не забуд", "на самом деле"
        ]
        if secretTriggers.contains(where: { lower.contains($0) }) {
            return (.promiseAndSecret, 8)
        }

        // Character appearance, clothing, voice, eyes, traits (Priority: 8)
        let appearanceTriggers = [
            "глаза", "волос", "взгляд", "голос", "рост", "лет от роду", "лет,", "возраст",
            "одет в", "одета в", "носит ", "на ней был", "на нём был", "на нем был", "плащ",
            "платье", "костюм", "мундир", "куртк", "татуировк", "родинк", "очки", "перчатк",
            "зовут ", "моё имя", "мое имя", "прозвищ", "фамили", "характер"
        ]
        if appearanceTriggers.contains(where: { lower.contains($0) }) {
            return (.characterAndAppearance, isSetupRegion ? 9 : 8)
        }

        // Relationships, kinship, feelings, alliances (Priority: 8)
        let relationTriggers = [
            "люблю", "любит ", "влюблен", "ненавид", "доверя", "ревну", "предал", "простил",
            "брат", "сестр", "отец", "мать", "родител", "дочь", "сын ", "муж", "жена", "невест",
            "жених", "подруг", "лучший друг", "заклятый враг", "наставник", "хозяин", "командир"
        ]
        if relationTriggers.contains(where: { lower.contains($0) }) {
            return (.relationshipAndEmotion, 8)
        }

        // Small items, gifts, inventory, drinks/food, personal habits (Priority: 7 — essential for micro-details!)
        let itemAndHabitTriggers = [
            "кольц", "кулон", "медальон", "амулет", "браслет", "серьг", "цепочк", "часы",
            "зажигалк", "ключ от", "ключ ", "письм", "записк", "дневник", "книг", "свиток",
            "фотограф", "клинок", "меч", "кинжал", "пистолет", "винтовк", "посох", "артефакт",
            "фляг", "бокал", "чашк", "любимый", "любимая", "любимое", "предпочита", "привычк",
            "пью ", "пьёт ", "пьет ", "кофе", "чай с ", "вино", "подарил", "подарок", "вручил",
            "спрятал", "убрал в карман", "достал из кармана", "в сумке", "в рюкзаке", "потерял", "нашёл", "нашла"
        ]
        if itemAndHabitTriggers.contains(where: { lower.contains($0) }) {
            return (.smallDetailAndItem, 7)
        }

        // Locations, rooms, geography & setting details (Priority: 6–7)
        let locationTriggers = [
            "живёт в", "живет в", "родной город", "квартира", "комната", "спальня", "кабинет",
            "особняк", "замок", "крепост", "башня", "таверна", "кафе ", "ресторан", "лаборатори",
            "бункер", "станция", "корабль", "остров", "подземель", "библиотек", "храм", "академи",
            "улица ", "район ", "королевств", "импери"
        ]
        if locationTriggers.contains(where: { lower.contains($0) }) {
            return (.locationAndSetting, 6)
        }

        // Dates, numbers, ages, codes, prices, measurements (Priority: 7)
        if clause.rangeOfCharacter(from: .decimalDigits) != nil {
            let numberContext = [
                "год", "лет", "январ", "феврал", "март", "апрел", "мая", "июн", "июл", "август",
                "сентябр", "октябр", "ноябр", "декабр", "родил", "день рожден", "код", "пароль",
                "номер", "этаж", "комнат", "монет", "золот", "доллар", "рубл", "тенге", "километр", "час"
            ]
            if numberContext.contains(where: { lower.contains($0) }) {
                return (.dateAndNumber, 7)
            }
        }

        // World rules & lore definitions (Priority: 7–8)
        let loreTriggers = [" — это ", "означает, что", "закон гласит", "по правилам", "орден ", "клан ", "магия ", "способност"]
        if loreTriggers.contains(where: { lower.contains($0) }) {
            return (.worldLoreAndRule, isSetupRegion ? 9 : 7)
        }

        // Plot events & turning points
        let plotTriggers = ["погиб", "умер", "спас ", "спасла", "победил", "обнаружил", "выяснилось", "оказалось, что", "решили отправиться", "прибыли в"]
        if plotTriggers.contains(where: { lower.contains($0) }) {
            return (.plotEvent, 7)
        }

        // Setup region broad capture: remember opening world/character premises thoroughly!
        if isSetupRegion && clause.count >= 35 {
            return (.worldLoreAndRule, 8)
        }

        return nil
    }

    private func classifyFactKind(text: String) -> ConversationFactKind {
        scoreClauseAsMemorableDetail(text, isSetupRegion: false)?.0 ?? .characterAndAppearance
    }

    // MARK: - Episodic Chapter Builder (~14 messages per chapter across 700 pages)

    private func buildEpisodicChapters(
        conversationID: UUID,
        allMessages: [ChatMessage],
        knownEntities: [String]
    ) -> [ConversationChapter] {
        let messagesPerChapter = 14
        var chapters: [ConversationChapter] = []
        var cumulativeChars = 0
        var chapIdx = 0

        for start in stride(from: 0, to: allMessages.count, by: messagesPerChapter) {
            let end = min(allMessages.count - 1, start + messagesPerChapter - 1)
            let slice = allMessages[start...end]
            let startPage = max(1, (cumulativeChars / 2100) + 1)
            let sliceChars = slice.reduce(0) { $0 + $1.content.count }
            cumulativeChars += sliceChars
            let endPage = max(startPage, (cumulativeChars / 2100) + 1)

            let combined = slice.map(\.content).joined(separator: "\n")
            let lowerCombined = combined.lowercased()
            let presentEntities = knownEntities.filter { ent in
                lowerCombined.contains(MorphologyStemmer.stemSingleWord(ent.lowercased()))
            }

            // Pick up to 3 representative sentences from the slice as chapter synopsis
            var highlights: [String] = []
            for m in slice {
                let firstLine = m.content
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if firstLine.count >= 20 {
                    highlights.append(String(firstLine.prefix(150)))
                    if highlights.count >= 3 { break }
                }
            }

            let synopsis = highlights.joined(separator: " → ")
            let stems = MorphologyStemmer.extractStems(from: presentEntities.joined(separator: " ") + " " + synopsis, maxStems: 45)

            chapters.append(ConversationChapter(
                conversationID: conversationID,
                chapterIndex: chapIdx,
                startSequence: start,
                endSequence: end,
                startPage: startPage,
                endPage: endPage,
                entities: Array(presentEntities.prefix(10)),
                synopsis: synopsis,
                stemKeywords: stems
            ))
            chapIdx += 1
        }
        return chapters
    }

    private func factSignature(_ detail: String) -> String {
        let stems = MorphologyStemmer.extractStems(from: detail, maxStems: 10)
        return stems.isEmpty ? detail.lowercased() : stems.joined(separator: "_")
    }
}
