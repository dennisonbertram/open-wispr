import Combine
import SwiftUI

struct SpeakerModalContext: Identifiable {
    let id = UUID()
    let speakerName: String
    let suggestions: [SpeakerSuggestion]
    let mergeCandidates: [String]
}

/// Right detail pane of `VIEW-04`: summary/transcript tabs, speaker pills,
/// Identify Speaker modal, room diarization toggle, export & confirmed delete.
struct MeetingDetailPane: View {
    let meetingID: String
    let initialMeeting: Meeting
    @ObservedObject var model: AppModel
    let actions: AppActions
    let highlightedTurnID: String?
    @Binding var tab: MeetingDetailTab

    @State private var meeting: Meeting?
    @State private var turns: [Turn] = []
    @State private var summary: MeetingSummary?
    @State private var speakerModal: SpeakerModalContext?
    @State private var activeHighlightID: String?
    @State private var confirmDelete = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    private let liveTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    init(
        meetingID: String,
        initialMeeting: Meeting,
        model: AppModel,
        actions: AppActions,
        highlightedTurnID: String?,
        tab: Binding<MeetingDetailTab>
    ) {
        self.meetingID = meetingID
        self.initialMeeting = initialMeeting
        self.model = model
        self.actions = actions
        self.highlightedTurnID = highlightedTurnID
        self._tab = tab
        self._meeting = State(initialValue: initialMeeting)
    }

    private var displayedMeeting: Meeting { meeting ?? initialMeeting }

