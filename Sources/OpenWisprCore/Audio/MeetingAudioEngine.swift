import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import os

extension AVAudioFormat {
    /// What `oneChannel` gives for sound in this format.
    var oneChannel: AVAudioFormat {
        channelCount > 1 ? AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) ?? self : self
    }
}

extension AVAudioPCMBuffer {
    /// A microphone can have 2 or 3 channels, 9 with voice processing, and an audio interface even more. They have no known
    /// positions, so `AVAudioConverter` does not know how to mix them and gives silence. With voice processing the
    /// first one is the voice without echo. Otherwise the microphone can be on any of them, so all are mixed.
    func oneChannel(voiceProcessed: Bool) -> AVAudioPCMBuffer {
        guard format.channelCount > 1, !format.isInterleaved, let input = floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: format.oneChannel, frameCapacity: max(1, frameLength)),
              let output = mono.floatChannelData?[0] else { return self }
        mono.frameLength = frameLength
        let count = vDSP_Length(frameLength)
        memcpy(output, input[0], Int(frameLength) * MemoryLayout<Float>.size)
        guard !voiceProcessed else { return mono }
        for channel in 1..<Int(format.channelCount) { vDSP_vadd(output, 1, input[channel], 1, output, 1, count) }
        var share = 1 / Float(format.channelCount)
        vDSP_vsmul(output, 1, &share, output, 1, count)
        return mono
    }
}

// MARK: - Microphone capture (You channel)

/// Captures the physical microphone at 16 kHz mono Float32 and rebuilds on route
/// changes (AirPods HFP 48 kHz → 16 kHz switch / unplug), falling back to the
/// built-in Mac microphone when needed (`REQ-008`).
/// Coalesces rapid AVAudioEngineConfigurationChange notifications (route switches
/// fire several) so a rebuild cannot re-trigger itself in a loop.
public struct RouteChangeCoalescer: Sendable {
    public let minimumIntervalMs: Int64
    private var lastHandledMs: Int64 = -1

    public init(minimumIntervalMs: Int64 = 750) {
        self.minimumIntervalMs = minimumIntervalMs
    }

    public mutating func shouldHandle(atMs: Int64) -> Bool {
        if lastHandledMs >= 0, atMs - lastHandledMs < minimumIntervalMs { return false }
        lastHandledMs = atMs
        return true
    }
}

public final class MeetingMicCapture: @unchecked Sendable {
    public var onSamples: (@Sendable ([Float]) -> Void)?
    public var onRouteChanged: (@Sendable (String) -> Void)?
    public var onFallbackToBuiltInMic: (@Sendable (String) -> Void)?

    private let engine = AVAudioEngine()
    private let targetFormat: AVAudioFormat
    private struct RouteState: Sendable {
        var rebuilding = false
        var coalescer = RouteChangeCoalescer()
    }

    private let running = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let converterLock = OSAllocatedUnfairLock<AVAudioConverter?>(initialState: nil)
    private let routeState = OSAllocatedUnfairLock<RouteState>(initialState: RouteState())
    private var configurationObserver: NSObjectProtocol?
    public var preferBuiltInMic = false
    private let logger = PrivacyLogger(category: .audio)

