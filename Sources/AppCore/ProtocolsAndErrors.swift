import Foundation

// MARK: - Core Architecture Protocols (Section 16: Swappable AI Engine & Clean Interfaces)

public enum GenerationStreamEvent: Sendable {
    case promptEvaluated(promptTokens: Int, timeToFirstTokenMs: Double)
    case reasoningToken(String)
    case answerToken(String)
    case completed(GenerationMetrics)
}

public struct PromptTurn: Sendable, Equatable {
    public let role: MessageRole
    public let content: String

    public init(role: MessageRole, content: String) {
        self.role = role
        self.content = content
    }
}

public protocol AIBackendProtocol: AnyObject, Sendable {
    var backendIdentifier: String { get }
    var loadedModel: InstalledModelRecord? { get async }
    var isModelLoaded: Bool { get async }

    func loadModel(
        _ record: InstalledModelRecord,
        modelFileURL: URL,
        contextLength: Int,
        gpuLayers: Int32,
        threads: Int
    ) async throws

    func unloadModel() async

    func clearKVCache() async

    func generateStream(
        turns: [PromptTurn],
        parameters: GenerationParameters,
        forceReasoningPrefix: Bool
    ) -> AsyncThrowingStream<GenerationStreamEvent, Error>

    func stopGenerationImmediately()
}

public struct WebSearchResultItem: Codable, Hashable, Sendable {
    public let title: String
    public let url: URL
    public let domain: String
    public let snippet: String
    public let providerName: String

    public init(title: String, url: URL, domain: String, snippet: String, providerName: String) {
        self.title = title
        self.url = url
        self.domain = domain
        self.snippet = snippet
        self.providerName = providerName
    }
}

public protocol SearchProviderProtocol: Sendable {
    var providerName: String { get }
    func search(query: String, maxResults: Int, language: AppLanguage) async throws -> [WebSearchResultItem]
}

// MARK: - Domain Errors

public enum NovaSeekError: LocalizedError, Sendable {
    case databaseError(String)
    case modelNotFound(String)
    case noInstalledModels
    case modelIncompatibleWithDevice(String)
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case invalidGGUFFile(String)
    case modelLoadFailed(String)
    case inferenceFailed(String)
    case importCorruptedArchive(String)
    case importSecurityViolation(String)
    case importUnsupportedFormat(String)
    case fileProcessingFailed(String)
    case fileTooLarge(maxMB: Int)
    case searchUnavailable(String)
    case accessProtectedOrCaptcha(URL)
    case networkOffline

    public var errorDescription: String? {
        switch self {
        case .databaseError(let msg):
            return "Ошибка базы данных: \(msg)"
        case .modelNotFound(let id):
            return "Модель «\(id)» не найдена."
        case .noInstalledModels:
            return "Нет установленных локальных моделей. Откройте «Менеджер моделей» и скачайте подходящую GGUF-модель для вашего iPhone."
        case .modelIncompatibleWithDevice(let reason):
            return "Модель превышает доступную память этого iPhone: \(reason)"
        case .insufficientDiskSpace(let req, let avail):
            let reqGB = ByteCountFormatter.string(fromByteCount: req, countStyle: .file)
            let availGB = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
            return "Недостаточно свободного места: требуется \(reqGB), доступно \(availGB)."
        case .invalidGGUFFile(let detail):
            return "Повреждённый или неподдерживаемый файл модели: \(detail)"
        case .modelLoadFailed(let detail):
            return "Не удалось загрузить модель в память: \(detail)"
        case .inferenceFailed(let detail):
            return "Ошибка генерации ответа: \(detail)"
        case .importCorruptedArchive(let detail):
            return "Повреждённый файл экспорта DeepSeek: \(detail)"
        case .importSecurityViolation(let detail):
            return "Импорт заблокирован системой безопасности: \(detail)"
        case .importUnsupportedFormat(let detail):
            return "Неподдерживаемый формат файла импорта: \(detail)"
        case .fileProcessingFailed(let detail):
            return "Не удалось обработать прикреплённый файл: \(detail)"
        case .fileTooLarge(let maxMB):
            return "Файл превышает безопасный локальный лимит (\(maxMB) МБ)."
        case .searchUnavailable(let detail):
            return "Веб-поиск временно недоступен: \(detail)"
        case .accessProtectedOrCaptcha(let url):
            return "Сайт \(url.host ?? url.absoluteString) защищён CAPTCHA или требует авторизации — пропущен в соответствии с правилами безопасности."
        case .networkOffline:
            return "Отсутствует подключение к интернету. Локальный ИИ продолжает работать офлайн."
        }
    }
}
