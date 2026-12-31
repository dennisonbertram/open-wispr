import AppKit
import CoreAudio
import EventKit
import Foundation

// MARK: - Pure detection model

public enum BrowserTabCheckResult: Equatable, Sendable {
    case meetURL(url: String, title: String?)
    /// WhatsApp or Telegram in the browser. It is only a call if there is sound in both directions.
    case messenger(MeetingPlatform)
    case nonMeeting(url: String, title: String?)
    case unavailable
}

public struct AudioProcessSnapshot: Equatable, Sendable {
    public let pid: pid_t
    public let audioObjectID: UInt32?
    public let bundleID: String?
    public let name: String?
    public let isRunningInput: Bool
    public let isRunningOutput: Bool
    public let parentPID: pid_t?

    public init(
        pid: pid_t,
        audioObjectID: UInt32? = nil,
        bundleID: String? = nil,
        name: String? = nil,
        isRunningInput: Bool = false,
        isRunningOutput: Bool = false,
        parentPID: pid_t? = nil
    ) {
        self.pid = pid
        self.audioObjectID = audioObjectID
        self.bundleID = bundleID
        self.name = name
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
        self.parentPID = parentPID
    }
}

public struct MeetingCandidate: Equatable, Sendable {
    public let platform: MeetingPlatform
    public let bundleID: String
    public let displayName: String
    public let title: String
    public let processIDs: [pid_t]
    public let processObjectIDs: [UInt32]
    public let calendarEventID: String?
    public let attendees: [String]

    public init(
        platform: MeetingPlatform,
        bundleID: String,
        displayName: String,
        title: String,
        processIDs: [pid_t],
        processObjectIDs: [UInt32] = [],
        calendarEventID: String? = nil,
        attendees: [String] = []
    ) {
        self.platform = platform
        self.bundleID = bundleID
        self.displayName = displayName
        self.title = title
        self.processIDs = processIDs
        self.processObjectIDs = processObjectIDs
        self.calendarEventID = calendarEventID
        self.attendees = attendees
    }
}

public enum MeetingDetectionDecision: Equatable, Sendable {
    case showBanner(MeetingCandidate)
    case autoStart(MeetingCandidate)
    case dismissBanner
    case autoStop
}

