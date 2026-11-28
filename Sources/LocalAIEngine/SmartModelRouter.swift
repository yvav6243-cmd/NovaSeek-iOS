import Foundation
import AppCore

public enum DetectedTaskIntent: String, Sendable {
    case quickQuestion
    case generalConversation
    case complexReasoningOrMath
    case programmingAndCode
    case documentAnalysis
}

public struct ModelRoutingDecision: Sendable, Equatable {
    public let selectedModel: InstalledModelRecord
    public let detectedIntent: DetectedTaskIntent
    public let didSwitchFromActiveModel: Bool
    public let explanation: String
    public let missingIdealCategoryNotice: String?

    public init(
        selectedModel: InstalledModelRecord,
        detectedIntent: DetectedTaskIntent,
        didSwitchFromActiveModel: Bool,
        explanation: String,
        missingIdealCategoryNotice: String?
    ) {
        self.selectedModel = selectedModel
        self.detectedIntent = detectedIntent
        self.didSwitchFromActiveModel = didSwitchFromActiveModel
        self.explanation = explanation
        self.missingIdealCategoryNotice = missingIdealCategoryNotice
    }
}

/// Intelligent Transparent Model Router (Section 8).
/// Selects the best installed & RAM-compatible model for the concrete user task, never switching silently,
/// and clearly recommending alternatives if an ideal specialized model is not installed.
public struct SmartModelRouter: Sendable {
    public init() {}

    public func classifyIntent(
        prompt: String,
        mode: WorkMode,
        attachments: [FileAttachment]
    ) -> DetectedTaskIntent {
        if !attachments.isEmpty {
            let codeExts: Set<String> = ["swift", "py", "js", "ts", "tsx", "c", "cpp", "h", "hpp", "rs", "go", "kt", "sql"]
            if attachments.allSatisfy({ codeExts.contains($0.fileExtension.lowercased()) }) {
                return .programmingAndCode
            }
            return .documentAnalysis
        }

        switch mode {
        case .reasoning:
            return .complexReasoningOrMath
        case .coding:
            return .programmingAndCode
        case .writing, .webSearch:
            return .generalConversation
        case .chat:
            break
        }

        let lower = prompt.lowercased()

        // Code indicators
        let codeSignals = [
            "```", "func ", "struct ", "class ", "import swiftui", "def ", "async ", "await ",
            "напиши код", "исправь ошибку", "рефакторинг", "алгоритм", "sql запрос", "python",
            "swift", "javascript", "typescript", "c++", "компиляц", "баг в коде", "код жаз"
        ]
        if codeSignals.contains(where: { lower.contains($0) }) {
            return .programmingAndCode
        }

        // Math & Complex Logic Reasoning indicators
        let reasoningSignals = [
            "докажи", "интеграл", "производн", "уравнени", "вероятност", "теорем", "логическ",
            "шаг за шагом", "почему именно", "проанализируй глубоко", "математ", "олимпиад",
            "solve ", "prove ", "integral", "derivative", "step by step", "дәлелде", "теңдеу"
        ]
        if reasoningSignals.contains(where: { lower.contains($0) }) {
            return .complexReasoningOrMath
        }

        // Short everyday greeting / simple lookup -> Fast model
        if prompt.count < 75 && !prompt.contains("\n") {
            return .quickQuestion
        }

        return .generalConversation
    }

