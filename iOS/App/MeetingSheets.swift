import OpenWisprKit
import SwiftUI

/// A short sheet on glass, as tall as what is in it.
private struct SheetBody<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 240

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                content
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
    }
}

struct ShareSheet: View {
    let model: AppModel
    let meeting: Meeting
    let hasNotes: Bool
    @State private var notes: URL?
    @State private var audio: URL?
    @State private var hasAudio = false

    var body: some View {
        SheetBody(title: "Share “\(meeting.title)”") {
            if hasNotes, let notes { link("Notes", notes, isMain: true) } else if !hasNotes {
                Text("There is no transcript to share yet.").foregroundStyle(Theme.secondary)
            }
            if let audio { link("Audio Recording", audio, isMain: !hasNotes) } else if hasAudio {
                HStack(spacing: 12) { ProgressView(); Text("Getting the audio ready") }.frame(minHeight: 44)
            } else {
                Text(meeting.audioDeletedAt == nil ? "The audio is not on this iPhone." : "The audio was deleted.").foregroundStyle(Theme.secondary)
            }
        }
        .task {
            if hasNotes { notes = model.notesFile(meeting) }
            hasAudio = !AppModel.audioFiles(meeting.id).isEmpty
            if hasAudio {
                audio = try? await AppModel.audioFile(meeting)
                hasAudio = audio != nil
            }
        }
    }

    private func link(_ title: String, _ url: URL, isMain: Bool) -> some View {
        ShareLink(item: url) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(GlassButtonStyle(isMain: isMain))
    }
}

struct DeleteSheet: View {
    let model: AppModel
    let meeting: Meeting
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetBody(title: "Delete “\(meeting.title)”?") {
            Text("The transcript, summary and audio are removed from this iPhone. This cannot be undone.").foregroundStyle(Theme.secondary)
            Button { dismiss(); model.delete(meeting) } label: { Text("Delete Meeting").frame(maxWidth: .infinity) }
                .buttonStyle(GlassButtonStyle(isMain: true, tint: Theme.recording))
            Button { dismiss() } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(GlassButtonStyle())
        }
    }
}

struct SpeakerSheet: View {
    let model: AppModel
    let meeting: Meeting
    let speaker: String
    let words: String
    @State private var name = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetBody(title: "Who is this?") {
            Text("“\(words)”").foregroundStyle(Theme.secondary).lineLimit(4)
            TextField("Name", text: $name).focused($focused).textContentType(.name).submitLabel(.done).onSubmit(save)
                .frame(minHeight: 48).padding(.horizontal, 16).glassEffect(.regular, in: .capsule)
            Button(action: save) { Text("Save").frame(maxWidth: .infinity) }.buttonStyle(GlassButtonStyle(isMain: true))
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear {
            if !speaker.hasPrefix("Speaker ") { name = speaker }
            focused = true
        }
    }

    private func save() {
        dismiss()
        model.name(speaker, name, in: meeting)
    }
}
