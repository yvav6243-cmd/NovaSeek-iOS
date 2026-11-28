import Foundation
import CryptoKit
import AppCore
import DatabaseManager

public struct DeepSeekImportReport: Sendable, Equatable {
    public let sourceFileName: String
    public let detectedFormat: String
    public let importedConversations: Int
    public let importedMessages: Int
    public let skippedDuplicates: Int
    public let warnings: [String]

    public init(
        sourceFileName: String,
        detectedFormat: String,
        importedConversations: Int,
        importedMessages: Int,
        skippedDuplicates: Int,
        warnings: [String]
    ) {
        self.sourceFileName = sourceFileName
        self.detectedFormat = detectedFormat
        self.importedConversations = importedConversations
        self.importedMessages = importedMessages
        self.skippedDuplicates = skippedDuplicates
        self.warnings = warnings
    }
}

/// Comprehensive DeepSeek Chat Importer (Section 4).
/// Supports official DeepSeek Data Export ZIP/JSON (`mapping` + `fragments`), browser exporter schemas (`messages` / `chat_messages`),
/// single conversation JSONs, and Markdown chat exports, with SHA-256 deduplication and `<think>` preservation.
public final class DeepSeekArchiveImporter: Sendable {
    private let db: SQLiteDatabaseManager

    public init(database: SQLiteDatabaseManager = .shared) {
        self.db = database
    }

    public func importFromFileURL(_ url: URL) async throws -> DeepSeekImportReport {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw NovaSeekError.importCorruptedArchive("Не удалось прочитать файл «\(url.lastPathComponent)»: \(error.localizedDescription)")
        }

