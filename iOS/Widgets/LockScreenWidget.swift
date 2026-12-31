import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LockScreenStatus.self) { context in
            HStack(spacing: 12) {
                Words(state: context.state, isStale: context.isStale)
                Spacer(minLength: 0)
                if !context.isStale { Buttons(state: context.state) }
            }
            .padding(16)
            .activityBackgroundTint(Theme.page.opacity(0.7))
            .activitySystemActionForegroundColor(Theme.accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Words(state: context.state, isStale: context.isStale).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) { if !context.isStale { Buttons(state: context.state) } }
            } compactLeading: {
                Symbol(state: context.state)
            } compactTrailing: {
                Clock(state: context.state).font(.subheadline.weight(.semibold)).frame(maxWidth: 52)
            } minimal: {
                Symbol(state: context.state)
            }
            .keylineTint(Theme.accent)
        }
    }
}

private struct Symbol: View {
    let state: LockScreenStatus.ContentState
    var body: some View {
        switch state {
        case .microphone: Image(systemName: "mic.fill").foregroundStyle(Theme.accent)
        case .recording: Image(systemName: "waveform").foregroundStyle(Theme.recording)
        case .paused: Image(systemName: "pause.fill").foregroundStyle(Theme.accent)
        }
    }
}

private struct Clock: View {
    let state: LockScreenStatus.ContentState
    var body: some View {
        switch state {
        case .microphone: EmptyView()
        case let .recording(since): Text(timerInterval: since ... .distantFuture, countsDown: false).monospacedDigit()
        case let .paused(time):
            Text(Duration.seconds(time).formatted(.time(pattern: time < 3600 ? .minuteSecond : .hourMinuteSecond))).monospacedDigit()
        }
    }
}

private struct Words: View {
    let state: LockScreenStatus.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label { Text(isStale ? "OpenWispr has stopped" : title) } icon: { Symbol(state: state) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
            if isStale {
                Text("Open it to continue.").foregroundStyle(Theme.text)
            } else if state == .microphone {
                Text("Ready to dictate").font(.headline).foregroundStyle(Theme.text)
            } else {
                Clock(state: state).font(.system(size: 34, weight: .light)).foregroundStyle(Theme.text)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var title: String {
        switch state {
        case .microphone: "Microphone on"
        case .recording: "Recording"
        case .paused: "Paused"
        }
    }
}

private struct Buttons: View {
    let state: LockScreenStatus.ContentState

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .microphone:
                Button("Turn Off", intent: LockScreenIntent(.turnOff)).tint(Theme.accent)
            case .recording:
                Button(intent: LockScreenIntent(.pause)) { round("pause.fill", "Pause") }.tint(Theme.accent)
                stop
            case .paused:
                Button(intent: ResumeIntent()) { round("play.fill", "Resume") }.tint(Theme.accent)
                stop
            }
        }
        .font(.headline)
    }

    private var stop: some View {
        Button(intent: LockScreenIntent(.stop)) { round("stop.fill", "Stop") }.tint(Theme.recording)
    }

    private func round(_ icon: String, _ name: String) -> some View {
        Image(systemName: icon).frame(width: 28, height: 32).accessibilityLabel(name)
    }
}
