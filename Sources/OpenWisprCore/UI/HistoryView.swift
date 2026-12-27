import AppKit
import SwiftUI

/// Every dictation, newest first, so text that never reached a text field can be recovered.
struct HistoryView: View {
    @ObservedObject var model: AppModel

    @State private var filterText = ""
    @State private var isConfirmingClear = false

    var body: some View {
        content
            .navigationTitle("History")
            .navigationSubtitle("\(model.dictations.count) \(model.dictations.count == 1 ? "dictation" : "dictations")")
            .searchable(text: $filterText, placement: .toolbar, prompt: "Search dictations")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear History", systemImage: "trash") { isConfirmingClear = true }
                        .help("Clear history")
                        .disabled(model.dictations.isEmpty)
                }
            }
            .confirmationDialog("Delete all dictations?", isPresented: $isConfirmingClear) {
                Button("Delete All", role: .destructive) { model.clearDictations() }
            } message: {
                Text("This removes every dictation saved on this Mac.")
            }
    }

    @ViewBuilder
    private var content: some View {
        let visible = matches
        if model.dictations.isEmpty {
            EmptyStateView(
                symbol: "clock.arrow.circlepath",
                title: "No dictations yet",
                message: "Hold your push-to-talk key and speak. Everything you dictate is saved here, on this Mac."
            )
        } else if visible.isEmpty {
            EmptyStateView(
                symbol: "magnifyingglass",
                title: "No dictations match",
                message: "No saved dictations contain “\(filterText)”.",
                actionTitle: "Clear Search",
                action: { filterText = "" }
            )
        } else {
            List {
                ForEach(Self.days(visible), id: \.day) { group in
                    Section(group.day.formatted(.dateTime.weekday(.wide).month(.wide).day())) {
                        ForEach(group.items, content: row)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ dictation: Dictation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(dictation.date.formatted(date: .omitted, time: .shortened))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(dictation.text)
                    .textSelection(.enabled)
                if !dictation.wasInserted {
                    Text("Not pasted")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentAmber)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copy", systemImage: "doc.on.doc") { copy(dictation.text) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Copy")
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button("Copy") { copy(dictation.text) }
            if let raw = dictation.rawText {
                Button("Copy Without Cleanup") { copy(raw) }
            }
            Button("Delete", role: .destructive) { model.deleteDictation(id: dictation.id) }
        }
    }

    private var matches: [Dictation] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.dictations }
        return model.dictations.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private static func days(_ dictations: [Dictation]) -> [(day: Date, items: [Dictation])] {
        Dictionary(grouping: dictations) { Calendar.current.startOfDay(for: $0.date) }
            .sorted { $0.key > $1.key }
            .map { (day: $0.key, items: $0.value) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.flowBarState = .toast("Copied")
    }
}