    private var isLiveRecording: Bool {
        model.isRecordingMeeting && displayedMeeting.statusValue == .recording
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if isLiveRecording { recordingStrip }
                    diarizeToggle
                    tabsRow
                    if tab == .summary {
                        summaryTab
                    } else {
                        transcriptTab
                    }
                }
                .padding(24)
            }
            .onAppear {
                load()
                if let highlightedTurnID {
                    activeHighlightID = highlightedTurnID
                    tab = .transcript
                    DispatchQueue.main.async {
                        withAnimation { proxy.scrollTo(highlightedTurnID, anchor: .center) }
                    }
                }
            }
            .onChange(of: highlightedTurnID) { _, newValue in
                guard let newValue else {
                    activeHighlightID = nil
                    return
                }
                activeHighlightID = newValue
                tab = .transcript
                DispatchQueue.main.async {
                    withAnimation { proxy.scrollTo(newValue, anchor: .center) }
                }
            }
            .onChange(of: model.dataRevision) { _, _ in load() }
            .onChange(of: meetingID) { _, _ in load() }
            .onReceive(liveTimer) { _ in
                if model.isRecordingMeeting { load() }
            }
        }
        .overlay { speakerModalOverlay }
        .confirmationDialog(
            "Delete this meeting permanently?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            PaperButton("Delete Meeting", role: .danger) {
                actions.deleteMeeting(meetingID)
            }
            PaperButton("Cancel", role: .secondary) {
                confirmDelete = false
            }
        } message: {
            Text("The transcript, summary, and retained audio for this meeting will be removed from this Mac.")
        }
    }

    // MARK: - Data

    private func load() {
        guard let database = model.database else { return }
        meeting = try? database.meeting(id: meetingID)
        turns = (try? database.turns(meetingID: meetingID)) ?? []
        summary = MeetingSummary.decode(from: meeting?.summaryJSON)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(displayedMeeting.title)
                    .font(EditorialPaper.displayTitle(24))
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PlatformBadge(platform: displayedMeeting.platformValue)
                    Text(DurationFormatter.meetingTimestamp(displayedMeeting.startedAt))
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    if let duration = displayedMeeting.durationMs {
                        Text(DurationFormatter.clock(duration))
                            .font(EditorialPaper.timestamp)
                            .foregroundStyle(EditorialPaper.textSecondary)
                    }
                }
            }
            Spacer(minLength: 12)
            GlassCluster(spacing: 8) {
                HStack(spacing: 8) {
                    PaperButton("Copy Markdown", systemImage: "doc.on.doc", role: .secondary) {
                        actions.copyMarkdown(meetingID)
                    }
                    .accessibilityLabel("Copy Meeting as Markdown")
                    PaperButton("Export .md", systemImage: "square.and.arrow.up", role: .secondary) {
                        actions.exportMarkdown(meetingID)
                    }
                    .accessibilityLabel("Export meeting as Markdown file")
                    PaperButton("Delete", systemImage: "trash", role: .danger) {
                        confirmDelete = true
                    }
                    .accessibilityLabel("Delete meeting")
                }
            }
        }
    }

    private var recordingStrip: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed: Int64 = {
                guard let started = model.recordingStartedAt else { return 0 }
                return Int64(max(0, context.date.timeIntervalSince(started)) * 1000)
            }()
            HStack(spacing: 8) {
                Circle().fill(EditorialPaper.accentCoral).frame(width: 8, height: 8)
                Text("● REC \(DurationFormatter.clock(elapsed))")
                    .font(EditorialPaper.timestamp)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                Text("Recording in progress — draft turns commit to SQLite every 5 seconds.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(10)
            .glassContentSurface(cornerRadius: GlassDesign.calloutRadius, tint: EditorialPaper.accentDangerText)
            .accessibilityLabel("Recording in progress, elapsed \(DurationFormatter.clock(elapsed))")
        }
    }

    private var diarizeToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { displayedMeeting.roomDiarize },
                set: { newValue in actions.setRoomDiarize(meetingID, newValue) }
            )) {
                Text("Multiple speakers in room (diarize Mic)")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.textPrimary)
            }
            .toggleStyle(.switch)
            .tint(EditorialPaper.brandTeal)
            .disabled(isLiveRecording)
            .accessibilityLabel("Multiple speakers in room, diarize microphone")
            Text("Separates colleagues sharing your Mac's microphone into their own speaker labels. Toggling on a finished meeting re-runs diarization when raw audio is retained.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    // MARK: - Tabs

    private var tabsRow: some View {
        HStack(spacing: 18) {
            tabButton(.summary, title: "Summary")
            tabButton(.transcript, title: "Transcript")
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(EditorialPaper.borderHairline.opacity(0.75)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Meeting detail tabs")
    }

    private func tabButton(_ target: MeetingDetailTab, title: String) -> some View {
        let isSelected = tab == target
        return Button {
            tab = target
        } label: {
            VStack(spacing: 6) {
                Text(title)
                    .font(EditorialPaper.sectionHeading)
                    .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textSecondary)
                Rectangle()
                    .fill(isSelected ? EditorialPaper.brandTeal : Color.clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Summary tab

    @ViewBuilder
    private var summaryTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let notice = model.summaryNotice {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(EditorialPaper.accentAmber)
                    Text(notice)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .glassContentSurface(cornerRadius: GlassDesign.calloutRadius, tint: EditorialPaper.accentAmber)
                .accessibilityLabel("Summary notice: \(notice)")
            }

            if model.summarizingMeetingID == meetingID {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Generating summary…")
                        .font(EditorialPaper.body)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
                .accessibilityLabel("Generating summary")
            } else if let summary, !summary.isEmpty {
                HStack {
                    Text("Generated by \(displayedMeeting.summarySource ?? SummarySource.localQwen.rawValue)")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    Spacer()
                    PaperButton("Regenerate", systemImage: "arrow.clockwise", role: .secondary) {
                        actions.generateSummary(meetingID, true)
                    }
                    .accessibilityLabel("Regenerate summary")
                }
                summarySection(title: "Key Topics", symbol: "list.bullet", items: summary.topics)
                summarySection(title: "Decisions", symbol: "checkmark.seal", items: summary.decisions)
                summarySection(title: "Action Items", symbol: "checklist", items: summary.actions)
            } else if isLiveRecording {
                Text("Summary generates automatically when the meeting ends (meetings ≥ 30 s).")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paperCard()
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(summaryHint)
                        .font(EditorialPaper.body)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    PaperButton("Generate Summary", systemImage: "sparkles", role: .primary) {
                        actions.generateSummary(meetingID, false)
                    }
                    .accessibilityLabel("Generate Summary")
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
            }
        }
    }

    private var summaryHint: String {
        let duration = displayedMeeting.durationMs ?? 0
        if MeetingSummaryPolicy.shouldAutoSummarize(durationMs: duration) {
            return "No summary is stored for this meeting yet. Generate one locally with Qwen3-4B — the transcript is wrapped as untrusted data."
        }
        return "This meeting is under 30 seconds, so summaries run on demand. Generate one locally with Qwen3-4B."
    }

    private func summarySection(title: String, symbol: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EditorialPaper.brandTeal)
                Text(title)
                    .font(EditorialPaper.sectionHeading)
                    .foregroundStyle(EditorialPaper.textPrimary)
            }
            if items.isEmpty {
                Text("—")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textMuted)
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(EditorialPaper.body)
                            .foregroundStyle(EditorialPaper.textSecondary)
                        Text(item)
                            .font(EditorialPaper.body)
                            .foregroundStyle(EditorialPaper.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    // MARK: - Transcript tab

    @ViewBuilder
    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: 4) {
            if turns.isEmpty {
                Text(isLiveRecording
                    ? "Listening… live draft turns appear here every 5 seconds."
                    : "No transcript turns yet. Finalize & Transcribe on a recovered meeting rebuilds the transcript from saved audio.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paperCard()
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turns) { turn in
                        transcriptRow(turn)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassContentSurface(cornerRadius: GlassDesign.calloutRadius)
            }
        }
    }

    private func transcriptRow(_ turn: Turn) -> some View {
        let isHighlighted = turn.id == activeHighlightID
        return HStack(alignment: .top, spacing: 10) {
            Text("[\(DurationFormatter.clock(turn.startMs))]")
                .font(EditorialPaper.timestamp)
                .foregroundStyle(EditorialPaper.textSecondary)
                .frame(width: 58, alignment: .leading)
            speakerView(for: turn)
            if turn.channelValue == .pause {
                Text(turn.text)
                    .font(EditorialPaper.body)
                    .italic()
                    .foregroundStyle(EditorialPaper.textSecondary)
                Spacer(minLength: 0)
            } else {
                Text(turn.text.isEmpty ? "…" : turn.text)
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHighlighted ? EditorialPaper.brandTeal.opacity(0.14) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isHighlighted ? EditorialPaper.brandTeal.opacity(0.55) : Color.clear, lineWidth: GlassDesign.borderWidth)
        )
        .id(turn.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("[\(DurationFormatter.clock(turn.startMs))] \(turn.speakerName): \(turn.text)")
        .accessibilityValue(isHighlighted ? "Search match" : "")
    }

    @ViewBuilder
    private func speakerView(for turn: Turn) -> some View {
        if turn.channelValue == .you || turn.channelValue == .pause {
            youPill
        } else {
            Button {
                openSpeakerModal(for: turn)
            } label: {
                remotePill(for: turn)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Speaker \(turn.speakerName). Identify speaker")
            .accessibilityHint("Opens the Identify Speaker dialog")
        }
    }

    private var youPill: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.system(size: 8, weight: .semibold))
            Text("You")
                .font(EditorialPaper.caption)
        }
        .foregroundStyle(EditorialPaper.brandTeal)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background {
            ZStack {
                if reduceTransparency {
                    Capsule().fill(EditorialPaper.brandTealTint)
                } else {
                    Capsule().fill(.regularMaterial)
                    Capsule().fill(EditorialPaper.brandTeal.opacity(0.16))
                }
            }
        }
        .overlay(
            Capsule().strokeBorder(
                GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
        )
        .overlay(Capsule().strokeBorder(EditorialPaper.brandTeal.opacity(0.28), lineWidth: GlassDesign.borderWidth))
        .accessibilityLabel("You, from your microphone, locked")
    }

    private func isUnidentified(_ name: String) -> Bool {
        name.range(of: "^(Room )?Speaker \\d+$", options: .regularExpression) != nil
    }

    @ViewBuilder
    private func remotePill(for turn: Turn) -> some View {
        if isUnidentified(turn.speakerName) {
            HStack(spacing: 4) {
                Text(turn.speakerName)
                    .font(EditorialPaper.caption)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(EditorialPaper.accentAmber)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                ZStack {
                    if reduceTransparency {
                        Capsule().fill(EditorialPaper.accentAmberTint)
                    } else {
                        Capsule().fill(.regularMaterial)
                        Capsule().fill(EditorialPaper.accentAmber.opacity(0.18))
                    }
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                    lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    EditorialPaper.accentAmber,
                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])
                )
            )
        } else {
            HStack(spacing: 4) {
                if turn.voiceprintID != nil {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(turn.speakerName)
                    .font(EditorialPaper.caption)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .opacity(0.6)
            }
            .foregroundStyle(EditorialPaper.namedFg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                ZStack {
                    if reduceTransparency {
                        Capsule().fill(EditorialPaper.namedBg)
                    } else {
                        Capsule().fill(.regularMaterial)
                        Capsule().fill(EditorialPaper.namedBg.opacity(0.72))
                    }
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                    lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                )
            )
            .overlay(Capsule().strokeBorder(EditorialPaper.namedFg.opacity(0.25), lineWidth: GlassDesign.borderWidth))
            .accessibilityValue(turn.voiceprintID != nil ? "Matched local voiceprint" : "Named speaker")
        }
    }

    private func openSpeakerModal(for turn: Turn) {
        guard let database = model.database else { return }
        let remoteNames = (try? database.remoteSpeakerNames(meetingID: meetingID)) ?? []
        let calendarAttendees = MeetingMarkdownBuilder.decodeAttendees(displayedMeeting.attendeesJSON)
        let voiceprints = (try? database.voiceprints()) ?? []
        let suggestions = SpeakerIdentificationService.suggestions(
            currentSpeaker: turn.speakerName,
            calendarAttendees: calendarAttendees,
            savedVoiceprints: voiceprints,
            remoteSpeakersInMeeting: remoteNames
        )
        let mergeCandidates = SpeakerIdentificationService.mergeCandidates(
            currentSpeaker: turn.speakerName,
            remoteSpeakersInMeeting: remoteNames
        )
        speakerModal = SpeakerModalContext(
            speakerName: turn.speakerName,
            suggestions: suggestions,
            mergeCandidates: mergeCandidates
        )
    }

    @ViewBuilder
    private var speakerModalOverlay: some View {
        if let context = speakerModal {
            ZStack {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { speakerModal = nil }
                IdentifySpeakerModal(
                    currentSpeaker: context.speakerName,
                    suggestions: context.suggestions,
                    mergeCandidates: context.mergeCandidates
                ) { newName, mergeInto, rememberVoice in
                    if let mergeInto {
                        actions.applySpeakerMerge(meetingID, context.speakerName, mergeInto, rememberVoice)
                    } else {
                        actions.applySpeakerRename(meetingID, context.speakerName, newName, rememberVoice)
                    }
                    speakerModal = nil
                } onCancel: {
                    speakerModal = nil
                }
            }
            .transition(.opacity)
        }
    }
}
