import Foundation

// MARK: - Complete RU / KK / EN Localization Engine (Section 6 & 13)

public enum L10n {
    public static func tr(_ key: Key, language: AppLanguage) -> String {
        switch language {
        case .russian: return key.ru
        case .kazakh: return key.kk
        case .english: return key.en
        }
    }

    public enum Key {
        case appName
        case appTagline
        case newChat
        case searchChatsPlaceholder
        case messagePlaceholder
        case pinnedSection
        case foldersSection
        case recentChatsSection
        case renameChat
        case deleteChat
        case pinChat
        case unpinChat
        case createFolder
        case moveToFolder
        case exportMarkdown
        case exportJSON
        case modelManager
        case importDeepSeek
        case aiMemory
        case settings
        case webSearchToggle
        case autoRouter
        case unloadModel
        case stopGeneration
        case continueAnswer
        case regenerate
        case editMessage
        case copyText
        case copyCode
        case copiedToast
        case sourcesHeader
        case thinkingHeader
        case privacySearchNotice
        case offlineReadyBadge
        case noModelInstalledTitle
        case noModelInstalledSubtitle
        case modeChat
        case modeReasoning
        case modeCoding
        case modeWriting
        case modeWebSearch
        case categoryFast
        case categoryGeneral
        case categoryReasoning
        case categoryCoding
        case categoryTextAnalysis
        case wipeAllData
        case backupData
        case restoreData
        case systemPromptTitle
        case temperatureTitle
        case topPTitle
        case maxTokensTitle
        case contextSizeTitle
        case interfaceLanguageTitle
        case themeTitle

        public var ru: String {
            switch self {
            case .appName: return "NovaSeek"
            case .appTagline: return "Персональный локальный ИИ для iPhone"
            case .newChat: return "Новый чат"
            case .searchChatsPlaceholder: return "Поиск по перепискам..."
            case .messagePlaceholder: return "Сообщение NovaSeek..."
            case .pinnedSection: return "Закреплённые"
            case .foldersSection: return "Папки"
            case .recentChatsSection: return "История диалогов"
            case .renameChat: return "Переименовать"
            case .deleteChat: return "Удалить"
            case .pinChat: return "Закрепить"
            case .unpinChat: return "Открепить"
            case .createFolder: return "Создать папку"
            case .moveToFolder: return "Переместить в папку"
            case .exportMarkdown: return "Экспорт в Markdown"
            case .exportJSON: return "Экспорт в JSON"
            case .modelManager: return "Менеджер моделей"
            case .importDeepSeek: return "Импорт из DeepSeek"
            case .aiMemory: return "Память ИИ"
            case .settings: return "Настройки"
            case .webSearchToggle: return "Поиск в сети"
            case .autoRouter: return "Умный выбор (Auto)"
            case .unloadModel: return "Выгрузить из ОЗУ"
            case .stopGeneration: return "Остановить"
            case .continueAnswer: return "Продолжить ответ"
            case .regenerate: return "Повторить"
            case .editMessage: return "Изменить запрос"
            case .copyText: return "Копировать"
            case .copyCode: return "Копировать код"
            case .copiedToast: return "Скопировано"
            case .sourcesHeader: return "Источники из интернета"
            case .thinkingHeader: return "Глубокое рассуждение"
            case .privacySearchNotice: return "При веб-поиске отправляется только короткий поисковый запрос. История переписки и файлы никогда не покидают ваш iPhone."
            case .offlineReadyBadge: return "100% локально • Без регистрации и API"
            case .noModelInstalledTitle: return "Установите локальную AI-модель"
            case .noModelInstalledSubtitle: return "Скачайте квантованную GGUF-модель один раз — и общайтесь без интернета, ключей и ограничений."
            case .modeChat: return "Общение"
            case .modeReasoning: return "Рассуждение"
            case .modeCoding: return "Код"
            case .modeWriting: return "Тексты"
            case .modeWebSearch: return "Веб-поиск"
            case .categoryFast: return "Быстрые модели"
            case .categoryGeneral: return "Универсальные"
            case .categoryReasoning: return "Reasoning (Логика)"
            case .categoryCoding: return "Программирование"
            case .categoryTextAnalysis: return "Анализ документов"
            case .wipeAllData: return "Удалить все данные"
            case .backupData: return "Создать резервную копию"
            case .restoreData: return "Восстановить из копии"
            case .systemPromptTitle: return "Системная инструкция (System Prompt)"
            case .temperatureTitle: return "Температура (креативность)"
            case .topPTitle: return "Top-P (выборка)"
            case .maxTokensTitle: return "Макс. длина ответа"
            case .contextSizeTitle: return "Окно контекста"
            case .interfaceLanguageTitle: return "Язык интерфейса"
            case .themeTitle: return "Тема оформления"
            }
        }

