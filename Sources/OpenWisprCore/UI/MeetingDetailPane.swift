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
    @State private var timelineWidth: CGFloat = 0
    @State private var map = VoiceMap()
    /// The moment under the pointer, from 0 to 1.
    @State private var pointed: CGFloat?
    @EnvironmentObject private var landscape: LandscapeState
    private let liveTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()
    private let voiceTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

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
                VStack(alignment: .leading, spacing: 0) {
                    timeline
                    VStack(alignment: .leading, spacing: 24) {
                        header
                        tabsRow
                        if tab == .summary {
                            summaryTab
                        } else {
                            transcriptTab
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding([.horizontal, .bottom], 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
            .onReceive(voiceTimer) { _ in
                if isLiveRecording { showLiveVoices() }
            }
            .onChange(of: pointed) { _, new in landscape.pointed = new }
            .onDisappear { landscape.pointed = nil }
            .onChange(of: activeHighlightID) { _, id in
                guard let id, pointed != nil else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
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
        if isLiveRecording {
            showLiveVoices()
        } else {
            map = VoiceMap(turns: turns, levels: try? database.voiceLevels(meetingID: meetingID))
            landscape.show(map)
        }
    }

    private func showLiveVoices() {
        map = VoiceMap(live: model.liveLevels())
        landscape.show(map, animated: false)
    }

    // MARK: - Timeline

    /// The part of the landscape above the title: point to see who spoke, click to read it.
    private var timeline: some View {
        LandscapeSpace(state: landscape, height: 190)
            .overlay {
                GeometryReader { geometry in
                    if let pointed, let turn = turn(at: pointed) {
                        let x = pointed * geometry.size.width
                        Rectangle()
                            .fill(LinearGradient(colors: [.clear, .primary.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom))
                            .frame(width: 1.5)
                            .offset(x: x)
                        Text("\(turn.speakerName)  \(DurationFormatter.clock(Int64(pointed * CGFloat(map.durationMs))))")
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                            .fixedSize()
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .glassCapsuleChrome()
                            // Stays inside the window near the right edge.
                            .alignmentGuide(.leading) { size in x + size.width + 12 > geometry.size.width ? size.width + 8 - x : -x - 8 }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.top, 4)
                    }
                }
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { timelineWidth = $0 }
            .onContinuousHover { phase in
                guard case let .active(point) = phase, timelineWidth > 0, !isLiveRecording, !turns.isEmpty else {
                    pointed = nil
                    return
                }
                pointed = min(1, max(0, point.x / timelineWidth))
            }
            .onTapGesture {
                guard let pointed, let turn = turn(at: pointed) else { return }
                tab = .transcript
                // The row does not exist until the transcript is showing.
                DispatchQueue.main.async { activeHighlightID = turn.id }
            }
            .accessibilityHidden(true) // The transcript gives the same names, times and words.
    }

    /// Who was speaking then, or whoever spoke closest to it.
    private func turn(at position: CGFloat) -> Turn? {
        let ms = Int64(position * CGFloat(map.durationMs))
        let voices = map.voices[min(VoiceMap.steps - 1, Int(position * CGFloat(VoiceMap.steps)))]
        // When people talk over each other, the louder one wins.
        func rank(_ turn: Turn) -> (Int64, Float) {
            (max(turn.startMs - ms, ms - turn.endMs, 0), -(map.person(named: turn.speakerName).map { voices[$0] } ?? 0))
        }
        return turns.filter { $0.channelValue != .pause && !$0.text.isEmpty }.min { rank($0) < rank($1) }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Steps down a size before it wraps.
            ViewThatFits(in: .horizontal) {
                Text(displayedMeeting.title).font(.system(size: 38, weight: .bold)).lineLimit(1)
                Text(displayedMeeting.title).font(.system(size: 30, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tracking(-0.8)
            .foregroundStyle(EditorialPaper.textPrimary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { details; people }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) { details }
                    HStack(spacing: 14) { people }
                }
            }
            .font(.callout)
            .lineLimit(1)
            .foregroundStyle(EditorialPaper.textSecondary)
        }
    }

    @ViewBuilder
    private var details: some View {
        PlatformBadge(platform: displayedMeeting.platformValue, plain: true)
        Text(DurationFormatter.meetingTimestamp(displayedMeeting.startedAt))
        if isLiveRecording {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                RecordingStatus(startedAt: model.recordingStartedAt, now: context.date)
            }
        } else if let duration = displayedMeeting.durationMs {
            Text(DurationFormatter.shortDuration(duration))
        }
    }

    /// Names in the colours of the landscape. The last colour is shared when there are more people than colours.
    @ViewBuilder
    private var people: some View {
        let named = map.people.count > VoiceMap.maxPeople ? VoiceMap.maxPeople - 1 : map.people.count
        ForEach(Array(map.people.prefix(named).enumerated()), id: \.element) { index, name in
            personLabel(name, EditorialPaper.voices[index])
        }
        if map.people.count > named {
            personLabel("\(map.people.count - named) others", EditorialPaper.voices[named])
        }
    }

    private func personLabel(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).fontWeight(.semibold).foregroundStyle(EditorialPaper.textPrimary)
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .secondaryAction) {
            Button("Copy as Markdown", systemImage: "doc.on.doc") { actions.copyMarkdown(meetingID) }
                .help("Copy as Markdown")
                .accessibilityLabel("Copy Meeting as Markdown")
            Button("Export", systemImage: "square.and.arrow.up") { actions.exportMarkdown(meetingID) }
                .help("Export as a Markdown file")
                .accessibilityLabel("Export meeting as Markdown file")
            Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                .help("Delete meeting")
                .accessibilityLabel("Delete meeting")
        }
    }

    private var diarizeToggle: some View {
        Toggle("Multiple people share this Mac’s microphone", isOn: Binding(
            get: { displayedMeeting.roomDiarize },
            set: { newValue in actions.setRoomDiarize(meetingID, newValue) }
        ))
        .toggleStyle(.switch)
        .controlSize(.mini)
        .help("Gives each person in the room their own speaker label. Needs the meeting’s saved audio.")
    }

    // MARK: - Tabs

    private var tabsRow: some View {
        Picker("Meeting detail tabs", selection: $tab) {
            Text("Summary").tag(MeetingDetailTab.summary)
            Text("Transcript").tag(MeetingDetailTab.transcript)
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .tint(EditorialPaper.selectedSegment) // Teal is for the main action.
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
                    Text("Generating summary")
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
                    Text(SummarySource.credit(for: displayedMeeting.summarySource))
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
                    PaperButton("Generate Summary", systemImage: "sparkles", role: .secondary) {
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
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EditorialPaper.brandTeal)
            if items.isEmpty {
                Text("—")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textMuted)
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text(item)
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 3)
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
            if !isLiveRecording { diarizeToggle }
            if turns.isEmpty {
                Text(isLiveRecording
                    ? "Listening"
                    : "No transcript yet. If this meeting was interrupted, choose Finish & Transcribe to rebuild it from the saved audio.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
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
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                speakerView(for: turn)
                Text(DurationFormatter.clock(turn.startMs))
                    .font(EditorialPaper.timestamp)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            Text(turn.text.isEmpty ? "…" : turn.text)
                .font(.system(size: 15))
                .lineSpacing(3)
                .italic(turn.channelValue == .pause)
                .foregroundStyle(turn.channelValue == .pause ? EditorialPaper.textSecondary : EditorialPaper.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            Capsule().fill(color(of: turn)).frame(width: 3)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: GlassDesign.rowRadius, style: .continuous)
                .fill(isHighlighted ? EditorialPaper.brandTeal.opacity(0.14) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: GlassDesign.rowRadius, style: .continuous)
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
            speakerLabel("You")
        } else {
            Button {
                openSpeakerModal(for: turn)
            } label: {
                remoteLabel(for: turn)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Speaker \(turn.speakerName). Identify speaker")
            .accessibilityHint("Opens the Identify Speaker dialog")
        }
    }

    private func color(of turn: Turn) -> Color {
        // While recording, everyone on the call shares one colour, as in the landscape.
        if isLiveRecording { return EditorialPaper.voices[turn.channelValue == .you ? 0 : 1] }
        return map.person(named: turn.speakerName).map { EditorialPaper.voices[$0] } ?? .secondary
    }

    private func isUnidentified(_ name: String) -> Bool {
        name.range(of: "^(Room )?Speaker \\d+$", options: .regularExpression) != nil
    }

    private func speakerLabel(_ name: String) -> some View {
        Text(name).font(.system(size: 14, weight: .semibold))
    }

    private func remoteLabel(for turn: Turn) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if turn.voiceprintID != nil {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
            speakerLabel(turn.speakerName)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .opacity(0.6)
        }
        // Amber marks a name that still needs your answer.
        .foregroundStyle(isUnidentified(turn.speakerName) ? EditorialPaper.accentAmber : EditorialPaper.textPrimary)
        .contentShape(Rectangle())
        .accessibilityValue(turn.voiceprintID != nil ? "Matched a saved voice" : "")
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
