import SwiftUI

public enum MeetingDetailTab: String, Sendable {
    case summary
    case transcript
}

/// `VIEW-04` — Meetings Workspace: recovery banners, `⌘K` FTS5 search + platform
/// filter chips, chronological list, and the summary/transcript detail pane.
public struct MeetingsWorkspaceView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    @State private var results = MeetingSearchResultSet(hits: [], query: "", platform: nil)
    @State private var detailTab: MeetingDetailTab = .summary
    @State private var highlightedTurnID: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            RecoveryBannersView(banners: model.recoveryBanners) { action in
                actions.handleRecoveryAction(action)
            }
            meetingAlertStrip
            header
            searchBar
            Rectangle().fill(EditorialPaper.borderHairline.opacity(0.75)).frame(height: 1)
            content
        }
        .onAppear { performSearch() }
        .onChange(of: model.searchQuery) { _, _ in performSearch(); validateSelection() }
        .onChange(of: model.platformFilter) { _, _ in performSearch(); validateSelection() }
        .onChange(of: model.dataRevision) { _, _ in performSearch(); validateSelection() }
        .onChange(of: model.meetings.count) { _, _ in performSearch(); validateSelection() }
        .onChange(of: model.searchFocusRequest) { _, _ in
            model.selectedSection = .meetings
            searchFocused = true
        }
    }

    // MARK: - Header / alert / search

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

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Meetings")
                    .font(EditorialPaper.displayTitle(26))
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text(subtitle)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            Spacer(minLength: 12)
            if model.isRecordingMeeting {
                PaperButton("Stop Recording", systemImage: "stop.fill", role: .danger) {
                    actions.stopRecording()
                }
                .accessibilityLabel("Stop recording meeting")
            } else {
                PaperButton("Record Meeting", systemImage: "plus", role: .primary) {
                    actions.startRecording()
                }
                .accessibilityLabel("Start recording a meeting")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var subtitle: String {
        if model.isRecordingMeeting {
            return "● Recording — everything stays on this Mac"
        }
        let count = model.meetings.count
        return count == 1 ? "1 meeting stored locally" : "\(count) meetings stored locally"
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(EditorialPaper.textMuted)
                        .accessibilityHidden(true)
                    TextField(
                        "",
                        text: $model.searchQuery,
                        prompt: Text("Search meetings (⌘K)").foregroundStyle(EditorialPaper.textMuted)
                    )
                    .textFieldStyle(.plain)
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .focused($searchFocused)
                    .onSubmit { performSearch() }
                    .accessibilityLabel("Search meetings")
                    if !model.searchQuery.isEmpty {
                        PaperButton("Clear", role: .ghost) {
                            model.searchQuery = ""
                        }
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: 340)
                .background {
                    ZStack {
                        if reduceTransparency {
                            RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
                                .fill(EditorialPaper.bgSurface)
                        } else {
                            RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
                                .fill(.regularMaterial)
                            RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
                                .fill(EditorialPaper.controlSurfaceTint)
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
                        .strokeBorder(
                            searchFocused ? EditorialPaper.brandTeal : EditorialPaper.borderControl,
                            lineWidth: searchFocused ? 2 : (colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: GlassDesign.controlRadius + 2, style: .continuous)
                        .stroke(EditorialPaper.focusRing, lineWidth: searchFocused ? GlassDesign.focusRingWidth : 0)
                        .padding(-GlassDesign.focusRingOffset)
                        .allowsHitTesting(false)
                )
                .shadow(color: EditorialPaper.glassShadow.opacity(searchFocused ? 0 : 0.5), radius: 4, x: 0, y: 1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                GlassCluster(spacing: 6) {
                    HStack(spacing: 6) {
                        FilterChip(title: "All", isSelected: model.platformFilter == nil) {
                            model.platformFilter = nil
                        }
                        ForEach(MeetingPlatform.allCases.filter { $0 != .manual }, id: \.self) { platform in
                            FilterChip(title: platform.rawValue, isSelected: model.platformFilter == platform) {
                                model.platformFilter = platform
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                if !results.query.isEmpty {
                    Text("\(results.hits.count) \(results.hits.count == 1 ? "match" : "matches")")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .accessibilityLabel("\(results.hits.count) search matches")
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if model.meetings.isEmpty {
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
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(results.hits, id: \.meeting.id) { hit in
                            WorkspaceMeetingRow(
                                meeting: hit.meeting,
                                isSelected: model.selectedMeetingID == hit.meeting.id,
                                matchedText: hit.matchedTurnText,
                                recordingStartedAt: model.selectedMeetingID == hit.meeting.id ? model.recordingStartedAt : nil
                            ) {
                                select(hit: hit)
                            }
                        }
                    }
                    .padding(16)
                }
                .frame(width: 320)
                Rectangle().fill(EditorialPaper.borderHairline.opacity(0.75)).frame(width: 1)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .glassContentSurface(cornerRadius: 0)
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
        if let database = model.database {
            let service = MeetingSearchService(database: database)
            if let set = try? service.search(query: model.searchQuery, platform: model.platformFilter) {
                results = set
                return
            }
        }
        let filtered = model.visibleMeetings().map {
            MeetingSearchHit(meeting: $0, snippet: nil, matchedTurnID: nil, matchedTurnText: nil)
        }
        results = MeetingSearchResultSet(hits: filtered, query: model.searchQuery, platform: model.platformFilter)
    }

    private func validateSelection() {
        if let selected = model.selectedMeetingID, !results.meetingIDs.contains(selected) {
            model.selectMeeting(nil)
            highlightedTurnID = nil
        }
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
public struct WorkspaceMeetingRow: View {
    private let meeting: Meeting
    private let isSelected: Bool
    private let matchedText: String?
    private let recordingStartedAt: Date?
    private let action: () -> Void

    public init(
        meeting: Meeting,
        isSelected: Bool,
        matchedText: String? = nil,
        recordingStartedAt: Date? = nil,
        action: @escaping () -> Void
    ) {
        self.meeting = meeting
        self.isSelected = isSelected
        self.matchedText = matchedText
        self.recordingStartedAt = recordingStartedAt
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if meeting.statusValue == .recording {
                        Circle().fill(EditorialPaper.accentCoral).frame(width: 7, height: 7)
                        Text(recordingLabel)
                            .font(EditorialPaper.timestamp)
                            .foregroundStyle(EditorialPaper.accentDangerText)
                    }
                    Text(meeting.title)
                        .font(EditorialPaper.bodyEmphasis)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                HStack(spacing: 8) {
                    PlatformBadge(platform: meeting.platformValue)
                    Text(DurationFormatter.meetingTimestamp(meeting.startedAt))
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    if let duration = meeting.durationMs {
                        Text(DurationFormatter.clock(duration))
                            .font(EditorialPaper.timestamp)
                            .foregroundStyle(EditorialPaper.textSecondary)
                    }
                }
                if let matchedText, !matchedText.isEmpty {
                    Text(matchedText)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(EditorialPaper.accentAmber.opacity(0.16))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(EditorialPaper.accentAmber.opacity(0.25), lineWidth: GlassDesign.borderWidth)
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassContentSurface(
                cornerRadius: GlassDesign.calloutRadius,
                tint: isSelected ? EditorialPaper.brandTeal : nil
            )
            .overlay(
                RoundedRectangle(cornerRadius: GlassDesign.calloutRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? EditorialPaper.brandTeal : EditorialPaper.glassStroke,
                        lineWidth: isSelected ? 1.5 : GlassDesign.borderWidth
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: GlassDesign.calloutRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(meeting.title), \(meeting.platform), \(DurationFormatter.meetingTimestamp(meeting.startedAt))\(matchedText.map { ", match: \($0)" } ?? "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var recordingLabel: String {
        guard let recordingStartedAt else { return "REC" }
        let elapsed = Int64(Date().timeIntervalSince(recordingStartedAt) * 1000)
        return "REC \(DurationFormatter.clock(elapsed))"
    }
}
