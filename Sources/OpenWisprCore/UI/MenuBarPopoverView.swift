import SwiftUI

/// `VIEW-03` — 300 px menu bar popover.
public struct MenuBarPopoverView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            hairline
            recordingControl
            copyLastDictationControl
            hairline
            infoRow(label: "Active mic", value: model.activeMicrophoneName)
            HStack {
                PrivacyPillView(status: model.privacyStatus)
                Spacer(minLength: 0)
            }
            hairline
            footer
        }
        .controlSize(.large)
        .tint(EditorialPaper.brandTeal)
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .onExitCommand { actions.closePopover() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("OpenWispr menu bar")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text("OpenWispr")
                    .font(EditorialPaper.sectionHeading)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Spacer(minLength: 0)
                if case .reset = model.tccHealth { TCCHealthBadge(status: model.tccHealth) }
            }
            if model.isRecordingMeeting {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    RecordingStatus(startedAt: model.recordingStartedAt, now: context.date)
                }
                .font(EditorialPaper.caption)
            }
        }
    }

    @ViewBuilder
    private var recordingControl: some View {
        if model.isRecordingMeeting {
            PaperButton("Stop Recording", systemImage: "stop.fill", role: .recording, expands: true) {
                actions.stopRecording()
            }
            .accessibilityLabel("Stop recording meeting")
        } else if model.pendant.isStarting {
            Text("Connecting to Omi")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textPrimary)
            PaperButton("Cancel", expands: true) {
                actions.stopRecording()
            }
        } else {
            PaperButton("Record Meeting", systemImage: "record.circle", role: .primary, expands: true) {
                actions.startRecording()
            }
            .accessibilityLabel("Start recording a meeting")
            if model.pendant.nearby {
                PaperButton("Record with Omi", systemImage: "dot.radiowaves.left.and.right", expands: true) {
                    actions.startOmiRecording()
                }
            }
        }
    }

    @ViewBuilder
    private var copyLastDictationControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                PaperButton("Copy Last Dictation", systemImage: "doc.on.doc", expands: true) {
                    actions.copyLastDictation()
                }
                .disabled(model.lastDictation == nil)
                Text("⌃⌘C")
                    .font(EditorialPaper.timestamp)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(EditorialPaper.controlSurfaceTint)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(EditorialPaper.glassStroke.opacity(0.6), lineWidth: 1)
                    }
            }
            if model.lastDictation == nil {
                Text("No last dictation yet")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(EditorialPaper.label)
                .foregroundStyle(EditorialPaper.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            PaperButton("Meetings", role: .ghost) {
                actions.openMainWindow(.meetings)
            }
            PaperButton("History", role: .ghost) {
                actions.openMainWindow(.history)
            }
            Spacer(minLength: 0)
            PaperButton("Settings", role: .ghost) {
                actions.openMainWindow(.settings)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(EditorialPaper.glassStroke.opacity(0.65))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}
