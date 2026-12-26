import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import os

/// Deterministic PCM chime used to verify that the macOS System Audio Recording
/// TCC grant is not silently zeroing a CoreAudio process tap (REQ-001 / TEST-001).
public struct ChimeAnalysis: Equatable, Sendable {
    public let peakMagnitude: Float
    public let sampleCount: Int
    public let isSilent: Bool
}

public enum VerificationChime {
    /// PRD REQ-001: `250 ms` soft local verification chime, asserted within `1.5 s`.
    public static let defaultDurationMs = 250
    public static let defaultSampleRate: Double = 48_000
    public static let silenceThreshold: Float = 0.0001

    /// Deterministic floating-point PCM sine tone with short fades to avoid clicks.
    public static func generatePCM(
        sampleRate: Double = defaultSampleRate,
        durationMs: Int = defaultDurationMs,
        frequency: Double = 880,
        amplitude: Float = 0.25
    ) -> [Float] {
        let count = max(1, Int(sampleRate * Double(durationMs) / 1000.0))
        var samples = [Float](repeating: 0, count: count)
        let fadeCount = max(1, count / 10)
        for index in 0..<count {
            let time = Double(index) / sampleRate
            let fadeIn = min(1.0, Double(index) / Double(fadeCount))
            let fadeOut = min(1.0, Double(count - 1 - index) / Double(fadeCount))
            let envelope = min(fadeIn, fadeOut)
            samples[index] = amplitude * Float(sin(2.0 * Double.pi * frequency * time) * envelope)
        }
        return samples
    }

    /// Measures peak magnitude with Accelerate `vDSP_maxmgv` and classifies silence.
    public static func analyze(_ samples: [Float]) -> ChimeAnalysis {
        guard !samples.isEmpty else {
            return ChimeAnalysis(peakMagnitude: 0, sampleCount: 0, isSilent: true)
        }
        var peak: Float = 0
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            vDSP_maxmgv(base, 1, &peak, vDSP_Length(buffer.count))
        }
        return ChimeAnalysis(
            peakMagnitude: peak,
            sampleCount: samples.count,
            isSilent: peak.isNaN || peak <= silenceThreshold
        )
    }

    /// Encodes 16-bit mono WAV data for local playback.
    public static func wavData(samples: [Float], sampleRate: Double = defaultSampleRate) -> Data {
        let byteRate = UInt32(sampleRate) * 2
        let dataSize = UInt32(samples.count * 2)
        var data = Data()
        func append(_ string: String) { data.append(contentsOf: Array(string.utf8)) }
        func appendLE(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append("RIFF")
        appendLE(36 + dataSize)
        append("WAVE")
        append("fmt ")
        appendLE(16)
        appendLE16(1) // PCM
        appendLE16(1) // mono
        appendLE(UInt32(sampleRate))
        appendLE(byteRate)
        appendLE16(2)
        appendLE16(16)
        append("data")
        appendLE(dataSize)
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            appendLE16(UInt16(bitPattern: Int16(clamped * 32767)))
        }
        return data
    }
}

public enum TapVerificationResult: Equatable, Sendable {
    case success(peakMagnitude: Float)
    case silentZero
    case failed(reason: String)

    public var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    public var message: String {
        switch self {
        case let .success(peak): return "System audio verified (peak \(String(format: "%.2f", peak)))"
        case .silentZero: return "System audio returned silence. Check that output isn't muted, then review System Settings → Privacy & Security → System Audio Recording."
        case let .failed(reason): return "System audio verification failed: \(reason)"
        }
    }

    /// Pure decision used by both the live verifier and tests.
    public static func evaluate(samples: [Float]) -> TapVerificationResult {
        let analysis = VerificationChime.analyze(samples)
        if analysis.isSilent { return .silentZero }
        return .success(peakMagnitude: analysis.peakMagnitude)
    }
}

public protocol SystemAudioTapVerifying: Sendable {
    func verifySystemAudioTap(timeoutMs: Int) async -> TapVerificationResult
}

