import Foundation
import SQLite3
import AppCore
import SecurityManager

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct FullBackupPayload: Codable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Date
    public let folders: [ChatFolder]
    public let conversations: [Conversation]
    public let messages: [ChatMessage]
    public let memories: [MemoryItem]
    public let conversationFacts: [ConversationFact]
    public let conversationChapters: [ConversationChapter]
    public let settings: [String: String]

    public init(
        schemaVersion: Int = 3,
        exportedAt: Date = Date(),
        folders: [ChatFolder],
        conversations: [Conversation],
        messages: [ChatMessage],
        memories: [MemoryItem],
        conversationFacts: [ConversationFact] = [],
        conversationChapters: [ConversationChapter] = [],
        settings: [String: String]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.folders = folders
        self.conversations = conversations
        self.messages = messages
        self.memories = memories
        self.conversationFacts = conversationFacts
        self.conversationChapters = conversationChapters
        self.settings = settings
    }
}

/// Encrypted local SQLite3 persistence engine (Section 12 & Section 20).
/// Every conversation title, message, imported DeepSeek chat, reasoning trace, attachment text, and AI memory fact
/// is encrypted at rest using authenticated AES-256-GCM bound to row AAD, with keyed HMAC-SHA256 blind search tokens
/// so ZERO plaintext chat words exist on disk.
public final class SQLiteDatabaseManager: @unchecked Sendable {
    public static let shared: SQLiteDatabaseManager = {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = baseDir.appendingPathComponent("NovaSeek", isDirectory: true)
        iOSDataProtectionEnforcer.hardenDirectoryAndContents(at: appDir, allowSystemBackup: false)
        let dbURL = appDir.appendingPathComponent("novaseek_vault_v2.sqlite")
        return try! SQLiteDatabaseManager(databaseURL: dbURL, cryptoVault: DatabaseCryptoVault())
    }()

    public let databaseURL: URL
    public let cryptoVault: DatabaseCryptoVault
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.novaseek.database.serial", qos: .userInitiated)
    private let jsonEncoder: JSONEncoder
    private let jsonDecoder: JSONDecoder

