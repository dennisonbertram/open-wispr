import SwiftUI

/// `VIEW-05` — Personal Dictionary (REQ-015).
/// Manages custom terms and `Misspelling → Correct` rules applied deterministically
/// post-ASR and as vocabulary hints in LLM cleanup prompts.
public struct DictionaryView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    @State private var misspelling = ""
    @State private var replacement = ""
    @State private var filterText = ""
    @State private var validationError: String?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            addForm
            filterBar
            content
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { model.reloadDictionary() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Personal Dictionary")
                    .font(EditorialPaper.displayTitle(26))
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text("Custom terms and Misspelling → Correct rules applied to every dictation.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            Spacer()
            Text("\(model.dictionaryEntries.count) / \(PersonalDictionaryEngine.maxActiveEntries) active")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textSecondary)
                .padding(.horizontal, GlassDesign.pillHorizontalPadding)
                .padding(.vertical, GlassDesign.pillVerticalPadding)
                .background {
                    ZStack {
                        if reduceTransparency {
                            Capsule().fill(EditorialPaper.bgSurface)
                        } else {
                            Capsule().fill(.regularMaterial)
                            Capsule().fill(EditorialPaper.controlSurfaceTint)
                        }
                    }
                }
                .overlay(
                    Capsule().strokeBorder(
                        GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                        lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                    )
                )
                .accessibilityLabel("\(model.dictionaryEntries.count) of \(PersonalDictionaryEngine.maxActiveEntries) active dictionary terms")
        }
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a term")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)
            HStack(spacing: 10) {
                PaperTextField(placeholder: "Misspelling (optional)", text: $misspelling)
                    .frame(maxWidth: 240)
                    .accessibilityLabel("Misspelling, optional")
                PaperTextField(placeholder: "Exact term", text: $replacement) {
                    addEntry()
                }
                .frame(maxWidth: 240)
                .accessibilityLabel("Exact term")
                PaperButton("Add Term", systemImage: "plus", role: .primary) {
                    addEntry()
                }
                .accessibilityLabel("Add dictionary term")
            }
            if let validationError {
                Text(validationError)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Validation error: \(validationError)")
            } else {
                Text("Leave Misspelling blank to only fix capitalization/spacing of the exact term (e.g. “core audio” → “CoreAudio”).")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            GlassCluster(spacing: 8) {
                HStack(spacing: 10) {
                    PaperTextField(placeholder: "Filter terms", text: $filterText)
                        .frame(maxWidth: 280)
                        .accessibilityLabel("Filter dictionary terms")
                    if !filterText.isEmpty {
                        PaperButton("Clear", role: .ghost) {
                            filterText = ""
                        }
                    }
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.dictionaryEntries.isEmpty {
            EmptyStateView(
                symbol: "character.book.closed",
                title: "No dictionary terms yet",
                message: "Add custom technical jargon, acronyms, or Misspelling → Correct rules so dictation spells them exactly right in both Raw ASR and Qwen3-4B cleanup modes."
            )
        } else if filteredEntries.isEmpty {
            EmptyStateView(
                symbol: "magnifyingglass",
                title: "No terms match",
                message: "No saved terms contain “\(filterText)”.",
                actionTitle: "Clear Filter",
                action: { filterText = "" }
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(filteredEntries) { entry in
                        entryRow(entry)
                    }
                }
                .padding(.bottom, 8)
            }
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

    private func entryRow(_ entry: DictionaryEntry) -> some View {
        HStack(spacing: 10) {
            if entry.misspelling.isEmpty {
                Text(entry.replacement)
                    .font(EditorialPaper.bodyEmphasis)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text("exact term")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
            } else {
                Text(entry.misspelling)
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(EditorialPaper.textMuted)
                    .accessibilityHidden(true)
                Text(entry.replacement)
                    .font(EditorialPaper.bodyEmphasis)
                    .foregroundStyle(EditorialPaper.textPrimary)
            }
            Spacer(minLength: 12)
            PaperButton("Remove", systemImage: "trash", role: .secondary) {
                removeEntry(entry)
            }
            .accessibilityLabel("Remove \(entry.replacement)")
        }
        .padding(12)
        .paperCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.misspelling.isEmpty
            ? "Exact term \(entry.replacement)"
            : "\(entry.misspelling) becomes \(entry.replacement)")
    }

    // MARK: - Actions

    private func addEntry() {
        validationError = nil
        guard let database = model.database else {
            validationError = "Local database is unavailable."
            return
        }
        do {
            _ = try database.addDictionaryEntry(misspelling: misspelling, replacement: replacement)
            misspelling = ""
            replacement = ""
            model.reloadDictionary()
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

    private func removeEntry(_ entry: DictionaryEntry) {
        try? model.database?.deleteDictionaryEntry(id: entry.id)
        model.reloadDictionary()
    }
}
