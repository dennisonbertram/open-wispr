import AppKit
import SwiftUI

/// Every dictation, newest first, so text that never reached a text field can be recovered.
struct HistoryView: View {
    @ObservedObject var model: AppModel

    @State private var filterText = ""
    @State private var isConfirmingClear = false
    @EnvironmentObject private var landscape: LandscapeState

    var body: some View {
        content
            .onAppear { landscape.start = 0 }
            .onChange(of: model.dictations, initial: true) { _, dictations in landscape.show(VoiceMap(dictations: dictations)) }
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
            .landscapeAbove(landscape)
        } else if visible.isEmpty {
            EmptyStateView(
                symbol: "magnifyingglass",
                title: "No dictations match",
                message: "No saved dictations contain “\(filterText)”.",
                actionTitle: "Clear Search",
                action: { filterText = "" }
            )
        } else {
            // The newest dictation is the one people come back for, so it is shown large.
            let latest = filterText.isEmpty ? visible.first : nil
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LandscapeSpace(state: landscape, height: latest == nil ? 96 : 124)
                    if let latest { latestDictation(latest) }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Self.days(latest == nil ? visible : Array(visible.dropFirst())), id: \.day) { group in
                            Text(latest != nil && Calendar.current.isDateInToday(group.day) ? "Earlier today" : Self.heading(group.day))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(EditorialPaper.textSecondary)
                                .padding(.top, 28)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { dictation in
                                if dictation.id != group.items.first?.id { Divider() }
                                row(dictation)
                            }
                        }
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func latestDictation(_ dictation: Dictation) -> some View {
        let isShort = dictation.text.count <= 280
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(Self.heading(dictation.date)), \(dictation.date.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(EditorialPaper.textSecondary)
                if !dictation.wasInserted {
                    Text("Not pasted").foregroundStyle(EditorialPaper.accentAmber)
                }
            }
            .font(.callout)
            Text(dictation.text)
                // A long dictation is set smaller, so it does not push the rest out of the window.
                .font(isShort ? .system(size: 28, weight: .semibold) : .system(size: 16))
                .tracking(isShort ? -0.4 : 0)
                .foregroundStyle(EditorialPaper.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            PaperButton("Copy", systemImage: "doc.on.doc", role: .secondary) { copy(dictation.text) }
                .controlSize(.large)
                .padding(.top, 6)
        }
        .contextMenu { menu(for: dictation) }
    }

    @ViewBuilder
    private func menu(for dictation: Dictation) -> some View {
        Button("Copy") { copy(dictation.text) }
        if let raw = dictation.rawText {
            Button("Copy Without Cleanup") { copy(raw) }
        }
        Button("Delete", role: .destructive) { model.deleteDictation(id: dictation.id) }
    }

    private static func heading(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    private func row(_ dictation: Dictation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(dictation.date.formatted(date: .omitted, time: .shortened))
                .foregroundStyle(EditorialPaper.textSecondary)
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
        .font(.system(size: 14))
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .contextMenu { menu(for: dictation) }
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
