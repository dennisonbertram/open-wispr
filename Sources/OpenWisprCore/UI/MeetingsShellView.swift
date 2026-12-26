import SwiftUI

/// `VIEW-04` shell: chronological meetings list, platform chips, and a detail pane.
/// STEP-07 upgrades this shell with summaries, diarization UI, and FTS5 search.
public struct MeetingsShellView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions
    @State private var deleteConfirmationID: String?

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            RecoveryBannersView(banners: model.recoveryBanners) { action in
                actions.handleRecoveryAction(action)
            }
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
            header
            searchBar
            Divider().overlay(EditorialPaper.borderHairline.opacity(0.75))
            content
        }
        .confirmationDialog(
            "Delete this meeting permanently?",
            isPresented: Binding(
                get: { deleteConfirmationID != nil },
                set: { if !$0 { deleteConfirmationID = nil } }
            ),
            titleVisibility: .visible
        ) {
            PaperButton("Delete Meeting", role: .danger) {
                if let id = deleteConfirmationID {
                    actions.deleteMeeting(id)
                    deleteConfirmationID = nil
                }
            }
            PaperButton("Cancel", role: .secondary) {
                deleteConfirmationID = nil
            }
        } message: {
            Text("The transcript, summary, and retained audio for this meeting will be removed from this Mac.")
        }
    }

    // MARK: - Header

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
        let count = model.meetings.count
        if model.isRecordingMeeting {
            return "● Recording — 1 active meeting"
        }
        return count == 1 ? "1 meeting stored locally" : "\(count) meetings stored locally"
    }

    // MARK: - Search + filters

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PaperTextField(placeholder: "Search meetings (⌘K)", text: $model.searchQuery)
                    .frame(maxWidth: 320)
                    .onChange(of: model.searchFocusRequest) { _, _ in
                        // STEP-07 focuses the search field and runs FTS5 queries live.
                    }
                if !model.searchQuery.isEmpty {
                    PaperButton("Clear", role: .ghost) {
                        model.searchQuery = ""
                    }
                }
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
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let visible = model.visibleMeetings()
        if model.meetings.isEmpty {
            EmptyStateView(
                symbol: "waveform.badge.plus",
                title: "No meetings yet",
                message: "Start a manual recording, or join a Zoom, Google Meet, or Slack Huddle call — Open Wispr detects it without a bot and keeps everything on this Mac.",
                actionTitle: "Record Meeting Now",
                action: actions.startRecording
            )
        } else if visible.isEmpty {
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
                meetingList(visible)
                    .frame(width: 320)
                Rectangle().fill(EditorialPaper.borderHairline.opacity(0.75)).frame(width: 1)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .glassContentSurface(cornerRadius: 0)
        }
    }

    private func meetingList(_ visible: [Meeting]) -> some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(visible) { meeting in
                    MeetingRowView(
                        meeting: meeting,
                        isSelected: model.selectedMeetingID == meeting.id,
                        recordingStartedAt: model.selectedMeetingID == meeting.id ? model.recordingStartedAt : nil
                    ) {
                        model.selectMeeting(meeting.id)
                    }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let meeting = model.selectedMeeting {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(meeting.title)
                                .font(EditorialPaper.displayTitle(24))
                                .foregroundStyle(EditorialPaper.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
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
                        }
                        Spacer(minLength: 12)
                        PaperButton("Delete", systemImage: "trash", role: .danger) {
                            deleteConfirmationID = meeting.id
                        }
                        .accessibilityLabel("Delete meeting")
                    }
                    MeetingTurnsView(meetingID: meeting.id, database: model.database)
                }
                .padding(24)
            }
        } else {
            EmptyStateView(
                symbol: "text.bubble",
                title: "Select a meeting",
                message: "Choose a meeting from the list to review its transcript and summary."
            )
        }
    }
}

/// Small capsule filter chip for platform filters.
public struct FilterChip: View {
    private let title: String
    private let isSelected: Bool
    private let action: () -> Void
    @FocusState private var isFocused: Bool

    public init(title: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(EditorialPaper.caption)
                .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textSecondary)
                .padding(.horizontal, GlassDesign.pillHorizontalPadding)
                .padding(.vertical, GlassDesign.pillVerticalPadding)
                .glassCapsuleChrome(tint: isSelected ? EditorialPaper.brandTeal : nil, interactive: true)
                .overlay(
                    Capsule().strokeBorder(
                        isSelected ? EditorialPaper.brandTeal.opacity(0.45) : Color.clear,
                        lineWidth: GlassDesign.borderWidth
                    )
                )
                .overlay(Capsule().strokeBorder(EditorialPaper.focusRing, lineWidth: isFocused ? 2 : 0))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Chronological meetings list row.
public struct MeetingRowView: View {
    private let meeting: Meeting
    private let isSelected: Bool
    private let recordingStartedAt: Date?
    private let action: () -> Void

    public init(meeting: Meeting, isSelected: Bool, recordingStartedAt: Date? = nil, action: @escaping () -> Void) {
        self.meeting = meeting
        self.isSelected = isSelected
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
        .accessibilityLabel("\(meeting.title), \(meeting.platform), \(DurationFormatter.meetingTimestamp(meeting.startedAt))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var recordingLabel: String {
        guard let recordingStartedAt else { return "REC" }
        let elapsed = Int64(Date().timeIntervalSince(recordingStartedAt) * 1000)
        return "REC \(DurationFormatter.clock(elapsed))"
    }
}

/// Read-only transcript preview for the shell detail pane. STEP-06/07 replace this
/// with diarized turns, speaker pills, summary, and export actions.
public struct MeetingTurnsView: View {
    private let meetingID: String
    private let database: DatabaseManager?
    @State private var turns: [Turn] = []

    public init(meetingID: String, database: DatabaseManager?) {
        self.meetingID = meetingID
        self.database = database
        _turns = State(initialValue: (try? database?.turns(meetingID: meetingID)) ?? [])
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transcript")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)
            if turns.isEmpty {
                Text("Transcript turns appear here as the meeting records. Live turns commit to SQLite every 5 seconds.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(turns) { turn in
                    HStack(alignment: .top, spacing: 10) {
                        Text(DurationFormatter.clock(turn.startMs))
                            .font(EditorialPaper.timestamp)
                            .foregroundStyle(EditorialPaper.textSecondary)
                            .frame(width: 52, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(turn.speakerName)
                                .font(EditorialPaper.caption)
                                .foregroundStyle(turn.channelValue == .you ? EditorialPaper.brandTeal : EditorialPaper.textSecondary)
                            Text(turn.text)
                                .font(EditorialPaper.body)
                                .foregroundStyle(EditorialPaper.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassContentSurface(cornerRadius: GlassDesign.calloutRadius)
        .onChange(of: meetingID) { _, newValue in
            turns = (try? database?.turns(meetingID: newValue)) ?? []
        }
    }
}
