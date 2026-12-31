import AppKit
import Combine
import Foundation

/// Live meeting auto-detector + `VIEW-02` 10-second countdown banner driver (`REQ-007`, `D-05`).
@MainActor
public final class MeetingDetector: ObservableObject {
    /// One-click consent notice copied by **Copy Notice**.
    public static func copyNotice(localOnly: Bool) -> String {
        "I’m taking meeting notes with OpenWispr. There’s no bot in the call" + (localOnly ? ", and the notes stay on my Mac." : ".")
    }
    public static let countdownDurationMs: Int64 = 10_000
    public typealias BrowserTabProvider = @MainActor ([(bundleID: String, name: String)]) -> BrowserTabCheckResult

    @Published public private(set) var pendingCandidate: MeetingCandidate?
    @Published public private(set) var countdownRemainingMs: Int64 = 0
    @Published public private(set) var isMonitoring = false
    @Published public var instantAutoStart: Bool

    /// Called when the user clicks **Start Transcribing** or instant auto-start fires.
    /// The `Bool` indicates the meeting is auto-detected (subject to 15 s auto-stop).
    public var onStartRequested: ((MeetingCandidate, Bool) -> Void)?
    /// Called 15 s after an auto-detected meeting's process releases mic input.
    public var onAutoStopRequested: (() -> Void)?
    /// Suppresses new banners while a meeting recording is already active.
    public var isRecordingActive: () -> Bool = { false }

    private var engine = MeetingDetectionEngine()
    private let database: DatabaseManager?
    private let scanner: @MainActor () -> [AudioProcessSnapshot]
    private let browserChecker: BrowserTabChecker
    private let browserTabProvider: BrowserTabProvider?
    private let calendarProvider: CalendarEventProvider
    private var ignoredBundleIDs: Set<String> = []
    private var timer: Timer?
    private var countdownTask: Task<Void, Never>?
    private let logger = PrivacyLogger(category: .meeting)

    public init(
        database: DatabaseManager? = nil,
        scanner: @escaping @MainActor () -> [AudioProcessSnapshot] = { CoreAudioProcessScanner.snapshot() },
        browserChecker: BrowserTabChecker = BrowserTabChecker(),
        calendarProvider: CalendarEventProvider = CalendarEventProvider(),
        browserTabProvider: BrowserTabProvider? = nil
    ) {
        self.database = database
        self.scanner = scanner
        self.browserChecker = browserChecker
        self.browserTabProvider = browserTabProvider
        self.calendarProvider = calendarProvider
        self.instantAutoStart = UserDefaults.standard.bool(forKey: "com.openwispr.instantAutoStart")
        reloadIgnoredApps()
    }

    // MARK: - Monitoring

