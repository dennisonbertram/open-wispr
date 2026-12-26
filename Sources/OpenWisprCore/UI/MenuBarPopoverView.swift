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
            infoRow(label: "Active Mic", value: model.activeMicrophoneName)
            HStack {
                PrivacyPillView(status: model.privacyStatus)
                Spacer(minLength: 0)
            }
            hairline
            footer
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .background {
            // Native NSPopover material shows through; the visual effect view is
            // the translucent fallback path for the SwiftUI content surface.
            VisualEffectView(material: .popover, blendingMode: .behindWindow)
                .ignoresSafeArea()
        }
        .onExitCommand { actions.closePopover() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Wispr menu bar")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Open Wispr")
                    .font(EditorialPaper.sectionHeading)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text(statusLine)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(model.isRecordingMeeting ? EditorialPaper.accentDangerText : EditorialPaper.textSecondary)
            }
            Spacer(minLength: 0)
            TCCHealthBadge(status: model.tccHealth)
        }
    }

    private var statusLine: String {
        if model.isRecordingMeeting {
            if let started = model.recordingStartedAt {
                let elapsed = Int64(Date().timeIntervalSince(started) * 1000)
                return "● REC \(DurationFormatter.clock(elapsed))"
            }
            return "● REC"
        }
        return model.privacyStatus.isLocalOnly ? "Local voice dictation & meetings" : "BYO cloud routing active"
    }

    @ViewBuilder
    private var recordingControl: some View {
        if model.isRecordingMeeting {
            PaperButton("Stop Recording", systemImage: "stop.fill", role: .danger, expands: true) {
                actions.stopRecording()
            }
            .accessibilityLabel("Stop recording meeting")
        } else {
            PaperButton("Record Meeting", systemImage: "record.circle", role: .primary, expands: true) {
                actions.startRecording()
            }
            .accessibilityLabel("Start recording a meeting")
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
                .opacity(model.lastDictation == nil ? 0.5 : 1)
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
                .foregroundStyle(EditorialPaper.textSecondary)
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
        HStack(spacing: 4) {
            PaperButton("Meetings", role: .ghost) {
                actions.openMainWindow(.meetings)
            }
            PaperButton("Setup…", role: .ghost) {
                actions.closePopover()
                actions.openOnboarding()
            }
            Spacer(minLength: 0)
            PaperButton("Settings…", role: .ghost) {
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