/// CoreAudio per-process mic-input detection rules (REQ-007 / TEST-006).
///
/// Only processes with `kAudioProcessPropertyIsRunningInput == 1` can ever produce
/// a candidate, so output-only media apps (YouTube, Spotify) trigger 0 banners.
public enum MeetingCandidateResolver {
    public static let zoomRootBundleID = "us.zoom.xos"
    public static let slackRootBundleID = "com.tinyspeck.slackmacgap"
    public static let browserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.dia"
    ]
    public static let zoomBundleIDs: Set<String> = [zoomRootBundleID]
    public static let slackBundleIDs: Set<String> = [slackRootBundleID]
    public static let faceTimeRootBundleID = "com.apple.FaceTime"
    public static let personalApps: [String: MeetingPlatform] = [
        faceTimeRootBundleID: .faceTime,
        "net.whatsapp.WhatsApp": .whatsApp,
        "ru.keepcoder.Telegram": .telegram,
        "org.telegram.desktop": .telegram,
        "com.tdesktop.Telegram": .telegram
    ]
    /// What "Ignore" on a call in the browser stands for, so that the browser's Meet calls are still found.
    static let messengerApps: [MeetingPlatform: String] = [.whatsApp: "net.whatsapp.WhatsApp", .telegram: "ru.keepcoder.Telegram"]
    public static let neverMeetingBundleIDs: Set<String> = [
        "com.spotify.client",
        "com.apple.Music",
        "com.apple.TV",
        "com.apple.QuickTimePlayerX",
        "com.openwispr.app"
    ]

    /// Known root bundle IDs (including helper bundles like `com.google.Chrome.helper`).
    public static func knownRoots() -> Set<String> {
        zoomBundleIDs.union(slackBundleIDs).union(browserBundleIDs).union(personalApps.keys)
    }

    public static func matchingRoot(forBundleID bundleID: String) -> String? {
        let lowered = bundleID.lowercased()
        // The macOS service that carries the sound of FaceTime calls, also those from Messages.
        if lowered == "com.apple.avconferenced" { return faceTimeRootBundleID }
        if let exact = knownRoots().first(where: { $0.lowercased() == lowered }) {
            return exact
        }
        return knownRoots().first { root in
            lowered.hasPrefix(root.lowercased() + ".") || lowered.hasPrefix(root.lowercased() + "-")
        }
    }

    public static func isBrowserBundle(_ bundleID: String) -> Bool {
        guard let root = matchingRoot(forBundleID: bundleID) else { return false }
        return browserBundleIDs.contains(root)
    }

    /// Maps a mic-holding process to its host browser. Safari's `com.apple.WebKit.*`
    /// helpers have no browser root of their own, so they map to Safari only when
    /// their ancestry resolves to Safari or Safari itself is running.
    public static func browserRoot(
        for process: AudioProcessSnapshot,
        allByPID: [pid_t: AudioProcessSnapshot],
        safariIsRunning: Bool
    ) -> String? {
        if let root = rootBundleID(for: process, allByPID: allByPID), browserBundleIDs.contains(root) {
            return root
        }
        if safariIsRunning, let bundle = process.bundleID, isSafariWebKitBundle(bundle) {
            return "com.apple.Safari"
        }
        return nil
    }

    public static func isSafariWebKitBundle(_ bundleID: String) -> Bool {
        bundleID.lowercased().hasPrefix("com.apple.webkit.")
    }

    /// Resolves helper/child PIDs up to parent bundle IDs (Zoom `CptHost`, Slack Helper, browser helpers).
    public static func rootBundleID(for process: AudioProcessSnapshot, allByPID: [pid_t: AudioProcessSnapshot]) -> String? {
        var current: AudioProcessSnapshot? = process
        var depth = 0
        while let candidate = current, depth < 5 {
            if let bundle = candidate.bundleID, !bundle.isEmpty {
                if let root = matchingRoot(forBundleID: bundle) {
                    return root
                }
            }
            if let name = candidate.name {
                let lowered = name.lowercased()
                // From the start of the name: "Dialpad" is not Dia, and "ZoomIt" is not Zoom.
                if lowered == "cpthost" || lowered.hasPrefix("zoom.us") { return zoomRootBundleID }
                if lowered.hasPrefix("slack helper") { return slackRootBundleID }
                if lowered.hasPrefix("google chrome") { return "com.google.Chrome" }
                if lowered.hasPrefix("safari") { return "com.apple.Safari" }
                if lowered.hasPrefix("brave browser") { return "com.brave.Browser" }
                if lowered.hasPrefix("microsoft edge") { return "com.microsoft.edgemac" }
                if lowered == "dia" || lowered.hasPrefix("dia helper") { return "company.thebrowser.dia" }
            }
            current = candidate.parentPID.flatMap { allByPID[$0] }
            depth += 1
        }
        return nil
    }

    private static func displayName(for root: String) -> String {
        switch root {
        case zoomRootBundleID: return "Zoom"
        case slackRootBundleID: return "Slack Huddle"
        case "com.google.Chrome": return "Google Chrome"
        case "com.apple.Safari": return "Safari"
        case "com.brave.Browser": return "Brave"
        case "com.microsoft.edgemac": return "Microsoft Edge"
        case "company.thebrowser.dia": return "Dia"
        default: return personalApps[root]?.rawValue ?? root
        }
    }

    public static func resolve(
        processes: [AudioProcessSnapshot],
        ignoredBundleIDs: Set<String> = [],
        selfPID: pid_t = getpid(),
        browserTab: BrowserTabCheckResult = .unavailable,
        browserTabs: [String: BrowserTabCheckResult] = [:],
        calendarTitle: String? = nil,
        calendarEventID: String? = nil,
        attendees: [String] = []
    ) -> MeetingCandidate? {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })
        var zoomMatches: [(AudioProcessSnapshot, String)] = []
        var slackMatches: [(AudioProcessSnapshot, String)] = []
        var browserMatches: [(AudioProcessSnapshot, String)] = []
        var personalMatches: [(AudioProcessSnapshot, String)] = []

        let safariIsRunning = processes.contains {
            $0.bundleID?.caseInsensitiveCompare("com.apple.Safari") == .orderedSame
        }
        func root(of process: AudioProcessSnapshot) -> String? {
            rootBundleID(for: process, allByPID: byPID)
                ?? browserRoot(for: process, allByPID: byPID, safariIsRunning: safariIsRunning)
        }
        /// A voice message only records. In a call the app plays the other person as well.
        func isPlaying(_ app: String) -> Bool { processes.contains { $0.isRunningOutput && root(of: $0) == app } }
        for process in processes {
            guard process.isRunningInput else { continue }
            guard process.pid != selfPID else { continue }
            if let bundle = process.bundleID, neverMeetingBundleIDs.contains(bundle) { continue }
            guard let root = root(of: process) else { continue }
            if ignoredBundleIDs.contains(root) { continue }
            if let bundle = process.bundleID, ignoredBundleIDs.contains(bundle) { continue }
            if zoomBundleIDs.contains(root) {
                zoomMatches.append((process, root))
            } else if slackBundleIDs.contains(root) {
                slackMatches.append((process, root))
            } else if browserBundleIDs.contains(root) {
                browserMatches.append((process, root))
            } else if personalApps[root] != nil, isPlaying(root) {
                personalMatches.append((process, root))
            }
        }

        func makeCandidate(platform: MeetingPlatform, root: String, matches: [(AudioProcessSnapshot, String)], defaultTitle: String) -> MeetingCandidate {
            // A personal call has nothing to do with the meeting in the calendar.
            let isPersonal = MeetingPlatform.personal.contains(platform)
            let title = !isPersonal && calendarTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? calendarTitle! : defaultTitle
            return MeetingCandidate(
                platform: platform,
                bundleID: root,
                displayName: displayName(for: root),
                title: title,
                processIDs: matches.map { $0.0.pid },
                processObjectIDs: matches.compactMap { $0.0.audioObjectID },
                calendarEventID: isPersonal ? nil : calendarEventID,
                attendees: isPersonal ? [] : attendees
            )
        }

        if !zoomMatches.isEmpty {
            return makeCandidate(platform: .zoom, root: zoomRootBundleID, matches: zoomMatches, defaultTitle: "Zoom Meeting")
        }
        if !slackMatches.isEmpty {
            return makeCandidate(platform: .slackHuddle, root: slackRootBundleID, matches: slackMatches, defaultTitle: "Slack Huddle")
        }
        // Each browser is judged by its own tab: one showing Meet first, then one that could not be asked.
        let answers = browserMatches.map { (root: $0.1, tab: browserTabs[$0.1] ?? browserTab) }
        for answer in answers {
            guard case let .meetURL(_, title) = answer.tab else { continue }
            let tabTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = (tabTitle?.isEmpty == false ? tabTitle! : "Google Meet")
            return makeCandidate(platform: .googleMeet, root: answer.root, matches: browserMatches.filter { $0.1 == answer.root }, defaultTitle: fallback)
        }
        if let app = personalMatches.first?.1, let platform = personalApps[app] {
            return makeCandidate(platform: platform, root: app, matches: personalMatches.filter { $0.1 == app }, defaultTitle: "\(platform.rawValue) Call")
        }
        // ponytail: a browser does not say which tab plays. A voice message with music in another tab counts as a call.
        for answer in answers {
            guard case let .messenger(platform) = answer.tab, isPlaying(answer.root),
                  messengerApps[platform].map(ignoredBundleIDs.contains) != true else { continue }
            return makeCandidate(platform: platform, root: answer.root, matches: browserMatches.filter { $0.1 == answer.root }, defaultTitle: "\(platform.rawValue) Call")
        }
        if let answer = answers.first(where: { $0.tab == .unavailable }) {
            // Automation permission declined: gracefully fall back to mic-input detection.
            return makeCandidate(platform: .googleMeet, root: answer.root, matches: browserMatches.filter { $0.1 == answer.root }, defaultTitle: "Browser meeting")
        }
        return nil
    }
}