    public func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        reloadIgnoredApps()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        pollTick()
    }

    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        isMonitoring = false
        dismissBanner()
    }

    public func reloadIgnoredApps() {
        let apps = (try? database?.ignoredApps()) ?? []
        ignoredBundleIDs = Set(apps.map(\.bundleID))
    }

    /// One poll cycle: reads CoreAudio processes, optional AppleScript Meet check,
    /// optional Calendar event, then feeds the pure detection engine.
    public func pollTick(atMs: Int64 = Int64(ProcessInfo.processInfo.systemUptime * 1000)) {
        let processes = scanner()
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })
        let safariIsRunning = processes.contains {
            $0.bundleID?.caseInsensitiveCompare("com.apple.Safari") == .orderedSame
        }
        var browserInputs: [(process: AudioProcessSnapshot, root: String)] = []
        for process in processes {
            guard process.isRunningInput, let bundle = process.bundleID, !bundle.isEmpty else { continue }
            if let root = MeetingCandidateResolver.browserRoot(for: process, allByPID: byPID, safariIsRunning: safariIsRunning) {
                if ignoredBundleIDs.contains(root) || ignoredBundleIDs.contains(bundle) { continue }
                browserInputs.append((process, root))
            }
        }
        // Ask one browser at a time, so that each answer stays with its browser.
        var browserTabs: [String: BrowserTabCheckResult] = [:]
        for input in browserInputs where browserTabs[input.root] == nil {
            let hostName = processes.first(where: { $0.bundleID == input.root && $0.name != nil })?.name
            let browser = [(bundleID: input.root, name: hostName ?? input.process.name ?? Self.browserAppName(for: input.root))]
            browserTabs[input.root] = browserTabProvider?(browser) ?? browserChecker.check(browsers: browser)
        }
        let calendar = calendarProvider.currentEvent()
        let decisions = engine.ingest(
            processes: processes,
            ignoredBundleIDs: ignoredBundleIDs,
            selfPID: getpid(),
            browserTab: .nonMeeting(url: "", title: nil),
            browserTabs: browserTabs,
            calendarTitle: calendar?.title,
            calendarEventID: calendar?.eventID,
            attendees: calendar?.attendees ?? [],
            atMs: atMs,
            instantAutoStart: instantAutoStart,
            recordingActive: isRecordingActive()
        )
        apply(decisions)
    }

    /// Directly feeds snapshots into the pure engine (for tests/previews).
    public func ingestForTesting(
        processes: [AudioProcessSnapshot],
        browserTab: BrowserTabCheckResult = .unavailable,
        calendarTitle: String? = nil,
        atMs: Int64,
        instantAutoStart: Bool = false,
        recordingActive: Bool = false
    ) -> [MeetingDetectionDecision] {
        let decisions = engine.ingest(
            processes: processes,
            ignoredBundleIDs: ignoredBundleIDs,
            selfPID: getpid(),
            browserTab: browserTab,
            calendarTitle: calendarTitle,
            atMs: atMs,
            instantAutoStart: instantAutoStart,
            recordingActive: recordingActive
        )
        apply(decisions)
        return decisions
    }

    private func apply(_ decisions: [MeetingDetectionDecision]) {
        for decision in decisions {
            switch decision {
            case let .showBanner(candidate):
                logger.log(.meetingDetection, detail: "banner \(candidate.platform.rawValue)")
                pendingCandidate = candidate
                countdownRemainingMs = Self.countdownDurationMs
                startCountdown()
            case let .autoStart(candidate):
                logger.log(.meetingDetection, detail: "autoStart \(candidate.platform.rawValue)")
                onStartRequested?(candidate, true)
            case .dismissBanner:
                // The engine has already dropped its banner, and may hold the next one.
                hideBanner()
            case .autoStop:
                logger.log(.meetingDetection, detail: "autoStop")
                onAutoStopRequested?()
            }
        }
    }

    // MARK: - Banner countdown (10 s)

    private func startCountdown() {
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var remaining = Self.countdownDurationMs
            while remaining > 0 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled { return }
                remaining -= 100
                self.countdownRemainingMs = max(0, remaining)
            }
            guard !Task.isCancelled else { return }
            self.dismissBanner()
        }
    }

    // MARK: - Banner actions

    public func startPendingMeeting() {
        guard let candidate = pendingCandidate else { return }
        dismissBanner()
        engine.markRecordingStarted(candidate: candidate, autoDetected: true)
        onStartRequested?(candidate, true)
    }

    public func ignorePendingApp() {
        guard let candidate = pendingCandidate else { return }
        let app = MeetingCandidateResolver.isBrowserBundle(candidate.bundleID)
            ? MeetingCandidateResolver.messengerApps[candidate.platform] ?? candidate.bundleID
            : candidate.bundleID
        try? database?.ignoreApp(bundleID: app)
        ignoredBundleIDs.insert(app)
        dismissBanner()
    }

    public func dismissBanner() {
        hideBanner()
        engine.clearBanner()
    }

    private func hideBanner() {
        countdownTask?.cancel()
        countdownTask = nil
        pendingCandidate = nil
        countdownRemainingMs = 0
    }

    public func copyNoticeToPasteboard(localOnly: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Self.copyNotice(localOnly: localOnly), forType: .string)
    }

    public func notifyManualRecordingStarted() {
        engine.markManualRecordingStarted()
        dismissBanner()
    }

    public func notifyRecordingStopped() {
        engine.markRecordingStopped()
    }

    private static func browserAppName(for bundleID: String) -> String {
        switch bundleID {
        case "com.google.Chrome": return "Google Chrome"
        case "com.apple.Safari": return "Safari"
        case "com.brave.Browser": return "Brave Browser"
        case "com.microsoft.edgemac": return "Microsoft Edge"
        case "company.thebrowser.dia": return "Dia"
        default: return bundleID
        }
    }
}