        public var kk: String {
            switch self {
            case .appName: return "NovaSeek"
            case .appTagline: return "iPhone-ға арналған жеке жергілікті ЖИ"
            case .newChat: return "Жаңа сұхбат"
            case .searchChatsPlaceholder: return "Сұхбаттардан іздеу..."
            case .messagePlaceholder: return "NovaSeek-ке хабарлама..."
            case .pinnedSection: return "Бекітілгендер"
            case .foldersSection: return "Қалталар"
            case .recentChatsSection: return "Сұхбат тарихы"
            case .renameChat: return "Атын өзгерту"
            case .deleteChat: return "Жою"
            case .pinChat: return "Бекіту"
            case .unpinChat: return "Бекітуден алу"
            case .createFolder: return "Қалта құру"
            case .moveToFolder: return "Қалтаға жылжыту"
            case .exportMarkdown: return "Markdown-ға экспорттау"
            case .exportJSON: return "JSON-ға экспорттау"
            case .modelManager: return "Модельдер менеджері"
            case .importDeepSeek: return "DeepSeek-тен импорттау"
            case .aiMemory: return "ЖИ жады"
            case .settings: return "Баптаулар"
            case .webSearchToggle: return "Интернеттен іздеу"
            case .autoRouter: return "Ақылды таңдау (Auto)"
            case .unloadModel: return "Жадтан босату"
            case .stopGeneration: return "Тоқтату"
            case .continueAnswer: return "Жауапты жалғастыру"
            case .regenerate: return "Қайта генерациялау"
            case .editMessage: return "Сұранысты өңдеу"
            case .copyText: return "Көшіру"
            case .copyCode: return "Кодты көшіру"
            case .copiedToast: return "Көшірілді"
            case .sourcesHeader: return "Интернет дереккөздері"
            case .thinkingHeader: return "Терең пайымдау"
            case .privacySearchNotice: return "Веб-іздеу кезінде тек қысқа іздеу сұранысы жіберіледі. Сұхбат тарихы мен файлдар iPhone-нан ешқашан шықпайды."
            case .offlineReadyBadge: return "100% жергілікті • Тіркеусіз және API-сіз"
            case .noModelInstalledTitle: return "Жергілікті ЖИ моделін орнатыңыз"
            case .noModelInstalledSubtitle: return "Квантталған GGUF моделін бір рет жүктеп алып, интернетсіз әрі шектеусіз сөйлесіңіз."
            case .modeChat: return "Сұхбат"
            case .modeReasoning: return "Пайымдау"
            case .modeCoding: return "Код"
            case .modeWriting: return "Мәтіндер"
            case .modeWebSearch: return "Веб-іздеу"
            case .categoryFast: return "Жылдам модельдер"
            case .categoryGeneral: return "Әмбебап"
            case .categoryReasoning: return "Reasoning (Логика)"
            case .categoryCoding: return "Бағдарламалау"
            case .categoryTextAnalysis: return "Құжаттарды талдау"
            case .wipeAllData: return "Барлық деректі өшіру"
            case .backupData: return "Сақтық көшірме жасау"
            case .restoreData: return "Көшірмеден қалпына келтіру"
            case .systemPromptTitle: return "Жүйелік нұсқаулық (System Prompt)"
            case .temperatureTitle: return "Температура"
            case .topPTitle: return "Top-P"
            case .maxTokensTitle: return "Макс. жауап ұзындығы"
            case .contextSizeTitle: return "Контекст терезесі"
            case .interfaceLanguageTitle: return "Интерфейс тілі"
            case .themeTitle: return "Көркемдеу тақырыбы"
            }
        }

