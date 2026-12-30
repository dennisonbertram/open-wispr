import Foundation
import os

public enum MeetingCaptureStopReason: Equatable, Sendable {
    case userStopped
    case lowDisk(availableBytes: Int64)
    case sleepInterrupted
    case autoStopped
}

public enum MeetingCaptureState: Equatable, Sendable {
    case idle
    case recording(meetingID: String)
    case stopped(meetingID: String, reason: MeetingCaptureStopReason)
    case interrupted(meetingID: String)

    public var activeMeetingID: String? {
        switch self {
        case .idle: return nil
        case let .recording(id): return id
        case let .stopped(id, _): return id
        case let .interrupted(id): return id
        }
    }

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}

public enum MeetingCaptureEvent: Equatable, Sendable {
    case started(meetingID: String)
    case draftTurnsFlushed(count: Int, atMs: Int64)
    case draftTurnsTranscribed(meetingID: String, count: Int)
    case lowDiskWarning(availableBytes: Int64)
    case stoppedLowDisk(availableBytes: Int64)
    case microphoneSilent
    case microphoneHeard
    case privateDictationBegan(atMs: Int64)
    case privateDictationEnded(pauseMs: Int64, markerInserted: Bool)
    case interruptedForSleep
}

public enum MeetingCaptureError: Error, Equatable, LocalizedError, Sendable {
    case alreadyRecording
    case meetingNotFound(String)
    case audioStoreFailed(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording: return "A meeting recording is already in progress."
        case let .meetingNotFound(id): return "Meeting \(id) was not found in the local database."
        case let .audioStoreFailed(reason): return "Could not open the meeting audio store: \(reason)"
        }
    }
}

/// Core meeting-capture coordinator (`REQ-008`–`REQ-010`):
/// incremental 16 kHz CAF chunking, 5-second SQLite WAL draft-turn flushes,
/// 30-second disk-space polling (`ENOSPC` protection), silent-microphone
/// detection, sleep/wake interruption, SIGKILL recovery, and mid-meeting private
/// `fn` dictation that mutes the `You` channel and logs `[Dictation pause — Xs]`.
public final class MeetingCaptureController: @unchecked Sendable {
    public static let draftFlushIntervalMs: Int64 = 5000
    public static let diskCheckIntervalMs: Int64 = 30_000
    public static let lowDiskWarnBytes: Int64 = 300_000_000
    public static let lowDiskStopBytes: Int64 = 100_000_000
    public static let microphoneSilentAfterMs: Int64 = 10_000
    public static let privateMarkerThresholdMs: Int64 = 400
    public static let cafChunkRotationMs: Int64 = 5000

    private struct State: Sendable {
        var state: MeetingCaptureState = .idle
        var meeting: Meeting?
        var store: AudioChunkStore?
        var lastFlushAtMs: Int64 = 0
        var lastDiskCheckAtMs: Int64 = 0
        var lastDraftTurnAtMs: Int64 = 0
        var youFramesSinceFlush: Int64 = 0
        var remoteFramesSinceFlush: Int64 = 0
        var youWindowSamples: [Float] = []
        var remoteWindowSamples: [Float] = []
        var micMuted = false
        var privateDictationStartMs: Int64?
        /// The microphone is off during a private dictation. Since when, and how many samples came in regardless.
        var youGapFromMs: Int64?
        var youGapFrames = 0
        /// Silence that a channel needs before its next audio, so that both go on together after an interruption.
        var owedFrames: [TurnChannel: Int] = [:]
        /// The clock time at which the saved audio would have begun, had it never been interrupted.
        var timelineZeroMs: Int64 = 0
        var microphoneSilentSinceMs: Int64?
        var microphoneIsSilent = false
        var diskWarning: String?
        var eventHandler: (@Sendable (MeetingCaptureEvent) -> Void)?
        var events: [MeetingCaptureEvent] = []
    }

    public let database: DatabaseManager
    public let dataRoot: URL
    public let audioRoot: URL
    private let clock: @Sendable () -> Int64
    private let diskProvider: any DiskSpaceProviding
    private let stateLock = OSAllocatedUnfairLock(initialState: State())
    private let draftTranscriberLock = OSAllocatedUnfairLock<(any DictationTranscribing)?>(initialState: nil)
    private let finalizationRequiredLock = OSAllocatedUnfairLock(initialState: false)
    /// Serial queue that moves CAF writes and SQLite draft flushes off the realtime
    /// CoreAudio/AVAudioEngine callback threads.
    private let audioQueue = DispatchQueue(label: "com.openwispr.meeting.audio", qos: .userInitiated)
    private let logger = PrivacyLogger(category: .meeting)

