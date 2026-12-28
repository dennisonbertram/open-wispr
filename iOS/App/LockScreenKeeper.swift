import ActivityKit
import Foundation
import Observation

extension AppModel {
    private var lockScreenState: LockScreenStatus.ContentState? {
        switch recorder.state {
        case .recording: .recording(since: .now.addingTimeInterval(-recorder.time()))
        case .paused, .pausedByCall: .paused(after: recorder.time())
        case .idle: microphone.isOn ? .microphone : nil
        }
    }

    /// Keeps the Lock Screen in step with the microphone for as long as the app runs.
    func keepLockScreen() {
        LockScreenAction.perform = { [weak self] action in
            guard let self else { return }
            switch action {
            case .turnOff: microphone.end()
            case .pause: recorder.pause()
            case .stop: recorder.stop()
            case .resume:
                await recorder.resume()
                if recorder.state != .recording { MeetingRecorder.notify("Recording is paused", "Open OpenWispr to resume.", id: "resume") }
            }
            await showOnLockScreen()
        }
        Task { [weak self] in
            let changes = Observations { [weak self] in [self?.recorder.state != .idle, self?.recorder.state == .recording, self?.microphone.isOn == true] }
            var last: [Bool]?
            for await now in changes where now != last { // The microphone writes a heartbeat every second.
                last = now
                await self?.showOnLockScreen()
            }
        }
        Task { [weak self] in
            while let self {
                if recorder.isActive || microphone.isOn { await showOnLockScreen() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func showOnLockScreen() async {
        guard let state = lockScreenState else {
            for activity in Activity<LockScreenStatus>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        // Sent again every minute. If iOS ends the app, the status says so and does not count on.
        let isPaused = if case .paused = state { true } else { false }
        let content = ActivityContent(state: state, staleDate: isPaused ? nil : .now.addingTimeInterval(150))
        if let activity = Activity<LockScreenStatus>.activities.first {
            await activity.update(content)
        } else {
            _ = try? Activity.request(attributes: LockScreenStatus(), content: content)
        }
    }
}
