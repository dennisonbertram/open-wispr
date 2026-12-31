import ActivityKit
import AppIntents
import Foundation

/// What the Lock Screen and the Dynamic Island show while the microphone is in use. Never what was said.
struct LockScreenStatus: ActivityAttributes {
    enum ContentState: Codable, Hashable {
        case microphone
        /// The clock counts from `since`, which is moved forward by every pause.
        case recording(since: Date)
        case paused(after: TimeInterval)
    }
}

enum LockScreenAction: String {
    case turnOff, pause, resume, stop
    /// Set by the app. The buttons run in the app, also when it is in the background.
    @MainActor static var perform: (LockScreenAction) async -> Void = { _ in }
}

struct LockScreenIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control Recording"
    static let isDiscoverable = false
    @Parameter(title: "Action") var action: String

    init() {}
    init(_ action: LockScreenAction) { self.action = action.rawValue }

    @MainActor func perform() async throws -> some IntentResult {
        if let action = LockScreenAction(rawValue: action) { await LockScreenAction.perform(action) }
        return .result()
    }
}

/// iOS lets only this kind of intent start the microphone while the app is in the background.
struct ResumeIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Resume Recording"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        await LockScreenAction.perform(.resume)
        return .result()
    }
}
