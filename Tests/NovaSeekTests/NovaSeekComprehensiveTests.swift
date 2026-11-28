import XCTest
import zlib
@testable import AppCore
@testable import SecurityManager
@testable import DatabaseManager
@testable import SettingsManager
@testable import MemoryManager
@testable import FileProcessor
@testable import DeepSeekImporter
@testable import ConversationManager
@testable import WebSearchEngine
@testable import ModelManager
@testable import LocalAIEngine
@testable import ChatEngine

// MARK: - Deterministic Test Local AI Backend

private final class DeterministicTestBackend: AIBackendProtocol, @unchecked Sendable {
    let backendIdentifier = "DeterministicTestBackend"
    private let lock = NSLock()
    private var currentModel: InstalledModelRecord?
    private var cancelled = false

    var loadedModel: InstalledModelRecord? {
        get async {
            lock.lock()
            defer { lock.unlock() }
            return currentModel
        }
    }

    var isModelLoaded: Bool {
        get async { await loadedModel != nil }
    }

    func loadModel(
        _ record: InstalledModelRecord,
        modelFileURL: URL,
        contextLength: Int,
        gpuLayers: Int32,
        threads: Int
    ) async throws {
        lock.lock()
        currentModel = record
        lock.unlock()
    }

    func unloadModel() async {
        lock.lock()
        currentModel = nil
        lock.unlock()
    }

    func clearKVCache() async {}

    func stopGenerationImmediately() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func generateStream(
        turns: [PromptTurn],
        parameters: GenerationParameters,
        forceReasoningPrefix: Bool
    ) -> AsyncThrowingStream<GenerationStreamEvent, Error> {
        lock.lock()
        cancelled = false
        let model = currentModel
        lock.unlock()

        return AsyncThrowingStream { continuation in
            Task {
                guard let model else {
                    continuation.finish(throwing: NovaSeekError.noInstalledModels)
                    return
                }
                continuation.yield(.promptEvaluated(promptTokens: turns.count * 12, timeToFirstTokenMs: 42.0))

                if forceReasoningPrefix && model.descriptor.supportsReasoningTokens {
                    continuation.yield(.reasoningToken("Анализирую импортированный и текущий контекст диалога..."))
                }

                let chunks = ["Ответ ", "от модели ", model.descriptor.name, " готов."]
                for chunk in chunks {
                    self.lock.lock()
                    let isStopped = self.cancelled
                    self.lock.unlock()
                    if isStopped || Task.isCancelled {
                        continuation.yield(.completed(GenerationMetrics(
                            modelID: model.id,
                            modelName: model.descriptor.name,
                            timeToFirstTokenMs: 42.0,
                            tokensPerSecond: 55.0,
                            promptTokens: 24,
                            completionTokens: 2,
                            wasStoppedByUser: true
                        )))
                        continuation.finish()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 10_000_000)
                    continuation.yield(.answerToken(chunk))
                }

                continuation.yield(.completed(GenerationMetrics(
                    modelID: model.id,
                    modelName: model.descriptor.name,
                    timeToFirstTokenMs: 42.0,
                    tokensPerSecond: 64.5,
                    promptTokens: 24,
                    completionTokens: chunks.count,
                    reasoningDurationSeconds: forceReasoningPrefix ? 0.3 : nil,
                    wasStoppedByUser: false
                )))
                continuation.finish()
            }
        }
    }
}

// MARK: - Complete Test Suite Covering Section 17 & Section 20 (Maximum Security & Privacy)

final class NovaSeekComprehensiveTests: XCTestCase {