    public init(databaseURL: URL, cryptoVault: DatabaseCryptoVault = DatabaseCryptoVault()) throws {
        self.databaseURL = databaseURL
        self.cryptoVault = cryptoVault
        self.jsonEncoder = JSONEncoder()
        self.jsonEncoder.dateEncodingStrategy = .millisecondsSince1970
        self.jsonDecoder = JSONDecoder()
        self.jsonDecoder.dateDecodingStrategy = .millisecondsSince1970

        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw NovaSeekError.databaseError(message)
        }
        self.db = opened
        try configurePragmasAndMigrations()
        iOSDataProtectionEnforcer.hardenDirectoryAndContents(at: dir, allowSystemBackup: false)
    }

    deinit {
        if let db {
            sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
            sqlite3_close_v2(db)
        }
    }

    private func configurePragmasAndMigrations() throws {
        try queue.sync {
            try execRaw("""
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;
                PRAGMA foreign_keys = ON;
                PRAGMA secure_delete = ON;
                PRAGMA temp_store = MEMORY;
                PRAGMA cache_size = -8000;
            """)

            // Drop any legacy plaintext FTS table so zero plaintext tokens ever remain on disk!
            try execRaw("""
                DROP TABLE IF EXISTS messages_fts;

                CREATE TABLE IF NOT EXISTS folders (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    icon_name TEXT NOT NULL,
                    color_hex TEXT NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS conversations (
                    id TEXT PRIMARY KEY NOT NULL,
                    external_id TEXT,
                    title TEXT NOT NULL,
                    folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
                    is_pinned INTEGER NOT NULL DEFAULT 0,
                    work_mode TEXT NOT NULL DEFAULT 'chat',
                    preferred_model_id TEXT,
                    custom_system_prompt TEXT,
                    rolling_summary TEXT,
                    summarized_up_to_seq INTEGER NOT NULL DEFAULT 0,
                    deep_indexed_up_to_seq INTEGER NOT NULL DEFAULT 0,
                    permanent_fact_count INTEGER NOT NULL DEFAULT 0,
                    origin TEXT NOT NULL DEFAULT 'native',
                    message_count INTEGER NOT NULL DEFAULT 0,
                    last_message_preview TEXT NOT NULL DEFAULT '',
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_conversations_updated ON conversations(is_pinned DESC, updated_at DESC);
                CREATE INDEX IF NOT EXISTS idx_conversations_external ON conversations(external_id);

                CREATE TABLE IF NOT EXISTS messages (
                    id TEXT PRIMARY KEY NOT NULL,
                    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    external_message_id TEXT,
                    sequence_index INTEGER NOT NULL,
                    role TEXT NOT NULL,
                    content TEXT NOT NULL,
                    reasoning_content TEXT,
                    citations_json TEXT NOT NULL,
                    attachments_json TEXT NOT NULL,
                    search_queries_json TEXT NOT NULL,
                    metrics_json TEXT,
                    variants_json TEXT,
                    active_variant_index INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    is_edited INTEGER NOT NULL DEFAULT 0
                );

                CREATE INDEX IF NOT EXISTS idx_messages_conv_seq ON messages(conversation_id, sequence_index ASC);

                CREATE TABLE IF NOT EXISTS messages_blind_index (
                    token_hmac TEXT NOT NULL,
                    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    message_id TEXT NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_blind_hmac ON messages_blind_index(token_hmac);
                CREATE INDEX IF NOT EXISTS idx_blind_msg ON messages_blind_index(message_id);

                CREATE TABLE IF NOT EXISTS memories (
                    id TEXT PRIMARY KEY NOT NULL,
                    category TEXT NOT NULL,
                    content TEXT NOT NULL,
                    keywords_json TEXT NOT NULL,
                    source_conversation_id TEXT,
                    is_enabled INTEGER NOT NULL DEFAULT 1,
                    is_pinned INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS installed_models (
                    id TEXT PRIMARY KEY NOT NULL,
                    descriptor_json TEXT NOT NULL,
                    local_relative_path TEXT NOT NULL,
                    installed_at REAL NOT NULL,
                    last_used_at REAL,
                    verified_file_size INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS app_settings (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS import_fingerprints (
                    fingerprint TEXT PRIMARY KEY NOT NULL,
                    conversation_id TEXT NOT NULL,
                    imported_at REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS conversation_facts (
                    id TEXT PRIMARY KEY NOT NULL,
                    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    subject_enc TEXT NOT NULL,
                    detail_enc TEXT NOT NULL,
                    stems_enc TEXT NOT NULL,
                    importance INTEGER NOT NULL DEFAULT 6,
                    is_pinned_core INTEGER NOT NULL DEFAULT 0,
                    source_seq INTEGER NOT NULL DEFAULT 0,
                    page_number INTEGER NOT NULL DEFAULT 1,
                    created_at REAL NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_conv_facts_conv ON conversation_facts(conversation_id, is_pinned_core DESC, importance DESC, source_seq ASC);

                CREATE TABLE IF NOT EXISTS conversation_chapters (
                    id TEXT PRIMARY KEY NOT NULL,
                    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    chapter_index INTEGER NOT NULL,
                    start_seq INTEGER NOT NULL,
                    end_seq INTEGER NOT NULL,
                    start_page INTEGER NOT NULL,
                    end_page INTEGER NOT NULL,
                    entities_enc TEXT NOT NULL,
                    synopsis_enc TEXT NOT NULL,
                    stems_enc TEXT NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_conv_chapters_conv ON conversation_chapters(conversation_id, chapter_index ASC);
            """)

            // Safe schema migration for existing v2 databases
            try? execRaw("ALTER TABLE conversations ADD COLUMN deep_indexed_up_to_seq INTEGER NOT NULL DEFAULT 0;")
            try? execRaw("ALTER TABLE conversations ADD COLUMN permanent_fact_count INTEGER NOT NULL DEFAULT 0;")
            try? execRaw("ALTER TABLE messages ADD COLUMN variants_json TEXT;")
            try? execRaw("ALTER TABLE messages ADD COLUMN active_variant_index INTEGER NOT NULL DEFAULT 0;")
        }
    }

    public func flushWriteAheadLog() {
        queue.sync {
            guard let db else { return }
            sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_FULL, nil, nil)
        }
    }

    public func updateBackupExclusionPolicy(allowSystemBackup: Bool) {
        let dir = databaseURL.deletingLastPathComponent()
        iOSDataProtectionEnforcer.hardenDirectoryAndContents(at: dir, allowSystemBackup: allowSystemBackup)
    }

    // MARK: - Settings KV (Custom System Prompt is also AES-256-GCM encrypted!)

    public func getSetting(forKey key: String) -> String? {
        queue.sync {
            guard let stmt = try? prepare("SELECT value FROM app_settings WHERE key = ? LIMIT 1;") else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: key)
            guard sqlite3_step(stmt) == SQLITE_ROW, let stored = columnText(stmt, index: 0) else { return nil }
            if stored.hasPrefix(DatabaseCryptoVault.ciphertextPrefix) {
                return try? cryptoVault.decrypt(stored, aad: "settings:\(key)")
            }
            return stored
        }
    }

    public func setSetting(_ value: String, forKey key: String) throws {
        try queue.sync {
            let storedValue: String
            if key == "customSystemPrompt" && !value.isEmpty {
                storedValue = try cryptoVault.encrypt(value, aad: "settings:\(key)")
            } else {
                storedValue = value
            }
            let stmt = try prepare("INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: key)
            bindText(stmt, index: 2, value: storedValue)
            try stepDone(stmt)
        }
    }

    public func fetchAllSettings() throws -> [String: String] {
        try queue.sync {
            let stmt = try prepare("SELECT key, value FROM app_settings;")
            defer { sqlite3_finalize(stmt) }
            var dict: [String: String] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let k = columnText(stmt, index: 0), let v = columnText(stmt, index: 1) {
                    if v.hasPrefix(DatabaseCryptoVault.ciphertextPrefix) {
                        dict[k] = try cryptoVault.decrypt(v, aad: "settings:\(k)")
                    } else {
                        dict[k] = v
                    }
                }
            }
            return dict
        }
    }

    // MARK: - Encrypted Folders CRUD

    public func saveFolder(_ folder: ChatFolder) throws {
        try queue.sync {
            let idStr = folder.id.uuidString
            let encName = try cryptoVault.encrypt(folder.name, aad: "folders:name:\(idStr)")
            let stmt = try prepare("""
                INSERT INTO folders (id, name, icon_name, color_hex, sort_order, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    icon_name = excluded.icon_name,
                    color_hex = excluded.color_hex,
                    sort_order = excluded.sort_order;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: idStr)
            bindText(stmt, index: 2, value: encName)
            bindText(stmt, index: 3, value: folder.iconName)
            bindText(stmt, index: 4, value: folder.colorHex)
            sqlite3_bind_int64(stmt, 5, Int64(folder.sortOrder))
            sqlite3_bind_double(stmt, 6, folder.createdAt.timeIntervalSince1970)
            try stepDone(stmt)
        }
    }

    public func deleteFolder(id: UUID) throws {
        try queue.sync {
            let stmt = try prepare("DELETE FROM folders WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            try stepDone(stmt)
        }
    }

    public func fetchFolders() throws -> [ChatFolder] {
        try queue.sync {
            let stmt = try prepare("SELECT id, name, icon_name, color_hex, sort_order, created_at FROM folders ORDER BY sort_order ASC, created_at ASC;")
            defer { sqlite3_finalize(stmt) }
            var results: [ChatFolder] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idStr = columnText(stmt, index: 0),
                      let id = UUID(uuidString: idStr),
                      let encName = columnText(stmt, index: 1),
                      let icon = columnText(stmt, index: 2),
                      let color = columnText(stmt, index: 3) else { continue }
                let decName = try cryptoVault.decrypt(encName, aad: "folders:name:\(idStr)")
                let order = Int(sqlite3_column_int64(stmt, 4))
                let created = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                results.append(ChatFolder(id: id, name: decName, iconName: icon, colorHex: color, sortOrder: order, createdAt: created))
            }
            return results
        }
    }

    // MARK: - Encrypted Conversations CRUD

    public func saveConversation(_ conv: Conversation) throws {
        try queue.sync {
            try upsertConversationInternal(conv)
        }
    }

    private func upsertConversationInternal(_ conv: Conversation) throws {
        let idStr = conv.id.uuidString
        let encTitle = try cryptoVault.encrypt(conv.title, aad: "conversations:title:\(idStr)")
        let encSysPrompt = try cryptoVault.encryptOptional(conv.customSystemPrompt, aad: "conversations:sys:\(idStr)")
        let encSummary = try cryptoVault.encryptOptional(conv.rollingSummary, aad: "conversations:sum:\(idStr)")
        let encPreview = try cryptoVault.encrypt(conv.lastMessagePreview, aad: "conversations:prev:\(idStr)")
        // Hash external_id if present so even imported DeepSeek chat IDs are opaque on disk
        let hashedExternalID: String? = try conv.externalID.flatMap { ext in
            ext.isEmpty ? nil : try cryptoVault.computeBlindIndexTokens(for: ext).first ?? ext
        }

        let stmt = try prepare("""
            INSERT INTO conversations (
                id, external_id, title, folder_id, is_pinned, work_mode,
                preferred_model_id, custom_system_prompt, rolling_summary,
                summarized_up_to_seq, deep_indexed_up_to_seq, permanent_fact_count,
                origin, message_count, last_message_preview,
                created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                external_id = excluded.external_id,
                title = excluded.title,
                folder_id = excluded.folder_id,
                is_pinned = excluded.is_pinned,
                work_mode = excluded.work_mode,
                preferred_model_id = excluded.preferred_model_id,
                custom_system_prompt = excluded.custom_system_prompt,
                rolling_summary = excluded.rolling_summary,
                summarized_up_to_seq = excluded.summarized_up_to_seq,
                deep_indexed_up_to_seq = excluded.deep_indexed_up_to_seq,
                permanent_fact_count = excluded.permanent_fact_count,
                origin = excluded.origin,
                message_count = excluded.message_count,
                last_message_preview = excluded.last_message_preview,
                updated_at = excluded.updated_at;
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: idStr)
        bindOptionalText(stmt, index: 2, value: hashedExternalID)
        bindText(stmt, index: 3, value: encTitle)
        bindOptionalText(stmt, index: 4, value: conv.folderID?.uuidString)
        sqlite3_bind_int(stmt, 5, conv.isPinned ? 1 : 0)
        bindText(stmt, index: 6, value: conv.workMode.rawValue)
        bindOptionalText(stmt, index: 7, value: conv.preferredModelID)
        bindOptionalText(stmt, index: 8, value: encSysPrompt)
        bindOptionalText(stmt, index: 9, value: encSummary)
        sqlite3_bind_int64(stmt, 10, Int64(conv.summarizedUpToSequence))
        sqlite3_bind_int64(stmt, 11, Int64(conv.deepIndexedUpToSequence))
        sqlite3_bind_int64(stmt, 12, Int64(conv.permanentFactCount))
        bindText(stmt, index: 13, value: conv.origin.rawValue)
        sqlite3_bind_int64(stmt, 14, Int64(conv.messageCount))
        bindText(stmt, index: 15, value: encPreview)
        sqlite3_bind_double(stmt, 16, conv.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 17, conv.updatedAt.timeIntervalSince1970)
        try stepDone(stmt)

        // Index title blind HMAC tokens under message_id = "title:<convID>"
        try replaceBlindTokensInternal(
            text: conv.title,
            conversationID: idStr,
            messageID: "title:\(idStr)"
        )
    }

    public func fetchConversations() throws -> [Conversation] {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, external_id, title, folder_id, is_pinned, work_mode,
                       preferred_model_id, custom_system_prompt, rolling_summary,
                       summarized_up_to_seq, deep_indexed_up_to_seq, permanent_fact_count,
                       origin, message_count, last_message_preview,
                       created_at, updated_at
                FROM conversations
                ORDER BY is_pinned DESC, updated_at DESC;
            """)
            defer { sqlite3_finalize(stmt) }
            var list: [Conversation] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let conv = try parseConversationRow(stmt)
                list.append(conv)
            }
            return list
        }
    }

    public func fetchConversation(id: UUID) throws -> Conversation? {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, external_id, title, folder_id, is_pinned, work_mode,
                       preferred_model_id, custom_system_prompt, rolling_summary,
                       summarized_up_to_seq, deep_indexed_up_to_seq, permanent_fact_count,
                       origin, message_count, last_message_preview,
                       created_at, updated_at
                FROM conversations
                WHERE id = ? LIMIT 1;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return try parseConversationRow(stmt)
        }
    }

    public func deleteConversation(id: UUID) throws {
        try queue.sync {
            try inTransaction {
                let fpStmt = try prepare("DELETE FROM import_fingerprints WHERE conversation_id = ?;")
                defer { sqlite3_finalize(fpStmt) }
                bindText(fpStmt, index: 1, value: id.uuidString)
                try stepDone(fpStmt)

                let stmt = try prepare("DELETE FROM conversations WHERE id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: id.uuidString)
                try stepDone(stmt)
            }
        }
    }

    // MARK: - Encrypted Messages & Blind HMAC Search

    public func saveMessage(_ message: ChatMessage, updateConversationMetadata: Bool = true) throws {
        try queue.sync {
            try inTransaction {
                try upsertMessageInternal(message)
                if updateConversationMetadata {
                    try refreshConversationStatsInternal(
                        conversationID: message.conversationID,
                        latestPlaintextContent: message.content,
                        touchedAt: message.createdAt
                    )
                }
            }
        }
    }

    public func batchImportConversations(
        items: [(conversation: Conversation, messages: [ChatMessage], fingerprint: String)]
    ) throws -> (imported: Int, skippedDuplicates: Int) {
        try queue.sync {
            var importedCount = 0
            var skippedCount = 0
            try inTransaction {
                for item in items {
                    if hasImportFingerprintInternal(item.fingerprint) {
                        skippedCount += 1
                        continue
                    }
                    if let extID = item.conversation.externalID,
                       !extID.isEmpty,
                       let hashedExt = try cryptoVault.computeBlindIndexTokens(for: extID).first,
                       hasConversationWithExternalIDInternal(hashedExt) {
                        skippedCount += 1
                        continue
                    }

                    try upsertConversationInternal(item.conversation)
                    for msg in item.messages {
                        try upsertMessageInternal(msg)
                    }
                    try recordImportFingerprintInternal(
                        fingerprint: item.fingerprint,
                        conversationID: item.conversation.id
                    )
                    importedCount += 1
                }
            }
            return (importedCount, skippedCount)
        }
    }

    public func hasImportFingerprint(_ fingerprint: String) -> Bool {
        queue.sync { hasImportFingerprintInternal(fingerprint) }
    }

    private func hasImportFingerprintInternal(_ fingerprint: String) -> Bool {
        guard let stmt = try? prepare("SELECT 1 FROM import_fingerprints WHERE fingerprint = ? LIMIT 1;") else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: fingerprint)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func hasConversationWithExternalIDInternal(_ hashedExternalID: String) -> Bool {
        guard let stmt = try? prepare("SELECT 1 FROM conversations WHERE external_id = ? LIMIT 1;") else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: hashedExternalID)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func recordImportFingerprintInternal(fingerprint: String, conversationID: UUID) throws {
        let stmt = try prepare("""
            INSERT INTO import_fingerprints (fingerprint, conversation_id, imported_at)
            VALUES (?, ?, ?)
            ON CONFLICT(fingerprint) DO NOTHING;
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: fingerprint)
        bindText(stmt, index: 2, value: conversationID.uuidString)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        try stepDone(stmt)
    }

    private func upsertMessageInternal(_ message: ChatMessage) throws {
        let msgIDStr = message.id.uuidString
        let convIDStr = message.conversationID.uuidString

        let encContent = try cryptoVault.encrypt(message.content, aad: "messages:content:\(msgIDStr)")
        let encReasoning = try cryptoVault.encryptOptional(message.reasoningContent, aad: "messages:think:\(msgIDStr)")
        let encCitations = try cryptoVault.encrypt(encodeToString(message.citations) ?? "[]", aad: "messages:cite:\(msgIDStr)")
        let encAttachments = try cryptoVault.encrypt(encodeToString(message.attachments) ?? "[]", aad: "messages:att:\(msgIDStr)")
        let encQueries = try cryptoVault.encrypt(encodeToString(message.searchQueriesExecuted) ?? "[]", aad: "messages:qry:\(msgIDStr)")
        let encVariants: String? = message.responseVariants.isEmpty
            ? nil
            : try cryptoVault.encrypt(encodeToString(message.responseVariants) ?? "[]", aad: "messages:var:\(msgIDStr)")
        let metricsJSON = message.metrics.flatMap { encodeToString($0) }

        let stmt = try prepare("""
            INSERT INTO messages (
                id, conversation_id, external_message_id, sequence_index, role,
                content, reasoning_content, citations_json, attachments_json,
                search_queries_json, metrics_json, variants_json, active_variant_index,
                created_at, is_edited
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                sequence_index = excluded.sequence_index,
                content = excluded.content,
                reasoning_content = excluded.reasoning_content,
                citations_json = excluded.citations_json,
                attachments_json = excluded.attachments_json,
                search_queries_json = excluded.search_queries_json,
                metrics_json = excluded.metrics_json,
                variants_json = excluded.variants_json,
                active_variant_index = excluded.active_variant_index,
                is_edited = excluded.is_edited;
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: msgIDStr)
        bindText(stmt, index: 2, value: convIDStr)
        bindOptionalText(stmt, index: 3, value: message.externalMessageID)
        sqlite3_bind_int64(stmt, 4, Int64(message.sequenceIndex))
        bindText(stmt, index: 5, value: message.role.rawValue)
        bindText(stmt, index: 6, value: encContent)
        bindOptionalText(stmt, index: 7, value: encReasoning)
        bindText(stmt, index: 8, value: encCitations)
        bindText(stmt, index: 9, value: encAttachments)
        bindText(stmt, index: 10, value: encQueries)
        bindOptionalText(stmt, index: 11, value: metricsJSON)
        bindOptionalText(stmt, index: 12, value: encVariants)
        sqlite3_bind_int64(stmt, 13, Int64(message.activeVariantIndex))
        sqlite3_bind_double(stmt, 14, message.createdAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 15, message.isEdited ? 1 : 0)
        try stepDone(stmt)

        // Update zero-plaintext HMAC blind index
        let combinedText = message.content + " " + (message.reasoningContent ?? "")
        try replaceBlindTokensInternal(
            text: combinedText,
            conversationID: convIDStr,
            messageID: msgIDStr
        )
    }

    private func replaceBlindTokensInternal(text: String, conversationID: String, messageID: String) throws {
        let delStmt = try prepare("DELETE FROM messages_blind_index WHERE message_id = ?;")
        defer { sqlite3_finalize(delStmt) }
        bindText(delStmt, index: 1, value: messageID)
        try stepDone(delStmt)

        let hmacTokens = try cryptoVault.computeBlindIndexTokens(for: text)
        guard !hmacTokens.isEmpty else { return }

        let insStmt = try prepare("INSERT INTO messages_blind_index (token_hmac, conversation_id, message_id) VALUES (?, ?, ?);")
        defer { sqlite3_finalize(insStmt) }
        for tok in hmacTokens {
            sqlite3_reset(insStmt)
            sqlite3_clear_bindings(insStmt)
            bindText(insStmt, index: 1, value: tok)
            bindText(insStmt, index: 2, value: conversationID)
            bindText(insStmt, index: 3, value: messageID)
            try stepDone(insStmt)
        }
    }

    private func refreshConversationStatsInternal(
        conversationID: UUID,
        latestPlaintextContent: String?,
        touchedAt: Date
    ) throws {
        let convIDStr = conversationID.uuidString
        let countStmt = try prepare("SELECT COUNT(*) FROM messages WHERE conversation_id = ?;")
        defer { sqlite3_finalize(countStmt) }
        bindText(countStmt, index: 1, value: convIDStr)
        var total = 0
        if sqlite3_step(countStmt) == SQLITE_ROW {
            total = Int(sqlite3_column_int64(countStmt, 0))
        }

        let plainPreview: String
        if let latestPlaintextContent {
            plainPreview = String(latestPlaintextContent.replacingOccurrences(of: "\n", with: " ").prefix(140))
        } else {
            var fetched = ""
            let prevStmt = try prepare("SELECT id, content FROM messages WHERE conversation_id = ? ORDER BY sequence_index DESC LIMIT 1;")
            defer { sqlite3_finalize(prevStmt) }
            bindText(prevStmt, index: 1, value: convIDStr)
            if sqlite3_step(prevStmt) == SQLITE_ROW,
               let mID = columnText(prevStmt, index: 0),
               let encLast = columnText(prevStmt, index: 1),
               let decLast = try? cryptoVault.decrypt(encLast, aad: "messages:content:\(mID)") {
                fetched = String(decLast.replacingOccurrences(of: "\n", with: " ").prefix(140))
            }
            plainPreview = fetched
        }

        let encPreview = try cryptoVault.encrypt(plainPreview, aad: "conversations:prev:\(convIDStr)")
        let upd = try prepare("""
            UPDATE conversations
            SET message_count = ?, last_message_preview = ?, updated_at = ?
            WHERE id = ?;
        """)
        defer { sqlite3_finalize(upd) }
        sqlite3_bind_int64(upd, 1, Int64(total))
        bindText(upd, index: 2, value: encPreview)
        sqlite3_bind_double(upd, 3, touchedAt.timeIntervalSince1970)
        bindText(upd, index: 4, value: convIDStr)
        try stepDone(upd)
    }

    public func fetchMessages(for conversationID: UUID) throws -> [ChatMessage] {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, conversation_id, external_message_id, sequence_index, role,
                       content, reasoning_content, citations_json, attachments_json,
                       search_queries_json, metrics_json, variants_json, active_variant_index,
                       created_at, is_edited
                FROM messages
                WHERE conversation_id = ?
                ORDER BY sequence_index ASC, created_at ASC;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: conversationID.uuidString)
            var list: [ChatMessage] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let msg = try parseMessageRow(stmt)
                list.append(msg)
            }
            return list
        }
    }

    public func deleteMessagesFromSequence(conversationID: UUID, fromSequenceInclusive: Int) throws {
        try queue.sync {
            try inTransaction {
                let idsStmt = try prepare("SELECT id FROM messages WHERE conversation_id = ? AND sequence_index >= ?;")
                defer { sqlite3_finalize(idsStmt) }
                bindText(idsStmt, index: 1, value: conversationID.uuidString)
                sqlite3_bind_int64(idsStmt, 2, Int64(fromSequenceInclusive))
                var ids: [String] = []
                while sqlite3_step(idsStmt) == SQLITE_ROW {
                    if let id = columnText(idsStmt, index: 0) { ids.append(id) }
                }

                for msgID in ids {
                    let bDel = try prepare("DELETE FROM messages_blind_index WHERE message_id = ?;")
                    defer { sqlite3_finalize(bDel) }
                    bindText(bDel, index: 1, value: msgID)
                    try stepDone(bDel)
                }

                let delStmt = try prepare("DELETE FROM messages WHERE conversation_id = ? AND sequence_index >= ?;")
                defer { sqlite3_finalize(delStmt) }
                bindText(delStmt, index: 1, value: conversationID.uuidString)
                sqlite3_bind_int64(delStmt, 2, Int64(fromSequenceInclusive))
                try stepDone(delStmt)

                try refreshConversationStatsInternal(
                    conversationID: conversationID,
                    latestPlaintextContent: nil,
                    touchedAt: Date()
                )
            }
        }
    }

    /// Searches conversations via keyed HMAC-SHA256 blind tokens (exact word match across all encrypted messages)
    /// without storing any plaintext index on disk!
    public func searchConversationIDs(query: String, limit: Int = 50) throws -> Set<UUID> {
        let queryHMACs = try cryptoVault.computeBlindIndexTokens(for: query)
        guard !queryHMACs.isEmpty else { return [] }

        return try queue.sync {
            var perTokenMatches: [Set<UUID>] = []
            let stmt = try prepare("SELECT DISTINCT conversation_id FROM messages_blind_index WHERE token_hmac = ? LIMIT ?;")
            defer { sqlite3_finalize(stmt) }

            for tok in queryHMACs {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindText(stmt, index: 1, value: tok)
                sqlite3_bind_int64(stmt, 2, Int64(limit * 2))

                var set = Set<UUID>()
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let s = columnText(stmt, index: 0), let uuid = UUID(uuidString: s) {
                        set.insert(uuid)
                    }
                }
                perTokenMatches.append(set)
            }

            guard var intersection = perTokenMatches.first else { return [] }
            for nextSet in perTokenMatches.dropFirst() {
                intersection.formIntersection(nextSet)
            }
            return intersection
        }
    }

    // MARK: - Per-Conversation Permanent Micro-Facts & Chapters (AES-256-GCM Encrypted)

    public func saveConversationFactsAndChapters(
        conversationID: UUID,
        facts: [ConversationFact],
        chapters: [ConversationChapter],
        indexedUpToSequence: Int,
        replaceExisting: Bool
    ) throws {
        try queue.sync {
            try inTransaction {
                let convStr = conversationID.uuidString
                if replaceExisting {
                    let delFacts = try prepare("DELETE FROM conversation_facts WHERE conversation_id = ?;")
                    defer { sqlite3_finalize(delFacts) }
                    bindText(delFacts, index: 1, value: convStr)
                    try stepDone(delFacts)

                    let delChaps = try prepare("DELETE FROM conversation_chapters WHERE conversation_id = ?;")
                    defer { sqlite3_finalize(delChaps) }
                    bindText(delChaps, index: 1, value: convStr)
                    try stepDone(delChaps)
                }

                if !facts.isEmpty {
                    let fStmt = try prepare("""
                        INSERT INTO conversation_facts (
                            id, conversation_id, kind, subject_enc, detail_enc, stems_enc,
                            importance, is_pinned_core, source_seq, page_number, created_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                            kind = excluded.kind,
                            subject_enc = excluded.subject_enc,
                            detail_enc = excluded.detail_enc,
                            stems_enc = excluded.stems_enc,
                            importance = excluded.importance,
                            is_pinned_core = excluded.is_pinned_core;
                    """)
                    defer { sqlite3_finalize(fStmt) }
                    for fact in facts {
                        sqlite3_reset(fStmt)
                        sqlite3_clear_bindings(fStmt)
                        let fID = fact.id.uuidString
                        let encSubj = try cryptoVault.encrypt(fact.subject, aad: "cfact:subj:\(fID)")
                        let encDet = try cryptoVault.encrypt(fact.detail, aad: "cfact:det:\(fID)")
                        let encStems = try cryptoVault.encrypt(encodeToString(fact.stemKeywords) ?? "[]", aad: "cfact:stem:\(fID)")
                        bindText(fStmt, index: 1, value: fID)
                        bindText(fStmt, index: 2, value: convStr)
                        bindText(fStmt, index: 3, value: fact.kind.rawValue)
                        bindText(fStmt, index: 4, value: encSubj)
                        bindText(fStmt, index: 5, value: encDet)
                        bindText(fStmt, index: 6, value: encStems)
                        sqlite3_bind_int64(fStmt, 7, Int64(fact.importance))
                        sqlite3_bind_int(fStmt, 8, fact.isPinnedCore ? 1 : 0)
                        sqlite3_bind_int64(fStmt, 9, Int64(fact.sourceSequenceIndex))
                        sqlite3_bind_int64(fStmt, 10, Int64(fact.estimatedPageNumber))
                        sqlite3_bind_double(fStmt, 11, fact.createdAt.timeIntervalSince1970)
                        try stepDone(fStmt)
                    }
                }

                if !chapters.isEmpty {
                    let cStmt = try prepare("""
                        INSERT INTO conversation_chapters (
                            id, conversation_id, chapter_index, start_seq, end_seq,
                            start_page, end_page, entities_enc, synopsis_enc, stems_enc
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                            entities_enc = excluded.entities_enc,
                            synopsis_enc = excluded.synopsis_enc,
                            stems_enc = excluded.stems_enc;
                    """)
                    defer { sqlite3_finalize(cStmt) }
                    for chap in chapters {
                        sqlite3_reset(cStmt)
                        sqlite3_clear_bindings(cStmt)
                        let cID = chap.id.uuidString
                        let encEnt = try cryptoVault.encrypt(encodeToString(chap.entities) ?? "[]", aad: "cchap:ent:\(cID)")
                        let encSyn = try cryptoVault.encrypt(chap.synopsis, aad: "cchap:syn:\(cID)")
                        let encStems = try cryptoVault.encrypt(encodeToString(chap.stemKeywords) ?? "[]", aad: "cchap:stem:\(cID)")
                        bindText(cStmt, index: 1, value: cID)
                        bindText(cStmt, index: 2, value: convStr)
                        sqlite3_bind_int64(cStmt, 3, Int64(chap.chapterIndex))
                        sqlite3_bind_int64(cStmt, 4, Int64(chap.startSequence))
                        sqlite3_bind_int64(cStmt, 5, Int64(chap.endSequence))
                        sqlite3_bind_int64(cStmt, 6, Int64(chap.startPage))
                        sqlite3_bind_int64(cStmt, 7, Int64(chap.endPage))
                        bindText(cStmt, index: 8, value: encEnt)
                        bindText(cStmt, index: 9, value: encSyn)
                        bindText(cStmt, index: 10, value: encStems)
                        try stepDone(cStmt)
                    }
                }

                let cntStmt = try prepare("SELECT COUNT(*) FROM conversation_facts WHERE conversation_id = ?;")
                defer { sqlite3_finalize(cntStmt) }
                bindText(cntStmt, index: 1, value: convStr)
                let totalFacts = sqlite3_step(cntStmt) == SQLITE_ROW ? Int(sqlite3_column_int64(cntStmt, 0)) : 0

                let updConv = try prepare("""
                    UPDATE conversations
                    SET deep_indexed_up_to_seq = MAX(deep_indexed_up_to_seq, ?),
                        permanent_fact_count = ?
                    WHERE id = ?;
                """)
                defer { sqlite3_finalize(updConv) }
                sqlite3_bind_int64(updConv, 1, Int64(indexedUpToSequence))
                sqlite3_bind_int64(updConv, 2, Int64(totalFacts))
                bindText(updConv, index: 3, value: convStr)
                try stepDone(updConv)
            }
        }
    }

    public func fetchConversationFacts(for conversationID: UUID) throws -> [ConversationFact] {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, conversation_id, kind, subject_enc, detail_enc, stems_enc,
                       importance, is_pinned_core, source_seq, page_number, created_at
                FROM conversation_facts
                WHERE conversation_id = ?
                ORDER BY is_pinned_core DESC, importance DESC, source_seq ASC;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: conversationID.uuidString)
            var out: [ConversationFact] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let fIDStr = columnText(stmt, index: 0),
                      let fID = UUID(uuidString: fIDStr),
                      let cIDStr = columnText(stmt, index: 1),
                      let cID = UUID(uuidString: cIDStr),
                      let kindStr = columnText(stmt, index: 2),
                      let encSubj = columnText(stmt, index: 3),
                      let encDet = columnText(stmt, index: 4),
                      let encStems = columnText(stmt, index: 5) else { continue }
                let subj = try cryptoVault.decrypt(encSubj, aad: "cfact:subj:\(fIDStr)")
                let det = try cryptoVault.decrypt(encDet, aad: "cfact:det:\(fIDStr)")
                let stemsJSON = try cryptoVault.decrypt(encStems, aad: "cfact:stem:\(fIDStr)")
                let stems: [String] = decodeFromString(stemsJSON) ?? []
                out.append(ConversationFact(
                    id: fID,
                    conversationID: cID,
                    kind: ConversationFactKind(rawValue: kindStr) ?? .smallDetailAndItem,
                    subject: subj,
                    detail: det,
                    stemKeywords: stems,
                    importance: Int(sqlite3_column_int64(stmt, 6)),
                    isPinnedCore: sqlite3_column_int(stmt, 7) != 0,
                    sourceSequenceIndex: Int(sqlite3_column_int64(stmt, 8)),
                    estimatedPageNumber: Int(sqlite3_column_int64(stmt, 9)),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))
                ))
            }
            return out
        }
    }

    public func fetchConversationChapters(for conversationID: UUID) throws -> [ConversationChapter] {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, conversation_id, chapter_index, start_seq, end_seq,
                       start_page, end_page, entities_enc, synopsis_enc, stems_enc
                FROM conversation_chapters
                WHERE conversation_id = ?
                ORDER BY chapter_index ASC;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: conversationID.uuidString)
            var out: [ConversationChapter] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cIDStr = columnText(stmt, index: 0),
                      let cID = UUID(uuidString: cIDStr),
                      let convStr = columnText(stmt, index: 1),
                      let convID = UUID(uuidString: convStr),
                      let encEnt = columnText(stmt, index: 7),
                      let encSyn = columnText(stmt, index: 8),
                      let encStems = columnText(stmt, index: 9) else { continue }
                let entJSON = try cryptoVault.decrypt(encEnt, aad: "cchap:ent:\(cIDStr)")
                let syn = try cryptoVault.decrypt(encSyn, aad: "cchap:syn:\(cIDStr)")
                let stemsJSON = try cryptoVault.decrypt(encStems, aad: "cchap:stem:\(cIDStr)")
                out.append(ConversationChapter(
                    id: cID,
                    conversationID: convID,
                    chapterIndex: Int(sqlite3_column_int64(stmt, 2)),
                    startSequence: Int(sqlite3_column_int64(stmt, 3)),
                    endSequence: Int(sqlite3_column_int64(stmt, 4)),
                    startPage: Int(sqlite3_column_int64(stmt, 5)),
                    endPage: Int(sqlite3_column_int64(stmt, 6)),
                    entities: decodeFromString(entJSON) ?? [],
                    synopsis: syn,
                    stemKeywords: decodeFromString(stemsJSON) ?? []
                ))
            }
            return out
        }
    }

    public func deleteConversationFact(id: UUID, conversationID: UUID) throws {
        try queue.sync {
            try inTransaction {
                let stmt = try prepare("DELETE FROM conversation_facts WHERE id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: id.uuidString)
                try stepDone(stmt)

                let cntStmt = try prepare("SELECT COUNT(*) FROM conversation_facts WHERE conversation_id = ?;")
                defer { sqlite3_finalize(cntStmt) }
                bindText(cntStmt, index: 1, value: conversationID.uuidString)
                let cnt = sqlite3_step(cntStmt) == SQLITE_ROW ? Int(sqlite3_column_int64(cntStmt, 0)) : 0

                let upd = try prepare("UPDATE conversations SET permanent_fact_count = ? WHERE id = ?;")
                defer { sqlite3_finalize(upd) }
                sqlite3_bind_int64(upd, 1, Int64(cnt))
                bindText(upd, index: 2, value: conversationID.uuidString)
                try stepDone(upd)
            }
        }
    }

    // MARK: - Encrypted AI Memories CRUD (Section 11 & Section 20)

    public func saveMemory(_ item: MemoryItem) throws {
        try queue.sync {
            let idStr = item.id.uuidString
            let encContent = try cryptoVault.encrypt(item.content, aad: "memories:content:\(idStr)")
            let encKeywords = try cryptoVault.encrypt(encodeToString(item.keywords) ?? "[]", aad: "memories:kw:\(idStr)")

            let stmt = try prepare("""
                INSERT INTO memories (
                    id, category, content, keywords_json, source_conversation_id,
                    is_enabled, is_pinned, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    category = excluded.category,
                    content = excluded.content,
                    keywords_json = excluded.keywords_json,
                    is_enabled = excluded.is_enabled,
                    is_pinned = excluded.is_pinned,
                    updated_at = excluded.updated_at;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: idStr)
            bindText(stmt, index: 2, value: item.category.rawValue)
            bindText(stmt, index: 3, value: encContent)
            bindText(stmt, index: 4, value: encKeywords)
            bindOptionalText(stmt, index: 5, value: item.sourceConversationID?.uuidString)
            sqlite3_bind_int(stmt, 6, item.isEnabled ? 1 : 0)
            sqlite3_bind_int(stmt, 7, item.isPinned ? 1 : 0)
            sqlite3_bind_double(stmt, 8, item.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 9, item.updatedAt.timeIntervalSince1970)
            try stepDone(stmt)
        }
    }

    public func deleteMemory(id: UUID) throws {
        try queue.sync {
            let stmt = try prepare("DELETE FROM memories WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            try stepDone(stmt)
        }
    }

    public func fetchMemories() throws -> [MemoryItem] {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, category, content, keywords_json, source_conversation_id,
                       is_enabled, is_pinned, created_at, updated_at
                FROM memories
                ORDER BY is_pinned DESC, updated_at DESC;
            """)
            defer { sqlite3_finalize(stmt) }
            var items: [MemoryItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idStr = columnText(stmt, index: 0),
                      let id = UUID(uuidString: idStr),
                      let catStr = columnText(stmt, index: 1),
                      let encContent = columnText(stmt, index: 2),
                      let encKeywords = columnText(stmt, index: 3) else { continue }
                let decContent = try cryptoVault.decrypt(encContent, aad: "memories:content:\(idStr)")
                let decKeywordsJSON = try cryptoVault.decrypt(encKeywords, aad: "memories:kw:\(idStr)")
                let category = MemoryCategory(rawValue: catStr) ?? .importantFact
                let keywords: [String] = decodeFromString(decKeywordsJSON) ?? []
                let srcID = columnText(stmt, index: 4).flatMap { UUID(uuidString: $0) }
                let enabled = sqlite3_column_int(stmt, 5) != 0
                let pinned = sqlite3_column_int(stmt, 6) != 0
                let created = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
                let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
                items.append(MemoryItem(
                    id: id,
                    category: category,
                    content: decContent,
                    keywords: keywords,
                    sourceConversationID: srcID,
                    isEnabled: enabled,
                    isPinned: pinned,
                    createdAt: created,
                    updatedAt: updated
                ))
            }
            return items
        }
    }

    // MARK: - Installed Models Registry

    public func saveInstalledModel(_ record: InstalledModelRecord) throws {
        try queue.sync {
            guard let descJSON = encodeToString(record.descriptor) else {
                throw NovaSeekError.databaseError("Failed to encode ModelDescriptor")
            }
            let stmt = try prepare("""
                INSERT INTO installed_models (
                    id, descriptor_json, local_relative_path, installed_at, last_used_at, verified_file_size
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    descriptor_json = excluded.descriptor_json,
                    local_relative_path = excluded.local_relative_path,
                    last_used_at = excluded.last_used_at,
                    verified_file_size = excluded.verified_file_size;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: record.id)
            bindText(stmt, index: 2, value: descJSON)
            bindText(stmt, index: 3, value: record.localRelativePath)
            sqlite3_bind_double(stmt, 4, record.installedAt.timeIntervalSince1970)
            if let used = record.lastUsedAt {
                sqlite3_bind_double(stmt, 5, used.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 5)
            }
            sqlite3_bind_int64(stmt, 6, record.verifiedFileSize)
            try stepDone(stmt)
        }
    }

    public func deleteInstalledModel(id: String) throws {
        try queue.sync {
            let stmt = try prepare("DELETE FROM installed_models WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id)
            try stepDone(stmt)
        }
    }

    public func fetchInstalledModels() throws -> [InstalledModelRecord] {
        try queue.sync {
            let stmt = try prepare("""
                SELECT id, descriptor_json, local_relative_path, installed_at, last_used_at, verified_file_size
                FROM installed_models
                ORDER BY installed_at DESC;
            """)
            defer { sqlite3_finalize(stmt) }
            var records: [InstalledModelRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = columnText(stmt, index: 0),
                      let descJSON = columnText(stmt, index: 1),
                      let descriptor: ModelDescriptor = decodeFromString(descJSON),
                      let relPath = columnText(stmt, index: 2) else { continue }
                let installedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                let lastUsed: Date? = sqlite3_column_type(stmt, 4) == SQLITE_NULL
                    ? nil
                    : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                let size = sqlite3_column_int64(stmt, 5)
                records.append(InstalledModelRecord(
                    id: id,
                    descriptor: descriptor,
                    localRelativePath: relPath,
                    installedAt: installedAt,
                    lastUsedAt: lastUsed,
                    verifiedFileSize: size
                ))
            }
            return records
        }
    }

    // MARK: - Encrypted Backups (`NSV1` AES-256-GCM + PBKDF2) & Cryptographic Erase (Section 20)

    public func exportEncryptedBackup(password: String) throws -> Data {
        let plainJSON = try exportFullBackupData()
        return try EncryptedBackupCodec.sealBackup(plaintextJSON: plainJSON, password: password)
    }

    public func restoreEncryptedBackup(from encryptedData: Data, password: String) throws {
        let plainJSON = try EncryptedBackupCodec.openBackup(encryptedContainer: encryptedData, password: password)
        try restoreFullBackup(from: plainJSON)
    }

    public func exportFullBackupData() throws -> Data {
        let folders = try fetchFolders()
        let conversations = try fetchConversations()
        var allMessages: [ChatMessage] = []
        var allFacts: [ConversationFact] = []
        var allChapters: [ConversationChapter] = []
        for conv in conversations {
            let msgs = try fetchMessages(for: conv.id)
            allMessages.append(contentsOf: msgs)
            allFacts.append(contentsOf: (try? fetchConversationFacts(for: conv.id)) ?? [])
            allChapters.append(contentsOf: (try? fetchConversationChapters(for: conv.id)) ?? [])
        }
        let memories = try fetchMemories()
        let settings = try fetchAllSettings()

        let payload = FullBackupPayload(
            folders: folders,
            conversations: conversations,
            messages: allMessages,
            memories: memories,
            conversationFacts: allFacts,
            conversationChapters: allChapters,
            settings: settings
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    public func restoreFullBackup(from data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(FullBackupPayload.self, from: data)

        for folder in payload.folders {
            try saveFolder(folder)
        }
        let groupedMessages = Dictionary(grouping: payload.messages, by: \.conversationID)
        let groupedFacts = Dictionary(grouping: payload.conversationFacts, by: \.conversationID)
        let groupedChapters = Dictionary(grouping: payload.conversationChapters, by: \.conversationID)
        for conv in payload.conversations {
            try saveConversation(conv)
            if let msgs = groupedMessages[conv.id] {
                for msg in msgs {
                    try saveMessage(msg, updateConversationMetadata: false)
                }
            }
            let facts = groupedFacts[conv.id] ?? []
            let chaps = groupedChapters[conv.id] ?? []
            if !facts.isEmpty || !chaps.isEmpty {
                try saveConversationFactsAndChapters(
                    conversationID: conv.id,
                    facts: facts,
                    chapters: chaps,
                    indexedUpToSequence: conv.deepIndexedUpToSequence,
                    replaceExisting: true
                )
            }
        }
        for memory in payload.memories {
            try saveMemory(memory)
        }
        for (k, v) in payload.settings {
            try setSetting(v, forKey: k)
        }
        flushWriteAheadLog()
    }

    /// Wipes all tables with `PRAGMA secure_delete = ON`, rotates the Keychain/Secure Enclave DEK (cryptographic erasure), and runs `VACUUM`.
    public func wipeAllUserData(preserveInstalledModels: Bool = true, rotateEncryptionKey: Bool = true) throws {
        try queue.sync {
            try inTransaction {
                try execRaw("""
                    DELETE FROM conversation_chapters;
                    DELETE FROM conversation_facts;
                    DELETE FROM messages_blind_index;
                    DELETE FROM messages;
                    DELETE FROM conversations;
                    DELETE FROM folders;
                    DELETE FROM memories;
                    DELETE FROM import_fingerprints;
                    DELETE FROM app_settings;
                """)
                if !preserveInstalledModels {
                    try execRaw("DELETE FROM installed_models;")
                }
            }
            if rotateEncryptionKey {
                try? cryptoVault.rotateKeys()
            }
            try? execRaw("VACUUM;")
            if let db {
                sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
            }
        }
    }

    // MARK: - Low-Level Encrypted Row Parsers

    private func parseConversationRow(_ stmt: OpaquePointer) throws -> Conversation {
        guard let idStr = columnText(stmt, index: 0),
              let id = UUID(uuidString: idStr),
              let encTitle = columnText(stmt, index: 2) else {
            throw NovaSeekError.databaseError("Повреждена строка таблицы conversations.")
        }
        let title = try cryptoVault.decrypt(encTitle, aad: "conversations:title:\(idStr)")
        let extID = columnText(stmt, index: 1)
        let folderID = columnText(stmt, index: 3).flatMap { UUID(uuidString: $0) }
        let pinned = sqlite3_column_int(stmt, 4) != 0
        let mode = columnText(stmt, index: 5).flatMap { WorkMode(rawValue: $0) } ?? .chat
        let prefModel = columnText(stmt, index: 6)
        let sysPrompt = try cryptoVault.decryptOptional(columnText(stmt, index: 7), aad: "conversations:sys:\(idStr)")
        let summary = try cryptoVault.decryptOptional(columnText(stmt, index: 8), aad: "conversations:sum:\(idStr)")
        let sumSeq = Int(sqlite3_column_int64(stmt, 9))
        let deepIdxSeq = Int(sqlite3_column_int64(stmt, 10))
        let factCount = Int(sqlite3_column_int64(stmt, 11))
        let origin = columnText(stmt, index: 12).flatMap { ConversationOrigin(rawValue: $0) } ?? .native
        let msgCount = Int(sqlite3_column_int64(stmt, 13))
        let encPreview = columnText(stmt, index: 14) ?? ""
        let preview = encPreview.isEmpty ? "" : (try cryptoVault.decrypt(encPreview, aad: "conversations:prev:\(idStr)"))
        let created = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15))
        let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16))

        return Conversation(
            id: id,
            externalID: extID,
            title: title,
            folderID: folderID,
            isPinned: pinned,
            workMode: mode,
            preferredModelID: prefModel,
            customSystemPrompt: sysPrompt,
            rollingSummary: summary,
            summarizedUpToSequence: sumSeq,
            deepIndexedUpToSequence: deepIdxSeq,
            permanentFactCount: factCount,
            origin: origin,
            messageCount: msgCount,
            lastMessagePreview: preview,
            createdAt: created,
            updatedAt: updated
        )
    }

    private func parseMessageRow(_ stmt: OpaquePointer) throws -> ChatMessage {
        guard let idStr = columnText(stmt, index: 0),
              let id = UUID(uuidString: idStr),
              let convStr = columnText(stmt, index: 1),
              let convID = UUID(uuidString: convStr),
              let roleStr = columnText(stmt, index: 4),
              let role = MessageRole(rawValue: roleStr),
              let encContent = columnText(stmt, index: 5),
              let encCitations = columnText(stmt, index: 7),
              let encAttachments = columnText(stmt, index: 8),
              let encQueries = columnText(stmt, index: 9) else {
            throw NovaSeekError.databaseError("Повреждена строка таблицы messages.")
        }

        let content = try cryptoVault.decrypt(encContent, aad: "messages:content:\(idStr)")
        let reasoning = try cryptoVault.decryptOptional(columnText(stmt, index: 6), aad: "messages:think:\(idStr)")
        let decCitationsJSON = try cryptoVault.decrypt(encCitations, aad: "messages:cite:\(idStr)")
        let decAttachmentsJSON = try cryptoVault.decrypt(encAttachments, aad: "messages:att:\(idStr)")
        let decQueriesJSON = try cryptoVault.decrypt(encQueries, aad: "messages:qry:\(idStr)")

        let extMsgID = columnText(stmt, index: 2)
        let seq = Int(sqlite3_column_int64(stmt, 3))
        let citations: [WebCitation] = decodeFromString(decCitationsJSON) ?? []
        let attachments: [FileAttachment] = decodeFromString(decAttachmentsJSON) ?? []
        let searchQueries: [String] = decodeFromString(decQueriesJSON) ?? []
        let metrics: GenerationMetrics? = columnText(stmt, index: 10).flatMap { decodeFromString($0) }
        let decVariantsJSON = try cryptoVault.decryptOptional(columnText(stmt, index: 11), aad: "messages:var:\(idStr)")
        let variants: [MessageResponseVariant] = decVariantsJSON.flatMap { decodeFromString($0) } ?? []
        let activeVariantIdx = Int(sqlite3_column_int64(stmt, 12))
        let created = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let edited = sqlite3_column_int(stmt, 14) != 0

        return ChatMessage(
            id: id,
            conversationID: convID,
            externalMessageID: extMsgID,
            sequenceIndex: seq,
            role: role,
            content: content,
            reasoningContent: reasoning,
            citations: citations,
            attachments: attachments,
            searchQueriesExecuted: searchQueries,
            metrics: metrics,
            responseVariants: variants,
            activeVariantIndex: activeVariantIdx,
            createdAt: created,
            isEdited: edited
        )
    }

    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try execRaw("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try body()
            try execRaw("COMMIT TRANSACTION;")
            return result
        } catch {
            try? execRaw("ROLLBACK TRANSACTION;")
            throw error
        }
    }

    private func execRaw(_ sql: String) throws {
        guard let db else { throw NovaSeekError.databaseError("Database closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw NovaSeekError.databaseError(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw NovaSeekError.databaseError("Database closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let validStmt = stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NovaSeekError.databaseError(msg)
        }
        return validStmt
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite step error \(rc)"
            throw NovaSeekError.databaseError(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, (value as NSString).utf8String, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func encodeToString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? jsonEncoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeFromString<T: Decodable>(_ json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? jsonDecoder.decode(T.self, from: data)
    }
}
