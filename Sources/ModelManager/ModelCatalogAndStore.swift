import Foundation
import Security
import Combine
import AppCore
import SecurityManager
import DatabaseManager

public struct ModelDownloadProgress: Sendable, Equatable {
    public let modelID: String
    public var fractionCompleted: Double
    public var bytesWritten: Int64
    public var totalBytesExpected: Int64
    public var speedBytesPerSec: Double
    public var isPaused: Bool

    public init(
        modelID: String,
        fractionCompleted: Double = 0,
        bytesWritten: Int64 = 0,
        totalBytesExpected: Int64 = 0,
        speedBytesPerSec: Double = 0,
        isPaused: Bool = false
    ) {
        self.modelID = modelID
        self.fractionCompleted = fractionCompleted
        self.bytesWritten = bytesWritten
        self.totalBytesExpected = totalBytesExpected
        self.speedBytesPerSec = speedBytesPerSec
        self.isPaused = isPaused
    }
}

/// Curated catalog of verified open-weight GGUF models for iPhone across all 5 categories (Section 5).
public enum CuratedModelCatalog {
    private static let GB: Int64 = 1024 * 1024 * 1024
    private static let MB: Int64 = 1024 * 1024

    public static let models: [ModelDescriptor] = [
        // 1. FAST MODELS
        ModelDescriptor(
            id: "qwen2.5-1.5b-instruct-q4_k_m",
            name: "Qwen 2.5 1.5B Instruct",
            author: "Qwen / Bartowski",
            summaryRU: "Сверхбыстрая компактная модель (50+ tok/s). Отлично понимает русский, казахский и английский, работает даже на iPhone с 4 ГБ ОЗУ.",
            summaryKK: "Өте жылдам ықшам модель. Қазақ, орыс және ағылшын тілдерін жақсы түсінеді, 4 ГБ ЖЖҚ бар iPhone-да еркін істейді.",
            summaryEN: "Ultra-fast compact model (50+ tok/s). Strong Russian, Kazakh & English support; runs smoothly even on 4 GB RAM iPhones.",
            category: .fast,
            quantization: "Q4_K_M",
            parameterCount: "1.5B",
            downloadURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf")!,
            fileSizeBytes: 1_117 * MB,
            minimumRAMBytes: 1_650 * MB,
            recommendedRAMBytes: 2_100 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: false,
            templateStyle: .chatML,
            languages: ["ru", "kk", "en"],
            localFileName: "qwen2.5-1.5b-instruct-q4_k_m.gguf"
        ),
        ModelDescriptor(
            id: "smollm2-1.7b-instruct-q4_k_m",
            name: "SmolLM2 1.7B Instruct",
            author: "HuggingFaceTB",
            summaryRU: "Лёгкая модель мгновенного отклика для быстрых вопросов, заметок и повседневных задач при минимальном расходе заряда батареи.",
            summaryKK: "Батареяны үнемдей отырып, жылдам сұрақтар мен күнделікті тапсырмаларға лезде жауап беретін жеңіл модель.",
            summaryEN: "Lightweight instant-response assistant optimized for low battery consumption and quick everyday tasks.",
            category: .fast,
            quantization: "Q4_K_M",
            parameterCount: "1.7B",
            downloadURL: URL(string: "https://huggingface.co/bartowski/SmolLM2-1.7B-Instruct-GGUF/resolve/main/SmolLM2-1.7B-Instruct-Q4_K_M.gguf")!,
            fileSizeBytes: 1_055 * MB,
            minimumRAMBytes: 1_600 * MB,
            recommendedRAMBytes: 2_000 * MB,
            maxContextLength: 8192,
            defaultContextLength: 4096,
            supportsReasoningTokens: false,
            templateStyle: .chatML,
            languages: ["en", "ru"],
            localFileName: "SmolLM2-1.7B-Instruct-Q4_K_M.gguf"
        ),

        // 2. GENERAL PURPOSE MODELS
        ModelDescriptor(
            id: "qwen2.5-3b-instruct-q4_k_m",
            name: "Qwen 2.5 3B Instruct",
            author: "Qwen",
            summaryRU: "Идеальный баланс ума и скорости для iPhone (6 ГБ+ ОЗУ). Живое естественное общение на русском, казахском и английском.",
            summaryKK: "iPhone (6 ГБ+ ЖЖҚ) үшін ақыл мен жылдамдықтың мінсіз теңгерімі. Қазақ, орыс, ағылшын тілдерінде еркін сұхбат.",
            summaryEN: "Ideal balance of intelligence and speed for 6 GB+ iPhones. Fluent natural dialogue in Russian, Kazakh, and English.",
            category: .general,
            quantization: "Q4_K_M",
            parameterCount: "3B",
            downloadURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf")!,
            fileSizeBytes: 2_010 * MB,
            minimumRAMBytes: 2_750 * MB,
            recommendedRAMBytes: 3_400 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: false,
            templateStyle: .chatML,
            languages: ["ru", "kk", "en"],
            localFileName: "qwen2.5-3b-instruct-q4_k_m.gguf"
        ),
        ModelDescriptor(
            id: "qwen3-4b-q4_k_m",
            name: "Qwen 3 4B (Hybrid Thinking)",
            author: "Qwen / Unsloth",
            summaryRU: "Современная флагманская 4B-модель с поддержкой как быстрого диалога, так и глубокого рассуждения (<think>), русского и казахского языков.",
            summaryKK: "Жылдам сұхбатты да, терең пайымдауды да (<think>), қазақ және орыс тілдерін де қолдайтын заманауи 4B модель.",
            summaryEN: "Flagship 4B hybrid model supporting both fast natural chat and `<think>` reasoning with strong RU/KK/EN fluency.",
            category: .general,
            quantization: "Q4_K_M",
            parameterCount: "4B",
            downloadURL: URL(string: "https://huggingface.co/Qwen/Qwen3-4B-GGUF/resolve/main/Qwen3-4B-Q4_K_M.gguf")!,
            fileSizeBytes: 2_498 * MB,
            minimumRAMBytes: 3_300 * MB,
            recommendedRAMBytes: 4_100 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: true,
            templateStyle: .chatML,
            languages: ["ru", "kk", "en"],
            localFileName: "Qwen3-4B-Q4_K_M.gguf"
        ),
        ModelDescriptor(
            id: "gemma-3-4b-it-q4_k_m",
            name: "Gemma 3 4B Instruct",
            author: "Google / Bartowski",
            summaryRU: "Выразительный собеседник для написания текстов, переводов (RU/KK/EN), объяснения сложных тем и креативных задач.",
            summaryKK: "Мәтін жазуға, аудармаға (RU/KK/EN) және күрделі тақырыптарды түсіндіруге арналған табиғи сұхбаттасушы.",
            summaryEN: "Expressive conversational model excelling at creative writing, nuanced RU/KK/EN translation, and clear explanations.",
            category: .general,
            quantization: "Q4_K_M",
            parameterCount: "4B",
            downloadURL: URL(string: "https://huggingface.co/bartowski/google_gemma-3-4b-it-GGUF/resolve/main/google_gemma-3-4b-it-Q4_K_M.gguf")!,
            fileSizeBytes: 2_490 * MB,
            minimumRAMBytes: 3_300 * MB,
            recommendedRAMBytes: 4_100 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: false,
            templateStyle: .gemma,
            languages: ["ru", "kk", "en"],
            localFileName: "google_gemma-3-4b-it-Q4_K_M.gguf"
        ),

        // 3. REASONING MODELS (DeepSeek R1 Distill)
        ModelDescriptor(
            id: "deepseek-r1-distill-qwen-1.5b-q4_k_m",
            name: "DeepSeek-R1 Distill 1.5B",
            author: "DeepSeek / Bartowski",
            summaryRU: "Официальная дистилляция DeepSeek-R1 для всех iPhone. Полноценная цепочка рассуждений (<think>) для математики, логики и олимпиадных задач.",
            summaryKK: "Барлық iPhone-ға арналған ресми DeepSeek-R1 дистилляциясы. Математика мен логикаға арналған толық <think> пайымдау тізбегі.",
            summaryEN: "Official DeepSeek-R1 distillation runnable on almost any iPhone. Genuine `<think>` chain-of-thought for math and logic.",
            category: .reasoning,
            quantization: "Q4_K_M",
            parameterCount: "1.5B",
            downloadURL: URL(string: "https://huggingface.co/bartowski/DeepSeek-R1-Distill-Qwen-1.5B-GGUF/resolve/main/DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf")!,
            fileSizeBytes: 1_118 * MB,
            minimumRAMBytes: 1_750 * MB,
            recommendedRAMBytes: 2_300 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: true,
            templateStyle: .deepSeekR1,
            languages: ["ru", "en", "kk"],
            localFileName: "DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf"
        ),
        ModelDescriptor(
            id: "deepseek-r1-distill-qwen-7b-q4_k_m",
            name: "DeepSeek-R1 Distill 7B",
            author: "DeepSeek / Bartowski",
            summaryRU: "Мощная reasoning-модель уровня настольных систем для iPhone 15 Pro / 16 / 17 (8 ГБ+ ОЗУ). Глубокий анализ, доказательства и сложный код.",
            summaryKK: "iPhone 15 Pro / 16 / 17 (8 ГБ+ ЖЖҚ) құрылғыларына арналған қуатты DeepSeek-R1 7B пайымдау моделі.",
            summaryEN: "Desktop-grade DeepSeek-R1 7B reasoning model for 8 GB+ RAM iPhones (15 Pro / 16 / 17). Deep math proofs and complex analysis.",
            category: .reasoning,
            quantization: "Q4_K_M",
            parameterCount: "7B",
            downloadURL: URL(string: "https://huggingface.co/bartowski/DeepSeek-R1-Distill-Qwen-7B-GGUF/resolve/main/DeepSeek-R1-Distill-Qwen-7B-Q4_K_M.gguf")!,
            fileSizeBytes: 4_680 * MB,
            minimumRAMBytes: 5_350 * MB,
            recommendedRAMBytes: 6_100 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: true,
            templateStyle: .deepSeekR1,
            languages: ["ru", "en", "kk"],
            localFileName: "DeepSeek-R1-Distill-Qwen-7B-Q4_K_M.gguf"
        ),

        // 4. CODING MODELS
        ModelDescriptor(
            id: "qwen2.5-coder-3b-instruct-q4_k_m",
            name: "Qwen 2.5 Coder 3B Instruct",
            author: "Qwen",
            summaryRU: "Специализированная модель программирования (Swift, Python, JS/TS, C++, SQL). Отличная скорость и точность синтаксиса на iPhone 6 ГБ+.",
            summaryKK: "Бағдарламалауға арналған арнайы модель (Swift, Python, JS/TS, C++, SQL). 6 ГБ+ iPhone-да жоғары дәлдік.",
            summaryEN: "Specialized coding assistant (Swift, Python, JS/TS, C++, SQL) with fast generation on 6 GB+ RAM iPhones.",
            category: .coding,
            quantization: "Q4_K_M",
            parameterCount: "3B",
            downloadURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-Coder-3B-Instruct-GGUF/resolve/main/qwen2.5-coder-3b-instruct-q4_k_m.gguf")!,
            fileSizeBytes: 2_010 * MB,
            minimumRAMBytes: 2_750 * MB,
            recommendedRAMBytes: 3_400 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: false,
            templateStyle: .chatML,
            languages: ["ru", "en", "kk"],
            localFileName: "qwen2.5-coder-3b-instruct-q4_k_m.gguf"
        ),
        ModelDescriptor(
            id: "qwen2.5-coder-7b-instruct-q4_k_m",
            name: "Qwen 2.5 Coder 7B Instruct",
            author: "Qwen",
            summaryRU: "Профессиональная coding-модель для рефакторинга, архитектуры и отладки сложных проектов (для iPhone с 8 ГБ+ ОЗУ).",
            summaryKK: "Күрделі жобаларды рефакторингтеу мен жөндеуге арналған кәсіби coding-модель (8 ГБ+ ЖЖҚ бар iPhone үшін).",
            summaryEN: "Pro-level 7B coding model for architecture, debugging, and multi-file code review on 8 GB+ RAM iPhones.",
            category: .coding,
            quantization: "Q4_K_M",
            parameterCount: "7B",
            downloadURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-Coder-7B-Instruct-GGUF/resolve/main/qwen2.5-coder-7b-instruct-q4_k_m.gguf")!,
            fileSizeBytes: 4_680 * MB,
            minimumRAMBytes: 5_350 * MB,
            recommendedRAMBytes: 6_100 * MB,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: false,
            templateStyle: .chatML,
            languages: ["ru", "en", "kk"],
            localFileName: "qwen2.5-coder-7b-instruct-q4_k_m.gguf"
        ),

        // 5. TEXT & DOCUMENT ANALYSIS MODELS
        ModelDescriptor(
            id: "llama-3.2-3b-instruct-q4_k_m",
            name: "Llama 3.2 3B Instruct (128K)",
            author: "Meta / Bartowski",
            summaryRU: "Оптимизирована для работы с длинными PDF/DOCX документами, суммаризации, извлечения фактов и сравнения файлов.",
            summaryKK: "Ұзын PDF/DOCX құжаттармен жұмыс істеуге, мазмұндауға және файлдарды салыстыруға оңтайландырылған.",
            summaryEN: "Optimized for long-context document Q&A, summarization, fact extraction, and multi-document comparison.",
            category: .textAnalysis,
            quantization: "Q4_K_M",
            parameterCount: "3.2B",
            downloadURL: URL(string: "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf")!,
            fileSizeBytes: 2_019 * MB,
            minimumRAMBytes: 2_800 * MB,
            recommendedRAMBytes: 3_500 * MB,
            maxContextLength: 131072,
            defaultContextLength: 8192,
            supportsReasoningTokens: false,
            templateStyle: .llama3,
            languages: ["en", "ru"],
            localFileName: "Llama-3.2-3B-Instruct-Q4_K_M.gguf"
        ),
        ModelDescriptor(
            id: "phi-4-mini-instruct-q4_k_m",
            name: "Phi-4 Mini 3.8B Instruct",
            author: "Microsoft / Bartowski",
            summaryRU: "Плотная аналитическая модель с высоким качеством работы по научным статьям, таблицам CSV/JSON и технической документации.",
            summaryKK: "Ғылыми мақалалармен, CSV/JSON кестелерімен және техникалық құжаттамамен жоғары сапада жұмыс істейтін модель.",
            summaryEN: "Dense analytical model tailored for technical documentation, structured JSON/CSV analysis, and research synthesis.",
            category: .textAnalysis,
            quantization: "Q4_K_M",
            parameterCount: "3.8B",
            downloadURL: URL(string: "https://huggingface.co/bartowski/microsoft_Phi-4-mini-instruct-GGUF/resolve/main/microsoft_Phi-4-mini-instruct-Q4_K_M.gguf")!,
            fileSizeBytes: 2_490 * MB,
            minimumRAMBytes: 3_250 * MB,
            recommendedRAMBytes: 4_000 * MB,
            maxContextLength: 32768,
            defaultContextLength: 8192,
            supportsReasoningTokens: false,
            templateStyle: .phi,
            languages: ["en", "ru"],
            localFileName: "microsoft_Phi-4-mini-instruct-Q4_K_M.gguf"
        )
    ]
}