public struct MeetingEmission: Equatable, Sendable {
    public let candidateBecameActive: MeetingCandidate?
    public let candidateCleared: Bool

    public init(candidateBecameActive: MeetingCandidate? = nil, candidateCleared: Bool = false) {
        self.candidateBecameActive = candidateBecameActive
        self.candidateCleared = candidateCleared
    }
}

/// Requires a candidate to be continuously present for `debounceMs` (Slack Huddles
/// are debounced `>= 2 s`).
public struct MeetingDebouncer: Sendable {
    public let debounceMs: Int64
    public private(set) var pendingKey: String?
    public private(set) var firstSeenAtMs: Int64 = 0
    public private(set) var emittedKey: String?

    public init(debounceMs: Int64 = 2000) {
        self.debounceMs = max(0, debounceMs)
    }

    public static func key(for candidate: MeetingCandidate) -> String {
        "\(candidate.platform.rawValue)|\(candidate.bundleID)"
    }

    public mutating func ingest(candidate: MeetingCandidate?, atMs: Int64) -> MeetingEmission {
        guard let candidate else {
            let hadAnything = pendingKey != nil || emittedKey != nil
            pendingKey = nil
            firstSeenAtMs = 0
            emittedKey = nil
            return MeetingEmission(candidateBecameActive: nil, candidateCleared: hadAnything)
        }
        let key = Self.key(for: candidate)
        if pendingKey != key {
            pendingKey = key
            firstSeenAtMs = atMs
            emittedKey = nil
        }
        if emittedKey == key {
            return MeetingEmission()
        }
        if atMs - firstSeenAtMs >= debounceMs {
            emittedKey = key
            return MeetingEmission(candidateBecameActive: candidate)
        }
        return MeetingEmission()
    }
}

