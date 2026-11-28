// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NovaSeekCore",
    defaultLocalization: "ru",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
        .library(name: "SecurityManager", targets: ["SecurityManager"]),
        .library(name: "DatabaseManager", targets: ["DatabaseManager"]),
        .library(name: "SettingsManager", targets: ["SettingsManager"]),
        .library(name: "MemoryManager", targets: ["MemoryManager"]),
        .library(name: "FileProcessor", targets: ["FileProcessor"]),
        .library(name: "DeepSeekImporter", targets: ["DeepSeekImporter"]),
        .library(name: "ConversationManager", targets: ["ConversationManager"]),
        .library(name: "WebSearchEngine", targets: ["WebSearchEngine"]),
        .library(name: "ModelManager", targets: ["ModelManager"]),
        .library(name: "LocalAIEngine", targets: ["LocalAIEngine"]),
        .library(name: "ChatEngine", targets: ["ChatEngine"]),
        .library(name: "UIComponents", targets: ["UIComponents"])
    ],
    dependencies: [
        .package(url: "https://github.com/mattt/llama.swift", .upToNextMajor(from: "2.10549.0"))
    ],
    targets: [
        // 1. AppCore — Domain entities, protocols, hardware diagnostics, localization (RU/KK/EN)
        .target(
            name: "AppCore",
            dependencies: []
        ),

        // 2. SecurityManager — AES-256-GCM Vault, Keychain + Secure Enclave, Face ID, Strict TLS & Network Audit
        .target(
            name: "SecurityManager",
            dependencies: ["AppCore"]
        ),

        // 3. DatabaseManager — Encrypted SQLite3 (AES-256-GCM + HMAC Blind Search + WAL)
        .target(
            name: "DatabaseManager",
            dependencies: ["AppCore", "SecurityManager"],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),

        // 4. SettingsManager — Persistent app, generation, router, security, and localization settings
        .target(
            name: "SettingsManager",
            dependencies: ["AppCore", "SecurityManager", "DatabaseManager"]
        ),

        // 5. MemoryManager — Encrypted local long-term user facts & preference memory
        .target(
            name: "MemoryManager",
            dependencies: ["AppCore", "SecurityManager", "DatabaseManager"]
        ),

        // 6. FileProcessor — Local PDF, DOCX, TXT, CSV, JSON, Markdown & Source Code extractor
        .target(
            name: "FileProcessor",
            dependencies: ["AppCore"],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),

        // 7. DeepSeekImporter — JSON & ZIP DeepSeek export parser with deduplication & Zip-Slip safety
        .target(
            name: "DeepSeekImporter",
            dependencies: ["AppCore", "SecurityManager", "DatabaseManager"],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),

        // 8. ConversationManager — Chat history, folders, pinning, export & smart context window manager
        .target(
            name: "ConversationManager",
            dependencies: ["AppCore", "SecurityManager", "DatabaseManager", "MemoryManager", "FileProcessor"]
        ),

        // 9. WebSearchEngine — HTTPS/TLS verified privacy-preserving multi-provider search & citation engine
        .target(
            name: "WebSearchEngine",
            dependencies: ["AppCore", "SecurityManager"]
        ),

        // 10. ModelManager — GGUF & CoreML catalog, SHA-256 & header validator, resumable HTTPS downloader
        .target(
            name: "ModelManager",
            dependencies: ["AppCore", "SecurityManager", "DatabaseManager"]
        ),

        // 11. LocalAIEngine — llama.cpp (Metal GPU) + CoreML runner + Smart Model Router
        .target(
            name: "LocalAIEngine",
            dependencies: [
                "AppCore",
                "ModelManager",
                "SettingsManager",
                .product(name: "LlamaSwift", package: "llama.swift")
            ],
            linkerSettings: [
                .linkedFramework("Metal", .when(platforms: [.iOS, .macOS])),
                .linkedFramework("Accelerate", .when(platforms: [.iOS, .macOS])),
                .linkedFramework("CoreML", .when(platforms: [.iOS, .macOS]))
            ]
        ),

        // 12. ChatEngine — End-to-end streaming orchestrator, modes, autonomous search & instant stop
        .target(
            name: "ChatEngine",
            dependencies: [
                "AppCore",
                "SecurityManager",
                "DatabaseManager",
                "SettingsManager",
                "MemoryManager",
                "FileProcessor",
                "DeepSeekImporter",
                "ConversationManager",
                "WebSearchEngine",
                "ModelManager",
                "LocalAIEngine"
            ]
        ),

        // 13. UIComponents — Native SwiftUI iPhone UI, Privacy & Security Dashboard, Face ID Shield
        .target(
            name: "UIComponents",
            dependencies: [
                "AppCore",
                "SecurityManager",
                "DatabaseManager",
                "SettingsManager",
                "MemoryManager",
                "FileProcessor",
                "DeepSeekImporter",
                "ConversationManager",
                "WebSearchEngine",
                "ModelManager",
                "LocalAIEngine",
                "ChatEngine"
            ]
        ),

        // Unit, Integration & Security Test Suite
        .testTarget(
            name: "NovaSeekTests",
            dependencies: [
                "AppCore",
                "SecurityManager",
                "DatabaseManager",
                "SettingsManager",
                "MemoryManager",
                "FileProcessor",
                "DeepSeekImporter",
                "ConversationManager",
                "WebSearchEngine",
                "ModelManager",
                "LocalAIEngine",
                "ChatEngine"
            ]
        )
    ]
)
