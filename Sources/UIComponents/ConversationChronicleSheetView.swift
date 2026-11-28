import SwiftUI
import AppCore
import ConversationManager
import ChatEngine

/// Dedicated screen displaying ALL permanent facts, character details, items, secrets, and chapters
/// automatically learned and remembered forever inside the active conversation (even across 700+ pages).
public struct ConversationChronicleSheetView: View {
    @ObservedObject public var orchestrator: ChatOrchestrator
    @ObservedObject private var conversationStore: ConversationStore
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var selectedKind: ConversationFactKind?
    @State private var newSubject = ""
    @State private var newDetail = ""
    @State private var newKind: ConversationFactKind = .smallDetailAndItem

    public init(orchestrator: ChatOrchestrator) {
        self.orchestrator = orchestrator
        self.conversationStore = orchestrator.conversationStore
    }

    public var body: some View {
        let facts = filteredFacts

        NavigationStack {
            List {
                // Overview & Re-Read Full Chat Button
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(
                                "Навсегда запомнено фактов: \(conversationStore.activeConversationFacts.count)",
                                systemImage: "brain.head.profile"
                            )
                            .font(.system(size: 14.5, weight: .bold))
                            Spacer()
                            Text("Глав: \(conversationStore.activeConversationChapters.count)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text("NovaSeek автоматически прочитывает все страницы этого чата при первом открытии и на каждом новом сообщении, сохраняя персонажей, внешность, предметы, обещания и мелкие детали навсегда в зашифрованной базе.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)

                        if let convID = conversationStore.activeConversationID {
                            Button {
                                orchestrator.triggerBackgroundDeepIndexingForAllUnindexedChats(forceReindexConversationID: convID)
                            } label: {
                                Label("Перечитать все страницы чата заново", systemImage: "doc.text.magnifyingglass")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Add Custom Permanent Detail to This Chat
                if let convID = conversationStore.activeConversationID {
                    Section("Добавить важную или мелкую деталь в память этого чата") {
                        Picker("Тип детали", selection: $newKind) {
                            ForEach(ConversationFactKind.allCases) { kind in
                                Text(kind.displayTitleRU).tag(kind)
                            }
                        }
                        TextField("Объект / Имя персонажа (необязательно)", text: $newSubject)
                        TextField("Деталь (напр.: У Элизы серебряный кулон с ключом от башни)", text: $newDetail, axis: .vertical)
                            .lineLimit(1...4)
                        Button("Запомнить навсегда в этом чате") {
                            conversationStore.addManualConversationFact(
                                conversationID: convID,
                                kind: newKind,
                                subject: newSubject,
                                detail: newDetail,
                                isPinnedCore: true
                            )
                            newSubject = ""
                            newDetail = ""
                        }
                        .disabled(newDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                // Category Filter Chips
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterChip(title: "Все (\(conversationStore.activeConversationFacts.count))", kind: nil)
                            ForEach(ConversationFactKind.allCases) { kind in
                                let cnt = conversationStore.activeConversationFacts.filter { $0.kind == kind }.count
                                if cnt > 0 {
                                    filterChip(title: "\(kind.displayTitleRU) (\(cnt))", kind: kind)
                                }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }

                // Permanent Facts List
                Section("Запомненные факты и мелкие детали (\(facts.count))") {
                    if facts.isEmpty {
                        Text("В этом чате пока нет извлечённых фактов. Отправьте сообщения или импортируйте переписку DeepSeek — ИИ сам прочитает и запомнит все детали.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(facts) { fact in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Image(systemName: fact.kind.iconName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.accentColor)
                                    Text(fact.subject)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                    if fact.isPinnedCore {
                                        Text("КАНОН")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.18), in: Capsule())
                                            .foregroundStyle(.orange)
                                    }
                                    Spacer()
                                    Text("Стр. \(fact.estimatedPageNumber)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text(fact.detail)
                                    .font(.system(size: 14))
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    conversationStore.deleteConversationFact(id: fact.id, conversationID: fact.conversationID)
                                } label: {
                                    Label("Удалить", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Поиск по именам, предметам, мелочам...")
            .navigationTitle("Память этого чата")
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

    private var filteredFacts: [ConversationFact] {
        var list = conversationStore.activeConversationFacts
        if let kind = selectedKind {
            list = list.filter { $0.kind == kind }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.detail.lowercased().contains(q) ||
                $0.subject.lowercased().contains(q)
            }
        }
        return list
    }

    private func filterChip(title: String, kind: ConversationFactKind?) -> some View {
        let active = selectedKind == kind
        return Button {
            selectedKind = kind
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color.primary.opacity(0.07), in: Capsule())
                .foregroundStyle(active ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