    private func makeIsolatedVaultDatabase() throws -> (SQLiteDatabaseManager, EphemeralMemoryKeyStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("novaseek_sec_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("vault.sqlite")
        let keyStore = EphemeralMemoryKeyStore()
        let vault = DatabaseCryptoVault(keyStore: keyStore)
        let db = try SQLiteDatabaseManager(databaseURL: dbURL, cryptoVault: vault)
        return (db, keyStore, dir)
    }

    // 1. Persistence, Blind HMAC Search & Reboot Recovery with Same Encryption Key
    @MainActor
    func testEncryptedPersistenceBlindSearchAndRestartRecovery() throws {
        let (db, keyStore, dir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ConversationStore(database: db)
        let folder = store.createFolder(name: "Секретный проект iOS")
        XCTAssertNotNil(folder)

        let conv = store.createNewConversation(title: "Оптимизация Metal шейдеров", mode: .coding, folderID: folder?.id)
        store.appendMessage(ChatMessage(
            conversationID: conv.id,
            sequenceIndex: 0,
            role: .user,
            content: "Как ускорить матричное умножение Q4_K_M на iPhone?"
        ))
        store.appendMessage(ChatMessage(
            conversationID: conv.id,
            sequenceIndex: 1,
            role: .assistant,
            content: "Используйте simdgroup_matrix и выравнивание памяти Metal.",
            reasoningContent: "Проверим спецификацию Apple GPU Family 9."
        ))
        store.togglePinConversation(id: conv.id)
        db.flushWriteAheadLog()

        // Re-open with same authorized KeyStore
        let reopenedDB = try SQLiteDatabaseManager(databaseURL: db.databaseURL, cryptoVault: DatabaseCryptoVault(keyStore: keyStore))
        let reopenedStore = ConversationStore(database: reopenedDB)

        XCTAssertEqual(reopenedStore.conversations.count, 1)
        XCTAssertEqual(reopenedStore.conversations[0].title, "Оптимизация Metal шейдеров")
        XCTAssertTrue(reopenedStore.conversations[0].isPinned)
        XCTAssertEqual(reopenedStore.activeMessages.count, 2)
        XCTAssertEqual(reopenedStore.activeMessages[1].reasoningContent, "Проверим спецификацию Apple GPU Family 9.")

        // Blind HMAC-SHA256 Search finds exact Cyrillic word without plaintext FTS!
        let hits = try reopenedDB.searchConversationIDs(query: "умножение")
        XCTAssertTrue(hits.contains(conv.id))
    }

    // 2. SECTION 20 SECURITY TEST: Unauthorized Database Access Without Key / Wrong Key & Zero Plaintext On Disk
    func testDatabaseRejectsAccessWithoutKeyAndStoresZeroPlaintextOnDisk() async throws {
        let (db, keyStore, dir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secretChatPhrase = "ULTRA_SECRET_CONVERSATION_PAYLOAD_994821"
        let secretDeepSeekPhrase = "IMPORTED_DEEPSEEK_PRIVATE_THOUGHT_773190"
        let secretMemoryPhrase = "USER_PRIVATE_PASSPORT_FACT_551209"

        // Save native chat + memory + imported DeepSeek chat
        let conv = Conversation(title: "SecretTitle_88123", lastMessagePreview: secretChatPhrase)
        try db.saveConversation(conv)
        try db.saveMessage(ChatMessage(
            conversationID: conv.id,
            sequenceIndex: 0,
            role: .user,
            content: secretChatPhrase
        ))
        try db.saveMemory(MemoryItem(category: .importantFact, content: secretMemoryPhrase))

        let importer = DeepSeekArchiveImporter(database: db)
        let dsJSON = """
        [{"id":"sec_ds_1","title":"PrivateDeepSeekTitle_4410","messages":[{"role":"user","content":"Hello"},{"role":"assistant","thinking":"\(secretDeepSeekPhrase)","content":"PrivateReply_3319"}]}]
        """
        _ = try await importer.importFromData(Data(dsJSON.utf8), fileName: "conversations.json")
        db.flushWriteAheadLog()

        // Inspect raw SQLite + WAL bytes on disk: MUST contain ZERO plaintext substrings!
        for fileName in ["vault.sqlite", "vault.sqlite-wal"] {
            let fileURL = dir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let rawBytes = try Data(contentsOf: fileURL)
                let rawLatin = String(decoding: rawBytes, as: ISOLatin1.self)
                XCTAssertFalse(rawLatin.contains(secretChatPhrase), "Plaintext chat leaked in \(fileName)!")
                XCTAssertFalse(rawLatin.contains(secretDeepSeekPhrase), "Plaintext DeepSeek import leaked in \(fileName)!")
                XCTAssertFalse(rawLatin.contains(secretMemoryPhrase), "Plaintext AI memory leaked in \(fileName)!")
                XCTAssertFalse(rawLatin.contains("PrivateDeepSeekTitle_4410"), "Plaintext DeepSeek title leaked in \(fileName)!")
            }
        }

        // Simulate attacker opening the database WITHOUT Keychain key
        let missingKeyStore = EphemeralMemoryKeyStore(initialKey: nil)
        let unauthorizedDB = try SQLiteDatabaseManager(
            databaseURL: db.databaseURL,
            cryptoVault: DatabaseCryptoVault(keyStore: missingKeyStore)
        )
        XCTAssertThrowsError(try unauthorizedDB.fetchConversations())
        XCTAssertThrowsError(try unauthorizedDB.fetchMessages(for: conv.id))
        XCTAssertThrowsError(try unauthorizedDB.fetchMemories())

        // Simulate attacker opening the database with a WRONG 256-bit key
        keyStore.replaceWithWrongKey()
        XCTAssertThrowsError(try db.fetchConversations())
        XCTAssertThrowsError(try db.fetchMessages(for: conv.id))
        XCTAssertThrowsError(try db.fetchMemories())
    }

    // 3. SECTION 20 SECURITY TEST: Encrypted Backup (`NSV1` AES-256-GCM + PBKDF2) Wrong Password & Bit-Flip Tampering
    func testEncryptedBackupSecurityAndTamperDetection() throws {
        let (db, _, dir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conv = Conversation(title: "Финансовая стратегия 2027")
        try db.saveConversation(conv)
        try db.saveMessage(ChatMessage(
            conversationID: conv.id,
            sequenceIndex: 0,
            role: .user,
            content: "Конфиденциальный план инвестиций"
        ))

        // Weak password (< 8 chars) must be rejected
        XCTAssertThrowsError(try db.exportEncryptedBackup(password: "12345"))

        let strongPassword = "CorrectHorse-BatteryStaple-2026!"
        let encryptedVault = try db.exportEncryptedBackup(password: strongPassword)

        // Verify encrypted backup does NOT contain plaintext
        let rawText = String(decoding: encryptedVault, as: ISOLatin1.self)
        XCTAssertFalse(rawText.contains("Конфиденциальный"))
        XCTAssertFalse(rawText.contains("Финансовая"))

        // Wrong password must fail AES-GCM authentication
        let (restoreDB, _, restoreDir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: restoreDir) }
        XCTAssertThrowsError(try restoreDB.restoreEncryptedBackup(from: encryptedVault, password: "WrongPassword12345!"))

        // Flipping 1 byte in ciphertext must fail AES-GCM tag verification
        var tamperedVault = encryptedVault
        let lastIdx = tamperedVault.count - 4
        tamperedVault[lastIdx] ^= 0xFF
        XCTAssertThrowsError(try restoreDB.restoreEncryptedBackup(from: tamperedVault, password: strongPassword))

        // Correct password restores 100% cleanly
        try restoreDB.restoreEncryptedBackup(from: encryptedVault, password: strongPassword)
        let restoredConvs = try restoreDB.fetchConversations()
        XCTAssertEqual(restoredConvs.count, 1)
        XCTAssertEqual(restoredConvs[0].title, "Финансовая стратегия 2027")
    }

    // 4. SECTION 20 SECURITY TEST: Network HTTPS Enforcement, Executable Blocking & Corrupted File Rejection
    func testNetworkSecurityCorruptedFilesAndZipSlipProtection() async throws {
        let (db, _, dir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: dir) }

        let auditor = NetworkSecurityAuditor()
        auditor.clearAuditLog()

        // HTTP must be blocked immediately
        let insecureURL = URL(string: "http://example.com/search?q=test")!
        XCTAssertThrowsError(try auditor.validateOutgoingURL(insecureURL, purpose: .webSearch))

        // Unknown executable payload over HTTPS must be blocked
        let malwareURL = URL(string: "https://example.com/payload.exe")!
        XCTAssertThrowsError(try auditor.validateOutgoingURL(malwareURL, purpose: .modelDownload))

        // Valid HTTPS GGUF URL passes
        let validHTTPS = URL(string: "https://huggingface.co/Qwen/model.gguf")!
        XCTAssertNoThrow(try auditor.validateOutgoingURL(validHTTPS, purpose: .modelDownload))

        // Corrupted GGUF file must be rejected
        let badGGUF = dir.appendingPathComponent("corrupt.gguf")
        try Data("NOT_A_GGUF_HEADER_AT_ALL_000000000000".utf8).write(to: badGGUF)
        XCTAssertThrowsError(try GGUFFileValidator.validateGGUFFile(at: badGGUF))

        // Corrupted JSON & Zip-Slip archive must be rejected
        let importer = DeepSeekArchiveImporter(database: db)
        do {
            _ = try await importer.importFromData(Data("{broken_json:[".utf8), fileName: "broken.json")
            XCTFail("Expected corrupted JSON error")
        } catch {}

        let sampleJSON = Data("[{\"id\":\"1\",\"title\":\"OK\",\"messages\":[{\"role\":\"user\",\"content\":\"Hi\"}]}]".utf8)
        let maliciousZip = makeStoredZipArchive(entryName: "../../etc/passwd.json", payload: sampleJSON)
        do {
            _ = try await importer.importFromData(maliciousZip, fileName: "slip.zip")
            XCTFail("Expected Zip-Slip rejection")
        } catch {}
    }

    // 5. SECTION 20 SECURITY TEST: App Reopen Auto-Lock & App Switcher Multitasking Shield
    @MainActor
    func testAppReopenLockingAndAppSwitcherShield() {
        let controller = AppLockAndPrivacyController(requireBiometricsOnLaunch: true)
        XCTAssertTrue(controller.isLocked, "Must start locked when Face ID is enabled")

        // Simulate unlocking
        controller.isLocked = false

        // Simulate swiping up to iOS App Switcher (.inactive)
        controller.handleSceneTransition(
            isActive: false,
            isBackground: false,
            requireFaceID: true,
            hideInAppSwitcher: true,
            timeout: .immediately
        )
        XCTAssertTrue(controller.isObscuredInAppSwitcher, "Must obscure chat contents in App Switcher")

        // Simulate entering background with immediate auto-lock
        controller.handleSceneTransition(
            isActive: false,
            isBackground: true,
            requireFaceID: true,
            hideInAppSwitcher: true,
            timeout: .immediately
        )
        XCTAssertTrue(controller.isLocked, "Must lock immediately on background when timeout == .immediately")

        // Simulate reopening app: remains locked until Face ID succeeds!
        controller.handleSceneTransition(
            isActive: true,
            isBackground: false,
            requireFaceID: true,
            hideInAppSwitcher: true,
            timeout: .immediately
        )
        XCTAssertTrue(controller.isLocked, "Must stay locked upon reopening until authenticated")
    }

    // 6. UTF-8 Cyrillic/Kazakh Split Safety, Reasoning Parser, Long Context & Smart Router
    @MainActor
    func testUTF8KazakhReasoningParserAndSmartRouter() async throws {
        var utf8 = UTF8ByteAccumulator()
        let kazakhGreeting = "Сәлем, әлем! Құпиялылық қорғалған 🔒"
        var reconstructed = ""
        for b in Array(kazakhGreeting.utf8) {
            reconstructed += utf8.append([b])
        }
        reconstructed += utf8.flushRemaining()
        XCTAssertEqual(reconstructed, kazakhGreeting)

        let (db, _, dir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fakeGGUFURL = dir.appendingPathComponent("valid_test.gguf")
        var ggufBytes = Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00, 0x00, 0x00])
        ggufBytes.append(Data(repeating: 0, count: 2048))
        try ggufBytes.write(to: fakeGGUFURL)
        _ = try GGUFFileValidator.validateGGUFFile(at: fakeGGUFURL)

        let modelStore = ModelStore(database: db, customDirectory: dir)
        let fastDesc = CuratedModelCatalog.models.first(where: { $0.category == .fast })!
        let reasonDesc = CuratedModelCatalog.models.first(where: { $0.category == .reasoning })!
        try db.saveInstalledModel(InstalledModelRecord(id: fastDesc.id, descriptor: fastDesc, localRelativePath: "valid_test.gguf", verifiedFileSize: 2056))
        try db.saveInstalledModel(InstalledModelRecord(id: reasonDesc.id, descriptor: reasonDesc, localRelativePath: "valid_test.gguf", verifiedFileSize: 2056))
        modelStore.reloadInstalledModels()

        let orchestrator = ChatOrchestrator(
            database: db,
            modelStore: modelStore,
            aiBackend: DeterministicTestBackend()
        )
        orchestrator.settings.webSearchEnabled = false

        orchestrator.sendUserPrompt("Меня зовут Арман. Докажи теорему Пифагора шаг за шагом.")
        while orchestrator.isGenerating {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertFalse(orchestrator.memoryStore.memories.isEmpty)
        XCTAssertEqual(orchestrator.loadedModelRecord?.id, reasonDesc.id)
    }

    // 7. DEEP HISTORY TEST: First-Open Full Reader & Permanent Micro-Fact Recall Across Hundreds of Messages
    @MainActor
    func testFirstOpenDeepReaderExtractsAndRecallsTinyDetailsForever() async throws {
        let (db, _, dir) = try makeIsolatedVaultDatabase()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ConversationStore(database: db)
        let conv = store.createNewConversation(title: "Хроники Северного Замка (700 страниц)", mode: .writing)

        // Page 1: Character sheet + tiny details (silver bracelet, scar, jasmine tea, secret code)
        store.appendMessage(ChatMessage(
            conversationID: conv.id,
            sequenceIndex: 0,
            role: .user,
            content: """
            Имя: Элизабет Вейл
            Возраст: 24 года
            Внешность: Изумрудные глаза и тонкий шрам над левой бровью.
            *Элизабет спрятала серебряный браслет с сапфиром в потайной карман плаща и пообещала Каю никогда не открывать дверь подвала №407.*
            Она всегда пьёт только зелёный чай с жасмином без сахара.
            """
        ))

        // Add 120 filler turns simulating hundreds of pages passing afterward
        for i in 1...120 {
            store.appendMessage(ChatMessage(
                conversationID: conv.id,
                sequenceIndex: i,
                role: i.isMultiple(of: 2) ? .user : .assistant,
                content: "Длинная дорожная сцена номер \(i): путники шли сквозь снежный перевал и обсуждали погоду и маршрут."
            ))
        }

        // Latest turn on a far later page mentions inflected forms ("Элизабет", "браслетом", "подвала")
        store.appendMessage(ChatMessage(
            conversationID: conv.id,
            sequenceIndex: 121,
            role: .user,
            content: "Элизабет остановилась у двери подвала и коснулась рукой запястья с браслетом. Что она обещала Каю и какой чай она любит?"
        ))

        // Run autonomous first-open Deep Reader across all 122 messages
        let reader = ConversationDeepReader(database: db)
        let totalFacts = try await reader.analyzeEntireConversationIfNeeded(conversationID: conv.id)
        XCTAssertGreaterThanOrEqual(totalFacts, 4)

        store.refreshActiveConversationFacts()

        // Build prompt for small 2048-token window (where message #0 was scrolled out 120 turns ago!)
        let promptTurns = store.buildPromptTurns(
            for: conv.id,
            systemInstruction: "Ты ведущий ролевой истории.",
            memorySection: nil,
            webSearchSection: nil,
            maxContextTokens: 2048,
            reservedOutputTokens: 400
        )

        let assembledSystem = promptTurns.first?.content ?? ""
        XCTAssertTrue(assembledSystem.contains("серебряный браслет"), "Tiny bracelet detail from page 1 must be recalled!")
        XCTAssertTrue(assembledSystem.contains("обещала Каю") || assembledSystem.contains("407"), "Promise & room number must be recalled!")
        XCTAssertTrue(assembledSystem.contains("жасмином"), "Small tea habit must be recalled!")
    }

    private func makeStoredZipArchive(entryName: String, payload: Data) -> Data {
        let nameBytes = Array(entryName.utf8)
        let crc: UInt32 = payload.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(crc32(0, base, uInt(payload.count)))
        }
        func appendU16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
        }