    public init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
    }

    public var isRunning: Bool { running.withLock { $0 } }

    @discardableResult
    public func start() -> Bool {
        guard !isRunning else { return true }
        let inputNode = engine.inputNode
        if let deviceID = Self.preferredInputDeviceID(preferBuiltIn: preferBuiltInMic), let audioUnit = inputNode.audioUnit {
            var device = deviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &device,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                logger.log(.audioEngine, detail: "input device select failed status=\(status)")
            }
        }

        // Enable system voice processing (echo cancellation) where supported; if the
        // device rejects it, continue with plain capture.
        do {
            try inputNode.setVoiceProcessingEnabled(true)
        } catch {
            logger.log(.audioEngine, detail: "voice processing unavailable")
        }
        let tapFormat = inputNode.outputFormat(forBus: 0)
        guard tapFormat.sampleRate > 0, tapFormat.channelCount > 0 else {
            return false
        }
        let inputFormat = tapFormat.oneChannel
        let voiceProcessed = inputNode.isVoiceProcessingEnabled
        let needsConversion = !(inputFormat.sampleRate == targetFormat.sampleRate
            && inputFormat.channelCount == 1
            && inputFormat.commonFormat == .pcmFormatFloat32)
        converterLock.withLock { $0 = needsConversion ? AVAudioConverter(from: inputFormat, to: targetFormat) : nil }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { [weak self] buffer, _ in
            self?.handleTap(buffer.oneChannel(voiceProcessed: voiceProcessed))
        }
        engine.prepare()
        do {
            try engine.start()
            running.withLock { $0 = true }
            installConfigurationObserver()
            logger.log(.audioEngine, detail: "meeting mic started")
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            converterLock.withLock { $0 = nil }
            logger.log(.audioEngine, detail: "meeting mic start failed")
            return false
        }
    }

    public func stop() {
        removeConfigurationObserver()
        guard isRunning else {
            converterLock.withLock { $0 = nil }
            return
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running.withLock { $0 = false }
        converterLock.withLock { $0 = nil }
    }

    /// Rebuilds the mic engine after an AirPods HFP sample-rate switch or headset
    /// unplug. Deliberately does NOT emit `onRouteChanged` (the engine-level handler
    /// owns rebuilding both channels and emitting the single toast), preventing a
    /// configuration-change → rebuild → configuration-change loop.
    public func rebuildAfterRouteChange() {
        guard isRunning else { return }
        let alreadyRebuilding = routeState.withLock { state -> Bool in
            if state.rebuilding { return true }
            state.rebuilding = true
            return false
        }
        guard !alreadyRebuilding else { return }
        defer { routeState.withLock { $0.rebuilding = false } }
        stop()
        preferBuiltInMic = true
        if !start() {
            onFallbackToBuiltInMic?("Headset disconnected — using built-in Mac mic")
        }
    }

    private func installConfigurationObserver() {
        removeConfigurationObserver()
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let shouldHandle = self.routeState.withLock { state -> Bool in
                guard !state.rebuilding else { return false }
                return state.coalescer.shouldHandle(atMs: EpochClock.nowMs())
            }
            if shouldHandle {
                self.onRouteChanged?("Audio route changed — rebuilding capture")
            }
        }
        configurationObserver = token
    }

    private func removeConfigurationObserver() {
        if let token = configurationObserver {
            NotificationCenter.default.removeObserver(token)
            configurationObserver = nil
        }
    }

    private func handleTap(_ input: AVAudioPCMBuffer) {
        let converter = converterLock.withLock { $0 }
        if let converter {
            let ratio = targetFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var error: NSError?
            let oneShot = MicOneShotBuffer(input)
            converter.convert(to: output, error: &error) { _, status in
                guard let next = oneShot.take() else {
                    status.pointee = .noDataNow
                    return nil
                }
                status.pointee = .haveData
                return next
            }
            if error == nil, let channel = output.floatChannelData?[0] {
                let count = Int(output.frameLength)
                if count > 0 {
                    onSamples?(Array(UnsafeBufferPointer(start: channel, count: count)))
                }
            }
        } else if let channel = input.floatChannelData?[0] {
            let count = Int(input.frameLength)
            if count > 0 {
                onSamples?(Array(UnsafeBufferPointer(start: channel, count: count)))
            }
        }
    }

    /// Resolves the input device from the Settings mic-priority list or the
    /// built-in preference; returns nil to use the system default.
    public static func preferredInputDeviceID(preferBuiltIn: Bool) -> AudioDeviceID? {
        if preferBuiltIn, let builtIn = builtInInputDeviceID() {
            return builtIn
        }
        let priority = UserDefaults.standard.stringArray(forKey: "com.openwispr.micPriorityOrder") ?? []
        guard !priority.isEmpty else { return nil }
        let devices = inputDevices()
        for name in priority {
            if let match = devices.first(where: { $0.name == name }) {
                return match.id
            }
        }
        return nil
    }

    public static func inputDevices() -> [(id: AudioDeviceID, name: String)] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &ids) == noErr else { return [] }
        var result: [(AudioDeviceID, String)] = []
        for device in ids {
            var streamAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streamAddress, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }
            var nameAddress = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var nameValue: CFString?
            var nameSize = UInt32(MemoryLayout<CFString?>.size)
            let status = withUnsafeMutablePointer(to: &nameValue) { pointer -> OSStatus in
                AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, pointer)
            }
            if status == noErr, let nameValue {
                result.append((device, nameValue as String))
            }
        }
        return result
    }

    /// Finds the built-in Mac microphone (`kAudioDeviceTransportTypeBuiltIn`).
    public static func builtInInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &devices) == noErr else {
            return nil
        }
        for device in devices {
            var transport: UInt32 = 0
            var transportAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var transportSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &transportSize, &transport) == noErr else {
                continue
            }
            guard transport == kAudioDeviceTransportTypeBuiltIn else { continue }
            // Must have input streams.
            var streamAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(device, &streamAddress, 0, nil, &streamSize) == noErr, streamSize > 0 {
                return device
            }
        }
        return nil
    }
}

