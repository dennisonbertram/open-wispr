import SwiftUI

public enum MeetingDetailTab: String, Sendable {
    case summary
    case transcript
    case ask
}

/// `VIEW-04` — Meetings Workspace: recovery banners, `⌘K` FTS5 toolbar search and
/// platform filter, chronological list, and the summary/transcript detail pane.
public struct MeetingsWorkspaceView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    @State private var results = MeetingSearchResultSet(hits: [], query: "", platform: nil)
    /// The list drops its selected highlight if it first renders without rows.
    @State private var hasLoaded = false
    @State private var detailTab: MeetingDetailTab = .summary
    @State private var highlightedTurnID: String?
    @EnvironmentObject private var landscape: LandscapeState
    @Binding private var searchPresented: Bool
    /// The meeting the delete question is about. The selection can change while it is open.
    @State private var meetingToDelete: String?
    @FocusState private var listFocused: Bool

    public init(model: AppModel, actions: AppActions, searchPresented: Binding<Bool>) {
        self.model = model
        self.actions = actions
        self._searchPresented = searchPresented
    }

    public var body: some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    RecoveryBannersView(banners: model.recoveryBanners) { action in
                        actions.handleRecoveryAction(action)
                    }
                    if model.pendant.isStarting { OmiConnectingStrip(cancel: actions.stopRecording) }
                    meetingAlertStrip
                }
                .padding(.bottom, model.recoveryBanners.isEmpty && model.meetingAlert == nil && !model.pendant.isStarting ? 0 : 8)
            }
            .navigationTitle("Meetings")
            .overlay(alignment: .topLeading) {
                // In the toolbar's row, over the list. An empty screen has its own large title.
                if !results.hits.isEmpty { HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Meetings").font(.system(size: 24, weight: .bold)).foregroundStyle(EditorialPaper.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    if let matchCount { Text(matchCount).font(.subheadline).foregroundStyle(EditorialPaper.textSecondary) }
                }
                .frame(height: 52)
                .padding(.leading, 30)
                .ignoresSafeArea() }
            }
            .toolbar { toolbarItems }
            .confirmationDialog(
                "Delete this meeting permanently?",
                isPresented: Binding(get: { meetingToDelete != nil }, set: { if !$0 { meetingToDelete = nil } }),
                titleVisibility: .visible,
                presenting: meetingToDelete
            ) { id in
                Button("Delete Meeting", role: .destructive) {
                    actions.deleteMeeting(id)
                }
            } message: { _ in
                Text("The transcript, summary, and retained audio for this meeting will be removed from this Mac.")
            }
            .onAppear {
                performSearch()
                if model.selectedMeetingID == nil { model.selectMeeting(results.hits.first?.meeting.id) }
                hasLoaded = true
                showRequestedPassage()
            }
            .onChange(of: model.requestedPassage) { _, _ in showRequestedPassage() }
            .onChange(of: model.searchQuery) { _, _ in performSearch(); validateSelection(); showMatchInOpenMeeting() }
            .onChange(of: model.platformFilter) { _, _ in performSearch(); validateSelection() }
            .onChange(of: model.dataRevision) { _, _ in performSearch(); validateSelection() }
            .onChange(of: model.meetings.count) { _, _ in performSearch(); validateSelection() }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let meetingID = model.selectedMeetingID, results.meetingIDs.contains(meetingID) {
                Button("Copy as Markdown", systemImage: "doc.on.doc") { actions.copyMarkdown(meetingID) }
                    .help("Copy as Markdown")
                    .accessibilityLabel("Copy Meeting as Markdown")
                Button("Export", systemImage: "square.and.arrow.up") { actions.exportMarkdown(meetingID) }
                    .help("Export as a Markdown file")
                    .accessibilityLabel("Export meeting as Markdown file")
                Button("Delete", systemImage: "trash", role: .destructive) { meetingToDelete = meetingID }
                    .help("Delete meeting")
                    .accessibilityLabel("Delete meeting")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Show", selection: $model.platformFilter) {
                    Text("All Meetings").tag(MeetingPlatform?.none)
                    ForEach(MeetingPlatform.allCases.filter { $0 != .manual }, id: \.self) { platform in
                        Text(platform.rawValue).tag(MeetingPlatform?.some(platform))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Filter", systemImage: model.platformFilter == nil
                    ? "line.3.horizontal.decrease"
                    : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Filter by meeting app")
            .accessibilityValue(model.platformFilter?.rawValue ?? "All Meetings")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isRecordingMeeting {
                Button("Stop Recording", systemImage: "stop.fill") { actions.stopRecording() }
                    .labelStyle(.titleAndIcon)
                    .tint(EditorialPaper.recordingFill)
                    .modifier(ProminentToolbarButton())
                    .accessibilityLabel("Stop recording meeting")
            } else if !model.pendant.isStarting {
                if model.pendant.nearby {
                    Button("Record with Omi", systemImage: "dot.radiowaves.left.and.right") { actions.startOmiRecording() }
                        .labelStyle(.titleAndIcon)
                        .help("Record a meeting with your Omi pendant as the microphone")
                }
                Button("Record", systemImage: "record.circle") { actions.startRecording() }
                    .labelStyle(.titleAndIcon)
                    .tint(EditorialPaper.brandFill)
                    .modifier(ProminentToolbarButton())
                    .help("Record a meeting")
                    .accessibilityLabel("Start recording a meeting")
            }
        }
        ToolbarSearch(text: $model.searchQuery, prompt: "Search meetings", isRequested: $searchPresented)
    }

    // MARK: - Alert

    @ViewBuilder
    private var meetingAlertStrip: some View {
        if let alert = model.meetingAlert {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EditorialPaper.accentAmber)
                Text(alert)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassContentSurface(cornerRadius: GlassDesign.calloutRadius, tint: EditorialPaper.accentAmber)
            .background(EditorialPaper.ground.opacity(0.88), in: .rect(cornerRadius: GlassDesign.calloutRadius))
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .accessibilityLabel("Warning: \(alert)")
        }
    }

    private var matchCount: String? {
        guard !results.query.isEmpty else { return nil }
        return "\(results.hits.count) \(results.hits.count == 1 ? "match" : "matches")"
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if !hasLoaded {
            Color.clear
        } else if model.meetings.isEmpty {
            EmptyStateView(
                page: "Meetings",
                title: "No meetings yet",
                message: "Join a call on Zoom, Google Meet or Slack and OpenWispr offers to take notes, with no bot in the call. Or record one yourself.",
                actionTitle: "Record Meeting",
                action: actions.startRecording
            )
            .onAppear {
                landscape.start = 0
                landscape.show(VoiceMap())
            }
        } else if results.hits.isEmpty {
            EmptyStateView(
                page: "Meetings",
                title: "No meetings match",
                message: "Try a different search term or clear the filter.",
                actionTitle: "Clear Search",
                action: {
                    model.searchQuery = ""
                    model.platformFilter = nil
                }
            )
        } else {
            HStack(spacing: 0) {
                list.frame(width: 282)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { landscape.start = $0 }
            }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(results.hits.enumerated()), id: \.element.meeting.id) { index, hit in
                        let isSelected = hit.meeting.id == model.selectedMeetingID
                        Button { select(hit: hit); listFocused = true } label: {
                            MeetingRow(meeting: hit.meeting, matchedText: hit.matchedTurnText, model: model)
                                .pane(isSelected: isSelected, isFocused: listFocused, isFrosted: true)
                        }
                        .rise(index)
                        .buttonStyle(.plain)
                        .focusable(false)
                        .accessibilityValue(hit.meeting.platformValue.rawValue)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
            .fadesUnderToolbar()
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                guard let index = results.hits.firstIndex(where: { $0.meeting.id == model.selectedMeetingID }) else {
                    if let first = results.hits.first { select(hit: first) }
                    return
                }
                let next = direction == .down ? index + 1 : direction == .up ? index - 1 : index
                guard next != index, results.hits.indices.contains(next) else { return }
                select(hit: results.hits[next])
                proxy.scrollTo(results.hits[next].meeting.id)
            }
            .accessibilityLabel("Meetings")
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let meetingID = model.selectedMeetingID,
           let meeting = results.hits.first(where: { $0.meeting.id == meetingID })?.meeting {
            MeetingDetailPane(
                meetingID: meeting.id,
                initialMeeting: meeting,
                model: model,
                actions: actions,
                highlightedTurnID: highlightedTurnID,
                tab: $detailTab
            )
            .id(meeting.id)
        } else {
            EmptyStateView(
                page: "Select a meeting",
                title: "Nothing is open",
                message: "Choose a meeting from the list to review its summary and transcript."
            )
        }
    }

    // MARK: - Search & selection

    private func performSearch() {
        results = search()
    }

    private func search() -> MeetingSearchResultSet {
        if let database = model.database,
           let set = try? MeetingSearchService(database: database).search(query: model.searchQuery, platform: model.platformFilter) {
            return set
        }
        let filtered = model.visibleMeetings().map {
            MeetingSearchHit(meeting: $0, snippet: nil, matchedTurnID: nil, matchedTurnText: nil)
        }
        return MeetingSearchResultSet(hits: filtered, query: model.searchQuery, platform: model.platformFilter)
    }

    /// A source clicked under an answer on the Ask page.
    private func showRequestedPassage() {
        guard let passage = model.requestedPassage else { return }
        model.requestedPassage = nil
        // A search or filter could be hiding the meeting.
        model.searchQuery = ""
        model.platformFilter = nil
        performSearch()
        model.selectMeeting(passage.meetingID)
        detailTab = passage.isSummary ? .summary : .transcript
        let turns = (try? model.database?.turns(meetingID: passage.meetingID)) ?? []
        highlightedTurnID = passage.isSummary ? nil : passage.row(in: turns)
    }

    private func validateSelection() {
        if let selected = model.selectedMeetingID, !results.meetingIDs.contains(selected) {
            model.selectMeeting(nil)
            highlightedTurnID = nil
        }
    }

    /// A meeting that is already open gets no selection change when it matches a
    /// search, so jump to its match here.
    private func showMatchInOpenMeeting() {
        // Without a search there is no match, and clearing one must not undo a jump to an answer's source.
        guard !model.searchQuery.isEmpty else { return }
        let turnID = results.hits.first { $0.meeting.id == model.selectedMeetingID }?.matchedTurnID
        highlightedTurnID = turnID
        if turnID != nil { detailTab = .transcript }
    }

    private func select(hit: MeetingSearchHit) {
        model.selectedSection = .meetings
        model.selectMeeting(hit.meeting.id)
        if !results.query.isEmpty || hit.matchedTurnID != nil {
            detailTab = .transcript
            highlightedTurnID = hit.matchedTurnID
        } else {
            detailTab = .summary
            highlightedTurnID = nil
        }
    }
}