/// Auto-detected meetings stop 15 s after the call process releases mic input (`REQ-008`).
public struct MeetingAutoStopTracker: Sendable {
    public let stopDelayMs: Int64
    public private(set) var inputActive: Bool
    private var releasedAtMs: Int64?

    public init(stopDelayMs: Int64 = 15_000, inputActive: Bool = true) {
        self.stopDelayMs = stopDelayMs
        self.inputActive = inputActive
    }

    public mutating func reset(inputActive: Bool) {
        self.inputActive = inputActive
        releasedAtMs = inputActive ? nil : releasedAtMs
    }

    /// Returns `true` once mic input has been inactive for `stopDelayMs`.
    public mutating func update(inputActive: Bool, atMs: Int64) -> Bool {
        self.inputActive = inputActive
        if inputActive {
            releasedAtMs = nil
            return false
        }
        if releasedAtMs == nil {
            releasedAtMs = atMs
        }
        guard let releasedAtMs else { return false }
        return atMs - releasedAtMs >= stopDelayMs
    }
}

/// Pure decision engine combining resolver + 2 s debounce + 10 s banner/instant
/// auto-start + 15 s auto-stop. Tested without CoreAudio hardware.
public struct MeetingDetectionEngine: Sendable {
    public var debounceMs: Int64
    public var autoStopDelayMs: Int64
    private var debouncer: MeetingDebouncer
    private var autoStopTracker: MeetingAutoStopTracker
    /// WhatsApp and Telegram may let go of the microphone while muted, but they also play videos after a call.
    private var mutedStopTracker = MeetingAutoStopTracker(stopDelayMs: 120_000)
    /// Neither listening nor playing: the app has left the call. One that still plays may only be muted.
    private var silentStopTracker = MeetingAutoStopTracker(stopDelayMs: 5000)
    public private(set) var bannerCandidate: MeetingCandidate?
    public private(set) var autoStartedCandidate: MeetingCandidate?
    /// Apps whose current call was already offered or recorded, so it is not offered again.
    private var offeredApps: Set<String> = []
    private var offeredReleasedAtMs: [String: Int64] = [:]

    public init(debounceMs: Int64 = 2000, autoStopDelayMs: Int64 = 15_000) {
        self.debounceMs = debounceMs
        self.autoStopDelayMs = autoStopDelayMs
        self.debouncer = MeetingDebouncer(debounceMs: debounceMs)
        self.autoStopTracker = MeetingAutoStopTracker(stopDelayMs: autoStopDelayMs)
    }

