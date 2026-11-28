# NovaSeek — Персональный локальный AI-ассистент для iPhone

**NovaSeek** — полноценное нативное iOS-приложение на **Swift + SwiftUI + llama.cpp (Metal GPU) + Core ML + SQLite (WAL + FTS5)**, созданное как автономная приватная альтернатива DeepSeek для личного использования на iPhone.

- **Без регистрации, аккаунтов, подписок и обязательных API-ключей.**
- **100% локальное хранение переписок и памяти на iPhone** (исключено из автовыгрузки в облако).
- **Работа офлайн** с квантованными GGUF-моделями (`Qwen 2.5/3`, `DeepSeek-R1 Distill`, `Gemma 3`, `Llama 3.2`, `Phi-4 Mini`) и ускорением на GPU Apple Silicon через **Metal**.
- **Полный импорт истории из DeepSeek** (`.json`, `.zip`, `mapping` + `fragments` с сохранением `<think>`, Markdown, кода, таблиц и продолжением длинных диалогов).
- **Автономный приватный Web Search** без платных ключей (DuckDuckGo + Wikipedia RU/KK/EN + Hacker News) с передачей только короткого поискового запроса и кликабельными источниками.

---

## Модульная архитектура (12 независимых модулей)

| Модуль | Назначение |
|---|---|
| `AppCore` | Доменные сущности, протоколы (`AIBackendProtocol`, `SearchProviderProtocol`), мониторинг памяти iPhone (`os_proc_available_memory`, Metal), локализация (`Русский`, `Қазақша`, `English`) |
| `SecurityManager` | Шифрование `AES-256-GCM` (`CryptoKit`), управление ключами в `Apple Keychain` + `Secure Enclave` (ECIES P-256), `Face ID` / Passcode (`LocalAuthentication`), строгая проверка `TLS 1.2+` / `X.509` и аудит сети |
| `DatabaseManager` | Полностью зашифрованное хранилище `SQLite3` (`AES-256-GCM` с привязкой к AAD строк + слепой `HMAC-SHA256` индекс поиска без открытого текста на диске), зашифрованные резервные копии `.novaseekvault` (`PBKDF2-HMAC-SHA256`) |
| `SettingsManager` | Реактивное хранение настроек генерации (`Temperature`, `Top-P`, `Top-K`, `Max Tokens`, `Context`), `System Prompt`, языка и темы |
| `MemoryManager` | Долговременная локальная память фактов о пользователе (отдельно от контекстного окна модели) с автоизвлечением и редактором |
| `FileProcessor` | Локальное извлечение текста и метаданных из `PDF`, `DOCX`, `TXT`, `JSON`, `CSV`, `Markdown`, `Swift`, `Python`, `JS/TS`, `C/C++` и др. |
| `DeepSeekImporter` | Импорт JSON и ZIP экспортов DeepSeek с защитой от дубликатов (SHA-256), `Zip-Slip`, `Zip-Bomb`, проверкой `CRC-32` и извлечением `<think>` |
| `ConversationManager` | Управление чатами, папками, закреплением, экспортом в Markdown/JSON и неразрушающим сжатием длинного контекста |
| `WebSearchEngine` | Автономный классификатор свежести, приватная дистилляция запроса, мультипровайдерный поиск, фильтрация антибот/CAPTCHA страниц |
| `ModelManager` | Каталог GGUF-моделей по 5 категориям, проверка заголовков GGUF v2/v3, оценка ОЗУ/диска, докачка (`URLSessionDownloadDelegate`) и локальный импорт `.gguf` |
| `LocalAIEngine` | Нативный бэкенд `llama.cpp` (`LlamaSwift` C API + Metal GPU), `CoreMLInferenceBackend`, потоковый декодер UTF-8 и `<think>`, `SmartModelRouter` |
| `ChatEngine` | Центральный оркестратор потоковой генерации, режимов работы (`Chat`, `Reasoning`, `Coding`, `Writing`, `Web Search`), мгновенной остановки и догенерации |
| `UIComponents` | Нативный интерфейс iPhone на SwiftUI + просмотрщик веб-источников на `WKWebView` |

---

## Реальные аппаратные ограничения iOS и как они решены

1. **Лимит оперативной памяти процесса (Jetsam) на iPhone**:
   - В [`App/NovaSeek.entitlements`](App/NovaSeek.entitlements) включён официальный ключ Apple `com.apple.developer.kernel.increased-memory-limit`, увеличивающий доступный лимит ОЗУ на iPhone.
   - Оценка совместимости опирается не на «паспортный» объём чипа, а на системный вызов ядра `os_proc_available_memory()`:
     - **iPhone с 4 ГБ ОЗУ**: рекомендуются модели `1.5B–1.7B Q4_K_M` (~1.1 ГБ).
     - **iPhone с 6 ГБ ОЗУ**: оптимальны модели `3B–4B Q4_K_M` (~2.0–2.5 ГБ).
     - **iPhone с 8 ГБ+ ОЗУ (15 Pro / 16 / 17)**: доступны модели `7B Q4_K_M` (`DeepSeek-R1 Distill 7B`, `Qwen 2.5 Coder 7B`, ~4.68 ГБ) при активном `increased-memory-limit`.
2. **Защита от аварийного завершения Metal GPU в фоне**:
   - При сворачивании приложения (`willResignActiveNotification`) активная отправка команд в Metal мгновенно останавливается, а журнал `SQLite WAL` сбрасывается на диск без потери сгенерированного текста.

---

## Сборка и установка на реальный iPhone

### Вариант 1: Через Xcode 16+ на macOS
```bash
brew install xcodegen
xcodegen generate
open NovaSeek.xcodeproj
```
1. В настройках таргета **NovaSeek → Signing & Capabilities** укажите ваш Team (Apple ID).
2. Подключите iPhone по кабелю и нажмите **Run (`⌘R`)**.
3. Для запуска модульных тестов всех 12 пакетов выполните:
   ```bash
   swift test
   ```

### Вариант 2: Автоматическая облачная сборка `.ipa` без Mac (GitHub Actions)
В репозитории настроен workflow [`.github/workflows/ios-build-and-test.yml`](.github/workflows/ios-build-and-test.yml):
1. Загрузите проект в приватный GitHub-репозиторий.
2. GitHub Actions на раннере `macos-15` автоматически прогонит `swift test` и соберёт `NovaSeek-iPhone.ipa`, который можно подписать и установить через AltStore / SideStore / Sideloadly.
