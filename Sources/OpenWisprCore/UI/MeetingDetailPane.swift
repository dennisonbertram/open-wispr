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
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if isLiveRecording { recordingStrip }
                    tabsRow
                    if tab == .summary {
                        summaryTab
                    } else {
                        transcriptTab
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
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
        .toolbar { toolbarItems }
        .sheet(item: $speakerModal) { speakerSheet($0) }
        .confirmationDialog(
            "Delete this meeting permanently?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Meeting", role: .destructive) {
                actions.deleteMeeting(meetingID)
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
        VStack(alignment: .leading, spacing: 4) {
            Text(displayedMeeting.title)
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                PlatformBadge(platform: displayedMeeting.platformValue, plain: true)
                Text(DurationFormatter.meetingTimestamp(displayedMeeting.startedAt))
                if let duration = displayedMeeting.durationMs {
                    Text(DurationFormatter.shortDuration(duration))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .secondaryAction) {
            Button("Copy as Markdown", systemImage: "doc.on.doc") { actions.copyMarkdown(meetingID) }
                .help("Copy as Markdown")
                .accessibilityLabel("Copy Meeting as Markdown")
            Button("Export…", systemImage: "square.and.arrow.up") { actions.exportMarkdown(meetingID) }
                .help("Export as a Markdown file")
                .accessibilityLabel("Export meeting as Markdown file")
            Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                .help("Delete meeting")
                .accessibilityLabel("Delete meeting")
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
                Text("Recording \(DurationFormatter.clock(elapsed))")
                    .font(EditorialPaper.timestamp)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                Text("The transcript updates every 5 seconds.")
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
            Toggle("Multiple people share this Mac's microphone", isOn: Binding(
                get: { displayedMeeting.roomDiarize },
                set: { newValue in actions.setRoomDiarize(meetingID, newValue) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(isLiveRecording)
            .accessibilityLabel("Multiple speakers in room, diarize microphone")
            Text("Gives each person in the room their own speaker label. Changing this on a finished meeting needs its saved audio.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Tabs

    private var tabsRow: some View {
        Picker("Meeting detail tabs", selection: $tab) {
            Text("Summary").tag(MeetingDetailTab.summary)
            Text("Transcript").tag(MeetingDetailTab.transcript)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    // MARK: - Summary tab

    @ViewBuilder
    private var summaryTab: some View {
        VStack(alignment: .leading, spacing: 20) {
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Generating summary")
            } else if let summary, !summary.isEmpty {
                summarySection(title: "Key Topics", items: summary.topics)
                summarySection(title: "Decisions", items: summary.decisions)
                summarySection(title: "Action Items", items: summary.actions)
                HStack(spacing: 8) {
                    Text("Generated by \(displayedMeeting.summarySource ?? SummarySource.localQwen.rawValue)")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    PaperButton("Regenerate", systemImage: "arrow.clockwise", role: .ghost) {
                        actions.generateSummary(meetingID, true)
                    }
                    .accessibilityLabel("Regenerate summary")
                }
            } else if isLiveRecording {
                Text("The summary is written when the meeting ends.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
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
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var summaryHint: String {
        let duration = displayedMeeting.durationMs ?? 0
        if MeetingSummaryPolicy.shouldAutoSummarize(durationMs: duration) {
            return "This meeting doesn't have a summary yet."
        }
        return "Meetings under 30 seconds aren't summarized automatically."
    }

    private func summarySection(title: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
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
                .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    // MARK: - Transcript tab

    @ViewBuilder
    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: 20) {
            diarizeToggle
            if turns.isEmpty {
                Text(isLiveRecording
                    ? "Listening… live draft turns appear here every 5 seconds."
                    : "No transcript turns yet. Finalize & Transcribe on a recovered meeting rebuilds the transcript from saved audio.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turns) { turn in
                        transcriptRow(turn)
                    }
                }
                .padding(.horizontal, -8) // rows carry their own highlight inset
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func transcriptRow(_ turn: Turn) -> some View {
        let isHighlighted = turn.id == activeHighlightID
        return HStack(alignment: .top, spacing: 10) {
            Text(DurationFormatter.clock(turn.startMs))
                .font(EditorialPaper.timestamp)
                .foregroundStyle(EditorialPaper.textSecondary)
                .frame(width: 44, alignment: .leading)
            speakerView(for: turn)
                .frame(width: 104, alignment: .leading)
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
        .statusCapsule(EditorialPaper.brandTeal)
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
            .statusCapsule(EditorialPaper.accentAmber)
            .overlay(
                Capsule().strokeBorder(
                    EditorialPaper.accentAmber,
                    style: StrokeStyle(lineWidth: 1, dash: [3, 2])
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
            .statusCapsule(EditorialPaper.namedFg)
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

    private func speakerSheet(_ context: SpeakerModalContext) -> some View {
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
}