    public func selectOptimalModel(
        prompt: String,
        mode: WorkMode,
        attachments: [FileAttachment],
        installedModels: [InstalledModelRecord],
        currentlyLoadedModelID: String?,
        preferredModelID: String?,
        autoRoutingEnabled: Bool
    ) throws -> ModelRoutingDecision {
        guard !installedModels.isEmpty else {
            throw NovaSeekError.noInstalledModels
        }

        let intent = classifyIntent(prompt: prompt, mode: mode, attachments: attachments)

        // Manual override when Smart Router is disabled
        if !autoRoutingEnabled {
            if let manualID = preferredModelID ?? currentlyLoadedModelID,
               let chosen = installedModels.first(where: { $0.id == manualID }) {
                return ModelRoutingDecision(
                    selectedModel: chosen,
                    detectedIntent: intent,
                    didSwitchFromActiveModel: chosen.id != currentlyLoadedModelID && currentlyLoadedModelID != nil,
                    explanation: "Выбрана вручную: \(chosen.descriptor.name)",
                    missingIdealCategoryNotice: nil
                )
            }
        }

        // Filter models compatible with current iPhone RAM budget
        let loadedSize = installedModels.first(where: { $0.id == currentlyLoadedModelID })?.verifiedFileSize ?? 0
        let runnableModels = installedModels.filter {
            DeviceHardwareMonitor.assessCompatibility(
                for: $0.descriptor,
                isAlreadyDownloaded: true,
                currentlyLoadedModelBytes: loadedSize
            ).canLoad
        }
        let candidates = runnableModels.isEmpty ? installedModels : runnableModels

        let desiredCategory: ModelCategory
        let reasonPrefix: String
        switch intent {
        case .quickQuestion:
            desiredCategory = .fast
            reasonPrefix = "Короткий вопрос → быстрая модель"
        case .generalConversation:
            desiredCategory = .general
            reasonPrefix = "Общение и текст → универсальная модель"
        case .complexReasoningOrMath:
            desiredCategory = .reasoning
            reasonPrefix = "Сложная логика / математика → reasoning-модель"
        case .programmingAndCode:
            desiredCategory = .coding
            reasonPrefix = "Программирование → coding-модель"
        case .documentAnalysis:
            desiredCategory = .textAnalysis
            reasonPrefix = "Работа с документами → модель с большим контекстом"
        }

        // Score installed candidates transparently
        var bestRecord = candidates[0]
        var bestScore = -Double.infinity

        for rec in candidates {
            var score = 0.0
            let desc = rec.descriptor

            if desc.category == desiredCategory {
                score += 45.0
            }
            if intent == .complexReasoningOrMath && desc.supportsReasoningTokens {
                score += 30.0
            }
            if intent == .documentAnalysis && desc.maxContextLength >= 32768 {
                score += 18.0
            }
            if rec.id == preferredModelID {
                score += 8.0
            }
            // Slight hysteresis bonus to avoid unnecessary multi-GB reload if already warm and nearly equivalent
            if rec.id == currentlyLoadedModelID {
                score += 12.0
            }

            if score > bestScore {
                bestScore = score
                bestRecord = rec
            }
        }

        let hasExactCategoryInstalled = candidates.contains(where: {
            $0.descriptor.category == desiredCategory ||
            (desiredCategory == .reasoning && $0.descriptor.supportsReasoningTokens)
        })

        let missingNotice: String?
        if !hasExactCategoryInstalled {
            switch desiredCategory {
            case .reasoning:
                missingNotice = "Совет: для глубоких рассуждений в Менеджере моделей доступна специализированная DeepSeek-R1 Distill. Сейчас отвечает лучшая из установленных (\(bestRecord.descriptor.name))."
            case .coding:
                missingNotice = "Совет: для задач программирования можно установить Qwen 2.5 Coder. Сейчас используется \(bestRecord.descriptor.name)."
            case .textAnalysis:
                missingNotice = "Совет: для анализа объёмных файлов доступна категория «Анализ документов» (Llama 3.2 / Phi-4 Mini). Сейчас отвечает \(bestRecord.descriptor.name)."
            case .fast, .general:
                missingNotice = nil
            }
        } else {
            missingNotice = nil
        }

        let didSwitch = (currentlyLoadedModelID != nil && currentlyLoadedModelID != bestRecord.id)
        return ModelRoutingDecision(
            selectedModel: bestRecord,
            detectedIntent: intent,
            didSwitchFromActiveModel: didSwitch,
            explanation: "\(reasonPrefix): \(bestRecord.descriptor.name)",
            missingIdealCategoryNotice: missingNotice
        )
    }
}
