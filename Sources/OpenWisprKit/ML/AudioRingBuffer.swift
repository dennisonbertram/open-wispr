import Foundation
import os

/// Bounded, pre-allocated Float32 ring buffer. Overflow drops the oldest samples
/// so the most recent `capacity` samples are always retained (REQ-004).
public final class AudioRingBuffer: @unchecked Sendable {
    private struct Storage {
        var samples: [Float]
        var head = 0
        var count = 0
    }

    private let storage: OSAllocatedUnfairLock<Storage>
    public let capacity: Int

    public init(capacity: Int) {
        let cap = max(1, capacity)
        self.capacity = cap
        self.storage = OSAllocatedUnfairLock(initialState: Storage(samples: [Float](repeating: 0, count: cap)))
    }

    public var count: Int { storage.withLock { $0.count } }
    public var isEmpty: Bool { count == 0 }
    public var isFull: Bool { count >= capacity }

    /// Appends samples, dropping the oldest ones when over capacity. Returns dropped count.
    @discardableResult
    public func write(_ newSamples: [Float]) -> Int {
        guard !newSamples.isEmpty else { return 0 }
        return storage.withLock { state in
            var dropped = 0
            for sample in newSamples {
                if state.count == capacity {
                    // Buffer full: overwrite the oldest sample at `head` and advance.
                    state.samples[state.head] = sample
                    state.head = (state.head + 1) % capacity
                    dropped += 1
                } else {
                    state.samples[state.head] = sample
                    state.head = (state.head + 1) % capacity
                    state.count += 1
                }
            }
            return dropped
        }
    }

    /// Copy of buffered samples oldest → newest without clearing.
    public func snapshot() -> [Float] {
        storage.withLock { state in
            Self.read(state, capacity: capacity)
        }
    }

    /// Returns all buffered samples oldest → newest and clears the buffer.
    public func drain() -> [Float] {
        storage.withLock { state in
            let output = Self.read(state, capacity: capacity)
            state.head = 0
            state.count = 0
            return output
        }
    }

    /// The newest `length` samples, oldest first. Shorter while the buffer is still filling.
    public func latest(_ length: Int) -> [Float] {
        storage.withLock { state in
            var tail = state
            tail.count = min(state.count, max(0, length))
            return Self.read(tail, capacity: capacity)
        }
    }

    public func clear() {
        storage.withLock { state in
            state.head = 0
            state.count = 0
        }
    }

    private static func read(_ state: Storage, capacity: Int) -> [Float] {
        guard state.count > 0 else { return [] }
        let start = (state.head - state.count + capacity) % capacity
        if start + state.count <= capacity {
            return Array(state.samples[start..<(start + state.count)])
        }
        return Array(state.samples[start..<capacity]) + Array(state.samples[0..<((start + state.count) % capacity)])
    }
}

/// Cold-start capture buffer: begins buffering microphone frames immediately when
/// PTT is pressed, even while `Parakeet-TDT-0.6B-v3` wakes on the ANE (REQ-004).
public final class ColdStartDictationBuffer: @unchecked Sendable {
    public let ringBuffer: AudioRingBuffer
    private let capturing = OSAllocatedUnfairLock<Bool>(initialState: false)

    /// Safety cap (5 minutes) so long utterances keep their beginning; normal
    /// push-to-talk utterances are far shorter.
    public static let defaultMaxSeconds: Double = 300

    public init(maxSeconds: Double = ColdStartDictationBuffer.defaultMaxSeconds, sampleRate: Double = 16_000) {
        self.ringBuffer = AudioRingBuffer(capacity: max(1, Int(maxSeconds * sampleRate)))
    }

    public var isCapturing: Bool { capturing.withLock { $0 } }

    /// Clears stale audio from the previous utterance and starts buffering immediately.
    public func beginCapture() {
        ringBuffer.clear()
        capturing.withLock { $0 = true }
    }

    /// Called from the microphone tap. Frames are ignored while not capturing.
    public func append(_ samples: [Float]) {
        guard isCapturing else { return }
        ringBuffer.write(samples)
    }

    /// Stops buffering and returns every captured sample (including the cold-start frames).
    public func endCaptureAndDrain() -> [Float] {
        capturing.withLock { $0 = false }
        return ringBuffer.drain()
    }

    public func cancel() {
        capturing.withLock { $0 = false }
        ringBuffer.clear()
    }
}

/// Unloads local models after 15 minutes without use (architecture.md §6, REQ-004).
public final class ModelResidencyManager: @unchecked Sendable {
    public static let defaultIdleTimeoutMs: Int64 = 15 * 60 * 1000

    private struct State {
        var lastUsedMs: Int64 = 0
        var loaded = false
        var unloadCount = 0
    }

    public let idleTimeoutMs: Int64
    private let state: OSAllocatedUnfairLock<State>
    private let now: @Sendable () -> Int64
    private let unloadHandler: (@Sendable () async -> Void)?

    public init(
        idleTimeoutMs: Int64 = ModelResidencyManager.defaultIdleTimeoutMs,
        loaded: Bool = false,
        now: @escaping @Sendable () -> Int64 = { EpochClock.nowMs() },
        unloadHandler: (@Sendable () async -> Void)? = nil
    ) {
        self.idleTimeoutMs = idleTimeoutMs
        self.now = now
        self.unloadHandler = unloadHandler
        self.state = OSAllocatedUnfairLock(initialState: State(loaded: loaded))
    }

    public var isLoaded: Bool { state.withLock { $0.loaded } }
    public var unloadCount: Int { state.withLock { $0.unloadCount } }

    public func markLoaded(atMs timestamp: Int64? = nil) {
        state.withLock { state in
            state.loaded = true
            state.lastUsedMs = timestamp ?? now()
        }
    }

    public func touch(atMs timestamp: Int64? = nil) {
        state.withLock { state in
            state.loaded = true
            state.lastUsedMs = timestamp ?? now()
        }
    }

    public func shouldUnload(atMs timestamp: Int64? = nil) -> Bool {
        let current = timestamp ?? now()
        return state.withLock { state in
            state.loaded && current - state.lastUsedMs >= idleTimeoutMs
        }
    }

    /// Unloads the model when the idle window expired. Returns `true` when unloaded.
    @discardableResult
    public func unloadIfIdle(atMs timestamp: Int64? = nil) async -> Bool {
        guard shouldUnload(atMs: timestamp) else { return false }
        state.withLock { state in
            state.loaded = false
            state.unloadCount += 1
        }
        if let unloadHandler { await unloadHandler() }
        return true
    }

    public func unloadNow() async {
        let wasLoaded = state.withLock { state -> Bool in
            guard state.loaded else { return false }
            state.loaded = false
            state.unloadCount += 1
            return true
        }
        if wasLoaded, let unloadHandler { await unloadHandler() }
    }
}
