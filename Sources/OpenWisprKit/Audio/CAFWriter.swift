import Foundation

/// Minimal, crash-safe 16 kHz Int16 mono `CAF` writer (REQ-009).
///
/// Every `append` updates the data-chunk size in the header and writes sample
/// bytes immediately, so a `SIGKILL` leaves a readable `.caf` chunk behind.
public final class CAFWriter {
    public static let sampleRate: Double = 16_000
    public static let channels: UInt32 = 1
    public static let bitsPerChannel: UInt32 = 16
    public static let dataSizeOffset: UInt64 = 56

    public let url: URL
    private let handle: FileHandle
    public private(set) var framesWritten: Int64 = 0

    public var bytesWritten: Int64 { framesWritten * 2 }
    public var durationMs: Int64 { Int64((Double(framesWritten) / Self.sampleRate * 1000).rounded()) }

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: url.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: url)
        try writeHeader()
    }

    deinit {
        try? handle.close()
    }

    private func writeHeader() throws {
        var header = Data()
        header.append(contentsOf: Array("caff".utf8))
        header.append(be16(1)) // version
        header.append(be16(0)) // flags

        // Audio Description chunk ("desc", 32 bytes)
        header.append(contentsOf: Array("desc".utf8))
        header.append(be64(32))
        header.append(beDouble(Self.sampleRate))
        header.append(contentsOf: Array("lpcm".utf8))
        // kLinearPCMFormatFlagIsSignedInteger (4) | kLinearPCMFormatFlagIsPacked (8)
        header.append(be32(12))
        header.append(be32(2)) // bytes per packet
        header.append(be32(1)) // frames per packet
        header.append(be32(Self.channels))
        header.append(be32(Self.bitsPerChannel))

        // Data chunk header ("data", size=4 for empty edit count) + editCount 0
        header.append(contentsOf: Array("data".utf8))
        header.append(be64(4))
        header.append(be32(0))

        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
        try handle.seekToEnd()
    }

    /// Appends mono Float32 samples (clamped to Int16 range) and updates the header.
    public func append(_ samples: [Float]) throws {
        guard !samples.isEmpty else { return }
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            var value = Int16(clamped * 32767).littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        framesWritten += Int64(samples.count)
        try updateDataSize()
    }

    public func appendInt16(_ samples: [Int16]) throws {
        guard !samples.isEmpty else { return }
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            var value = sample.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        framesWritten += Int64(samples.count)
        try updateDataSize()
    }

    private func updateDataSize() throws {
        let dataChunkSize = Int64(4 + framesWritten * 2)
        try handle.seek(toOffset: Self.dataSizeOffset)
        try handle.write(contentsOf: be64(UInt64(bitPattern: dataChunkSize)))
        try handle.seekToEnd()
    }

    /// Flushes header + sample bytes to disk (called every 5s and on stop/sleep).
    public func flush() throws {
        try updateDataSize()
        try handle.synchronize()
    }

    public func close() throws {
        try flush()
        try handle.close()
    }

    // MARK: - Reading

    /// Reads a CAF file produced by `CAFWriter` back into Float32 samples.
    public static func readSamples(from url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        return try parseSamples(from: data)
    }

    public static func parseSamples(from data: Data) throws -> [Float] {
        guard data.count >= 8 else { return [] }
        let bytes = [UInt8](data)
        func u32BE(_ offset: Int) -> UInt32 {
            (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
        }
        func i64BE(_ offset: Int) -> Int64 {
            var value: UInt64 = 0
            for index in 0..<8 { value = (value << 8) | UInt64(bytes[offset + index]) }
            return Int64(bitPattern: value)
        }
        guard u32BE(0) == 0x63616666 else { // 'caff'
            throw CAFError.invalidHeader
        }
        var offset = 8
        var samples: [Float] = []
        while offset + 12 <= bytes.count {
            let type = u32BE(offset)
            let size = i64BE(offset + 4)
            let bodyStart = offset + 12
            if type == 0x64617461 { // 'data'
                let sampleStart = bodyStart + 4 // skip edit count
                guard sampleStart <= bytes.count else { break }
                let available = bytes.count - sampleStart
                // The audio is always last. After a crash the header can say that there is less than was saved.
                let sampleCount = available / 2
                samples.reserveCapacity(samples.count + sampleCount)
                var index = 0
                while index < sampleCount {
                    let position = sampleStart + index * 2
                    let raw = UInt16(bytes[position]) | (UInt16(bytes[position + 1]) << 8)
                    samples.append(Float(Int16(bitPattern: raw)) / 32768.0)
                    index += 1
                }
                break
            } else {
                // Nothing can follow a chunk that says it is longer than the file.
                guard size >= 0, size <= Int64(bytes.count - bodyStart) else { break }
                offset = bodyStart + Int(size)
            }
        }
        return samples
    }

    // MARK: - Big-endian helpers

    private func be16(_ value: UInt16) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    private func be32(_ value: UInt32) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    private func be64(_ value: UInt64) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    private func beDouble(_ value: Double) -> Data {
        var big = value.bitPattern.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }
}

public enum CAFError: Error, Equatable, LocalizedError, Sendable {
    case invalidHeader
    case openFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHeader: return "Not a valid CAF audio chunk."
        case let .openFailed(reason): return "Could not open audio chunk: \(reason)"
        }
    }
}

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
