import SwiftUI

/// `VIEW-05` — Personal Dictionary. STEP-01 shell; STEP-04 adds add/remove + validation.
public struct DictionaryView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Personal Dictionary")
                    .font(EditorialPaper.displayTitle(26))
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text("Custom terms and Misspelling → Correct rules applied to every dictation.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            if model.dictionaryEntries.isEmpty {
                EmptyStateView(
                    symbol: "character.book.closed",
                    title: "No dictionary terms yet",
                    message: "Add custom technical jargon, acronyms, or Misspelling → Correct rules to keep them spelled exactly right."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.dictionaryEntries) { entry in
                            HStack {
                                if entry.misspelling.isEmpty {
                                    Text(entry.replacement)
                                        .font(EditorialPaper.bodyEmphasis)
                                        .foregroundStyle(EditorialPaper.textPrimary)
                                } else {
                                    Text(entry.misspelling)
                                        .font(EditorialPaper.body)
                                        .foregroundStyle(EditorialPaper.textSecondary)
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(EditorialPaper.textMuted)
                                    Text(entry.replacement)
                                        .font(EditorialPaper.bodyEmphasis)
                                        .foregroundStyle(EditorialPaper.textPrimary)
                                }
                                Spacer()
                            }
                            .padding(12)
                            .paperCard()
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(EditorialPaper.bgCanvas)
    }
}