/// Chronological meetings list row with optional search-match snippet.
private struct MeetingRow: View {
    let meeting: Meeting
    let matchedText: String?
    @ObservedObject var model: AppModel
    @State private var map: VoiceMap?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(2)
            if meeting.statusValue == .recording {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    RecordingStatus(startedAt: model.recordingStartedAt, now: context.date)
                }
            } else {
                Text(details)
                    .foregroundStyle(.primary.opacity(0.72))
                    .lineLimit(1)
            }
            if let matchedText, !matchedText.isEmpty {
                Text(matchedText)
                    .foregroundStyle(.primary.opacity(0.72))
                    .lineLimit(2)
            }
            if meeting.statusValue == .recording {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    VoiceStrip(map: VoiceMap(live: model.liveLevels()))
                }
            } else {
                VoiceStrip(map: map ?? VoiceMap())
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(EditorialPaper.textPrimary)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: model.dataRevision) {
            guard let database = model.database, meeting.statusValue != .recording else { return }
            let id = meeting.id
            map = await Task.detached { try? database.voiceMap(meetingID: id) }.value
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [DurationFormatter.meetingTimestamp(meeting.startedAt)]
        if let duration = meeting.durationMs { parts.append(DurationFormatter.shortDuration(duration)) }
        return parts.joined(separator: " · ")
    }
}