// MARK: - GGUF Binary Header Validator (Section 14)

public enum GGUFFileValidator {
    /// Verifies that a downloaded or imported file has a genuine `GGUF` magic header (version 2 or 3) and non-truncated header.
    public static func validateGGUFFile(at url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize >= 1024 else {
            throw NovaSeekError.invalidGGUFFile("Размер файла слишком мал (\(fileSize) байт) — загрузка не завершена или ссылка неверна.")
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 24), header.count >= 24 else {
            throw NovaSeekError.invalidGGUFFile("Не удалось прочитать заголовок GGUF.")
        }

        // Magic bytes: 'G' (0x47), 'G' (0x47), 'U' (0x55), 'F' (0x46)
        guard header[0] == 0x47, header[1] == 0x47, header[2] == 0x55, header[3] == 0x46 else {
            throw NovaSeekError.invalidGGUFFile("Неверная сигнатура файла (ожидается GGUF).")
        }

        let version = UInt32(header[4]) | (UInt32(header[5]) << 8) | (UInt32(header[6]) << 16) | (UInt32(header[7]) << 24)
        guard version == 2 || version == 3 else {
            throw NovaSeekError.invalidGGUFFile("Версия формата GGUF v\(version) не поддерживается (требуется v2 или v3).")
        }

        return fileSize
    }
}

