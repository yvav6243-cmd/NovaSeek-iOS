import Foundation
import Combine
import AppCore
import SecurityManager
import DatabaseManager

@MainActor
public final class SettingsStore: ObservableObject {
    private let db: SQLiteDatabaseManager

    @Published public var language: AppLanguage {
        didSet { persist("language", language.rawValue) }
    }

    @Published public var theme: AppTheme {
        didSet { persist("theme", theme.rawValue) }
    }

    @Published public var customSystemPrompt: String {
        didSet { persist("customSystemPrompt", customSystemPrompt) }
    }

    @Published public var temperature: Float {
        didSet { persist("temperature", String(temperature)) }
    }

    @Published public var topP: Float {
        didSet { persist("topP", String(topP)) }
    }

    @Published public var topK: Int32 {
        didSet { persist("topK", String(topK)) }
    }

    @Published public var repeatPenalty: Float {
        didSet { persist("repeatPenalty", String(repeatPenalty)) }
    }

    @Published public var maxResponseTokens: Int {
        didSet { persist("maxResponseTokens", String(maxResponseTokens)) }
    }

    @Published public var contextWindowTokens: Int {
        didSet { persist("contextWindowTokens", String(contextWindowTokens)) }
    }

    @Published public var gpuLayers: Int32 {
        didSet { persist("gpuLayers", String(gpuLayers)) }
    }

    @Published public var smartRouterEnabled: Bool {
        didSet { persist("smartRouterEnabled", smartRouterEnabled ? "1" : "0") }
    }

    @Published public var selectedModelID: String? {
        didSet { persist("selectedModelID", selectedModelID ?? "") }
    }

    @Published public var webSearchEnabled: Bool {
        didSet { persist("webSearchEnabled", webSearchEnabled ? "1" : "0") }
    }

    @Published public var autonomousWebSearchEnabled: Bool {
        didSet { persist("autonomousWebSearchEnabled", autonomousWebSearchEnabled ? "1" : "0") }
    }

    @Published public var memoryEnabled: Bool {
        didSet { persist("memoryEnabled", memoryEnabled ? "1" : "0") }
    }

    @Published public var autoExtractMemory: Bool {
        didSet { persist("autoExtractMemory", autoExtractMemory ? "1" : "0") }
    }

    @Published public var unloadModelOnBackgroundWarning: Bool {
        didSet { persist("unloadModelOnBackgroundWarning", unloadModelOnBackgroundWarning ? "1" : "0") }
    }

    // MARK: - Section 20: Maximum Security & Privacy Settings

    @Published public var requireFaceID: Bool {
        didSet { persist("requireFaceID", requireFaceID ? "1" : "0") }
    }

    @Published public var allowPasscodeFallback: Bool {
        didSet { persist("allowPasscodeFallback", allowPasscodeFallback ? "1" : "0") }
    }

    @Published public var autoLockTimeout: AutoLockTimeout {
        didSet { persist("autoLockTimeout", String(autoLockTimeout.rawValue)) }
    }

    @Published public var hideContentInAppSwitcher: Bool {
        didSet { persist("hideContentInAppSwitcher", hideContentInAppSwitcher ? "1" : "0") }
    }

    @Published public var allowSystemCloudBackups: Bool {
        didSet {
            persist("allowSystemCloudBackups", allowSystemCloudBackups ? "1" : "0")
            db.updateBackupExclusionPolicy(allowSystemBackup: allowSystemCloudBackups)
        }
    }

    @Published public var allowModelNetworkDownloads: Bool {
        didSet { persist("allowModelNetworkDownloads", allowModelNetworkDownloads ? "1" : "0") }
    }

