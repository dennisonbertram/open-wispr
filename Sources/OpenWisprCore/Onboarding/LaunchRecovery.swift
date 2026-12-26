import Foundation

/// Actions attached to launch recovery banners (REQ-018 / VIEW-04).
public enum RecoveryAction: Equatable, Sendable {
    case finalizeMeeting(String)
    case resumeMeeting(String)
    case discardMeeting(String)
    case reverifyPermissions
    case openSettings(PermissionKind)
    case copyTCCResetHint
}

public struct RecoveryBannerAction: Identifiable, Equatable, Sendable {
    public enum Style: String, Sendable {
        case primary
        case secondary
        case danger
    }

    public let id: String
    public let title: String
    public let style: Style
    public let action: RecoveryAction

    public init(id: String, title: String, style: Style, action: RecoveryAction) {
        self.id = id
        self.title = title
        self.style = style
        self.action = action
    }
}

public struct RecoveryBannerSpec: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case tccReset
        case orphanedMeeting
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let message: String
    public let tccutilHint: String?
    public let actions: [RecoveryBannerAction]

    public init(
        id: String,
        kind: Kind,
        title: String,
        message: String,
        tccutilHint: String?,
        actions: [RecoveryBannerAction]
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.tccutilHint = tccutilHint
        self.actions = actions
    }
}

/// Builds the launch preflight recovery banners from TCC health and orphaned WAL meetings.
public enum LaunchRecovery {
    public static func banners(
        tcc: TCCPreflightResult,
        orphanedMeetings: [Meeting],
        now: Int64 = EpochClock.nowMs()
    ) -> [RecoveryBannerSpec] {
        var banners: [RecoveryBannerSpec] = []

        let broken = tcc.brokenPermissions
        if !broken.isEmpty {
            let names = broken.map(\.title).joined(separator: ", ")
            let verb = broken.count == 1 ? "is" : "are"
            let hint = PermissionRecoveryGuide.tccutilResetHint(for: broken)
            var actions: [RecoveryBannerAction] = broken.map { kind in
                RecoveryBannerAction(
                    id: "tcc-open-\(kind.rawValue)",
                    title: "Open \(kind.title) Settings",
                    style: .primary,
                    action: .openSettings(kind)
                )
            }
            actions.append(RecoveryBannerAction(
                id: "tcc-reverify",
                title: "Re-verify",
                style: .secondary,
                action: .reverifyPermissions
            ))
            if !hint.isEmpty {
                actions.append(RecoveryBannerAction(
                    id: "tcc-copy-hint",
                    title: "Copy tccutil Reset",
                    style: .secondary,
                    action: .copyTCCResetHint
                ))
            }
            banners.append(RecoveryBannerSpec(
                id: "tcc-reset",
                kind: .tccReset,
                title: "macOS permissions need attention",
                message: "\(names) \(verb) not granted for Open Wispr. Grant access in System Settings, or copy the reset command below, run it in Terminal, and re-grant.",
                tccutilHint: hint,
                actions: actions
            ))
        }

        for meeting in orphanedMeetings {
            let effectiveEnd = meeting.endedAt ?? now
            let durationMs = max(0, effectiveEnd - meeting.startedAt)
            let label = DurationFormatter.shortDuration(durationMs)
            var actions: [RecoveryBannerAction] = []
            if meeting.statusValue == .interrupted {
                actions.append(RecoveryBannerAction(
                    id: "orphan-resume-\(meeting.id)",
                    title: "Resume",
                    style: .primary,
                    action: .resumeMeeting(meeting.id)
                ))
            }
            actions.append(RecoveryBannerAction(
                id: "orphan-finalize-\(meeting.id)",
                title: "Finalize & Transcribe",
                style: meeting.statusValue == .interrupted ? .secondary : .primary,
                action: .finalizeMeeting(meeting.id)
            ))
            actions.append(RecoveryBannerAction(
                id: "orphan-discard-\(meeting.id)",
                title: "Discard",
                style: .danger,
                action: .discardMeeting(meeting.id)
            ))
            banners.append(RecoveryBannerSpec(
                id: "orphan-\(meeting.id)",
                kind: .orphanedMeeting,
                title: "Interrupted meeting recovered (\(label))",
                message: "“\(meeting.title)” was still recording when Open Wispr stopped. The saved audio chunks and SQLite transcript are intact.",
                tccutilHint: nil,
                actions: actions
            ))
        }
        return banners
    }
}