private final class MicOneShotBuffer: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

// MARK: - Streaming resampler

/// Resamples a stream of mono Float32 samples to 16 kHz while carrying the
/// fractional source position (and the previous chunk's last sample for
/// cross-callback interpolation) into the next callback. Rounding the output
/// count down independently for each callback would discard the sub-sample
/// remainder every callback and accumulate drift over a long meeting.
struct StreamingResampler: Sendable {
    /// Input frames per output frame (`inputRate / 16000`).
    private let ratio: Double
    private let passthrough: Bool
    /// Source position, in input frames relative to the start of the next chunk,
    /// of the next output frame. May be slightly negative when a fractional
    /// position falls between the previous chunk's last sample and the next
    /// chunk's first sample (hence `carrySample`).
    private var nextPosition: Double = 0
    /// Last input sample of the previous non-empty chunk.
    private var carrySample: Float?

    init(inputRate: Double) {
        let rate = inputRate > 0 ? inputRate : 16_000
        self.ratio = rate / 16_000.0
        self.passthrough = abs(rate - 16_000) < 0.5
    }

    mutating func reset() {
        nextPosition = 0
        carrySample = nil
    }

    /// Consumes one callback's worth of input and returns the output frames whose
    /// source positions fall inside this chunk. A leftover fractional position is
    /// deferred to the next call rather than rounded away.
    mutating func process(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        if passthrough { return samples }

        let frameCount = samples.count
        // `local` is the previous chunk's last sample (when available) followed by
        // this chunk, so an output position just before this chunk can interpolate
        // across the callback boundary. `offset` is the chunk-relative position of
        // `local[0]`.
        var local: [Float]
        let offset: Double
        if let carrySample {
            local = [Float](repeating: 0, count: frameCount + 1)
            local[0] = carrySample
            local.replaceSubrange(1..., with: samples)
            offset = -1
        } else {
            local = samples
            offset = 0
        }
        let lastLocalPosition = Double(local.count - 1)

        var output: [Float] = []
        output.reserveCapacity(Int(Double(frameCount) / ratio) + 2)
        var position = nextPosition
        while true {
            let localPosition = position - offset
            if localPosition > lastLocalPosition { break }
            let floorIndex = Int(floor(localPosition))
            let lowerIndex = max(0, min(local.count - 1, floorIndex))
            let upperIndex = min(local.count - 1, lowerIndex + 1)
            let fraction = Float(localPosition - Double(floorIndex))
            let lower = local[lowerIndex]
            let upper = local[upperIndex]
            output.append(lower + (upper - lower) * fraction)
            position += ratio
        }

        nextPosition = position - Double(frameCount)
        carrySample = samples[frameCount - 1]
        return output
    }
}

// MARK: - System audio Process Tap capture (Remote channel)

