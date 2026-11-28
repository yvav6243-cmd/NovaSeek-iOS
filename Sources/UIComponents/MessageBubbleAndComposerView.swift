import SwiftUI
import AppCore
import ChatEngine

// MARK: - Single Message Row (User Bubble + DeepSeek-Style Assistant Reasoning, Citations & Actions)

public struct MessageRowView: View {
    public let message: ChatMessage
    public let language: AppLanguage
    public let isActivelyStreamingThisMessage: Bool
    public let onEditUserPrompt: (String) -> Void
    public let onRegenerate: () -> Void
    public let onContinueAnswer: () -> Void
    public let onOpenCitation: (WebCitation) -> Void
    public let onCopied: () -> Void

    @State private var isReasoningExpanded: Bool = true
    @State private var isEditingPrompt: Bool = false
    @State private var editedPromptDraft: String = ""
    @State private var selectedAttachmentPreview: FileAttachment?

    public init(
        message: ChatMessage,
        language: AppLanguage,
        isActivelyStreamingThisMessage: Bool,
        onEditUserPrompt: @escaping (String) -> Void,
        onRegenerate: @escaping () -> Void,
        onContinueAnswer: @escaping () -> Void,
        onOpenCitation: @escaping (WebCitation) -> Void,
        onCopied: @escaping () -> Void
    ) {
        self.message = message
        self.language = language
        self.isActivelyStreamingThisMessage = isActivelyStreamingThisMessage
        self.onEditUserPrompt = onEditUserPrompt
        self.onRegenerate = onRegenerate
        self.onContinueAnswer = onContinueAnswer
        self.onOpenCitation = onOpenCitation
        self.onCopied = onCopied
    }

    public var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 8) {
            if message.role == .user {
                userMessageBubble
            } else if message.role == .assistant {
                assistantMessageBlock
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
        .sheet(item: $selectedAttachmentPreview) { file in
            AttachmentPreviewSheet(attachment: file)
        }
    }

    private var userMessageBubble: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(message.attachments) { file in
                            Button {
                                selectedAttachmentPreview = file
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text.fill")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(file.fileName)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .lineLimit(1)
                                        Text(file.structureSummary)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if isEditingPrompt {
                VStack(alignment: .trailing, spacing: 8) {
                    TextField("", text: $editedPromptDraft, axis: .vertical)
                        .lineLimit(2...10)
                        .padding(10)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

                    HStack(spacing: 10) {
                        Button("Отмена") {
                            isEditingPrompt = false
                        }
                        .font(.system(size: 13.5))
                        Button("Сохранить и отправить") {
                            isEditingPrompt = false
                            onEditUserPrompt(editedPromptDraft)
                        }
                        .buttonStyle(.borderedProminent)
                        .font(.system(size: 13.5, weight: .semibold))
                    }
                }
                .frame(maxWidth: 340)
            } else {
                Text(message.content)
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.18, green: 0.42, blue: 0.98), Color(red: 0.25, green: 0.48, blue: 1.0)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    .textSelection(.enabled)
                    .contextMenu {
                        Button {
                            copyToPasteboard(message.content)
                            onCopied()
                        } label: {
                            Label(L10n.tr(.copyText, language: language), systemImage: "doc.on.doc")
                        }
                        Button {
                            editedPromptDraft = message.content
                            isEditingPrompt = true
                        } label: {
                            Label(L10n.tr(.editMessage, language: language), systemImage: "pencil")
                        }
                    }

                HStack(spacing: 12) {
                    if message.isEdited {
                        Text("изменено")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        editedPromptDraft = message.content
                        isEditingPrompt = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.leading, 36)
    }

    private var assistantMessageBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Model & Telemetry Header
            HStack(spacing: 6) {
                Circle()
                    .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .top, endPoint: .bottom))
                    .frame(width: 22, height: 22)
                    .overlay(
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    )

                Text(message.metrics?.modelName ?? "NovaSeek")
                    .font(.system(size: 13, weight: .semibold))

                if let metrics = message.metrics, metrics.tokensPerSecond > 0 {
                    Text(String(format: "• %.1f tok/s • TTFT %.0f мс", metrics.tokensPerSecond, metrics.timeToFirstTokenMs))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            // Web Search Citations Strip (Section 3 & 7)
            if !message.citations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("\(L10n.tr(.sourcesHeader, language: language)) (\(message.citations.count))")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if let q = message.searchQueriesExecuted.first {
                            Text("• «\(q)»")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(message.citations) { cite in
                                Button {
                                    onOpenCitation(cite)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 4) {
                                            Text("[\(cite.index)]")
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(Color.accentColor)
                                            Text(cite.domain)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Text(cite.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                            .foregroundStyle(.primary)
                                    }
                                    .frame(width: 175, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // DeepSeek-Style Collapsible Chain-of-Thought `<think>` Drawer
            if let reasoning = message.reasoningContent, !reasoning.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            isReasoningExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "brain.head.profile")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.indigo)
                            Text(L10n.tr(.thinkingHeader, language: language))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                            if let dur = message.metrics?.reasoningDurationSeconds {
                                Text(String(format: "(%.1f сек)", dur))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.tertiary)
                            }
                            Image(systemName: isReasoningExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.indigo.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if isReasoningExpanded {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color.indigo.opacity(0.45))
                                .frame(width: 2.5)
                            Text(reasoning)
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                        }
                        .padding(.leading, 6)
                        .padding(.vertical, 2)
                    }
                }
            }

            // Rich Markdown + Code + Tables + Formulas Content
            if !message.content.isEmpty {
                RichMarkdownView(markdown: message.content, language: language, onCopied: onCopied)
            } else if isActivelyStreamingThisMessage && (message.reasoningContent?.isEmpty ?? true) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Формирование ответа...")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            // Assistant Action Bar (Copy, Share, Regenerate, Continue Answer)
            if !isActivelyStreamingThisMessage && (!message.content.isEmpty || message.reasoningContent != nil) {
                HStack(spacing: 16) {
                    Button {
                        copyToPasteboard(message.content)
                        onCopied()
                    } label: {
                        Label(L10n.tr(.copyText, language: language), systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly)
                    }

                    ShareLink(item: message.content) {
                        Image(systemName: "square.and.arrow.up")
                    }

                    Button {
                        onRegenerate()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }

                    Button {
                        onContinueAnswer()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "text.append")
                            Text(L10n.tr(.continueAnswer, language: language))
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                }
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .padding(.trailing, 8)
    }
}