    public init(
        database: DatabaseManager,
        dataRoot: URL = DatabaseManager.defaultDataDirectory(),
        clock: @escaping @Sendable () -> Int64 = { EpochClock.nowMs() },
        diskProvider: any DiskSpaceProviding = SystemDiskSpaceProvider()
    ) {
        self.database = database
        self.dataRoot = dataRoot
        self.audioRoot = dataRoot.appendingPathComponent("audio", isDirectory: true)
        self.clock = clock
        self.diskProvider = diskProvider
    }

    public func setEventHandler(_ handler: (@Sendable (MeetingCaptureEvent) -> Void)?) {
        stateLock.withLock { $0.eventHandler = handler }
    }

    /// Optional ASR engine for live 5-second draft turns. When set, each flushed
    /// window is transcribed asynchronously and its draft turns updated in SQLite.
    public func setDraftTranscriber(_ transcriber: (any DictationTranscribing)?) {
        draftTranscriberLock.withLock { $0 = transcriber }
    }

    /// Marks that post-meeting transcription/diarization must finish before raw
    /// audio may be purged. A configured draft transcriber already implies this.
    public func setPostMeetingFinalizationRequired(_ required: Bool) {
        finalizationRequiredLock.withLock { $0 = required }
    }

    private var requiresPostMeetingFinalization: Bool {
        if finalizationRequiredLock.withLock({ $0 }) { return true }
        return draftTranscriberLock.withLock { $0 != nil }
    }

    /// Non-blocking entry points for realtime audio callbacks.
    public func enqueueYou(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        audioQueue.async { [weak self] in self?.appendYou(samples) }
    }

    public func enqueueRemote(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        audioQueue.async { [weak self] in self?.appendRemote(samples) }
    }

    /// Waits for queued audio callbacks to finish before changing capture state.
    private func drainAudioQueue() {
        audioQueue.sync {}
    }

    private func publish(_ event: MeetingCaptureEvent) {
        let handler = stateLock.withLock { state -> (@Sendable (MeetingCaptureEvent) -> Void)? in
            guard let handler = state.eventHandler else {
                state.events.append(event)
                return nil
            }
            return handler
        }
        handler?(event)
    }

    /// Drains queued events and invokes the handler outside the lock.
    private func flushEvents() {
        let (events, handler) = stateLock.withLock { state -> ([MeetingCaptureEvent], (@Sendable (MeetingCaptureEvent) -> Void)?) in
            let drained = state.events
            state.events.removeAll()
            return (drained, state.eventHandler)
        }
        if let handler {
            for event in events {
                handler(event)
            }
        }
    }

    // MARK: - Observable snapshot

