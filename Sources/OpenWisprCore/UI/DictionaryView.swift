import SwiftUI

/// `VIEW-05` — Personal Dictionary (REQ-015).
/// Manages custom terms and `Misspelling → Correct` rules applied deterministically
/// post-ASR and as vocabulary hints in LLM cleanup prompts.
public struct DictionaryView: View {
    @ObservedObject private var model: AppModel

    @State private var filterText = ""
    @State private var isAdding = false
    @EnvironmentObject private var landscape: LandscapeState

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        content
            .navigationTitle("Dictionary")
            .toolbar {
                WindowTools {
                    ToolGroup {
                        Button("Add Term", systemImage: "plus") { isAdding = true }
                            .help("Add a term")
                            .accessibilityLabel("Add dictionary term")
                    }
                    .buttonStyle(ToolIconStyle())
                    SearchField(text: $filterText, prompt: "Search terms")
                }
            }
            .sheet(isPresented: $isAdding) { AddTermSheet(model: model) }
            .onAppear {
                model.reloadDictionary()
                landscape.start = 0
                landscape.show(VoiceMap(dictations: model.dictations))
            }
    }

    /// Mentions the limit once it is near.
    private var subtitle: String {
        let count = model.dictionaryEntries.count, limit = PersonalDictionaryEngine.maxActiveEntries
        return count > limit * 4 / 5 ? "\(count) of \(limit) terms in use." : "Names and terms it always gets right."
    }

    @ViewBuilder
    private var content: some View {
        if model.dictionaryEntries.isEmpty {
            EmptyStateView(
                page: "Dictionary",
                title: "No dictionary terms yet",
                message: "Add names, products and acronyms so dictation spells them the way you do.",
                actionTitle: "Add Term",
                role: .primary,
                action: { isAdding = true }
            )
        } else if filteredEntries.isEmpty {
            EmptyStateView(
                page: "Dictionary",
                title: "No terms match",
                message: "No saved terms contain “\(filterText)”.",
                actionTitle: "Clear Search",
                action: { filterText = "" }
            )
        } else {
            let entries = filteredEntries
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LandscapeSpace(state: landscape, height: 136)
                    Text("Dictionary").pageTitle().accessibilityAddTraits(.isHeader).rise(0)
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                    columns(say: Text("When you say"), write: Text("Write"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EditorialPaper.brandTeal)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            row(entry)
                                .overlay(alignment: .bottom) { if entry.id != entries.last?.id { Hairline() } }
                        }
                    }
                    .padding(.horizontal, 20)
                    .pane()
                    .rise(1)
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, GlassDesign.pageMargin)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fadesUnderToolbar()
        }
    }

    private func columns(say: some View, write: some View) -> some View {
        HStack(spacing: 16) {
            say.frame(maxWidth: .infinity, alignment: .leading)
            write.frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 24, height: 1)
        }
    }

    private func row(_ entry: DictionaryEntry) -> some View {
        columns(
            say: Text(entry.misspelling.isEmpty ? "The same term" : entry.misspelling)
                .font(.system(size: 17))
                .foregroundStyle(EditorialPaper.textSecondary),
            write: Text(entry.replacement).font(.system(size: 17, weight: .semibold)).foregroundStyle(EditorialPaper.textPrimary)
        )
        .textSelection(.enabled)
        .overlay(alignment: .trailing) {
            Button("Remove \(entry.replacement)", systemImage: "trash") { removeEntry(entry) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(EditorialPaper.textSecondary)
                .help("Remove \(entry.replacement)")
        }
        .padding(.vertical, 14)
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