// MARK: - Attachment Document Inspector Sheet

public struct AttachmentPreviewSheet: View {
    public let attachment: FileAttachment
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(attachment.structureSummary, systemImage: "doc.text.magnifyingglass")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("~\(attachment.estimatedTokens) токенов")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    Text(attachment.extractedText)
                        .font(.system(size: 13.5, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding()
            }
            .navigationTitle(attachment.fileName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Ergonomic One-Handed Bottom Composer (Section 3, 7, 9, 10)

public struct BottomChatComposerView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @Binding public var inputText: String
    public let onTapAttachFile: () -> Void
    public let onTapImportDeepSeek: () -> Void

    public init(
        orchestrator: ChatOrchestrator,
        inputText: Binding<String>,
        onTapAttachFile: @escaping () -> Void,
        onTapImportDeepSeek: @escaping () -> Void
    ) {
        self.orchestrator = orchestrator
        self._inputText = inputText
        self.onTapAttachFile = onTapAttachFile
        self.onTapImportDeepSeek = onTapImportDeepSeek
    }

    public var body: some View {
        let lang = orchestrator.settings.language

        VStack(spacing: 8) {
            // Live AI Activity Status Pill
            if orchestrator.activityStatus != .idle {
                activityIndicatorBanner
            }

            // Pending Attached Files Strip
            if !orchestrator.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(orchestrator.pendingAttachments) { att in
                            HStack(spacing: 6) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.accentColor)
                                Text(att.fileName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Button {
                                    orchestrator.removePendingAttachment(id: att.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            // Work Mode & Web Search Pills (DeepSeek-style DeepThink + Search + Modes)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(WorkMode.allCases) { mode in
                        let isSelected = orchestrator.activeWorkMode == mode
                        Button {
                            orchestrator.setWorkMode(mode)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(L10n.modeName(mode, language: lang))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Divider().frame(height: 18)

                    // Explicit Manual Web Search Switch
                    Button {
                        orchestrator.settings.webSearchEnabled.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: orchestrator.settings.webSearchEnabled ? "network" : "network.slash")
                                .font(.system(size: 12))
                            Text(L10n.tr(.webSearchToggle, language: lang))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            orchestrator.settings.webSearchEnabled ? Color.green.opacity(0.14) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                        .foregroundStyle(orchestrator.settings.webSearchEnabled ? .green : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
            }

            // Input Box + Attach Menu + Send / Instant Stop Button
            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button {
                        onTapAttachFile()
                    } label: {
                        Label("Прикрепить документ / код", systemImage: "paperclip")
                    }
                    Button {
                        onTapImportDeepSeek()
                    } label: {
                        Label(L10n.tr(.importDeepSeek, language: lang), systemImage: "tray.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 4)

                TextField(L10n.tr(.messagePlaceholder, language: lang), text: $inputText, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 16))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                if orchestrator.isGenerating {
                    Button {
                        orchestrator.stopGeneration()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.red, in: Circle())
                    }
                    .accessibilityLabel(L10n.tr(.stopGeneration, language: lang))
                    .padding(.bottom, 2)
                } else {
                    let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !orchestrator.pendingAttachments.isEmpty
                    Button {
                        let text = inputText
                        inputText = ""
                        orchestrator.sendUserPrompt(text)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(canSend ? Color.accentColor : Color.gray.opacity(0.35), in: Circle())
                    }
                    .disabled(!canSend)
                    .padding(.bottom, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var activityIndicatorBanner: some View {
        HStack(spacing: 8) {
            switch orchestrator.activityStatus {
            case .idle:
                EmptyView()
            case .loadingModel(let name, _):
                ProgressView().controlSize(.small)
                Text("Загрузка \(name) в Metal GPU...")
            case .indexingDeepHistory(let processed, let total, let facts):
                ProgressView().controlSize(.small)
                Text("Чтение всей истории (\(processed)/\(total)) • Запомнено фактов: \(facts)")
            case .routingModel(let name, let reason):
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.accentColor)
                Text("\(name) • \(reason)")
            case .searchingWeb(let query):
                ProgressView().controlSize(.small)
                Text("Поиск в интернете: «\(query)»")
            case .readingSources(let count):
                ProgressView().controlSize(.small)
                Text("Анализ \(count) веб-источников...")
            case .processingContext(let tokens):
                ProgressView().controlSize(.small)
                Text("Обработка контекста (~\(tokens) токенов)...")
            case .thinking(let speed):
                ProgressView().controlSize(.small)
                Text(String(format: "Рассуждение (<think>) • %.1f tok/s", speed))
            case .generating(let speed, let ttft):
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text(String(format: "Генерация • %.1f tok/s • TTFT %.0f мс", speed, ttft))
            case .stopping:
                ProgressView().controlSize(.small)
                Text("Остановка генерации...")
            case .error(let msg):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(msg).lineLimit(2)
                Spacer()
                Button {
                    orchestrator.activityStatus = .idle
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .padding(.horizontal, 12)
    }
}