        var zip = Data()
        appendU32(&zip, 0x04034B50); appendU16(&zip, 20); appendU16(&zip, 0); appendU16(&zip, 0)
        appendU16(&zip, 0); appendU16(&zip, 0); appendU32(&zip, crc)
        appendU32(&zip, UInt32(payload.count)); appendU32(&zip, UInt32(payload.count))
        appendU16(&zip, UInt16(nameBytes.count)); appendU16(&zip, 0)
        zip.append(contentsOf: nameBytes); zip.append(payload)

        let centralOffset = UInt32(zip.count)
        appendU32(&zip, 0x02014B50); appendU16(&zip, 20); appendU16(&zip, 20); appendU16(&zip, 0)
        appendU16(&zip, 0); appendU16(&zip, 0); appendU16(&zip, 0); appendU32(&zip, crc)
        appendU32(&zip, UInt32(payload.count)); appendU32(&zip, UInt32(payload.count))
        appendU16(&zip, UInt16(nameBytes.count)); appendU16(&zip, 0); appendU16(&zip, 0)
        appendU16(&zip, 0); appendU16(&zip, 0); appendU32(&zip, 0); appendU32(&zip, 0)
        zip.append(contentsOf: nameBytes)
        let centralSize = UInt32(zip.count) - centralOffset

        appendU32(&zip, 0x06054B50); appendU16(&zip, 0); appendU16(&zip, 0)
        appendU16(&zip, 1); appendU16(&zip, 1); appendU32(&zip, centralSize)
        appendU32(&zip, centralOffset); appendU16(&zip, 0)
        return zip
    }
}
