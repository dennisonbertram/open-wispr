import SwiftUI

public enum MeetingDetailTab: String, Sendable {
    case summary
    case transcript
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
    @Binding private var searchPresented: Bool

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
                    meetingAlertStrip
                }
            }
            .navigationTitle("Meetings")
            .navigationSubtitle(subtitle)
            .searchable(text: $model.searchQuery, isPresented: $searchPresented, placement: .toolbar, prompt: "Search meetings")
            .toolbar { toolbarItems }
            .onAppear { performSearch(); hasLoaded = true }
            .onChange(of: model.searchQuery) { _, _ in performSearch(); validateSelection(); showMatchInOpenMeeting() }
            .onChange(of: model.platformFilter) { _, _ in performSearch(); validateSelection() }
            .onChange(of: model.dataRevision) { _, _ in performSearch(); validateSelection() }
            .onChange(of: model.meetings.count) { _, _ in performSearch(); validateSelection() }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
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
        ToolbarItem(placement: .primaryAction) {
            if model.isRecordingMeeting {
                Button("Stop Recording", systemImage: "stop.fill") { actions.stopRecording() }
                    .labelStyle(.titleAndIcon)
                    .tint(EditorialPaper.dangerFill)
                    .modifier(ProminentToolbarButton())
                    .accessibilityLabel("Stop recording meeting")
            } else {
                Button("Record", systemImage: "record.circle") { actions.startRecording() }
                    .labelStyle(.titleAndIcon)
                    .tint(EditorialPaper.brandFill)
                    .modifier(ProminentToolbarButton())
                    .help("Record a meeting")
                    .accessibilityLabel("Start recording a meeting")
            }
        }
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
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .accessibilityLabel("Warning: \(alert)")
        }
    }

    private var matchCount: String? {
        guard !results.query.isEmpty else { return nil }
        return "\(results.hits.count) \(results.hits.count == 1 ? "match" : "matches")"
    }

    private var subtitle: String {
        if model.isRecordingMeeting {
            return matchCount.map { "Recording · \($0)" } ?? "Recording — everything stays on this Mac"
        }
        if let matchCount { return matchCount }
        let count = model.meetings.count
        return count == 1 ? "1 meeting" : "\(count) meetings"
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if !hasLoaded {
            Color.clear
        } else if model.meetings.isEmpty {
            EmptyStateView(
                symbol: "waveform.badge.plus",
                title: "No meetings yet",
                message: "Start a manual recording, or join a Zoom, Google Meet, or Slack Huddle call — Open Wispr detects it without a bot and keeps everything on this Mac.",
                actionTitle: "Record Meeting Now",
                action: actions.startRecording
            )
        } else if results.hits.isEmpty {
            EmptyStateView(
                symbol: "magnifyingglass",
                title: "No meetings match",
                message: "Try a different search term or clear the platform filter.",
                actionTitle: "Clear Search",
                action: {
                    model.searchQuery = ""
                    model.platformFilter = nil
                }
            )
        } else {
            HStack(spacing: 0) {
                List(selection: Binding<String?>(
                    get: { model.selectedMeetingID },
                    set: { id in
                        guard let hit = results.hits.first(where: { $0.meeting.id == id }) else { return }
                        select(hit: hit)
                    }
                )) {
                    ForEach(results.hits, id: \.meeting.id) { hit in
                        MeetingRow(meeting: hit.meeting, matchedText: hit.matchedTurnText, recordingStartedAt: model.recordingStartedAt)
                            .tag(hit.meeting.id)
                    }
                }
                .listStyle(.inset)
                .frame(width: 280)
                Divider()
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
                symbol: "text.bubble",
                title: "Select a meeting",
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

    private func validateSelection() {
        if let selected = model.selectedMeetingID, !results.meetingIDs.contains(selected) {
            model.selectMeeting(nil)
            highlightedTurnID = nil
        }
    }

    /// A meeting that is already open gets no selection change when it matches a
    /// search, so jump to its match here.
    private func showMatchInOpenMeeting() {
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
    let recordingStartedAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title)
                .font(.headline)
                .lineLimit(2)
            if meeting.statusValue == .recording {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label(recordingLabel(at: context.date), systemImage: "record.circle.fill")
                        .monospacedDigit()
                        .foregroundStyle(EditorialPaper.accentDangerText)
                }
            } else {
                Text(details)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let matchedText, !matchedText.isEmpty {
                Text(matchedText)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .font(.subheadline)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [DurationFormatter.meetingTimestamp(meeting.startedAt)]
        if let duration = meeting.durationMs { parts.append(DurationFormatter.shortDuration(duration)) }
        parts.append(meeting.platformValue.rawValue)
        return parts.joined(separator: " · ")
    }

    private func recordingLabel(at date: Date) -> String {
        guard let recordingStartedAt else { return "Recording" }
        return "Recording \(DurationFormatter.clock(Int64(date.timeIntervalSince(recordingStartedAt) * 1000)))"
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