    public mutating func ingest(
        processes: [AudioProcessSnapshot],
        ignoredBundleIDs: Set<String> = [],
        selfPID: pid_t = getpid(),
        browserTab: BrowserTabCheckResult = .unavailable,
        browserTabs: [String: BrowserTabCheckResult] = [:],
        calendarTitle: String? = nil,
        calendarEventID: String? = nil,
        attendees: [String] = [],
        atMs: Int64,
        instantAutoStart: Bool = false,
        recordingActive: Bool = false
    ) -> [MeetingDetectionDecision] {
        let resolved = MeetingCandidateResolver.resolve(
            processes: processes,
            ignoredBundleIDs: ignoredBundleIDs,
            selfPID: selfPID,
            browserTab: browserTab,
            browserTabs: browserTabs,
            calendarTitle: calendarTitle,
            calendarEventID: calendarEventID,
            attendees: attendees
        )
        let emission = debouncer.ingest(candidate: resolved, atMs: atMs)
        var decisions: [MeetingDetectionDecision] = []

        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })
        let safariIsRunning = processes.contains {
            $0.bundleID?.caseInsensitiveCompare("com.apple.Safari") == .orderedSame
        }
        func processesOf(_ app: String) -> [AudioProcessSnapshot] {
            processes.filter {
                (MeetingCandidateResolver.rootBundleID(for: $0, allByPID: byPID)
                    ?? MeetingCandidateResolver.browserRoot(for: $0, allByPID: byPID, safariIsRunning: safariIsRunning)) == app
            }
        }

        // A call ends when its app has been off the microphone for a second. The tab in front says nothing about it.
        // A call app that still plays sound may only be muted. A browser may be playing anything.
        for app in offeredApps {
            if let releasedAtMs = offeredReleasedAtMs[app], atMs - releasedAtMs >= 1000 {
                offeredApps.remove(app)
                offeredReleasedAtMs[app] = nil
            } else if processesOf(app).contains(where: { $0.isRunningInput || ($0.isRunningOutput && !MeetingCandidateResolver.isBrowserBundle(app)) }) {
                offeredReleasedAtMs[app] = nil
            } else if offeredReleasedAtMs[app] == nil {
                offeredReleasedAtMs[app] = atMs
            }
        }

        let fresh = emission.candidateBecameActive.flatMap { offeredApps.contains($0.bundleID) ? nil : $0 }
        // The banner goes when its call ends, its app quits, or another call takes its place.
        if let banner = bannerCandidate,
           fresh != nil || !offeredApps.contains(banner.bundleID) || processesOf(banner.bundleID).isEmpty {
            bannerCandidate = nil
            decisions.append(.dismissBanner)
        }
        if let candidate = fresh {
            if let active = autoStartedCandidate, active.bundleID != candidate.bundleID {
                // Another call began before the recording of the last one ended. Offer it after that.
                debouncer = MeetingDebouncer(debounceMs: debounceMs)
            } else {
                offeredApps.insert(candidate.bundleID)
            }
            if !recordingActive, bannerCandidate == nil, autoStartedCandidate == nil {
                if instantAutoStart {
                    autoStartedCandidate = candidate
                    autoStopTracker.reset(inputActive: true)
                    silentStopTracker.reset(inputActive: true)
                    mutedStopTracker.reset(inputActive: true)
                    decisions.append(.autoStart(candidate))
                } else {
                    bannerCandidate = candidate
                    decisions.append(.showBanner(candidate))
                }
            }
        }

        if let active = autoStartedCandidate {
            let ofCall = processes.filter { process in
                guard process.isRunningInput || process.isRunningOutput else { return false }
                if process.bundleID == active.bundleID { return true }
                if MeetingCandidateResolver.rootBundleID(for: process, allByPID: byPID) == active.bundleID { return true }
                if let bundle = process.bundleID, bundle.lowercased().hasPrefix(active.bundleID.lowercased() + ".") { return true }
                if MeetingCandidateResolver.isBrowserBundle(active.bundleID),
                   MeetingCandidateResolver.browserRoot(for: process, allByPID: byPID, safariIsRunning: safariIsRunning) == active.bundleID {
                    return true
                }
                return false
            }
            let released = autoStopTracker.update(inputActive: ofCall.contains(where: \.isRunningInput), atMs: atMs)
            let silent = silentStopTracker.update(inputActive: !ofCall.isEmpty, atMs: atMs)
            let mutedTooLong = mutedStopTracker.update(inputActive: ofCall.contains(where: \.isRunningInput), atMs: atMs)
            // The service behind FaceTime only plays calls, so its sound means that the call goes on.
            let isMuted = active.bundleID == MeetingCandidateResolver.faceTimeRootBundleID
                || MeetingCandidateResolver.personalApps[active.bundleID] != nil && !mutedTooLong
            if released && !isMuted || silent {
                autoStartedCandidate = nil
                // Not the user's choice: if the call goes on, it is offered again.
                offeredApps.remove(active.bundleID)
                offeredReleasedAtMs[active.bundleID] = nil
                decisions.append(.autoStop)
            }
        }
        return decisions
    }

    public mutating func clearBanner() {
        bannerCandidate = nil
    }

    /// Marks a recording started from the banner/auto-start (subject to 15 s auto-stop).
    public mutating func markRecordingStarted(candidate: MeetingCandidate, autoDetected: Bool) {
        bannerCandidate = nil
        if autoDetected {
            autoStartedCandidate = candidate
            autoStopTracker.reset(inputActive: true)
            silentStopTracker.reset(inputActive: true)
            mutedStopTracker.reset(inputActive: true)
        } else {
            autoStartedCandidate = nil
        }
    }

    /// Manual recordings never auto-stop.
    public mutating func markManualRecordingStarted() {
        bannerCandidate = nil
        autoStartedCandidate = nil
    }

    public mutating func markRecordingStopped() {
        autoStartedCandidate = nil
        autoStopTracker.reset(inputActive: false)
    }
}

