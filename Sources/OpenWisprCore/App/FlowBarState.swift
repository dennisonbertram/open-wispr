import CoreGraphics
import Foundation

/// Visual state of the non-activating Flow Bar (`VIEW-02`).
public enum FlowBarState: Equatable, Sendable {
    case hidden
    case idle
    case listening(levels: [CGFloat])
    case warming
    case processing
    case midMeetingPaused
    case toast(String)
    case error(String)

    public var isVisible: Bool {
        if case .hidden = self { return false }
        return true
    }

    /// Clicking these opens the dictation history. The rest let clicks through to the app below.
    public var opensHistory: Bool {
        switch self {
        case .idle, .toast: return true
        default: return false
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .hidden: return "Flow Bar hidden"
        case .idle: return "Open dictation history"
        case .listening: return "Listening. Hold fn and speak."
        case .warming: return "Warming model"
        case .processing: return "Cleaning dictation"
        case .midMeetingPaused: return "Meeting microphone paused for private dictation"
        case let .toast(message): return message
        case let .error(message): return "Error: \(message)"
        }
    }
}

/// Hides the idle Flow Bar while a meeting is recording when the user enabled
/// `"Hide Flow Bar during screen sharing"` (REQ-016). Active dictation states and
/// toasts stay visible so the user still sees feedback.
public enum FlowBarVisibilityPolicy {
    public static func effectiveState(
        _ state: FlowBarState,
        isMeetingRecording: Bool,
        hideDuringScreenShare: Bool
    ) -> FlowBarState {
        guard hideDuringScreenShare, isMeetingRecording else { return state }
        if case .idle = state { return .hidden }
        return state
    }

    public static func shouldHide(
        _ state: FlowBarState,
        isMeetingRecording: Bool,
        hideDuringScreenShare: Bool
    ) -> Bool {
        if case .hidden = effectiveState(state, isMeetingRecording: isMeetingRecording, hideDuringScreenShare: hideDuringScreenShare) {
            return true
        }
        return false
    }
}

/// Deterministic Flow Bar sizing/positioning so layout can be unit-tested
/// without an `NSWindow`.
public enum FlowBarMetrics {
    public static let bottomInset: CGFloat = 24
    public static let maxWidth: CGFloat = 340

    public static func size(for state: FlowBarState) -> CGSize {
        switch state {
        case .hidden:
            return .zero
        case .idle:
            return CGSize(width: 56, height: 8)
        case .listening:
            return CGSize(width: 160, height: 36)
        case .warming:
            return CGSize(width: 178, height: 36)
        case .processing:
            return CGSize(width: 152, height: 36)
        case .midMeetingPaused:
            return CGSize(width: 232, height: 36)
        case let .toast(message), let .error(message):
            let estimated = 32 + CGFloat(message.count) * 7.2
            let width = max(120, min(maxWidth, estimated))
            let height: CGFloat = message.count > 44 ? 52 : 36
            return CGSize(width: width, height: height)
        }
    }

    /// Bottom-center anchor of the Flow Bar on the given screen `visibleFrame`.
    public static func origin(for size: CGSize, in visibleFrame: CGRect, bottomInset: CGFloat = FlowBarMetrics.bottomInset) -> CGPoint {
        CGPoint(
            x: (visibleFrame.midX - size.width / 2).rounded(),
            y: (visibleFrame.minY + bottomInset).rounded()
        )
    }
}