/// Captures all system audio **except OpenWispr's own process** using
/// `AudioHardwareCreateProcessTap` + `CATapDescription(stereoGlobalTapButExcludeProcesses:)`
/// so Chromium/WebKit helper sub-processes never drop audio and no Screen Recording
/// permission is required (`REQ-008`, `D-08`).
public final class ProcessTapCapture: @unchecked Sendable {
    public var onSamples: (@Sendable ([Float]) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?

    private struct TapState: Sendable {
        var tapID: AudioObjectID = kAudioObjectUnknown
        var aggregateID: AudioObjectID = kAudioObjectUnknown
        var ioProcID: AudioDeviceIOProcID?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: TapState())
    private let logger = PrivacyLogger(category: .audio)

    /// Mutable resampler owned by one IOProc callback chain. The callback queue is
    /// serial, so access is confined to that queue while the tap is running.
    private final class ResamplerBox: @unchecked Sendable {
        private var resampler: StreamingResampler

        init(inputSampleRate: Double) {
            self.resampler = StreamingResampler(inputRate: inputSampleRate)
        }

        func process(_ samples: [Float]) -> [Float] {
            resampler.process(samples)
        }
    }

    public init() {}

    public var isRunning: Bool {
        stateLock.withLock { $0.ioProcID != nil }
    }

    @discardableResult
    public func start() -> Bool {
        stop()
        guard let selfObjectID = CoreAudioProcessScanner.selfProcessObjectID() else {
            onFailure?("Could not resolve OpenWispr's CoreAudio process object")
            return false
        }

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [selfObjectID])
        tapDescription.uuid = UUID()
        tapDescription.name = "OpenWispr Meeting Capture"
        tapDescription.isPrivate = true
        // Per CATapDescription.h: exclusive == true taps ALL processes except those listed.
        tapDescription.isExclusive = true

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &tapID)
        guard tapStatus == noErr else {
            onFailure?("AudioHardwareCreateProcessTap OSStatus \(tapStatus)")
            return false
        }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OpenWispr Meeting Capture",
            kAudioAggregateDeviceUIDKey: "com.openwispr.meeting.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID)
        guard aggregateStatus == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            onFailure?("AudioHardwareCreateAggregateDevice OSStatus \(aggregateStatus)")
            return false
        }

        let inputSampleRate = Self.nominalSampleRate(of: aggregateID) ?? 48_000
        let resampler = ResamplerBox(inputSampleRate: inputSampleRate)
        let queue = DispatchQueue(label: "com.openwispr.meeting.tap", qos: .userInteractive)
        var ioProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            let mono = Self.downmixToMono(from: inInputData)
            let samples = resampler.process(mono)
            if !samples.isEmpty {
                self.onSamples?(samples)
            }
        }
        guard ioStatus == noErr, let ioProcID else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            onFailure?("AudioDeviceCreateIOProcIDWithBlock OSStatus \(ioStatus)")
            return false
        }

        let startStatus = AudioDeviceStart(aggregateID, ioProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            onFailure?("AudioDeviceStart OSStatus \(startStatus)")
            return false
        }

        let finalTapID = tapID
        let finalAggregateID = aggregateID
        let finalProcID = ioProcID
        stateLock.withLock { state in
            state.tapID = finalTapID
            state.aggregateID = finalAggregateID
            state.ioProcID = finalProcID
        }
        logger.log(.audioEngine, detail: "process tap started")
        return true
    }

    /// Rebuilds the tap after a device/route change (AirPods HFP switch / unplug).
    @discardableResult
    public func rebuild() -> Bool {
        stop()
        return start()
    }

    public func stop() {
        let old: TapState = stateLock.withLock { state in
            let snapshot = state
            state = TapState()
            return snapshot
        }
        if let ioProcID = old.ioProcID, old.aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(old.aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(old.aggregateID, ioProcID)
        }
        if old.aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(old.aggregateID)
        }
        if old.tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(old.tapID)
        }
    }

    /// Mixes all float buffers to mono (handling interleaved multi-channel buffers
    /// per frame) and resamples to 16 kHz as a one-shot chunk.
    static func readMonoSamples(from inputData: UnsafePointer<AudioBufferList>, inputSampleRate: Double) -> [Float] {
        resampleTo16k(downmixToMono(from: inputData), inputRate: inputSampleRate)
    }

    /// Mixes all float buffers to mono, handling interleaved multi-channel buffers
    /// per frame.
    static func downmixToMono(from inputData: UnsafePointer<AudioBufferList>) -> [Float] {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        var mono: [Float] = []
        for buffer in bufferList {
            guard let data = buffer.mData else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let totalFloats = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let frames = totalFloats / channels
            guard frames > 0 else { continue }
            let floats = data.bindMemory(to: Float.self, capacity: totalFloats)
            var bufferMono = [Float](repeating: 0, count: frames)
            if channels == 1 {
                for frame in 0..<frames { bufferMono[frame] = floats[frame] }
            } else {
                let scale = 1.0 / Float(channels)
                for frame in 0..<frames {
                    var sum: Float = 0
                    let base = frame * channels
                    for channel in 0..<channels { sum += floats[base + channel] }
                    bufferMono[frame] = sum * scale
                }
            }
            if mono.isEmpty {
                mono = bufferMono
            } else if mono.count == frames {
                for index in 0..<frames { mono[index] = (mono[index] + bufferMono[index]) * 0.5 }
            }
        }
        return mono
    }

    /// One-shot resampling for a single buffer (tests and callers that hold the
    /// whole signal at once). Live capture uses `StreamingResampler` so fractional
    /// source positions survive callback boundaries.
    static func resampleTo16k(_ samples: [Float], inputRate: Double) -> [Float] {
        guard !samples.isEmpty, inputRate > 0 else { return [] }
        var resampler = StreamingResampler(inputRate: inputRate)
        return resampler.process(samples)
    }

    static func nominalSampleRate(of deviceID: AudioObjectID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sampleRate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate)
        return status == noErr ? sampleRate : nil
    }
}