// MARK: - Live CoreAudio process scanner

public enum CoreAudioProcessScanner {
    /// Reads `kAudioHardwarePropertyProcessObjectList` and per-process pid/bundle/
    /// `IsRunningInput`/`IsRunningOutput` flags.
    public static func snapshot() -> [AudioProcessSnapshot] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &listAddress, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &listAddress, 0, nil, &dataSize, &objectIDs) == noErr else {
            return []
        }
        var results: [AudioProcessSnapshot] = []
        for objectID in objectIDs {
            var pid: pid_t = 0
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(objectID, &pidAddress, 0, nil, &pidSize, &pid) == noErr else { continue }
            let bundleID = readString(objectID, selector: kAudioProcessPropertyBundleID)
            let runningInput = readUInt32(objectID, selector: kAudioProcessPropertyIsRunningInput) == 1
            let runningOutput = readUInt32(objectID, selector: kAudioProcessPropertyIsRunningOutput) == 1
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName
            results.append(AudioProcessSnapshot(
                pid: pid,
                audioObjectID: objectID,
                bundleID: bundleID,
                name: name,
                isRunningInput: runningInput,
                isRunningOutput: runningOutput,
                parentPID: parentPID(of: pid)
            ))
        }
        return results
    }

    /// Resolves a process's parent PID via `sysctl(KERN_PROC_PID)` so helper
    /// processes can be attributed to their host app.
    public static func parentPID(of pid: pid_t) -> pid_t? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let result = mib.withUnsafeMutableBufferPointer { buffer -> Int32 in
            sysctl(buffer.baseAddress, UInt32(buffer.count), &info, &size, nil, 0)
        }
        guard result == 0, size > 0 else { return nil }
        let ppid = info.kp_eproc.e_ppid
        return ppid > 0 ? ppid : nil
    }

    public static func selfProcessObjectID() -> AudioObjectID? {
        var pid = getpid()
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &objectID
        )
        guard status == noErr, objectID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return objectID
    }

    private static func readUInt32(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return value
    }

    private static func readString(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer -> OSStatus in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return (value as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Optional AppleScript browser tab check

@MainActor
public final class BrowserTabChecker {
    public init() {}

    public struct CheckedTab: Equatable, Sendable {
        public let bundleID: String
        public let url: String
        public let title: String?
    }

    /// Runs the optional `NSAppleScript` check for browsers currently holding mic input.
    /// Returns `.unavailable` when Automation permission is declined (graceful fallback).
    public func check(browsers: [(bundleID: String, name: String)]) -> BrowserTabCheckResult {
        guard !browsers.isEmpty else { return .nonMeeting(url: "", title: nil) }
        var unavailable = false
        var sawNonMeeting = false
        for browser in browsers {
            guard let script = Self.script(for: browser.bundleID, appName: browser.name) else {
                unavailable = true
                continue
            }
            guard let output = Self.run(script) else {
                unavailable = true
                continue
            }
            let lines = output.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let url = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if Self.isMeet(url) {
                return .meetURL(url: url, title: title)
            }
            if let platform = Self.messenger(url) { return .messenger(platform) }
            sawNonMeeting = true
        }
        if sawNonMeeting { return .nonMeeting(url: "", title: nil) }
        return unavailable ? .unavailable : .nonMeeting(url: "", title: nil)
    }

    static func isMeet(_ url: String) -> Bool {
        URLComponents(string: url)?.host?.lowercased() == "meet.google.com"
    }

    static func messenger(_ url: String) -> MeetingPlatform? {
        switch URLComponents(string: url)?.host?.lowercased() {
        case "web.whatsapp.com": .whatsApp
        case "web.telegram.org": .telegram
        default: nil
        }
    }

    static func script(for bundleID: String, appName: String) -> String? {
        let escapedName = appName.replacingOccurrences(of: "\"", with: "\\\"")
        switch bundleID {
        case "com.apple.Safari":
            return "tell application \"Safari\" to return (URL of current tab of front window) & linefeed & (name of current tab of front window)"
        case "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.dia":
            return "tell application \"\(escapedName)\" to return (URL of active tab of front window) & linefeed & (title of active tab of front window)"
        default:
            return nil
        }
    }

    private static func run(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil { return nil }
        return result.stringValue
    }
}

// MARK: - Optional Calendar current event

public struct CalendarMeetingInfo: Equatable, Sendable {
    public let title: String
    public let eventID: String
    public let attendees: [String]

    public init(title: String, eventID: String, attendees: [String]) {
        self.title = title
        self.eventID = eventID
        self.attendees = attendees
    }
}

/// Reads the active Calendar event when Calendar access has been granted (never prompts).
@MainActor
public final class CalendarEventProvider {
    public init() {}

    public func currentEvent(at date: Date = Date()) -> CalendarMeetingInfo? {
        let status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess else { return nil }
        let store = EKEventStore()
        let windowStart = date.addingTimeInterval(-300)
        let windowEnd = date.addingTimeInterval(300)
        let predicate = store.predicateForEvents(withStart: windowStart, end: windowEnd, calendars: nil)
        let events = store.events(matching: predicate).filter { event in
            let declinedSelf = (event.attendees ?? []).contains { participant in
                participant.isCurrentUser && participant.participantStatus == .declined
            }
            return Self.shouldInclude(
                isAllDay: event.isAllDay,
                isFree: event.availability == .free,
                start: event.startDate,
                end: event.endDate,
                at: date,
                declinedByCurrentUser: declinedSelf
            )
        }
        guard let event = events.first else { return nil }
        let attendees = (event.attendees ?? [])
            .compactMap { $0.name }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return CalendarMeetingInfo(
            title: event.title ?? "Meeting",
            eventID: event.eventIdentifier ?? UUID().uuidString,
            attendees: Array(Set(attendees)).sorted()
        )
    }

    /// Pure filter: excludes all-day events, declined events, free events, and
    /// events that do not cover `at` (REQ-011).
    nonisolated public static func shouldInclude(
        isAllDay: Bool,
        isFree: Bool,
        start: Date,
        end: Date?,
        at date: Date,
        declinedByCurrentUser: Bool
    ) -> Bool {
        guard !isAllDay, !isFree, !declinedByCurrentUser else { return false }
        guard start <= date, let end, end >= date else { return false }
        return true
    }
}