/// The meeting's landscape at list size. Bars thicken left to right, like the logo.
private struct VoiceStrip: View {
    let map: VoiceMap
    private static let bars = 44

    var body: some View {
        Canvas { context, size in
            // The first and last bars touch the edges, in line with the title above.
            let pitch = (size.width - 2.8) / CGFloat(Self.bars - 1)
            for bar in 0..<Self.bars {
                let voices = map.voices[(bar * 2 + 1) * VoiceMap.steps / (Self.bars * 2)]
                let person = voices.indices.max { voices[$0] < voices[$1] }!
                let width = 1 + 1.8 * CGFloat(bar) / CGFloat(Self.bars - 1)
                let height = max(width, size.height * CGFloat(voices[person]))
                let rect = CGRect(x: CGFloat(bar) * pitch, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Capsule().path(in: rect), with: .color(EditorialPaper.voices[person]))
            }
        }
        .frame(height: 24)
        .padding(.top, 8)
        .accessibilityHidden(true)
    }
}

/// Tinted Liquid Glass for the one primary toolbar action (macOS 26+).
private struct ProminentToolbarButton: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

/// Shown from Record with Omi until the pendant's first audio.
struct OmiConnectingStrip: View {
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Connecting to Omi")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textPrimary)
            Spacer(minLength: 0)
            Button("Cancel", action: cancel).controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassContentSurface(cornerRadius: GlassDesign.calloutRadius)
        .background(EditorialPaper.ground.opacity(0.88), in: .rect(cornerRadius: GlassDesign.calloutRadius))
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }
}