// MARK: - Dual-channel engine

/// Combines the physical microphone (`You`) and the global-excluding-self CoreAudio
/// Process Tap (`Remote`), with AirPods HFP rebuild + built-in mic fallback toasts.
@MainActor
public final class DualChannelAudioEngine {
    /// Short enough for the two lines of the pill.
    static let noSystemAudio = "Only your microphone is recorded. Allow System Audio Recording in System Settings."

    public let controller: MeetingCaptureController
    private let mic = MeetingMicCapture()
    private let tap = ProcessTapCapture()
    public var onNotice: ((String) -> Void)?
    public private(set) var isRunning = false
    public private(set) var isMicPausedForPrivateDictation = false
    private let logger = PrivacyLogger(category: .audio)

    public init(controller: MeetingCaptureController) {
        self.controller = controller
        mic.onSamples = { [weak controller] samples in
            controller?.enqueueYou(samples)
        }
        tap.onSamples = { [weak controller] samples in
            controller?.enqueueRemote(samples)
        }
        tap.onFailure = { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.onNotice?("System audio tap unavailable: \(reason)")
            }
        }
        mic.onRouteChanged = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.handleRouteChange(message)
            }
        }
        mic.onFallbackToBuiltInMic = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.onNotice?(message)
            }
        }
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        isMicPausedForPrivateDictation = false
        mic.preferBuiltInMic = UserDefaults.standard.bool(forKey: AppPreferenceKeys.preferBuiltInMic)
        if !mic.start() {
            onNotice?("Microphone unavailable — check Microphone permission in System Settings")
        }
        if tap.start() {
            logger.log(.audioEngine, detail: "dual channel started")
        } else {
            onNotice?(Self.noSystemAudio)
        }
    }

    public func stop() {
        isRunning = false
        isMicPausedForPrivateDictation = false
        mic.stop()
        tap.stop()
    }

    /// Stops the meeting mic engine so the private dictation capture can exclusively
    /// own the input device (D-06); `Remote` Process Tap continues uninterrupted.
    public func pauseMicForPrivateDictation() {
        guard isRunning else { return }
        isMicPausedForPrivateDictation = true
        mic.stop()
    }

    public func resumeMicAfterPrivateDictation() {
        guard isRunning, isMicPausedForPrivateDictation else { return }
        isMicPausedForPrivateDictation = false
        if !mic.start() {
            onNotice?("Microphone unavailable after private dictation — check System Settings")
        }
    }

    /// Rebuilds both channels after an AirPods HFP sample-rate switch or headset unplug.
    public func handleRouteChange(_ message: String) {
        guard isRunning else { return }
        let tapRebuilt = tap.rebuild()
        if !tapRebuilt {
            onNotice?("System audio tap needs to rebuild — your transcript continues on the mic channel")
        }
        if !isMicPausedForPrivateDictation {
            mic.rebuildAfterRouteChange()
        }
        onNotice?(message)
    }

    public func rebuildAfterRouteChange() {
        handleRouteChange("Audio route changed — rebuilt capture on the built-in mic")
    }
}
