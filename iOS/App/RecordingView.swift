import OpenWisprKit
import SwiftUI

struct RecordingView: View {
    let model: AppModel
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.scenePhase) private var phase
    @Environment(\.screenEdges) private var edges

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
            if !recorder.words.isEmpty {
                ScrollView {
                    Text(recorder.words)
                        .font(.title3)
                        .frame(maxWidth: 560, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)
                .scrollIndicators(.hidden)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                        Color.black
                    }
                }
                .frame(maxHeight: height == .compact ? 72 : 180)
                .padding(.top, 8)
                .transition(.opacity)
                .accessibilityLabel("Live transcript")
                .accessibilityValue(recorder.words)
            }
            buttons.padding(.top, recorder.words.isEmpty ? 26 : 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, height == .compact ? 12 : edges.rail != nil ? 28 : width == .regular ? 120 : 84)
        .animation(.smooth, value: recorder.words.isEmpty)
        // Nobody reads along while the iPhone is locked, so the recognizer rests then.
        .task(id: recorder.state == .recording && phase == .active) {
            if recorder.state == .recording, phase == .active { await recorder.followWords(terms: model.terms.map(\.replacement)) }
        }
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
