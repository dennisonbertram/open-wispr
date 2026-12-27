import SwiftUI

/// `VIEW-05` — Personal Dictionary (REQ-015).
/// Manages custom terms and `Misspelling → Correct` rules applied deterministically
/// post-ASR and as vocabulary hints in LLM cleanup prompts.
public struct DictionaryView: View {
    @ObservedObject private var model: AppModel

    @State private var filterText = ""
    @State private var isAdding = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        content
            .navigationTitle("Dictionary")
            .navigationSubtitle("\(model.dictionaryEntries.count) of \(PersonalDictionaryEngine.maxActiveEntries) terms")
            .searchable(text: $filterText, placement: .toolbar, prompt: "Search terms")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Term", systemImage: "plus") { isAdding = true }
                        .help("Add a term")
                        .accessibilityLabel("Add dictionary term")
                }
            }
            .sheet(isPresented: $isAdding) { AddTermSheet(model: model) }
            .onAppear { model.reloadDictionary() }
    }

    @ViewBuilder
    private var content: some View {
        if model.dictionaryEntries.isEmpty {
            EmptyStateView(
                symbol: "character.book.closed",
                title: "No dictionary terms yet",
                message: "Add names, products and acronyms so dictation spells them the way you do.",
                actionTitle: "Add Term",
                role: .primary,
                action: { isAdding = true }
            )
        } else if filteredEntries.isEmpty {
            EmptyStateView(
                symbol: "magnifyingglass",
                title: "No terms match",
                message: "No saved terms contain “\(filterText)”.",
                actionTitle: "Clear Search",
                action: { filterText = "" }
            )
        } else {
            Table(filteredEntries) {
                TableColumn("Write") { entry in
                    Text(entry.replacement).fontWeight(.medium)
                }
                TableColumn("When you say") { entry in
                    Text(entry.misspelling.isEmpty ? "The same term" : entry.misspelling)
                        .foregroundStyle(.secondary)
                }
                TableColumn("") { entry in
                    Button("Remove \(entry.replacement)", systemImage: "trash") { removeEntry(entry) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Remove \(entry.replacement)")
                }
                .width(32)
            }
            .alternatingRowBackgrounds(.disabled)
        }
    }

    private var filteredEntries: [DictionaryEntry] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.dictionaryEntries }
        return model.dictionaryEntries.filter { entry in
            entry.replacement.localizedCaseInsensitiveContains(query)
                || entry.misspelling.localizedCaseInsensitiveContains(query)
        }
    }

    private func removeEntry(_ entry: DictionaryEntry) {
        try? model.database?.deleteDictionaryEntry(id: entry.id)
        model.reloadDictionary()
    }
}

/// Two-field form for a new term.
struct AddTermSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var misspelling = ""
    @State private var replacement = ""
    @State private var validationError: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Write", text: $replacement, prompt: Text("CoreAudio"))
                        .accessibilityLabel("Exact term")
                    TextField("When you say", text: $misspelling, prompt: Text("Optional"))
                        .accessibilityLabel("Misspelling, optional")
                } header: {
                    Text("Add Term")
                } footer: {
                    Text(validationError ?? "Leave “When you say” empty to fix only the capitals and spacing of the term.")
                        .font(.callout)
                        .foregroundStyle(validationError == nil ? Color.secondary : EditorialPaper.accentDangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(validationError.map { "Validation error: \($0)" } ?? "Leave When you say empty to fix only capitals and spacing")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack(spacing: 8) {
                Spacer()
                PaperButton("Cancel", role: .secondary) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                PaperButton("Add", role: .primary) { addEntry() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func addEntry() {
        validationError = nil
        guard let database = model.database else {
            validationError = "Couldn’t open your dictionary. Restart OpenWispr and try again."
            return
        }
        do {
            _ = try database.addDictionaryEntry(misspelling: misspelling, replacement: replacement)
            model.reloadDictionary()
            dismiss()
        } catch let error as StorageError {
            if case let .invalidDictionaryEntry(validation) = error {
                validationError = validation.errorDescription
            } else {
                validationError = error.localizedDescription
            }
        } catch let error as DictionaryValidationError {
            validationError = error.errorDescription
        } catch {
            validationError = "Couldn't save that term. Try again."
        }
    }
}
