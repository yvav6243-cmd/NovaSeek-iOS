import SwiftUI
import AppCore
import ChatEngine

// MARK: - Minimalist DeepSeek-Style Message Row with Response Version Switcher (< 1 / N >)

public struct MessageRowView: View {
    public let message: ChatMessage
    public let language: AppLanguage
    public let isActivelyStreamingThisMessage: Bool
    public let onEditUserPrompt: (String) -> Void
    public let onRegenerate: () -> Void
    public let onContinueAnswer: () -> Void
    public let onSelectVariant: (Int) -> Void
    public let onOpenCitation: (WebCitation) -> Void
    public let onCopied: () -> Void

    @State private var isReasoningExpanded: Bool = false
    @State private var isCitationsExpanded: Bool = false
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
        onSelectVariant: @escaping (Int) -> Void = { _ in },
        onOpenCitation: @escaping (WebCitation) -> Void,
        onCopied: @escaping () -> Void
    ) {
        self.message = message
        self.language = language
        self.isActivelyStreamingThisMessage = isActivelyStreamingThisMessage
        self.onEditUserPrompt = onEditUserPrompt
        self.onRegenerate = onRegenerate
        self.onContinueAnswer = onContinueAnswer
        self.onSelectVariant = onSelectVariant
        self.onOpenCitation = onOpenCitation
        self.onCopied = onCopied
    }

    public var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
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

    // MARK: - Clean User Bubble (Soft Neutral Tint, Edit via Context Menu)

    private var userMessageBubble: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { file in
                            Button {
                                selectedAttachmentPreview = file
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.text")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    Text(file.fileName)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.06), in: Capsule())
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
                        .padding(11)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))

                    HStack(spacing: 10) {
                        Button("Отмена") { isEditingPrompt = false }
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                        Button("Сохранить") {
                            isEditingPrompt = false
                            onEditUserPrompt(editedPromptDraft)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: 330)
            } else {
                Text(message.content)
                    .font(.system(size: 16))
                    .lineSpacing(3)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
            }
        }
        .padding(.leading, 44)
    }

    // MARK: - Airy Minimalist Assistant Response Block

    private var assistantMessageBlock: some View {
        let showThinkExpanded = isReasoningExpanded || (isActivelyStreamingThisMessage && message.content.isEmpty)

        return VStack(alignment: .leading, spacing: 10) {
            // Compact Collapsible Sources Pill (Only when web search was used)
            if !message.citations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isCitationsExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                                .font(.system(size: 11.5))
                            Text("\(L10n.tr(.sourcesHeader, language: language)) (\(message.citations.count))")
                                .font(.system(size: 12.5, weight: .medium))
                            Image(systemName: isCitationsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if isCitationsExpanded {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(message.citations) { cite in
                                    Button {
                                        onOpenCitation(cite)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("[\(cite.index)] \(cite.domain)")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Text(cite.title)
                                                .font(.system(size: 12.5))
                                                .lineLimit(1)
                                                .foregroundStyle(.primary)
                                        }
                                        .frame(width: 170, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }

            // Subtle Collapsible Reasoning `<think>` Block
            if let reasoning = message.reasoningContent, !reasoning.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isReasoningExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5))
                            Text(L10n.tr(.thinkingHeader, language: language))
                                .font(.system(size: 12.5, weight: .medium))
                            if let dur = message.metrics?.reasoningDurationSeconds {
                                Text(String(format: "%.1f с", dur))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.tertiary)
                            }
                            Image(systemName: showThinkExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    if showThinkExpanded {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.primary.opacity(0.15))
                                .frame(width: 2)
                            Text(reasoning)
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                        }
                        .padding(.leading, 4)
                    }
                }
            }

            // Main Markdown Content
            if !message.content.isEmpty {
                RichMarkdownView(markdown: message.content, language: language, onCopied: onCopied)
            } else if isActivelyStreamingThisMessage && (message.reasoningContent?.isEmpty ?? true) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Печатает…")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            // Clean Minimal Bottom Action Bar + Response Version Switcher (< 1 / N >)
            if !isActivelyStreamingThisMessage && (!message.content.isEmpty || message.reasoningContent != nil) {
                HStack(spacing: 14) {
                    // Saved Regenerated Variants Switcher (`< 1 / 3 >`)
                    if message.totalVariantsCount > 1 {
                        HStack(spacing: 6) {
                            Button {
                                onSelectVariant(message.activeVariantIndex - 1)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 22, height: 22)
                            }
                            .disabled(message.activeVariantIndex <= 0)
                            .opacity(message.activeVariantIndex <= 0 ? 0.35 : 1)

                            Text("\(message.activeVariantIndex + 1)/\(message.totalVariantsCount)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)

                            Button {
                                onSelectVariant(message.activeVariantIndex + 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 22, height: 22)
                            }
                            .disabled(message.activeVariantIndex >= message.totalVariantsCount - 1)
                            .opacity(message.activeVariantIndex >= message.totalVariantsCount - 1 ? 0.35 : 1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }

                    Button {
                        copyToPasteboard(message.content)
                        onCopied()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }

                    Button {
                        onRegenerate()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }

                    Button {
                        onContinueAnswer()
                    } label: {
                        Image(systemName: "text.append")
                    }

                    ShareLink(item: message.content) {
                        Image(systemName: "square.and.arrow.up")
                    }

                    Spacer()

                    if let metrics = message.metrics, metrics.tokensPerSecond > 0 {
                        Text(String(format: "%.0f t/s", metrics.tokensPerSecond))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .padding(.trailing, 4)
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

// MARK: - Ultra-Clean DeepSeek-Inspired Unified Bottom Composer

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
        let isThinkingMode = orchestrator.activeWorkMode == .reasoning
        let isWebEnabled = orchestrator.settings.webSearchEnabled

        VStack(spacing: 6) {
            if orchestrator.activityStatus != .idle {
                quietStatusLine
            }

            if !orchestrator.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(orchestrator.pendingAttachments) { att in
                            HStack(spacing: 5) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(att.fileName)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Button {
                                    orchestrator.removePendingAttachment(id: att.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            // Single Unified Rounded Composer Pill (Clean DeepSeek Layout)
            VStack(spacing: 8) {
                TextField(L10n.tr(.messagePlaceholder, language: lang), text: $inputText, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 16))
                    .padding(.horizontal, 4)

                HStack(spacing: 8) {
                    // Attach / Import Menu
                    Menu {
                        Button {
                            onTapAttachFile()
                        } label: {
                            Label("Прикрепить файл", systemImage: "paperclip")
                        }
                        Button {
                            onTapImportDeepSeek()
                        } label: {
                            Label(L10n.tr(.importDeepSeek, language: lang), systemImage: "tray.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }

                    // Compact DeepThink Toggle
                    Button {
                        orchestrator.setWorkMode(isThinkingMode ? .chat : .reasoning)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("DeepThink")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isThinkingMode ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                        .foregroundStyle(isThinkingMode ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)

                    // Compact Web Search Toggle
                    Button {
                        orchestrator.settings.webSearchEnabled.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("Поиск")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isWebEnabled ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                        .foregroundStyle(isWebEnabled ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)

                    // Subtle Compact Mode Menu (Chat / RP Writing / Coding)
                    Menu {
                        ForEach(WorkMode.allCases) { mode in
                            Button {
                                orchestrator.setWorkMode(mode)
                            } label: {
                                Label(L10n.modeName(mode, language: lang), systemImage: mode.systemImage)
                            }
                        }
                    } label: {
                        Image(systemName: orchestrator.activeWorkMode == .chat ? "slider.horizontal.3" : orchestrator.activeWorkMode.systemImage)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(orchestrator.activeWorkMode == .chat || orchestrator.activeWorkMode == .reasoning ? .secondary : Color.accentColor)
                            .frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.05), in: Circle())
                    }

                    Spacer()

                    // Send or Instant Stop Button
                    if orchestrator.isGenerating {
                        Button {
                            orchestrator.stopGeneration()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Color.primary, in: Circle())
                        }
                        .accessibilityLabel(L10n.tr(.stopGeneration, language: lang))
                    } else {
                        let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !orchestrator.pendingAttachments.isEmpty
                        Button {
                            let text = inputText
                            inputText = ""
                            orchestrator.sendUserPrompt(text)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(canSend ? Color.accentColor : Color.primary.opacity(0.18), in: Circle())
                        }
                        .disabled(!canSend)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var quietStatusLine: some View {
        HStack(spacing: 6) {
            switch orchestrator.activityStatus {
            case .idle:
                EmptyView()
            case .loadingModel(let name, _):
                ProgressView().controlSize(.mini)
                Text("Загрузка \(name)…")
            case .indexingDeepHistory(let processed, let total, let facts):
                ProgressView().controlSize(.mini)
                Text("Изучение чата (\(processed)/\(total)) • \(facts) фактов")
            case .routingModel(let name, _):
                Text(name)
            case .searchingWeb(let query):
                ProgressView().controlSize(.mini)
                Text("Поиск: \(query)")
            case .readingSources(let count):
                ProgressView().controlSize(.mini)
                Text("Чтение \(count) источников…")
            case .processingContext:
                ProgressView().controlSize(.mini)
                Text("Подготовка ответа…")
            case .thinking(let speed):
                ProgressView().controlSize(.mini)
                Text(String(format: "Думает • %.0f t/s", speed))
            case .generating(let speed, _):
                Text(String(format: "%.0f tok/s", speed))
            case .stopping:
                Text("Остановка…")
            case .error(let msg):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(msg).lineLimit(2)
                Spacer()
                Button {
                    orchestrator.activityStatus = .idle
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
    }
}
