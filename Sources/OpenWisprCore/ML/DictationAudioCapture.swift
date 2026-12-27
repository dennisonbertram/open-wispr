@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Single-use wrapper so the converter input block can hand one buffer across
/// the `@Sendable` boundary safely (the block is invoked serially by AVAudioConverter).
private final class OneShotInputBuffer: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

/// Immediate cold-start microphone capture into a `ColdStartDictationBuffer`
/// (`REQ-004`): audio capture starts the instant PTT is pressed, so the first
/// 1–3 seconds of speech are buffered while Parakeet wakes on the ANE.
public final class DictationAudioCapture: @unchecked Sendable {
    public static let sampleRate: Double = 16_000
    public static let bufferCapacitySeconds: Double = 300

    private let buffer: ColdStartDictationBuffer
    private let engine = AVAudioEngine()
    private var sink: AVAudioSinkNode?
    /// Converts and stores audio off the real-time thread, in order.
    private let queue = DispatchQueue(label: "com.openwispr.dictation-audio", qos: .userInteractive)
    private let targetFormat: AVAudioFormat
    private let converterLock = OSAllocatedUnfairLock<AVAudioConverter?>(initialState: nil)
    private let running = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let logger = PrivacyLogger(category: .audio)

    public init(maxSeconds: Double = DictationAudioCapture.bufferCapacitySeconds) {
        self.buffer = ColdStartDictationBuffer(maxSeconds: maxSeconds, sampleRate: Self.sampleRate)
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        )!
    }

    public var isRunning: Bool { running.withLock { $0 } }

    /// Starts buffering microphone samples into the ring buffer.
    public func start() {
        guard !isRunning else {
            return
        }
        buffer.beginCapture()

        let inputNode = engine.inputNode
        let preferBuiltIn = UserDefaults.standard.bool(forKey: AppPreferenceKeys.preferBuiltInMic)
        if let deviceID = MeetingMicCapture.preferredInputDeviceID(preferBuiltIn: preferBuiltIn),
           let audioUnit = inputNode.audioUnit {
            var device = deviceID
            _ = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &device,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }
        // Voice processing (VPIO) can return silent 9-channel buffers on
        // macOS 27.x, which makes every dictation transcribe as empty.
        // Capture the raw microphone input instead.
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            buffer.cancel()
            logger.log(.audioEngine, detail: "dictation capture unavailable")
            return
        }

        let needsConversion = !(inputFormat.sampleRate == targetFormat.sampleRate
            && inputFormat.channelCount == 1
            && inputFormat.commonFormat == .pcmFormatFloat32)
        let converter: AVAudioConverter? = needsConversion ? AVAudioConverter(from: inputFormat, to: targetFormat) : nil
        converterLock.withLock { $0 = converter }

        // A tap delivers about 100 ms at a time and drops the unfinished part on stop, which cuts off
        // the last word. A sink node delivers every few milliseconds.
        let sink = AVAudioSinkNode { [weak self] _, frameCount, list in
            guard let self, let copy = Self.copy(list, frames: frameCount, format: inputFormat) else { return noErr }
            self.queue.async { self.store(copy.buffer) }
            return noErr
        }
        self.sink = sink
        engine.attach(sink)
        engine.connect(inputNode, to: sink, format: inputFormat)
        engine.prepare()
        do {
            try engine.start()
            running.withLock { $0 = true }
            logger.log(.audioEngine, detail: "dictation capture started")
        } catch {
            removeSink()
            converterLock.withLock { $0 = nil }
            buffer.cancel()
            logger.log(.audioEngine, detail: "dictation capture failed")
        }
    }

    /// Stops capture and returns all buffered 16 kHz mono Float32 samples.
    public func stopAndDrain() -> [Float] {
        stopEngine()
        let samples = buffer.endCaptureAndDrain()
        return samples
    }

    /// Cancels capture and discards buffered audio (short tap / screen lock).
    public func cancel() {
        stopEngine()
        buffer.cancel()
    }

    private func stopEngine() {
        guard isRunning else {
            converterLock.withLock { $0 = nil }
            return
        }
        engine.stop()
        removeSink()
        queue.sync {} // Wait for the last sounds to be stored.
        running.withLock { $0 = false }
        converterLock.withLock { $0 = nil }
    }

    /// Loudness of the last `count` slices of 50 ms, oldest first, from 0 (silence) to 1.
    public func levels(_ count: Int) -> [CGFloat] {
        Self.levels(of: buffer.ringBuffer.latest(count * Self.levelSlice), count: count)
    }

    static let levelSlice = Int(sampleRate / 20)

    static func levels(of samples: [Float], count: Int) -> [CGFloat] {
        (0..<count).map { index in
            let end = samples.count - (count - 1 - index) * levelSlice
            guard end > 0 else { return 0 }
            let slice = samples[max(0, end - levelSlice)..<end]
            let meanSquare = slice.reduce(Float(0)) { $0 + $1 * $1 } / Float(slice.count)
            guard meanSquare > 0 else { return 0 }
            // -55 dB is a quiet room, -20 dB is a clear voice close to the microphone.
            return CGFloat(min(1, max(0, (10 * log10(meanSquare) + 55) / 35)))
        }
    }

    private func removeSink() {
        guard let sink else { return }
        engine.disconnectNodeInput(sink)
        engine.detach(sink)
        self.sink = nil
    }

    private struct SendableBuffer: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    private static func copy(_ list: UnsafePointer<AudioBufferList>, frames: AVAudioFrameCount, format: AVAudioFormat) -> SendableBuffer? {
        guard frames > 0, let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        copy.frameLength = frames
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        for (from, to) in zip(source, UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)) {
            guard let input = from.mData, let output = to.mData else { return nil }
            memcpy(output, input, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return SendableBuffer(buffer: copy)
    }

    private func store(_ input: AVAudioPCMBuffer) {
        let converter = converterLock.withLock { $0 }
        if let converter {
            let ratio = targetFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var conversionError: NSError?
            let oneShot = OneShotInputBuffer(input)
            converter.convert(to: output, error: &conversionError) { _, status in
                guard let next = oneShot.take() else {
                    status.pointee = .noDataNow
                    return nil
                }
                status.pointee = .haveData
                return next
            }
            if conversionError == nil, let channel = output.floatChannelData?[0] {
                let count = Int(output.frameLength)
                if count > 0 {
                    buffer.append(Array(UnsafeBufferPointer(start: channel, count: count)))
                }
            }
        } else if let channel = input.floatChannelData?[0] {
            let count = Int(input.frameLength)
            if count > 0 {
                buffer.append(Array(UnsafeBufferPointer(start: channel, count: count)))
            }
        }
    }
}
