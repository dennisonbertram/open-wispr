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