/// Creates a temporary CoreAudio process tap on Open Wispr's own process, plays
/// the deterministic chime locally, and asserts non-silence within `timeoutMs`
/// so macOS's silent TCC denial bug is caught during onboarding.
public final class CoreAudioTapVerifier: SystemAudioTapVerifying, @unchecked Sendable {
    private let logger = PrivacyLogger(category: .onboarding)

    public init() {}

    public func verifySystemAudioTap(timeoutMs: Int = 1500) async -> TapVerificationResult {
        let selfObjectID = Self.selfProcessObjectID()
        guard selfObjectID != AudioObjectID(kAudioObjectUnknown) else {
            return .failed(reason: "Could not resolve Open Wispr's CoreAudio process object")
        }

        let tapDescription = CATapDescription(stereoMixdownOfProcesses: [selfObjectID])
        tapDescription.uuid = UUID()
        tapDescription.name = "Open Wispr Verification Tap"
        tapDescription.isPrivate = true

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &tapID)
        guard tapStatus == noErr else {
            return .failed(reason: "AudioHardwareCreateProcessTap OSStatus \(tapStatus)")
        }
        defer { AudioHardwareDestroyProcessTap(tapID) }

        let aggregateUID = "com.openwispr.verify.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Open Wispr Verification",
            kAudioAggregateDeviceUIDKey: aggregateUID,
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
            return .failed(reason: "AudioHardwareCreateAggregateDevice OSStatus \(aggregateStatus)")
        }
        defer { AudioHardwareDestroyAggregateDevice(aggregateID) }

        let peakBox = OSAllocatedUnfairLock<Float>(initialState: 0)
        var ioProcID: AudioDeviceIOProcID?
        let queue = DispatchQueue(label: "com.openwispr.verify.io")
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { _, inInputData, _, _, _ in
            let measuredPeak = Self.peakMagnitude(inInputData)
            if measuredPeak > 0 {
                peakBox.withLock { $0 = max($0, measuredPeak) }
            }
        }
        guard ioStatus == noErr, let ioProcID else {
            return .failed(reason: "AudioDeviceCreateIOProcIDWithBlock OSStatus \(ioStatus)")
        }
        defer {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }

        let startStatus = AudioDeviceStart(aggregateID, ioProcID)
        guard startStatus == noErr else {
            return .failed(reason: "AudioDeviceStart OSStatus \(startStatus)")
        }

        // Play the deterministic chime locally; the self-tap captures our own output.
        let chime = VerificationChime.generatePCM()
        let wav = VerificationChime.wavData(samples: chime)
        var player: AVAudioPlayer?
        do {
            let audioPlayer = try AVAudioPlayer(data: wav)
            audioPlayer.volume = 1.0
            audioPlayer.play()
            player = audioPlayer
        } catch {
            // Playback failure is reported via silent-zero below; keep tap alive briefly.
        }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if peakBox.withLock({ $0 }) > VerificationChime.silenceThreshold {
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        player?.stop()
        let peak = peakBox.withLock { $0 }
        logger.log(.onboardingStep, detail: "tapVerify peak>\(peak > VerificationChime.silenceThreshold)")
        if peak <= VerificationChime.silenceThreshold {
            return .silentZero
        }
        return .success(peakMagnitude: peak)
    }

    /// Peak magnitude across all float buffers in a CoreAudio input buffer list.
    private static func peakMagnitude(_ inputData: UnsafePointer<AudioBufferList>) -> Float {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        var result: Float = 0
        for buffer in bufferList {
            guard let data = buffer.mData else { continue }
            let floatCount = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            guard floatCount > 0 else { continue }
            let floats = data.bindMemory(to: Float.self, capacity: floatCount)
            var bufferPeak: Float = 0
            vDSP_maxmgv(floats, 1, &bufferPeak, vDSP_Length(floatCount))
            result = max(result, bufferPeak)
        }
        return result
    }

    /// Resolves the `AudioObjectID` for this process via
    /// `kAudioHardwarePropertyTranslatePIDToProcessObject`.
    public static func selfProcessObjectID() -> AudioObjectID {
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
        return status == noErr ? objectID : AudioObjectID(kAudioObjectUnknown)
    }
}
