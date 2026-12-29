import OpenWisprKit
import SwiftUI

/// The small window after a meeting: its transcript at once, and its summary as soon as that is written.
struct MeetingEndedView: View {
    let meetingID: String
    @ObservedObject var model: AppModel
    let onOpen: () -> Void
    let onClose: () -> Void

    static let size = CGSize(width: 380, height: 480)

    @State private var meeting: Meeting?
    @State private var turns: [Turn] = []
    @State private var summary: MeetingSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let meeting { PlatformBadge(platform: meeting.platformValue) }
                    Text("Meeting saved")
                        .font(EditorialPaper.caption)
                    Spacer(minLength: 4)
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                Text(meeting?.title ?? "")
                    .font(EditorialPaper.sectionHeading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let duration = meeting?.durationMs {
                    Text(DurationFormatter.shortDuration(duration))
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
            }
            if let progress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress).font(EditorialPaper.caption)
                }
                .accessibilityElement(children: .combine)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let summary, !summary.isEmpty {
                        section("Key Topics", summary.topics)
                        section("Decisions", summary.decisions)
                        section("Action Items", summary.actions)
                        Divider()
                    }
                    if let missing { Text(missing).font(EditorialPaper.caption).foregroundStyle(EditorialPaper.textSecondary) }
                    ForEach(spoken) { row($0) }
                    if spoken.isEmpty, progress == nil {
                        Text("No words were heard in this meeting.")
                            .font(EditorialPaper.body)
                            .foregroundStyle(EditorialPaper.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            PaperButton("Open Meeting", role: .primary, expands: true, action: onOpen)
        }
        .foregroundStyle(EditorialPaper.textPrimary)
        .controlSize(.large)
        // The panel never becomes key; without this its main button is drawn grey.
        .environment(\.controlActiveState, .key)
        .padding(16)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .glassChromeSurface(cornerRadius: GlassDesign.modalRadius, tint: EditorialPaper.overlayTint)
        .padding(MeetingDetectionBannerView.shadowMargin)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Meeting saved: \(meeting?.title ?? "")")
        .onAppear(perform: load)
        .onChange(of: model.dataRevision) { _, _ in load() }
        .onChange(of: model.summarizingMeetingID) { _, _ in load() }
    }

    private func load() {
        guard let database = model.database else { return }
        meeting = try? database.meeting(id: meetingID)
        if meeting == nil { return onClose() } // Deleted in the meantime.
        turns = (try? database.turns(meetingID: meetingID)) ?? []
        summary = MeetingSummary.decode(from: meeting?.summaryJSON)
    }

    private var spoken: [Turn] { turns.filter { $0.channelValue != .pause && !$0.text.isEmpty } }

    private var progress: String? {
        if meeting?.statusValue == .finalizing { return "Finishing the transcript" }
        return model.summarizingMeetingID == meetingID ? "Writing the summary" : nil
    }

    /// Only said when the other side of the call was heard.
    private var missing: String? {
        guard progress == nil, !spoken.isEmpty, let platform = meeting?.platformValue, platform != .omi, platform != .manual else { return nil }
        if !spoken.contains(where: { $0.channelValue == .you }) { return "Nothing was heard from your microphone." }
        if !spoken.contains(where: { $0.channelValue == .remote }) { return "Nothing was heard from the other people." }
        return nil
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(EditorialPaper.caption).foregroundStyle(EditorialPaper.brandTeal)
                ForEach(Array(items.enumerated()), id: \.offset) { Text($0.element).font(EditorialPaper.body) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ turn: Turn) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(turn.speakerName).font(EditorialPaper.caption)
                Text(DurationFormatter.clock(turn.startMs))
                    .font(EditorialPaper.timestamp)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            Text(turn.text)
                .font(EditorialPaper.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
