@preconcurrency import AVFoundation

/// Receives microphone buffers on the audio thread and keeps 16 kHz mono samples only while asked to.
final class AudioTap: @unchecked Sendable {
    static let sampleRate = 16_000.0
    static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

    private let lock = NSLock()
    private var samples: [Float]?
    private var recent = [Float](repeating: 0, count: SharedSession.levelCount)
    private var converter: AVAudioConverter?
    private var forward: (@Sendable ([Float]) -> Void)?

    /// With `forward`, audio is passed on as it arrives and not kept here. A meeting can last hours.
    func begin(forward: (@Sendable ([Float]) -> Void)? = nil) {
        lock.withLock { samples = []; recent = recent.map { _ in 0 }; self.forward = forward }
        #if targetEnvironment(simulator)
        playFile()
        #endif
    }

    #if targetEnvironment(simulator)
    /// The simulator can hear `Documents/microphone.wav` instead of the Mac's microphone.
    private var isPlaying = false
    private func playFile() {
        guard let file = try? AVAudioFile(forReading: .documentsDirectory.appending(path: "microphone.wav")) else { return }
        isPlaying = true
        Task.detached { [self] in
            while let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048),
                  (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, lock.withLock({ samples != nil }) {
                add(buffer)
                try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / buffer.format.sampleRate))
            }
        }
    }
    #endif

    /// Returns what was heard since `begin`, and stops keeping audio.
    func finish() -> [Float] { lock.withLock { defer { samples = nil; forward = nil }; return samples ?? [] } }

    /// The samples after the first `count`, so they can be saved while the person is still speaking.
    func samples(after count: Int) -> [Float] { lock.withLock { Array((samples ?? []).dropFirst(count)) } }

    var levels: [Float] { lock.withLock { recent } }
    var seconds: Double { lock.withLock { Double(samples?.count ?? 0) / Self.sampleRate } }

    /// Outside any actor, because the closure runs on the audio thread.
    nonisolated func install(on node: AVAudioInputNode) {
        node.installTap(onBus: 0, bufferSize: 2048, format: node.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            self?.receive(buffer)
        }
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        #if targetEnvironment(simulator)
        if isPlaying { return }
        #endif
        add(buffer)
    }

    private func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard samples != nil else { return }
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: Self.format) }
        guard let converter, let output = AVAudioPCMBuffer(
            pcmFormat: Self.format,
            frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * Self.sampleRate / buffer.format.sampleRate) + 32
        ) else { return }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
        converter.convert(to: output, error: nil) { _, status in
            status.pointee = pending == nil ? .noDataNow : .haveData
            defer { pending = nil }
            return pending
        }
        guard let data = output.floatChannelData, output.frameLength > 0 else { return }
        let new = UnsafeBufferPointer(start: data[0], count: Int(output.frameLength))
        if let forward { forward(Array(new)) } else { samples?.append(contentsOf: new) }
        let power = (new.reduce(0) { $0 + $1 * $1 } / Float(new.count)).squareRoot()
        // -50 dB is silence in a quiet room, -10 dB is loud speech close to the phone.
        recent.removeFirst()
        recent.append(max(0, min(1, (20 * log10(max(power, 1e-6)) + 50) / 40)))
    }
}
