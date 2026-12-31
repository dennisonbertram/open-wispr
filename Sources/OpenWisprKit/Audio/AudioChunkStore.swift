import Foundation

/// Rotates per-channel 16 kHz CAF chunks every `rotationMs` (5 s) so completed
/// chunks are always durable and readable after a crash (REQ-009).
public final class AudioChunkStore: @unchecked Sendable {
    public let directory: URL
    public let rotationMs: Int64
    private var writers: [TurnChannel: CAFWriter] = [:]
    private var chunkNumbers: [TurnChannel: Int] = [.you: 0, .remote: 0]
    private var chunkStartMs: [TurnChannel: Int64] = [:]

    public init(directory: URL, rotationMs: Int64 = 5000) throws {
        self.directory = directory
        self.rotationMs = rotationMs
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Resume support: continue numbering after the highest existing chunk per channel.
        for channel in [TurnChannel.you, TurnChannel.remote] {
            let maxNumber = Self.chunkFiles(in: directory, channel: channel)
                .compactMap { url -> Int? in
                    let name = url.deletingPathExtension().lastPathComponent
                    let parts = name.split(separator: "-")
                    return parts.count == 2 ? Int(parts[1]) : nil
                }
                .max() ?? 0
            chunkNumbers[channel] = maxNumber
        }
    }

    public static func filePrefix(for channel: TurnChannel) -> String {
        switch channel {
        case .you: return "you"
        case .remote: return "remote"
        case .pause: return "pause"
        }
    }

    public static func chunkFiles(in directory: URL, channel: TurnChannel) -> [URL] {
        let prefix = filePrefix(for: channel) + "-"
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "caf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Appends samples to a channel, rotating to a new chunk when `rotationMs` elapsed.
    public func append(_ samples: [Float], channel: TurnChannel, atMs: Int64) throws {
        guard !samples.isEmpty else { return }
        if let start = chunkStartMs[channel], atMs - start >= rotationMs {
            try closeWriter(channel)
        }
        let writer = try writerForAppend(channel: channel, atMs: atMs)
        try writer.append(samples)
    }

    /// Closes the current chunk if the rotation interval elapsed (even without new audio).
    @discardableResult
    public func rotateIfNeeded(channel: TurnChannel, atMs: Int64) throws -> Bool {
        guard let start = chunkStartMs[channel], atMs - start >= rotationMs else { return false }
        guard writers[channel] != nil else { return false }
        try closeWriter(channel)
        return true
    }

    private func writerForAppend(channel: TurnChannel, atMs: Int64) throws -> CAFWriter {
        if let writer = writers[channel] { return writer }
        let nextNumber = (chunkNumbers[channel] ?? 0) + 1
        let name = String(format: "%@-%05d.caf", Self.filePrefix(for: channel), nextNumber)
        let url = directory.appendingPathComponent(name)
        let writer = try CAFWriter(url: url)
        writers[channel] = writer
        chunkNumbers[channel] = nextNumber
        chunkStartMs[channel] = atMs
        return writer
    }

    private func closeWriter(_ channel: TurnChannel) throws {
        guard let writer = writers.removeValue(forKey: channel) else { return }
        try writer.close()
        chunkStartMs[channel] = nil
    }

    /// Flushes headers + fsyncs open chunks without closing them.
    public func flushOpenChunks() throws {
        for writer in writers.values {
            try writer.flush()
        }
    }

    public func closeAll() throws {
        for channel in Array(writers.keys) {
            try closeWriter(channel)
        }
    }

    public var openChunkCount: Int { writers.count }

    public func chunkFiles(for channel: TurnChannel) -> [URL] {
        Self.chunkFiles(in: directory, channel: channel)
    }

    public func readSamples(channel: TurnChannel) -> [Float] {
        Self.readSamples(in: directory, channel: channel)
    }

    /// A damaged file becomes silence of its length, so that the rest stays readable and in its place.
    public static func readSamples(in directory: URL, channel: TurnChannel) -> [Float] {
        var samples: [Float] = []
        for file in chunkFiles(in: directory, channel: channel) {
            samples += readChunk(file)
        }
        return samples
    }

    static func readChunk(_ file: URL) -> [Float] {
        let frames = frameCount(of: file)
        if let read = try? CAFWriter.readSamples(from: file), read.count == frames { return read }
        return [Float](repeating: 0, count: frames)
    }

    /// From the size of the file, so that a long meeting is measured at once and a damaged file counts too.
    private static func frameCount(of file: URL) -> Int {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        return max(0, bytes - 68) / 2
    }

    public func totalFrames(for channel: TurnChannel) -> Int64 {
        chunkFiles(for: channel).reduce(0) { $0 + Int64(Self.frameCount(of: $1)) }
    }

    public func durationMs(for channel: TurnChannel) -> Int64 {
        Int64((Double(totalFrames(for: channel)) / CAFWriter.sampleRate * 1000).rounded())
    }
}