    public init(database: SQLiteDatabaseManager = .shared) {
        self.db = database

        let savedLang = database.getSetting(forKey: "language").flatMap(AppLanguage.init(rawValue:))
        self.language = savedLang ?? .russian

        let savedTheme = database.getSetting(forKey: "theme").flatMap(AppTheme.init(rawValue:))
        self.theme = savedTheme ?? .system

        self.customSystemPrompt = database.getSetting(forKey: "customSystemPrompt") ?? ""
        self.temperature = database.getSetting(forKey: "temperature").flatMap(Float.init) ?? 0.7
        self.topP = database.getSetting(forKey: "topP").flatMap(Float.init) ?? 0.9
        self.topK = database.getSetting(forKey: "topK").flatMap(Int32.init) ?? 40
        self.repeatPenalty = database.getSetting(forKey: "repeatPenalty").flatMap(Float.init) ?? 1.1
        self.maxResponseTokens = database.getSetting(forKey: "maxResponseTokens").flatMap(Int.init) ?? 2048
        self.contextWindowTokens = database.getSetting(forKey: "contextWindowTokens").flatMap(Int.init) ?? 4096
        self.gpuLayers = database.getSetting(forKey: "gpuLayers").flatMap(Int32.init) ?? 99
        self.smartRouterEnabled = (database.getSetting(forKey: "smartRouterEnabled") ?? "1") == "1"

        let modelRaw = database.getSetting(forKey: "selectedModelID") ?? ""
        self.selectedModelID = modelRaw.isEmpty ? nil : modelRaw

        self.webSearchEnabled = (database.getSetting(forKey: "webSearchEnabled") ?? "1") == "1"
        self.autonomousWebSearchEnabled = (database.getSetting(forKey: "autonomousWebSearchEnabled") ?? "1") == "1"
        self.memoryEnabled = (database.getSetting(forKey: "memoryEnabled") ?? "1") == "1"
        self.autoExtractMemory = (database.getSetting(forKey: "autoExtractMemory") ?? "1") == "1"
        self.unloadModelOnBackgroundWarning = (database.getSetting(forKey: "unloadModelOnBackgroundWarning") ?? "1") == "1"

        self.requireFaceID = (database.getSetting(forKey: "requireFaceID") ?? "0") == "1"
        self.allowPasscodeFallback = (database.getSetting(forKey: "allowPasscodeFallback") ?? "1") == "1"
        self.autoLockTimeout = database.getSetting(forKey: "autoLockTimeout")
            .flatMap(Int.init)
            .flatMap(AutoLockTimeout.init(rawValue:)) ?? .immediately
        self.hideContentInAppSwitcher = (database.getSetting(forKey: "hideContentInAppSwitcher") ?? "1") == "1"
        self.allowSystemCloudBackups = (database.getSetting(forKey: "allowSystemCloudBackups") ?? "0") == "1"
        self.allowModelNetworkDownloads = (database.getSetting(forKey: "allowModelNetworkDownloads") ?? "1") == "1"
    }

    public var currentGenerationParameters: GenerationParameters {
        GenerationParameters(
            temperature: temperature,
            topP: topP,
            topK: topK,
            repeatPenalty: repeatPenalty,
            maxTokens: maxResponseTokens,
            contextLength: contextWindowTokens,
            gpuLayers: gpuLayers,
            cpuThreads: DeviceHardwareMonitor.optimalInferenceThreads()
        )
    }

    public func defaultSystemInstruction(for mode: WorkMode) -> String {
        let baseIdentity: String
        switch language {
        case .russian:
            baseIdentity = """
            Ты — NovaSeek, умный, быстрый и естественный персональный ИИ-собеседник, работающий локально на iPhone пользователя.
            Свободно и грамотно общайся на русском, казахском и английском языках (отвечай на языке запроса пользователя, если он не попросил иначе).
            Избегай пустых штампов, повторений и канцеляризмов. Адаптируй длину и глубину ответа под суть вопроса: на короткий вопрос отвечай чётко, на сложную задачу давай глубокий разбор.
            Используй аккуратный Markdown, формулы и блоки кода с указанием языка.
            """
        case .kazakh:
            baseIdentity = """
            Сен — NovaSeek, пайдаланушының iPhone құрылғысында жергілікті жұмыс істейтін ақылды әрі жылдам жеке ЖИ-көмекшісің.
            Қазақ, орыс және ағылшын тілдерінде еркін, табиғи және сауатты жауап бер. Жасанды шаблондар мен қайталаулардан аулақ бол.
            """
        case .english:
            baseIdentity = """
            You are NovaSeek, an intelligent, fast, natural personal AI assistant running locally on the user's iPhone.
            Communicate fluently in Russian, Kazakh, and English, matching the user's language unless asked otherwise.
            Avoid robotic clichés and repetition; adapt answer depth and length naturally to the prompt.
            """
        }

        let modeSpecific: String
        switch mode {
        case .chat:
            modeSpecific = "Веди живой, вдумчивый диалог, точно удерживая контекст прошлых реплик."
        case .reasoning:
            modeSpecific = "Тщательно проверяй логику, математические выкладки, граничные случаи и причинно-следственные связи шаг за шагом перед финальным выводом."
        case .coding:
            modeSpecific = "Пиши чистый, производительный, компилируемый код без заглушек. Объясняй архитектурные решения и проверяй обработку ошибок."
        case .writing:
            modeSpecific = "Создавай выразительные, стилистически выверенные тексты с живым ритмом, точной лексикой и ясной структурой."
        case .webSearch:
            modeSpecific = "Опирайся на предоставленные актуальные веб-источники, указывай ссылки вида [1], [2], сопоставляй факты из разных источников и честно отмечай расхождения."
        }

        var parts = [baseIdentity, modeSpecific]
        let trimmedCustom = customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            parts.append("Дополнительные инструкции пользователя:\n\(trimmedCustom)")
        }
        return parts.joined(separator: "\n\n")
    }

    public func resetToDefaults() {
        temperature = 0.7
        topP = 0.9
        topK = 40
        repeatPenalty = 1.1
        maxResponseTokens = 2048
        contextWindowTokens = 4096
        gpuLayers = 99
        customSystemPrompt = ""
        smartRouterEnabled = true
        webSearchEnabled = true
        autonomousWebSearchEnabled = true
        memoryEnabled = true
        autoExtractMemory = true
    }

    private func persist(_ key: String, _ value: String) {
        try? db.setSetting(value, forKey: key)
    }
}