    public var state: MeetingCaptureState { stateLock.withLock { $0.state } }
    /// Loudness since this recording started or was resumed.
    /// Has its own lock, so drawing never waits for audio to be written to disk.
    public var levels: VoiceLevels { liveLevels.withLock { $0 } }
    private let liveLevels = OSAllocatedUnfairLock(initialState: VoiceLevels())
    public var isRecording: Bool { stateLock.withLock { $0.state.isRecording } }
    public var activeMeetingID: String? { stateLock.withLock { $0.meeting?.id } }
    public var isMicMutedForPrivateDictation: Bool { stateLock.withLock { $0.micMuted } }
    public var microphoneIsSilent: Bool { stateLock.withLock { $0.microphoneIsSilent } }
    public var diskWarning: String? { stateLock.withLock { $0.diskWarning } }
    public var activeAudioDirectory: URL? {
        stateLock.withLock { $0.meeting?.audioDir.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    }

    public static func pauseMarkerText(seconds: Int) -> String {
        "[Dictation pause — \(seconds)s]"
    }

    private static func megabytes(_ bytes: Int64) -> Int {
        Int(bytes / 1_000_000)
    }

    // MARK: - Start / stop

    @discardableResult
    public func startMeeting(
        platform: MeetingPlatform,
        title: String,
        calendarEventID: String? = nil,
        attendeesJSON: String? = nil,
        atMs: Int64? = nil
    ) throws -> Meeting {
        let now = atMs ?? clock()
        let meeting: Meeting = try stateLock.withLock { state in
            guard !state.state.isRecording else { throw MeetingCaptureError.alreadyRecording }
            let id = UUID().uuidString
            let directory = audioRoot.appendingPathComponent(id, isDirectory: true)
            let store: AudioChunkStore
            do {
                store = try AudioChunkStore(directory: directory, rotationMs: Self.cafChunkRotationMs)
            } catch {
                throw MeetingCaptureError.audioStoreFailed(String(describing: error))
            }
            var created = Meeting(
                id: id,
                title: title,
                platform: platform,
                calendarEventID: calendarEventID,
                attendeesJSON: attendeesJSON,
                startedAt: now,
                endedAt: nil,
                status: .recording,
                audioDir: directory.path
            )
            created = try database.insertMeeting(created)
            state.state = .recording(meetingID: id)
            state.meeting = created
            state.store = store
            state.lastFlushAtMs = now
            state.lastDiskCheckAtMs = now
            state.lastDraftTurnAtMs = now
            state.timelineZeroMs = now
            state.owedFrames = [:]
            (state.youGapFromMs, state.youGapFrames) = (nil, 0)
            state.youFramesSinceFlush = 0
            state.remoteFramesSinceFlush = 0
            liveLevels.withLock { $0 = VoiceLevels() }
            state.micMuted = false
            state.privateDictationStartMs = nil
            state.microphoneSilentSinceMs = nil
            state.microphoneIsSilent = false
            state.diskWarning = nil
            state.events.append(.started(meetingID: id))
            return created
        }
        flushEvents()
        // Immediate low-disk evaluation at start (< 100 MB stops gracefully before audio starts).
        if checkDisk(atMs: now) {
            return (try? database.meeting(id: meeting.id)) ?? meeting
        }
        return meeting
    }

    @discardableResult
    public func stopMeeting(reason: MeetingCaptureStopReason = .userStopped, atMs: Int64? = nil) -> Meeting? {
        drainAudioQueue()
        let now = atMs ?? clock()
        let updated: Meeting? = stateLock.withLock { state in
            guard case .recording = state.state, let meeting = state.meeting else { return nil }
            flushDraftTurnsLocked(state: &state, atMs: now, force: true)
            try? state.store?.closeAll()
            let isSleep = reason == .sleepInterrupted
            let pendingFinalization = !isSleep && requiresPostMeetingFinalization
            let status: MeetingStatus = isSleep
                ? .interrupted
                : (pendingFinalization ? .finalizing : .completed)
            let endedAt: Int64? = isSleep ? nil : now
            try? database.setMeetingStatus(id: meeting.id, status: status, endedAt: endedAt)
            let result = (try? database.meeting(id: meeting.id)) ?? meeting
            state.state = isSleep ? .interrupted(meetingID: meeting.id) : .stopped(meetingID: meeting.id, reason: reason)
            state.meeting = result
            state.store = nil
            state.micMuted = false
            state.privateDictationStartMs = nil
            state.microphoneSilentSinceMs = nil
            state.microphoneIsSilent = false
            state.lastDraftTurnAtMs = now
            state.youFramesSinceFlush = 0
            state.remoteFramesSinceFlush = 0
            return result
        }
        flushEvents()
        return updated
    }

    /// Low-disk graceful stop: closes CAF chunks cleanly, keeps SQLite WAL transcript intact.
    private func checkDisk(atMs now: Int64) -> Bool {
        let stopped: Bool = stateLock.withLock { state in
            guard case .recording = state.state else { return false }
            let available = diskProvider.availableBytes(at: audioRoot)
            state.lastDiskCheckAtMs = now
            if available < Self.lowDiskStopBytes {
                flushDraftTurnsLocked(state: &state, atMs: now, force: true)
                try? state.store?.closeAll()
                if let meeting = state.meeting {
                    try? database.setMeetingStatus(id: meeting.id, status: requiresPostMeetingFinalization ? .finalizing : .completed, endedAt: now)
                    state.meeting = (try? database.meeting(id: meeting.id)) ?? meeting
                }
                let meetingID = state.meeting?.id ?? ""
                state.state = .stopped(meetingID: meetingID, reason: .lowDisk(availableBytes: available))
                state.store = nil
                state.micMuted = false
                state.privateDictationStartMs = nil
                state.diskWarning = "Recording stopped: only \(Self.megabytes(available)) MB free. Your transcript is intact."
                state.events.append(.stoppedLowDisk(availableBytes: available))
                logger.log(.meeting, detail: "stopped low disk")
                return true
            }
            if available < Self.lowDiskWarnBytes {
                let message = "Low disk space: \(Self.megabytes(available)) MB free. Recording stops automatically below 100 MB."
                if state.diskWarning != message {
                    state.diskWarning = message
                    state.events.append(.lowDiskWarning(availableBytes: available))
                    logger.log(.meeting, detail: "low disk warning")
                }
            } else {
                state.diskWarning = nil
            }
            return false
        }
        flushEvents()
        return stopped
    }

    // MARK: - Audio ingestion

    /// Appends `You` channel samples and watches for exact zeros: a working microphone always hears some noise.
    /// While private dictation is active the meeting `You` channel is muted and these frames are dropped (D-06).
    public func appendYou(_ samples: [Float], atMs: Int64? = nil) {
        guard !samples.isEmpty else { return }
        let now = atMs ?? clock()
        stateLock.withLock { state in
            guard case .recording = state.state, let store = state.store else { return }
            payOwed(state: &state, store: store, channel: .you, atMs: now)
            if state.micMuted {
                // Keep the CAF timeline aligned with wall-clock turns by writing silence
                // instead of dropping the frames (no private audio is ever stored).
                let silence = [Float](repeating: 0, count: samples.count)
                try? store.append(silence, channel: .you, atMs: now)
                state.youGapFrames += samples.count
                state.youWindowSamples.append(contentsOf: silence)
                liveLevels.withLock { $0.append(silence, channel: .you) }
            } else {
                fillPrivateGap(state: &state, store: store, atMs: now, next: samples.count)
                try? store.append(samples, channel: .you, atMs: now)
                state.youFramesSinceFlush += Int64(samples.count)
                state.youWindowSamples.append(contentsOf: samples)
                liveLevels.withLock { $0.append(samples, channel: .you) }
                // A pendant that is out of reach is filled up with silence, and has its own warning.
                let bitExactZero = state.meeting?.platformValue != .omi && samples.allSatisfy { $0 == 0 }
                if bitExactZero {
                    if state.microphoneSilentSinceMs == nil {
                        state.microphoneSilentSinceMs = now
                    }
                    if !state.microphoneIsSilent,
                       let start = state.microphoneSilentSinceMs,
                       now - start >= Self.microphoneSilentAfterMs {
                        state.microphoneIsSilent = true
                        state.events.append(.microphoneSilent)
                        logger.log(.meeting, detail: "microphone silent")
                    }
                } else if state.microphoneIsSilent || state.microphoneSilentSinceMs != nil {
                    let hadWarning = state.microphoneIsSilent
                    state.microphoneSilentSinceMs = nil
                    state.microphoneIsSilent = false
                    if hadWarning {
                        state.events.append(.microphoneHeard)
                    }
                }
            }
            tickLocked(state: &state, atMs: now)
        }
        flushEvents()
    }

    /// Silence for the time the microphone was off, so that the audio keeps matching the clock times of the turns.
    private func fillPrivateGap(state: inout State, store: AudioChunkStore, atMs now: Int64, next count: Int) {
        guard let from = state.youGapFromMs else { return }
        let missing = Int(max(0, now - from)) * 16 - state.youGapFrames - count
        (state.youGapFromMs, state.youGapFrames) = (nil, 0)
        // The pendant's audio is placed by its packet count and has no such gap.
        guard missing > 0, state.meeting?.platformValue != .omi else { return }
        // A clock that was set forward is not an hour of dictation.
        let count = min(missing, 3_600 * 16_000)
        addSilence(count, channel: .you, store: store, atMs: now)
        liveLevels.withLock { $0.append([Float](repeating: 0, count: count), channel: .you) }
    }

    private func payOwed(state: inout State, store: AudioChunkStore, channel: TurnChannel, atMs now: Int64) {
        guard let owed = state.owedFrames.removeValue(forKey: channel) else { return }
        addSilence(owed, channel: channel, store: store, atMs: now)
        // A file of its own: Meet's speaking times are placed by when each file began.
        try? store.closeAll()
    }

    /// A minute at a time, to keep the memory small.
    private func addSilence(_ count: Int, channel: TurnChannel, store: AudioChunkStore, atMs now: Int64) {
        var left = count
        while left > 0 {
            let silence = [Float](repeating: 0, count: min(left, 960_000))
            try? store.append(silence, channel: channel, atMs: now)
            left -= silence.count
        }
    }

    /// Appends `Remote` Process Tap samples. They are exact zeros whenever nobody else speaks, so silence here says nothing.
    public func appendRemote(_ samples: [Float], atMs: Int64? = nil) {
        guard !samples.isEmpty else { return }
        let now = atMs ?? clock()
        stateLock.withLock { state in
            guard case .recording = state.state, let store = state.store else { return }
            payOwed(state: &state, store: store, channel: .remote, atMs: now)
            try? store.append(samples, channel: .remote, atMs: now)
            state.remoteFramesSinceFlush += Int64(samples.count)
            state.remoteWindowSamples.append(contentsOf: samples)
            liveLevels.withLock { $0.append(samples, channel: .remote) }

            tickLocked(state: &state, atMs: now)
        }
        flushEvents()
    }

    private func tickLocked(state: inout State, atMs now: Int64) {
        if now - state.lastFlushAtMs >= Self.draftFlushIntervalMs {
            flushDraftTurnsLocked(state: &state, atMs: now, force: false)
        }
        if now - state.lastDiskCheckAtMs >= Self.diskCheckIntervalMs {
            state.lastDiskCheckAtMs = now
            let available = diskProvider.availableBytes(at: audioRoot)
            if available < Self.lowDiskStopBytes {
                flushDraftTurnsLocked(state: &state, atMs: now, force: true)
                try? state.store?.closeAll()
                if let meeting = state.meeting {
                    try? database.setMeetingStatus(id: meeting.id, status: requiresPostMeetingFinalization ? .finalizing : .completed, endedAt: now)
                    state.meeting = (try? database.meeting(id: meeting.id)) ?? meeting
                }
                let meetingID = state.meeting?.id ?? ""
                state.state = .stopped(meetingID: meetingID, reason: .lowDisk(availableBytes: available))
                state.store = nil
                state.micMuted = false
                state.privateDictationStartMs = nil
                state.diskWarning = "Recording stopped: only \(Self.megabytes(available)) MB free. Your transcript is intact."
                state.events.append(.stoppedLowDisk(availableBytes: available))
                logger.log(.meeting, detail: "stopped low disk")
                return
            } else if available < Self.lowDiskWarnBytes {
                let message = "Low disk space: \(Self.megabytes(available)) MB free. Recording stops automatically below 100 MB."
                if state.diskWarning != message {
                    state.diskWarning = message
                    state.events.append(.lowDiskWarning(availableBytes: available))
                    logger.log(.meeting, detail: "low disk warning")
                }
            } else {
                state.diskWarning = nil
            }
        }
    }

    /// Commits draft turns for elapsed 5-second windows into SQLite WAL + flushes CAF headers.
    private func flushDraftTurnsLocked(state: inout State, atMs now: Int64, force: Bool) {
        guard case .recording = state.state, let meeting = state.meeting, let store = state.store else { return }
        let windowStart = state.lastDraftTurnAtMs
        let elapsed = now - windowStart
        guard elapsed > 0, (force || elapsed >= Self.draftFlushIntervalMs) else {
            state.lastFlushAtMs = now
            return
        }
        _ = try? store.rotateIfNeeded(channel: .you, atMs: now)
        _ = try? store.rotateIfNeeded(channel: .remote, atMs: now)
        try? store.flushOpenChunks()

        var inserted = 0
        let relativeStart = max(0, windowStart - state.timelineZeroMs)
        let relativeEnd = max(relativeStart + 1, now - state.timelineZeroMs)
        var insertedYouTurn: Turn?
        var insertedRemoteTurn: Turn?
        if state.youFramesSinceFlush > 0, !state.micMuted {
            let turn = Turn(
                meetingID: meeting.id,
                channel: .you,
                // The pendant hears the whole room, so nobody is "You" yet.
                speakerName: meeting.platformValue == .omi ? "Speaker" : "You",
                startMs: relativeStart,
                endMs: relativeEnd,
                text: ""
            )
            if (try? database.insertTurn(turn)) != nil {
                inserted += 1
                insertedYouTurn = turn
            }
        }
        if state.remoteFramesSinceFlush > 0 {
            let turn = Turn(
                meetingID: meeting.id,
                channel: .remote,
                speakerName: "Remote",
                startMs: relativeStart,
                endMs: relativeEnd,
                text: ""
            )
            if (try? database.insertTurn(turn)) != nil {
                inserted += 1
                insertedRemoteTurn = turn
            }
        }
        state.lastDraftTurnAtMs = now
        state.lastFlushAtMs = now
        state.youFramesSinceFlush = 0
        state.remoteFramesSinceFlush = 0
        let youWindow = state.youWindowSamples
        let remoteWindow = state.remoteWindowSamples
        state.youWindowSamples.removeAll(keepingCapacity: true)
        state.remoteWindowSamples.removeAll(keepingCapacity: true)
        if inserted > 0 {
            state.events.append(.draftTurnsFlushed(count: inserted, atMs: now))
        }
        let transcriber = draftTranscriberLock.withLock { $0 }
        if let transcriber, insertedYouTurn != nil || insertedRemoteTurn != nil {
            let meetingID = meeting.id
            let db = database
            let youTurn = insertedYouTurn
            let remoteTurn = insertedRemoteTurn
            Task.detached(priority: .utility) { [weak self] in
                var updated = 0
                if let youTurn, !youWindow.isEmpty,
                   let text = try? await transcriber.transcribe(samples: youWindow) {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        var updatedTurn = youTurn
                        updatedTurn.text = trimmed
                        if (try? db.updateTurn(updatedTurn)) != nil { updated += 1 }
                    }
                }
                if let remoteTurn, !remoteWindow.isEmpty,
                   let text = try? await transcriber.transcribe(samples: remoteWindow) {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        var updatedTurn = remoteTurn
                        updatedTurn.text = trimmed
                        if (try? db.updateTurn(updatedTurn)) != nil { updated += 1 }
                    }
                }
                if updated > 0 {
                    self?.publish(.draftTurnsTranscribed(meetingID: meetingID, count: updated))
                }
            }
        }
    }

    // MARK: - Mid-meeting private dictation (REQ-010 / D-06)

    /// Mutes the meeting `You` channel while dictation audio routes to the private buffer.
    public func beginPrivateDictation(atMs: Int64? = nil) {
        drainAudioQueue()
        let now = atMs ?? clock()
        stateLock.withLock { state in
            guard case .recording = state.state, !state.micMuted else { return }
            flushDraftTurnsLocked(state: &state, atMs: now, force: true)
            state.micMuted = true
            // Kept when the microphone has not been heard since the last dictation.
            if state.youGapFromMs == nil { state.youGapFromMs = now }
            if !state.microphoneIsSilent { state.microphoneSilentSinceMs = nil }
            state.privateDictationStartMs = now
            state.events.append(.privateDictationBegan(atMs: now))
            logger.log(.meeting, detail: "private dictation began")
        }
        flushEvents()
    }

    /// Resumes the meeting `You` channel and logs `[Dictation pause — Xs]` when the
    /// private dictation lasted at least 400 ms (private words are never added).
    public func endPrivateDictation(atMs: Int64? = nil) {
        drainAudioQueue()
        let now = atMs ?? clock()
        stateLock.withLock { state in
            guard case .recording = state.state, state.micMuted else { return }
            let startedAt = state.privateDictationStartMs ?? now
            let elapsed = max(0, now - startedAt)
            // What the others said meanwhile, while the times still fit it.
            flushDraftTurnsLocked(state: &state, atMs: now, force: true)
            state.micMuted = false
            state.privateDictationStartMs = nil
            var markerInserted = false
            if elapsed >= Self.privateMarkerThresholdMs, let meeting = state.meeting {
                let seconds = max(1, Int((Double(elapsed) / 1000.0).rounded()))
                let turn = Turn(
                    meetingID: meeting.id,
                    channel: .pause,
                    speakerName: "You",
                    startMs: max(0, startedAt - state.timelineZeroMs),
                    endMs: max(0, now - state.timelineZeroMs),
                    text: Self.pauseMarkerText(seconds: seconds)
                )
                markerInserted = (try? database.insertTurn(turn)) != nil
            }
            state.lastDraftTurnAtMs = now
            state.youFramesSinceFlush = 0
            state.events.append(.privateDictationEnded(pauseMs: elapsed, markerInserted: markerInserted))
            logger.log(.meeting, detail: "private dictation ended marker=\(markerInserted)")
        }
        flushEvents()
    }

    // MARK: - Sleep / wake (REQ-009)

    /// Marks the meeting `interrupted`, flushes draft turns + fsyncs CAF chunks.
    @discardableResult
    public func handleWillSleep(atMs: Int64? = nil) -> Meeting? {
        drainAudioQueue()
        let now = atMs ?? clock()
        let updated: Meeting? = stateLock.withLock { state in
            guard case .recording = state.state, let meeting = state.meeting else { return nil }
            flushDraftTurnsLocked(state: &state, atMs: now, force: true)
            try? state.store?.flushOpenChunks()
            try? state.store?.closeAll()
            try? database.setMeetingStatus(id: meeting.id, status: .interrupted, endedAt: nil)
            let result = (try? database.meeting(id: meeting.id)) ?? meeting
            state.meeting = result
            state.store = nil
            state.state = .interrupted(meetingID: meeting.id)
            state.micMuted = false
            state.privateDictationStartMs = nil
            state.events.append(.interruptedForSleep)
            logger.log(.meeting, detail: "interrupted for sleep")
            return result
        }
        flushEvents()
        return updated
    }

    /// Resumes an interrupted recording after wake into the same audio directory.
    @discardableResult
    public func resumeInterruptedMeeting(meetingID: String, atMs: Int64? = nil) throws -> Meeting {
        let now = atMs ?? clock()
        let updated: Meeting = try stateLock.withLock { state in
            guard !state.state.isRecording else { throw MeetingCaptureError.alreadyRecording }
            guard let meeting = try database.meeting(id: meetingID) else {
                throw MeetingCaptureError.meetingNotFound(meetingID)
            }
            let directory = meeting.audioDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? audioRoot.appendingPathComponent(meetingID, isDirectory: true)
            let store: AudioChunkStore
            do {
                store = try AudioChunkStore(directory: directory, rotationMs: Self.cafChunkRotationMs)
            } catch {
                throw MeetingCaptureError.audioStoreFailed(String(describing: error))
            }
            try coverTail(of: meeting, store: store)
            let (recordedMs, owed) = owedSilence(of: meeting, store: store)
            try database.setMeetingStatus(id: meetingID, status: .recording, endedAt: nil)
            let result = (try? database.meeting(id: meetingID)) ?? meeting
            state.state = .recording(meetingID: meetingID)
            state.meeting = result
            state.store = store
            state.lastFlushAtMs = now
            state.lastDiskCheckAtMs = now
            state.lastDraftTurnAtMs = now
            state.timelineZeroMs = now - recordedMs
            state.owedFrames = owed
            (state.youGapFromMs, state.youGapFrames) = (nil, 0)
            state.youFramesSinceFlush = 0
            state.remoteFramesSinceFlush = 0
            liveLevels.withLock { $0 = VoiceLevels() }
            state.micMuted = false
            state.privateDictationStartMs = nil
            state.microphoneSilentSinceMs = nil
            state.microphoneIsSilent = false
            state.events.append(.started(meetingID: meetingID))
            logger.log(.meeting, detail: "resumed interrupted meeting")
            return result
        }
        flushEvents()
        return updated
    }

    /// How long the meeting is so far, and the silence that each channel needs to get there.
    /// Meetings from older versions can have turns that end after their audio.
    private func owedSilence(of meeting: Meeting, store: AudioChunkStore) -> (recordedMs: Int64, owed: [TurnChannel: Int]) {
        let frames = [TurnChannel.you: store.totalFrames(for: .you), .remote: store.totalFrames(for: .remote)]
        let longest = frames.values.max() ?? 0
        let turnsEnd = ((try? database.turns(meetingID: meeting.id)) ?? []).map(\.endMs).max() ?? 0
        let end = max(longest, min(turnsEnd * 16, longest + 600 * 16_000))
        return (end / 16, frames.mapValues { Int(end - $0) }.filter { $0.value > 1600 })
    }

    /// A crash loses the turn for the last few seconds, whose audio is saved. Without a turn it is never transcribed.
    private func coverTail(of meeting: Meeting, store: AudioChunkStore) throws {
        let turns = try database.turns(meetingID: meeting.id)
        for channel in [TurnChannel.you, .remote] {
            guard let last = turns.filter({ $0.channelValue == channel }).max(by: { $0.endMs < $1.endMs }) else { continue }
            let end = store.durationMs(for: channel)
            guard end > last.endMs + 250 else { continue }
            try database.insertTurn(Turn(
                meetingID: meeting.id, channel: channel, speakerName: last.speakerName, startMs: last.endMs, endMs: end, text: ""
            ))
        }
    }

    // MARK: - Crash / SIGKILL recovery (REQ-018 / TEST-014)

    /// Finalizes an orphaned `recording`/`interrupted` meeting from its chunked CAF
    /// files + SQLite WAL rows without losing any captured audio or draft turns.
    @discardableResult
    public func recoverOrphanedMeeting(meetingID: String) throws -> Meeting {
        try stateLock.withLock { state in
            guard let meeting = try database.meeting(id: meetingID) else {
                throw MeetingCaptureError.meetingNotFound(meetingID)
            }
            let directory = meeting.audioDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? audioRoot.appendingPathComponent(meetingID, isDirectory: true)
            var longestMs: Int64 = 0
            if let store = try? AudioChunkStore(directory: directory, rotationMs: Self.cafChunkRotationMs) {
                longestMs = max(longestMs, store.durationMs(for: .you))
                longestMs = max(longestMs, store.durationMs(for: .remote))
                try coverTail(of: meeting, store: store)
            }
            let turns = (try? database.turns(meetingID: meetingID)) ?? []
            longestMs = max(longestMs, turns.map(\.endMs).max() ?? 0)
            if let existingEnd = meeting.endedAt {
                longestMs = max(longestMs, existingEnd - meeting.startedAt)
            }
            let endedAt = max(meeting.startedAt + longestMs, meeting.startedAt)
            let status: MeetingStatus = requiresPostMeetingFinalization ? .finalizing : .completed
            try database.setMeetingStatus(id: meetingID, status: status, endedAt: endedAt)
            let result = (try? database.meeting(id: meetingID)) ?? meeting
            if case let .interrupted(currentID) = state.state, currentID == meetingID {
                state.state = .stopped(meetingID: meetingID, reason: .sleepInterrupted)
            }
            logger.log(.meeting, detail: "recovered orphaned meeting")
            return result
        }
    }

    /// IDs of meetings whose post-meeting transcription has not completed yet.
    public func pendingFinalizationMeetingIDs() throws -> [String] {
        try database.meetings(withStatus: .finalizing).map(\.id)
    }

    /// Resumes post-meeting finalization for meetings left in `finalizing` at launch.
    /// The supplied closure is the finalization job; status becomes `completed`
    /// only after that job calls `completeFinalization`.
    @discardableResult
    public func resumePendingFinalizations(_ finalize: (String) -> Void) throws -> [String] {
        let meetingIDs = try pendingFinalizationMeetingIDs()
        for meetingID in meetingIDs {
            finalize(meetingID)
        }
        return meetingIDs
    }

    /// Marks post-meeting finalization complete so retention may purge raw audio.
    @discardableResult
    public func completeFinalization(meetingID: String, atMs: Int64? = nil) throws -> Meeting? {
        guard let meeting = try database.meeting(id: meetingID), meeting.statusValue == .finalizing else {
            return try database.meeting(id: meetingID)
        }
        let endedAt = meeting.endedAt ?? atMs ?? clock()
        try database.setMeetingStatus(id: meetingID, status: .completed, endedAt: endedAt)
        return try database.meeting(id: meetingID)
    }

    /// Concatenates all chunked CAF audio for a channel (used by finalize + transcription).
    public func readAudio(meetingID: String, channel: TurnChannel) throws -> [Float] {
        let meeting = stateLock.withLock { state -> Meeting? in
            if let active = state.meeting, active.id == meetingID { return active }
            return try? database.meeting(id: meetingID)
        }
        guard let meeting else { throw MeetingCaptureError.meetingNotFound(meetingID) }
        let directory = meeting.audioDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? audioRoot.appendingPathComponent(meetingID, isDirectory: true)
        return AudioChunkStore.readSamples(in: directory, channel: channel)
    }
}
