import OpenWisprKit
import SwiftUI

struct RecordingView: View {
    let model: AppModel
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height

    private var recorder: MeetingRecorder { model.recorder }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                Text(DurationFormatter.clock(Int64(recorder.time(at: context.date) * 1000)))
                    .font(.system(size: 76, weight: .light)).monospacedDigit().tracking(-2).minimumScaleFactor(0.5).lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.3), value: Int(recorder.time(at: context.date)))
            }
            Text(status).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.top, 8)
            buttons.padding(.top, 26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, height == .compact ? 12 : width == .regular ? 120 : 84)
        .overlay(alignment: .topLeading) {
            IconButton(name: "Hide recording", icon: "chevron.down") { withAnimation(.smooth(duration: 0.5)) { model.showsRecording = false } }
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(.horizontal, 20)
        }
        .onChange(of: recorder.map, initial: true) { _, map in model.stage.show(map) }
    }

    private var status: String {
        switch recorder.state {
        case .paused: "Paused"
        case .pausedByCall: "Paused, because another app is using the microphone"
        default:
            recorder.minutesLeft.map { "Storage is almost full. Recording stops in \($0) \($0 == 1 ? "minute" : "minutes")." } ?? "Recording. You can lock your iPhone."
        }
    }

    private var buttons: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if recorder.state == .recording {
                Button("Pause") { withAnimation(.smooth) { recorder.pause() } }.buttonStyle(GlassButtonStyle())
            } else {
                Button("Resume") { Task { await recorder.resume() } }.buttonStyle(GlassButtonStyle(isMain: true))
            }
            Button("Stop") { recorder.stop() }.buttonStyle(GlassButtonStyle(isMain: true, tint: Theme.recording))
        }
    }
}