        public var en: String {
            switch self {
            case .appName: return "NovaSeek"
            case .appTagline: return "Personal On-Device AI for iPhone"
            case .newChat: return "New Chat"
            case .searchChatsPlaceholder: return "Search conversations..."
            case .messagePlaceholder: return "Message NovaSeek..."
            case .pinnedSection: return "Pinned"
            case .foldersSection: return "Folders"
            case .recentChatsSection: return "Recent Chats"
            case .renameChat: return "Rename"
            case .deleteChat: return "Delete"
            case .pinChat: return "Pin"
            case .unpinChat: return "Unpin"
            case .createFolder: return "Create Folder"
            case .moveToFolder: return "Move to Folder"
            case .exportMarkdown: return "Export Markdown"
            case .exportJSON: return "Export JSON"
            case .modelManager: return "Model Manager"
            case .importDeepSeek: return "Import from DeepSeek"
            case .aiMemory: return "AI Memory"
            case .settings: return "Settings"
            case .webSearchToggle: return "Web Search"
            case .autoRouter: return "Smart Router (Auto)"
            case .unloadModel: return "Unload from RAM"
            case .stopGeneration: return "Stop"
            case .continueAnswer: return "Continue Answer"
            case .regenerate: return "Regenerate"
            case .editMessage: return "Edit Prompt"
            case .copyText: return "Copy"
            case .copyCode: return "Copy Code"
            case .copiedToast: return "Copied"
            case .sourcesHeader: return "Web Sources"
            case .thinkingHeader: return "Deep Reasoning"
            case .privacySearchNotice: return "Web Search sends only a short search query. Your chat history and files never leave your iPhone."
            case .offlineReadyBadge: return "100% On-Device • No Sign-Up or API Keys"
            case .noModelInstalledTitle: return "Install a Local AI Model"
            case .noModelInstalledSubtitle: return "Download a quantized GGUF model once and chat offline with zero limits or subscriptions."
            case .modeChat: return "Chat"
            case .modeReasoning: return "Reasoning"
            case .modeCoding: return "Coding"
            case .modeWriting: return "Writing"
            case .modeWebSearch: return "Web Search"
            case .categoryFast: return "Fast Models"
            case .categoryGeneral: return "General Purpose"
            case .categoryReasoning: return "Reasoning"
            case .categoryCoding: return "Coding"
            case .categoryTextAnalysis: return "Document Analysis"
            case .wipeAllData: return "Delete All Data"
            case .backupData: return "Create Backup"
            case .restoreData: return "Restore Backup"
            case .systemPromptTitle: return "System Prompt"
            case .temperatureTitle: return "Temperature"
            case .topPTitle: return "Top-P"
            case .maxTokensTitle: return "Max Response Tokens"
            case .contextSizeTitle: return "Context Window"
            case .interfaceLanguageTitle: return "Interface Language"
            case .themeTitle: return "Appearance"
            }
        }
    }

    public static func modeName(_ mode: WorkMode, language: AppLanguage) -> String {
        switch mode {
        case .chat: return tr(.modeChat, language: language)
        case .reasoning: return tr(.modeReasoning, language: language)
        case .coding: return tr(.modeCoding, language: language)
        case .writing: return tr(.modeWriting, language: language)
        case .webSearch: return tr(.modeWebSearch, language: language)
        }
    }

    public static func categoryName(_ category: ModelCategory, language: AppLanguage) -> String {
        switch category {
        case .fast: return tr(.categoryFast, language: language)
        case .general: return tr(.categoryGeneral, language: language)
        case .reasoning: return tr(.categoryReasoning, language: language)
        case .coding: return tr(.categoryCoding, language: language)
        case .textAnalysis: return tr(.categoryTextAnalysis, language: language)
        }
    }
}