// MARK: - Model Store & Resumable Downloader

@MainActor
public final class ModelStore: NSObject, ObservableObject {
    private let db: SQLiteDatabaseManager
    public let modelsDirectoryURL: URL

    @Published public private(set) var catalog: [ModelDescriptor] = CuratedModelCatalog.models
    @Published public private(set) var installedModels: [InstalledModelRecord] = []
    @Published public private(set) var activeDownloads: [String: ModelDownloadProgress] = [:]
    @Published public var lastErrorMessage: String?

    private var urlSession: URLSession!
    private var downloadTasks: [String: URLSessionDownloadTask] = [:]
    private var resumeDataMap: [String: Data] = [:]
    private var descriptorByTaskID: [Int: ModelDescriptor] = [:]
    private var speedTrackers: [Int: (lastTime: TimeInterval, lastBytes: Int64)] = [:]

    public init(database: SQLiteDatabaseManager = .shared, customDirectory: URL? = nil) {
        self.db = database
        if let customDirectory {
            self.modelsDirectoryURL = customDirectory
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.modelsDirectoryURL = base.appendingPathComponent("Models", isDirectory: true)
        }
        super.init()

        try? FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        iOSDataProtectionEnforcer.hardenDirectoryAndContents(at: modelsDirectoryURL, allowSystemBackup: false)

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.timeoutIntervalForResource = 60 * 60 * 6 // Up to 6 hours for multi-GB models
        self.urlSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)

