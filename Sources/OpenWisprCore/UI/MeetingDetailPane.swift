import Combine
import SwiftUI

struct SpeakerModalContext: Identifiable {
    let id = UUID()
    let speakerName: String
    let suggestions: [SpeakerSuggestion]
    let mergeCandidates: [String]
}

/// The transcript rows on screen. A class, so that scrolling does not redraw the page.
@MainActor private final class ShownRows {
    var ids: Set<String> = []
    /// The row to scroll to, until it has shown once. After that the person may scroll away.
    var sought: String?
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
    @State private var timelineWidth: CGFloat = 0
    @State private var map = VoiceMap()
    @State private var chatMessages: [ChatMessage] = []
    @State private var isConfirmingChatDelete = false
    @State private var shownRows = ShownRows()
    @State private var revealing: Task<Void, Never>?
    /// The moment under the pointer, from 0 to 1.
    @State private var pointed: CGFloat?
    @Namespace private var tabs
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
                    VStack(alignment: .leading, spacing: 20) {
                        header.rise(0)
                        tabsRow.rise(1)
                        Group {
                            switch tab {
                            case .summary: summaryTab
                            case .transcript: transcriptTab
                            case .ask: askTab(proxy)
                            }
                        }
                        .rise(2)
                        Color.clear.frame(height: 1).id(ChatThread.end)
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding([.horizontal, .bottom], GlassDesign.pageMargin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .modifier(FollowsChat(proxy: proxy, chat: model.chat, meetingID: meetingID, messages: $chatMessages, isOn: tab == .ask))
            .onAppear {
                load()
                if let highlightedTurnID { reveal(highlightedTurnID, proxy) }
            }
            .onChange(of: highlightedTurnID) { _, newValue in
                guard let newValue else {
                    activeHighlightID = nil
                    revealing?.cancel()
                    return
                }
                reveal(newValue, proxy)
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
            .onDisappear { landscape.pointed = nil; revealing?.cancel() }
            .onChange(of: activeHighlightID) { _, id in
                guard let id, pointed != nil else { return }
                reveal(id, proxy)
            }
        }
        .fadesUnderToolbar()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if tab == .ask {
                ChatField(chat: model.chat, meetingID: meetingID)
                    .frame(maxWidth: 720)
                    .padding(.horizontal, GlassDesign.pageMargin)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog("Delete this conversation?", isPresented: $isConfirmingChatDelete) {
            Button("Delete Conversation", role: .destructive) { model.chat.delete(meetingID: meetingID) }
        } message: {
            Text("Your questions and the answers about this meeting are removed. The meeting stays.")
        }
        .sheet(item: $speakerModal) { speakerSheet($0) }
    }

    // MARK: - Data

    /// Shows the transcript at one row. SwiftUI drops a scroll to a row that is not laid out yet, so this asks until the row shows.
    private func reveal(_ id: String, _ proxy: ScrollViewProxy) {
        activeHighlightID = id
        tab = .transcript
        shownRows.sought = shownRows.ids.contains(id) ? nil : id
        revealing?.cancel()
        revealing = Task {
            for _ in 0..<10 {
                await Task.yield()
                guard !Task.isCancelled, tab == .transcript else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
                try? await Task.sleep(for: .milliseconds(300))
                if shownRows.sought == nil { return }
            }
        }
    }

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
        LandscapeSpace(state: landscape, height: 206)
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
                Text(displayedMeeting.title).pageTitle().lineLimit(1)
                Text(displayedMeeting.title).pageTitle(size: 30)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { details; people }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) { details }
                    HStack(spacing: 14) { people }
                }
            }
            .font(.system(size: 14))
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
        HStack(spacing: 0) {
            tabButton("Summary", .summary)
            tabButton("Transcript", .transcript)
            tabButton("Ask", .ask)
        }
        .padding(4)
        .glassCapsuleChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Meeting detail tabs")
    }

    private func tabButton(_ title: String, _ value: MeetingDetailTab) -> some View {
        let isOn = tab == value
        return Button { withAnimation(.spring(duration: 0.35, bounce: 0.2)) { tab = value } } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
                .padding(.horizontal, 16)
                .frame(height: 28)
                .background { if isOn { Capsule().fill(EditorialPaper.brandTeal.opacity(0.16)).matchedGeometryEffect(id: "tab", in: tabs) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - Ask tab

    private func askTab(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ChatThread(
                model: model, chat: model.chat, actions: actions, meetingID: meetingID, messages: chatMessages,
                examples: ["What was this meeting about?", "What did we decide?", "What are the action items?"]
            ) { source in
                guard !source.isSummary else { return tab = .summary }
                guard let id = source.row(in: turns) else { return tab = .transcript }
                reveal(id, proxy)
            }
            if !chatMessages.isEmpty {
                PaperButton("Delete Conversation", systemImage: "trash", role: .ghost) { isConfirmingChatDelete = true }
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
        }
    }

    // MARK: - Summary tab

    @ViewBuilder
    private var summaryTab: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                .font(.system(size: 13, weight: .semibold))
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
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pane()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    // MARK: - Transcript tab

    @ViewBuilder
    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !isLiveRecording, displayedMeeting.platformValue != .omi { diarizeToggle }
            if turns.isEmpty {
                Text(isLiveRecording
                    ? "Listening"
                    : "No transcript yet. If this meeting was interrupted, choose Finish & Transcribe to rebuild it from the saved audio.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Lazy: a long meeting has thousands of turns.
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(turns) { turn in
                        transcriptRow(turn)
                    }
                }
                .padding(12) // Rows carry their own highlight inset.
                .frame(maxWidth: .infinity, alignment: .leading)
                .pane()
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
        .onAppear {
            shownRows.ids.insert(turn.id)
            if shownRows.sought == turn.id { shownRows.sought = nil }
        }
        .onDisappear { shownRows.ids.remove(turn.id) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("[\(DurationFormatter.clock(turn.startMs))] \(turn.speakerName): \(turn.text)")
        .accessibilityValue(isHighlighted ? "Search match" : "")
    }

    @ViewBuilder
    private func speakerView(for turn: Turn) -> some View {
        if turn.channelValue == .you || turn.channelValue == .pause {
            speakerLabel("You")
        } else if isLiveRecording || model.finishingMeetingIDs.contains(meetingID) {
            // A name given now would be lost when the transcript is finished.
            speakerLabel(turn.speakerName)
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

/// Reads this meeting's conversation when it changes, and scrolls to what is new while it is showing.
private struct FollowsChat: ViewModifier {
    let proxy: ScrollViewProxy
    @ObservedObject var chat: ChatController
    let meetingID: String
    @Binding var messages: [ChatMessage]
    let isOn: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: chat.revision, initial: true) { _, _ in messages = chat.messages(meetingID: meetingID) }
            .onChange(of: messages.count) { _, _ in if isOn { proxy.scrollTo(ChatThread.end, anchor: .bottom) } }
            .onChange(of: chat.state) { _, _ in if isOn { proxy.scrollTo(ChatThread.end, anchor: .bottom) } }
    }
}