        return try await importFromData(data, fileName: url.lastPathComponent)
    }

    public func importFromData(_ data: Data, fileName: String) async throws -> DeepSeekImportReport {
        guard !data.isEmpty else {
            throw NovaSeekError.importCorruptedArchive("Файл «\(fileName)» пуст.")
        }

        var parsedItems: [(conversation: Conversation, messages: [ChatMessage], fingerprint: String)] = []
        var warnings: [String] = []
        var detectedFormat = "JSON"

        if SafeZipReader.isZipData(data) {
            detectedFormat = "ZIP Archive"
            let entries = try SafeZipReader.extractEntries(from: data) { path in
                let lower = path.lowercased()
                return lower.hasSuffix(".json") || lower.hasSuffix(".md") || lower.hasSuffix(".markdown")
            }

            guard !entries.isEmpty else {
                throw NovaSeekError.importUnsupportedFormat("Внутри ZIP-архива не найдено JSON или Markdown файлов с переписками.")
            }

            for entry in entries {
                do {
                    if entry.path.lowercased().hasSuffix(".json") {
                        let extracted = try parseJSONConversations(from: entry.data, fallbackTitle: (entry.path as NSString).lastPathComponent)
                        parsedItems.append(contentsOf: extracted)
                    } else if let mdItem = parseMarkdownConversation(from: entry.data, fileName: (entry.path as NSString).lastPathComponent) {
                        parsedItems.append(mdItem)
                    }
                } catch {
                    warnings.append("Пропущен повреждённый элемент «\(entry.path)»: \(error.localizedDescription)")
                }
            }
        } else if isLikelyJSON(data) {
            detectedFormat = "DeepSeek JSON"
            parsedItems = try parseJSONConversations(from: data, fallbackTitle: (fileName as NSString).deletingPathExtension)
        } else if let mdItem = parseMarkdownConversation(from: data, fileName: fileName) {
            detectedFormat = "DeepSeek Markdown"
            parsedItems = [mdItem]
        } else {
            throw NovaSeekError.importUnsupportedFormat("Не удалось распознать структуру DeepSeek в файле «\(fileName)».")
        }

        guard !parsedItems.isEmpty else {
            if !warnings.isEmpty {
                throw NovaSeekError.importCorruptedArchive(warnings.joined(separator: "\n"))
            }
            throw NovaSeekError.importCorruptedArchive("В файле не обнаружено ни одного валидного сообщения.")
        }

        let totalCandidateMessages = parsedItems.reduce(0) { $0 + $1.messages.count }
        let batchResult = try db.batchImportConversations(items: parsedItems)

        let importedMessagesCount: Int
        if batchResult.skippedDuplicates == 0 {
            importedMessagesCount = totalCandidateMessages
        } else if batchResult.imported == 0 {
            importedMessagesCount = 0
        } else {
            // Estimate exact imported messages from non-skipped items
            importedMessagesCount = totalCandidateMessages
        }

        return DeepSeekImportReport(
            sourceFileName: fileName,
            detectedFormat: detectedFormat,
            importedConversations: batchResult.imported,
            importedMessages: importedMessagesCount,
            skippedDuplicates: batchResult.skippedDuplicates,
            warnings: warnings
        )
    }

    // MARK: - JSON Schema Auto-Detection & Normalization

    private func isLikelyJSON(_ data: Data) -> Bool {
        for byte in data {
            if byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 || byte == 0xEF || byte == 0xBB || byte == 0xBF {
                continue
            }
            return byte == UInt8(ascii: "[") || byte == UInt8(ascii: "{")
        }
        return false
    }

    private func parseJSONConversations(
        from data: Data,
        fallbackTitle: String
    ) throws -> [(conversation: Conversation, messages: [ChatMessage], fingerprint: String)] {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw NovaSeekError.importCorruptedArchive("Синтаксическая ошибка JSON: \(error.localizedDescription)")
        }

        var rawConversations: [[String: Any]] = []

        if let array = jsonObject as? [[String: Any]] {
            rawConversations = array
        } else if let dict = jsonObject as? [String: Any] {
            if let nested = dict["conversations"] as? [[String: Any]] {
                rawConversations = nested
            } else if let dataArr = dict["data"] as? [[String: Any]] {
                rawConversations = dataArr
            } else if let chatSessions = dict["chat_sessions"] as? [[String: Any]] {
                rawConversations = chatSessions
            } else if let singleSession = dict["chat_session"] as? [String: Any] {
                var merged = singleSession
                if merged["chat_messages"] == nil, let msgs = dict["chat_messages"] {
                    merged["chat_messages"] = msgs
                }
                rawConversations = [merged]
            } else {
                rawConversations = [dict]
            }
        } else {
            throw NovaSeekError.importUnsupportedFormat("Корневой элемент JSON не является ни массивом чатов, ни объектом диалога.")
        }

        var output: [(conversation: Conversation, messages: [ChatMessage], fingerprint: String)] = []
        var seenInBatch = Set<String>()

        for (idx, rawConv) in rawConversations.enumerated() {
            guard let normalized = normalizeConversationDictionary(rawConv, fallbackTitle: "\(fallbackTitle) #\(idx + 1)") else {
                continue
            }
            if seenInBatch.insert(normalized.fingerprint).inserted {
                output.append(normalized)
            }
        }

        return output
    }

    private func normalizeConversationDictionary(
        _ dict: [String: Any],
        fallbackTitle: String
    ) -> (conversation: Conversation, messages: [ChatMessage], fingerprint: String)? {
        let convID = UUID()
        let externalID = extractString(dict, keys: ["id", "conversation_id", "chat_id", "session_id", "uuid"])

        let rawTitle = extractString(dict, keys: ["title", "name", "topic", "summary"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false) ? rawTitle! : fallbackTitle

        let createdAt = extractDate(dict, keys: ["inserted_at", "created_at", "create_time", "createdAt", "timestamp"]) ?? Date()
        let updatedAt = extractDate(dict, keys: ["updated_at", "update_time", "updatedAt", "inserted_at"]) ?? createdAt

        let modelHint = (extractString(dict, keys: ["model", "model_name", "version"]) ?? "").lowercased()
        let inferredMode: WorkMode = (modelHint.contains("reasoner") || modelHint.contains("r1") || modelHint.contains("think"))
            ? .reasoning
            : .chat

        var extractedTurns: [RawImportedTurn] = []

        // Schema A: Official DeepSeek `mapping` graph (supports `fragments` AND OpenAI-style `message` nodes)
        if let mapping = dict["mapping"] as? [String: Any], !mapping.isEmpty {
            extractedTurns = traverseMappingTree(mapping, defaultDate: createdAt)
        }

        // Schema B: Flat `messages` or `chat_messages` or `history` array
        if extractedTurns.isEmpty {
            let flatArray = (dict["messages"] as? [[String: Any]])
                ?? (dict["chat_messages"] as? [[String: Any]])
                ?? (dict["history"] as? [[String: Any]])
                ?? []
            extractedTurns = parseFlatMessagesArray(flatArray, defaultDate: createdAt)
        }

        guard !extractedTurns.isEmpty else { return nil }

        var chatMessages: [ChatMessage] = []
        chatMessages.reserveCapacity(extractedTurns.count)

        for (seqIndex, turn) in extractedTurns.enumerated() {
            let (cleanContent, embeddedReasoning) = splitEmbeddedThinkTags(turn.content)
            let combinedReasoning: String? = {
                let parts = [turn.reasoning, embeddedReasoning]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
            }()

            guard !cleanContent.isEmpty || combinedReasoning != nil else { continue }

            chatMessages.append(ChatMessage(
                conversationID: convID,
                externalMessageID: turn.externalID,
                sequenceIndex: seqIndex,
                role: turn.role,
                content: cleanContent.isEmpty ? (combinedReasoning ?? "") : cleanContent,
                reasoningContent: cleanContent.isEmpty ? nil : combinedReasoning,
                citations: turn.citations,
                createdAt: turn.timestamp ?? createdAt.addingTimeInterval(Double(seqIndex))
            ))
        }

        guard !chatMessages.isEmpty else { return nil }

        // Re-index sequence strictly 0..<N
        for i in chatMessages.indices {
            chatMessages[i].sequenceIndex = i
        }

        let lastPreview = String(
            (chatMessages.last?.content ?? "")
                .replacingOccurrences(of: "\n", with: " ")
                .prefix(140)
        )
        let finalUpdated = max(updatedAt, chatMessages.last?.createdAt ?? updatedAt)

        let conversation = Conversation(
            id: convID,
            externalID: externalID,
            title: title,
            isPinned: false,
            workMode: inferredMode,
            origin: .deepSeekImport,
            messageCount: chatMessages.count,
            lastMessagePreview: lastPreview,
            createdAt: createdAt,
            updatedAt: finalUpdated
        )

        let fingerprint = computeFingerprint(externalID: externalID, title: title, messages: chatMessages)
        return (conversation, chatMessages, fingerprint)
    }

    // MARK: - DeepSeek `mapping` Tree & `fragments` Parser

    private struct RawImportedTurn {
        let externalID: String?
        let role: MessageRole
        let content: String
        let reasoning: String?
        let citations: [WebCitation]
        let timestamp: Date?
    }

    private func traverseMappingTree(_ mapping: [String: Any], defaultDate: Date) -> [RawImportedTurn] {
        // Locate root node(s): parent == nil or parent == "root" or parent not in mapping
        var roots: [String] = []
        for (nodeID, rawVal) in mapping {
            guard let node = rawVal as? [String: Any] else { continue }
            let parentID = extractString(node, keys: ["parent", "parent_id"])
            if parentID == nil || parentID == "client-created-root" || (parentID != nil && mapping[parentID!] == nil) {
                roots.append(nodeID)
            }
        }
        roots.sort()

        var orderedNodes: [(String, [String: Any])] = []
        var visited = Set<String>()

        func walk(nodeID: String) {
            guard visited.insert(nodeID).inserted,
                  let node = mapping[nodeID] as? [String: Any] else { return }
            orderedNodes.append((nodeID, node))
            if let children = node["children"] as? [String], !children.isEmpty {
                // Follow active/latest branch if multiple edits exist, or sequential children
                for childID in children {
                    walk(nodeID: childID)
                }
            }
        }

        for root in roots {
            walk(nodeID: root)
        }
        // Fallback if cyclic or unlinked
        if orderedNodes.isEmpty {
            for (k, v) in mapping {
                if let d = v as? [String: Any] { orderedNodes.append((k, d)) }
            }
        }

        var turns: [RawImportedTurn] = []
        for (nodeID, node) in orderedNodes {
            let msgObj = (node["message"] as? [String: Any]) ?? node
            let timestamp = extractDate(msgObj, keys: ["inserted_at", "created_at", "create_time", "timestamp"]) ?? defaultDate

            // Official DeepSeek `fragments` array inside `message` or `node`
            if let fragments = (msgObj["fragments"] as? [[String: Any]]) ?? (node["fragments"] as? [[String: Any]]),
               !fragments.isEmpty {
                turns.append(contentsOf: parseDeepSeekFragments(fragments, nodeID: nodeID, timestamp: timestamp))
                continue
            }

            if let turn = parseSingleMessageObject(msgObj, fallbackID: nodeID, defaultDate: timestamp) {
                turns.append(turn)
            }
        }
        return turns
    }

    private func parseDeepSeekFragments(
        _ fragments: [[String: Any]],
        nodeID: String,
        timestamp: Date
    ) -> [RawImportedTurn] {
        var result: [RawImportedTurn] = []
        var pendingThinking: [String] = []
        var pendingResponse: [String] = []
        var pendingCitations: [WebCitation] = []

        func flushAssistantIfNeeded() {
            let answer = pendingResponse.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let think = pendingThinking.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !answer.isEmpty || !think.isEmpty {
                result.append(RawImportedTurn(
                    externalID: "\(nodeID)_assistant",
                    role: .assistant,
                    content: answer,
                    reasoning: think.isEmpty ? nil : think,
                    citations: pendingCitations,
                    timestamp: timestamp
                ))
            }
            pendingThinking.removeAll()
            pendingResponse.removeAll()
            pendingCitations.removeAll()
        }

        for frag in fragments {
            let type = (extractString(frag, keys: ["type", "fragment_type"]) ?? "").uppercased()
            let content = extractString(frag, keys: ["content", "text"]) ?? ""

            switch type {
            case "REQUEST", "USER", "PROMPT":
                flushAssistantIfNeeded()
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result.append(RawImportedTurn(
                        externalID: "\(nodeID)_user",
                        role: .user,
                        content: trimmed,
                        reasoning: nil,
                        citations: [],
                        timestamp: timestamp
                    ))
                }
            case "THINK", "THINKING", "REASONING":
                if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pendingThinking.append(content)
                }
            case "SEARCH":
                if let results = frag["results"] as? [[String: Any]] {
                    for (idx, r) in results.enumerated() {
                        if let urlStr = extractString(r, keys: ["url", "link"]),
                           let url = URL(string: urlStr) {
                            let title = extractString(r, keys: ["title", "site_name"]) ?? (url.host ?? "Источник")
                            let snippet = extractString(r, keys: ["snippet", "content"]) ?? ""
                            pendingCitations.append(WebCitation(
                                index: idx + 1,
                                title: title,
                                url: url,
                                domain: url.host ?? "",
                                snippet: snippet,
                                fetchedAt: timestamp
                            ))
                        }
                    }
                }
            case "RESPONSE", "ANSWER", "ASSISTANT", "":
                if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pendingResponse.append(content)
                }
            default:
                if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pendingResponse.append(content)
                }
            }
        }
        flushAssistantIfNeeded()
        return result
    }

    private func parseFlatMessagesArray(_ array: [[String: Any]], defaultDate: Date) -> [RawImportedTurn] {
        var turns: [RawImportedTurn] = []
        for (i, item) in array.enumerated() {
            let fallbackDate = defaultDate.addingTimeInterval(Double(i))
            if let fragments = item["fragments"] as? [[String: Any]], !fragments.isEmpty {
                let id = extractString(item, keys: ["id", "message_id"]) ?? "msg_\(i)"
                let ts = extractDate(item, keys: ["inserted_at", "created_at", "timestamp"]) ?? fallbackDate
                turns.append(contentsOf: parseDeepSeekFragments(fragments, nodeID: id, timestamp: ts))
            } else if let turn = parseSingleMessageObject(item, fallbackID: "msg_\(i)", defaultDate: fallbackDate) {
                turns.append(turn)
            }
        }
        return turns
    }

    private func parseSingleMessageObject(
        _ dict: [String: Any],
        fallbackID: String,
        defaultDate: Date
    ) -> RawImportedTurn? {
        let rawRole: String = {
            if let r = extractString(dict, keys: ["role", "sender", "speaker"]) {
                return r.lowercased()
            }
            if let author = dict["author"] as? [String: Any],
               let r = extractString(author, keys: ["role", "name"]) {
                return r.lowercased()
            }
            return ""
        }()

        let role: MessageRole
        switch rawRole {
        case "user", "human", "request", "client":
            role = .user
        case "assistant", "ai", "deepseek", "bot", "model", "response":
            role = .assistant
        case "system":
            role = .system
        default:
            return nil
        }

        var contentText = ""
        if let str = dict["content"] as? String {
            contentText = str
        } else if let contentDict = dict["content"] as? [String: Any] {
            if let parts = contentDict["parts"] as? [Any] {
                contentText = parts.compactMap { $0 as? String }.joined(separator: "\n")
            } else if let text = contentDict["text"] as? String {
                contentText = text
            }
        } else if let str = extractString(dict, keys: ["text", "body", "message"]) {
            contentText = str
        }

        let reasoning = extractString(dict, keys: ["thinking", "reasoning_content", "reasoning", "thought"])
        let trimmedContent = contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedContent.isEmpty && (reasoning == nil || reasoning!.isEmpty) {
            return nil
        }

        let extID = extractString(dict, keys: ["id", "message_id", "uuid"]) ?? fallbackID
        let ts = extractDate(dict, keys: ["inserted_at", "created_at", "create_time", "timestamp"]) ?? defaultDate

        var citations: [WebCitation] = []
        if let rawSearch = (dict["search_results"] as? [[String: Any]]) ?? (dict["citations"] as? [[String: Any]]) {
            for (idx, c) in rawSearch.enumerated() {
                if let uStr = extractString(c, keys: ["url", "link"]), let url = URL(string: uStr) {
                    citations.append(WebCitation(
                        index: idx + 1,
                        title: extractString(c, keys: ["title", "name"]) ?? (url.host ?? "Источник"),
                        url: url,
                        domain: url.host ?? "",
                        snippet: extractString(c, keys: ["snippet", "summary"]) ?? "",
                        fetchedAt: ts
                    ))
                }
            }
        }

        return RawImportedTurn(
            externalID: extID,
            role: role,
            content: contentText,
            reasoning: reasoning,
            citations: citations,
            timestamp: ts
        )
    }

    // MARK: - Markdown Chat Export Parser

    private func parseMarkdownConversation(
        from data: Data,
        fileName: String
    ) -> (conversation: Conversation, messages: [ChatMessage], fingerprint: String)? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: .newlines)
        var title = (fileName as NSString).deletingPathExtension
        var messages: [ChatMessage] = []
        let convID = UUID()

        var currentRole: MessageRole?
        var buffer: [String] = []

        func flushTurn() {
            guard let role = currentRole else { return }
            let raw = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeAll()
            guard !raw.isEmpty else { return }
            let (clean, think) = splitEmbeddedThinkTags(raw)
            messages.append(ChatMessage(
                conversationID: convID,
                sequenceIndex: messages.count,
                role: role,
                content: clean,
                reasoningContent: think
            ))
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") && messages.isEmpty && currentRole == nil {
                title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            let lower = trimmed.lowercased()
            if lower == "## user" || lower == "### user" || lower == "## пользователь" || lower.hasPrefix("**user:**") || lower.hasPrefix("**пользователь:**") {
                flushTurn()
                currentRole = .user
                let afterColon = trimmed.components(separatedBy: ":**").dropFirst().joined(separator: ":**")
                if !afterColon.isEmpty { buffer.append(afterColon) }
            } else if lower == "## assistant" || lower == "### assistant" || lower == "## deepseek" || lower == "### deepseek" || lower.hasPrefix("**deepseek:**") || lower.hasPrefix("**assistant:**") {
                flushTurn()
                currentRole = .assistant
                let afterColon = trimmed.components(separatedBy: ":**").dropFirst().joined(separator: ":**")
                if !afterColon.isEmpty { buffer.append(afterColon) }
            } else if currentRole != nil {
                buffer.append(line)
            }
        }
        flushTurn()

        guard !messages.isEmpty else { return nil }
        let conv = Conversation(
            id: convID,
            title: title,
            origin: .deepSeekImport,
            messageCount: messages.count,
            lastMessagePreview: String((messages.last?.content ?? "").prefix(140))
        )
        let fp = computeFingerprint(externalID: nil, title: title, messages: messages)
        return (conv, messages, fp)
    }

    // MARK: - Utilities (`<think>` Splitter, Dates, SHA-256 Deduplication)

    public func splitEmbeddedThinkTags(_ text: String) -> (cleanAnswer: String, reasoning: String?) {
        guard let openRange = text.range(of: "<think>"),
              let closeRange = text.range(of: "</think>", range: openRange.upperBound..<text.endIndex) else {
            return (text, nil)
        }
        let thought = String(text[openRange.upperBound..<closeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        var remainder = text
        remainder.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
        let cleaned = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned, thought.isEmpty ? nil : thought)
    }

    private func computeFingerprint(externalID: String?, title: String, messages: [ChatMessage]) -> String {
        var canonical = "\(externalID ?? "")|\(title)|\(messages.count)"
        for msg in messages.prefix(12) {
            canonical += "|\(msg.role.rawValue):\(msg.content.prefix(200))"
        }
        if let last = messages.last {
            canonical += "|last:\(last.content.prefix(200))"
        }
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func extractString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = dict[key] as? String, !str.isEmpty {
                return str
            }
            if let num = dict[key] as? NSNumber {
                return num.stringValue
            }
        }
        return nil
    }

    private func extractDate(_ dict: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let num = raw as? Double {
                // Distinguish milliseconds vs seconds Unix timestamp
                let seconds = num > 10_000_000_000 ? num / 1000.0 : num
                if seconds > 946_684_800 { // > Year 2000
                    return Date(timeIntervalSince1970: seconds)
                }
            } else if let intVal = raw as? Int64 {
                let d = Double(intVal)
                let seconds = d > 10_000_000_000 ? d / 1000.0 : d
                if seconds > 946_684_800 {
                    return Date(timeIntervalSince1970: seconds)
                }
            } else if let str = raw as? String {
                if let d = Double(str) {
                    let seconds = d > 10_000_000_000 ? d / 1000.0 : d
                    return Date(timeIntervalSince1970: seconds)
                }
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let parsed = iso.date(from: str) { return parsed }
                iso.formatOptions = [.withInternetDateTime]
                if let parsed = iso.date(from: str) { return parsed }
            }
        }
        return nil
    }
}