        reloadInstalledModels()
    }

    public func reloadInstalledModels() {
        let records = (try? db.fetchInstalledModels()) ?? []
        // Keep only records whose file actually exists on disk
        var valid: [InstalledModelRecord] = []
        for rec in records {
            let fileURL = resolveLocalURL(for: rec)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                valid.append(rec)
            } else {
                try? db.deleteInstalledModel(id: rec.id)
            }
        }
        self.installedModels = valid
    }

    public func resolveLocalURL(for record: InstalledModelRecord) -> URL {
        modelsDirectoryURL.appendingPathComponent(record.localRelativePath)
    }

    public func isInstalled(_ modelID: String) -> Bool {
        installedModels.contains(where: { $0.id == modelID })
    }

    public func compatibility(for descriptor: ModelDescriptor, loadedModelBytes: Int64 = 0) -> ModelCompatibilityVerdict {
        DeviceHardwareMonitor.assessCompatibility(
            for: descriptor,
            isAlreadyDownloaded: isInstalled(descriptor.id),
            currentlyLoadedModelBytes: loadedModelBytes
        )
    }

    // MARK: - Download Lifecycle (Never auto-downloads without explicit user tap!)

    public func startDownload(_ descriptor: ModelDescriptor, allowNetworkDownloads: Bool = true) throws {
        guard allowNetworkDownloads else {
            throw NovaSeekError.modelLoadFailed("Сетевая загрузка моделей отключена пользователем в разделе «Privacy & Security».")
        }
        try NetworkSecurityAuditor.shared.validateOutgoingURL(descriptor.downloadURL, purpose: .modelDownload)
        if isInstalled(descriptor.id) { return }
        if downloadTasks[descriptor.id] != nil { return }

        let verdict = compatibility(for: descriptor)
        if case .insufficientDiskSpace(let avail, let req) = verdict {
            throw NovaSeekError.insufficientDiskSpace(requiredBytes: req, availableBytes: avail)
        }

        let task: URLSessionDownloadTask
        if let resumeData = resumeDataMap.removeValue(forKey: descriptor.id) {
            task = urlSession.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: descriptor.downloadURL)
            request.setValue("NovaSeek-iOS/1.0", forHTTPHeaderField: "User-Agent")
            task = urlSession.downloadTask(with: request)
        }

        downloadTasks[descriptor.id] = task
        descriptorByTaskID[task.taskIdentifier] = descriptor
        activeDownloads[descriptor.id] = ModelDownloadProgress(
            modelID: descriptor.id,
            fractionCompleted: 0,
            bytesWritten: 0,
            totalBytesExpected: descriptor.fileSizeBytes
        )
        task.resume()
    }

    public func pauseDownload(modelID: String) {
        guard let task = downloadTasks.removeValue(forKey: modelID) else { return }
        descriptorByTaskID.removeValue(forKey: task.taskIdentifier)
        task.cancel { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                if let data {
                    self.resumeDataMap[modelID] = data
                }
                if var prog = self.activeDownloads[modelID] {
                    prog.isPaused = true
                    prog.speedBytesPerSec = 0
                    self.activeDownloads[modelID] = prog
                }
            }
        }
    }

    public func cancelDownload(modelID: String) {
        if let task = downloadTasks.removeValue(forKey: modelID) {
            descriptorByTaskID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        resumeDataMap.removeValue(forKey: modelID)
        activeDownloads.removeValue(forKey: modelID)
    }

    public func deleteInstalledModel(id: String) throws {
        guard let rec = installedModels.first(where: { $0.id == id }) else { return }
        let fileURL = resolveLocalURL(for: rec)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        try db.deleteInstalledModel(id: id)
        reloadInstalledModels()
    }

    /// Allows importing a local `.gguf` or `.mlmodelc` directly from the iOS Files app without internet.
    @discardableResult
    public func importLocalModelFile(
        from sourceURL: URL,
        category: ModelCategory = .general,
        templateStyle: ChatTemplateStyle = .chatML,
        supportsReasoning: Bool = false
    ) throws -> InstalledModelRecord {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let fileName = sourceURL.lastPathComponent
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard ext == "gguf" || ext == "mlmodelc" else {
            throw NovaSeekError.invalidGGUFFile("Поддерживаются только файлы .gguf и .mlmodelc.")
        }

        let destinationURL = modelsDirectoryURL.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)

        let verifiedBytes: Int64
        if ext == "gguf" {
            do {
                verifiedBytes = try GGUFFileValidator.validateGGUFFile(at: destinationURL)
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                throw error
            }
        } else {
            let attrs = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
            verifiedBytes = (attrs[.size] as? NSNumber)?.int64Value ?? (512 * 1024 * 1024)
        }

        let lowerName = fileName.lowercased()
        let autoReasoning = supportsReasoning || lowerName.contains("r1") || lowerName.contains("reason") || lowerName.contains("qwen3")
        let autoTemplate: ChatTemplateStyle = lowerName.contains("deepseek-r1") ? .deepSeekR1
            : lowerName.contains("llama-3") ? .llama3
            : lowerName.contains("gemma") ? .gemma
            : lowerName.contains("phi-") ? .phi
            : templateStyle

        let cleanID = "local-\(fileName.lowercased().replacingOccurrences(of: " ", with: "-"))"
        let descriptor = ModelDescriptor(
            id: cleanID,
            name: (fileName as NSString).deletingPathExtension,
            author: "Локальный файл",
            summaryRU: "Импортированная пользователем локальная модель (\(fileName)).",
            summaryKK: "Пайдаланушы импорттаған жергілікті модель (\(fileName)).",
            summaryEN: "User-imported local model (\(fileName)).",
            category: category,
            format: ext == "gguf" ? .gguf : .coreML,
            quantization: "Local",
            parameterCount: ByteCountFormatter.string(fromByteCount: verifiedBytes, countStyle: .file),
            downloadURL: destinationURL,
            fileSizeBytes: verifiedBytes,
            minimumRAMBytes: verifiedBytes + 550 * 1024 * 1024,
            recommendedRAMBytes: verifiedBytes + 1024 * 1024 * 1024,
            maxContextLength: 32768,
            defaultContextLength: 4096,
            supportsReasoningTokens: autoReasoning,
            templateStyle: autoTemplate,
            localFileName: fileName
        )

        let record = InstalledModelRecord(
            id: cleanID,
            descriptor: descriptor,
            localRelativePath: fileName,
            verifiedFileSize: verifiedBytes
        )
        try db.saveInstalledModel(record)
        if !catalog.contains(where: { $0.id == descriptor.id }) {
            catalog.insert(descriptor, at: 0)
        }
        reloadInstalledModels()
        return record
    }

    public func markModelUsed(id: String) {
        guard var rec = installedModels.first(where: { $0.id == id }) else { return }
        rec.lastUsedAt = Date()
        try? db.saveInstalledModel(rec)
        reloadInstalledModels()
    }
}

