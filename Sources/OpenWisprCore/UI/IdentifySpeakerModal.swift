import SwiftUI

/// `VIEW-04` Identify Speaker modal (REQ-011 / TEST-009).
///
/// Shows Calendar attendee suggestions (all-day/declined/current-user events are
/// filtered upstream), saved local voiceprints, free-text input, a dynamic
/// **Merge with…** list of the other remote speakers in this meeting, and an
/// **unchecked-by-default** `"Remember voice locally"` opt-in checkbox.
/// Applying renames every matching turn in the **current meeting only**.
public struct IdentifySpeakerModal: View {
    private let currentSpeaker: String
    private let suggestions: [SpeakerSuggestion]
    private let mergeCandidates: [String]
    private let onApply: (_ newName: String, _ mergeInto: String?, _ rememberVoice: Bool) -> Void
    private let onCancel: () -> Void

    @State private var draft: IdentifySpeakerDraft

    public init(
        currentSpeaker: String,
        suggestions: [SpeakerSuggestion],
        mergeCandidates: [String],
        onApply: @escaping (_ newName: String, _ mergeInto: String?, _ rememberVoice: Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.currentSpeaker = currentSpeaker
        self.suggestions = suggestions
        self.mergeCandidates = mergeCandidates
        self.onApply = onApply
        self.onCancel = onCancel
        _draft = State(initialValue: IdentifySpeakerDraft(currentSpeaker: currentSpeaker))
    }

    private var calendarSuggestions: [SpeakerSuggestion] {
        suggestions.filter { $0.source == .calendar }
    }

    private var voiceprintSuggestions: [SpeakerSuggestion] {
        suggestions.filter { $0.source == .voiceprint }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if !calendarSuggestions.isEmpty {
                suggestionSection(title: "Calendar attendees", items: calendarSuggestions)
            }
            if !voiceprintSuggestions.isEmpty {
                suggestionSection(title: "Saved voices", items: voiceprintSuggestions)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Speaker name")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                PaperTextField(placeholder: "Enter a name", text: $draft.name)
                    .accessibilityLabel("Speaker name")
            }

            if !mergeCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Merge with…")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    Picker("Merge with another speaker", selection: $draft.mergeInto) {
                        Text("Don't merge").tag(String?.none)
                        ForEach(mergeCandidates, id: \.self) { candidate in
                            Text(candidate).tag(String?.some(candidate))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    .accessibilityLabel("Merge with another speaker in this meeting")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $draft.rememberVoice) {
                    Text("Remember voice locally")
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .toggleStyle(.switch)
                .tint(EditorialPaper.brandTeal)
                .accessibilityLabel("Remember voice locally")
                Text("Off by default. Saves this speaker's local voiceprint in SQLite so future meetings recognize them. Older meetings are never changed.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                PaperButton("Cancel", role: .secondary, action: onCancel)
                    .accessibilityLabel("Cancel speaker identification")
                PaperButton("Apply", systemImage: "checkmark", role: .primary) {
                    guard let target = draft.resolvedTargetName else { return }
                    onApply(target, draft.isMerge ? draft.mergeInto : nil, draft.rememberVoice)
                }
                .disabled(!draft.canApply)
                .opacity(draft.canApply ? 1 : 0.5)
                .accessibilityLabel("Apply speaker name")
            }
        }
        .padding(18)
        .frame(width: 420, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: EditorialPaper.radiusCard, style: .continuous)
                .fill(EditorialPaper.bgSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: EditorialPaper.radiusCard, style: .continuous)
                .strokeBorder(EditorialPaper.borderHairline, lineWidth: 1)
        )
        .shadow(color: EditorialPaper.floatingShadow, radius: 16, x: 0, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Identify Speaker")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Identify Speaker")
                .font(EditorialPaper.displayTitle(20))
                .foregroundStyle(EditorialPaper.textPrimary)
            Text("Currently labeled \(currentSpeaker). Renaming updates every matching turn in this meeting only.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func suggestionSection(title: String, items: [SpeakerSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textSecondary)
            FlowRow(items: items) { suggestion in
                let isSelected = draft.name == suggestion.name
                Button {
                    draft.name = suggestion.name
                    draft.mergeInto = nil
                } label: {
                    HStack(spacing: 5) {
                        if suggestion.source == .voiceprint {
                            Image(systemName: "waveform.badge.checkmark")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(suggestion.name)
                            .font(EditorialPaper.caption)
                    }
                    .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(isSelected ? EditorialPaper.brandTealTint : EditorialPaper.bgSubtle)
                    )
                    .overlay(
                        Capsule().strokeBorder(isSelected ? EditorialPaper.brandTeal : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(suggestion.name), \(title)")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

/// Simple wrapping layout for suggestion chips.
private struct FlowRow<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let content: (Item) -> Content

    init(items: [Item], @ViewBuilder content: @escaping (Item) -> Content) {
        self.items = items
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { index in
                HStack(spacing: 6) {
                    content(items[index])
                    if index + 1 < items.count {
                        content(items[index + 1])
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

extension SpeakerSuggestion: Identifiable {
    public var id: String { "\(source.rawValue)|\(name.lowercased())" }
}