extension ModelStore: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        var cfError: CFError?
        if SecTrustEvaluateWithError(serverTrust, &cfError) {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        let now = Date().timeIntervalSince1970
        Task { @MainActor in
            guard let descriptor = self.descriptorByTaskID[taskID] else { return }
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : descriptor.fileSizeBytes
            let fraction = expected > 0 ? min(1.0, Double(totalBytesWritten) / Double(expected)) : 0

            var speed: Double = self.activeDownloads[descriptor.id]?.speedBytesPerSec ?? 0
            if let prev = self.speedTrackers[taskID] {
                let dt = now - prev.lastTime
                if dt >= 0.4 {
                    speed = Double(totalBytesWritten - prev.lastBytes) / dt
                    self.speedTrackers[taskID] = (now, totalBytesWritten)
                }
            } else {
                self.speedTrackers[taskID] = (now, totalBytesWritten)
            }

            self.activeDownloads[descriptor.id] = ModelDownloadProgress(
                modelID: descriptor.id,
                fractionCompleted: fraction,
                bytesWritten: totalBytesWritten,
                totalBytesExpected: expected,
                speedBytesPerSec: max(0, speed),
                isPaused: false
            )
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        // Move downloaded temporary file immediately before URLSession deletes it on return!
        let tempCopyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("novaseek_dl_\(UUID().uuidString).gguf")
        let moveError: Error?
        do {
            if FileManager.default.fileExists(atPath: tempCopyURL.path) {
                try FileManager.default.removeItem(at: tempCopyURL)
            }
            try FileManager.default.moveItem(at: location, to: tempCopyURL)
            moveError = nil
        } catch {
            moveError = error
        }

        Task { @MainActor in
            defer {
                self.speedTrackers.removeValue(forKey: taskID)
                if let desc = self.descriptorByTaskID.removeValue(forKey: taskID) {
                    self.downloadTasks.removeValue(forKey: desc.id)
                    self.activeDownloads.removeValue(forKey: desc.id)
                }
            }

            guard let descriptor = self.descriptorByTaskID[taskID] else {
                try? FileManager.default.removeItem(at: tempCopyURL)
                return
            }
            if let moveError {
                self.lastErrorMessage = moveError.localizedDescription
                return
            }

            let finalURL = self.modelsDirectoryURL.appendingPathComponent(descriptor.localFileName)
            do {
                let verifiedSize = try GGUFFileValidator.validateGGUFFile(at: tempCopyURL)
                let computedSHA = try NetworkSecurityAuditor.computeFileSHA256(
                    at: tempCopyURL,
                    expectedHex: descriptor.sha256
                )
                if FileManager.default.fileExists(atPath: finalURL.path) {
                    try FileManager.default.removeItem(at: finalURL)
                }
                try FileManager.default.moveItem(at: tempCopyURL, to: finalURL)
                iOSDataProtectionEnforcer.applyAttributes(to: finalURL, allowSystemBackup: false)

                NetworkSecurityAuditor.shared.recordCompletedRequest(
                    purpose: .modelDownload,
                    url: descriptor.downloadURL,
                    sanitizedSummary: "Проверена модель \(descriptor.name) (SHA-256: \(computedSHA.prefix(12))…)",
                    statusCode: 200,
                    bytes: verifiedSize
                )

                var verifiedDescriptor = descriptor
                verifiedDescriptor.sha256 = computedSHA
                let record = InstalledModelRecord(
                    id: descriptor.id,
                    descriptor: verifiedDescriptor,
                    localRelativePath: descriptor.localFileName,
                    verifiedFileSize: verifiedSize
                )
                try self.db.saveInstalledModel(record)
                self.reloadInstalledModels()
            } catch {
                try? FileManager.default.removeItem(at: tempCopyURL)
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        let taskID = task.taskIdentifier
        Task { @MainActor in
            if let desc = self.descriptorByTaskID.removeValue(forKey: taskID) {
                self.downloadTasks.removeValue(forKey: desc.id)
                if let resumeData = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                    self.resumeDataMap[desc.id] = resumeData
                    if var prog = self.activeDownloads[desc.id] {
                        prog.isPaused = true
                        prog.speedBytesPerSec = 0
                        self.activeDownloads[desc.id] = prog
                    }
                } else {
                    self.activeDownloads.removeValue(forKey: desc.id)
                }
            }
            self.lastErrorMessage = error.localizedDescription
        }
    }
}
