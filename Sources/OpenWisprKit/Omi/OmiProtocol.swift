import AVFoundation

/// Wire formats of the Omi pendant's live audio, taken from BasedHardware/omi firmware 3.0.21:
/// `firmware/omi/src/lib/core/transport.c` and `config.h`.
///
/// OpenWispr only listens. The pendant's stored recordings are not touched: there is no
/// command for them here, and the transport cannot write a characteristic.
public enum OmiProtocol {
    public static let audioService = "19B10000-E8F2-537E-4F6C-D104768A1214"
    public static let audioData = "19B10001-E8F2-537E-4F6C-D104768A1214"
    public static let audioCodec = "19B10002-E8F2-537E-4F6C-D104768A1214"
    public static let batteryService = "180F"
    public static let batteryLevel = "2A19"
    public static let deviceInfoService = "180A"
    public static let firmwareRevision = "2A26"

    /// Opus, 16 kHz mono, 320 samples (20 ms) a frame.
    public static let opusCodecID: UInt8 = 21
    public static let samplesPerFrame = 320
}

/// Joins live audio notifications (`[packet id, little-endian][fragment index][bytes]`)
/// back into Opus frames and counts the frames that never arrived.
///
/// The pendant numbers notifications, not frames: one number for each, and the fragment index
/// starts at 0 with every frame (`push_to_gatt`).
public struct OmiFrameAssembler {
    public struct Frame: Equatable {
        public var opus: Data
        /// Frames lost since the previous one.
        public var missing: Int
    }

    private var lastID: UInt16?
    private var lastIndex: UInt8 = 0
    private var building: Data?
    private var firstID: UInt16 = 0
    private var fragments = 0
    private var lastLength = 0
    /// Every fragment but the last of a frame is as long as the connection allows.
    private var longest = 0
    private var fragmented = false
    /// The number after the last frame given out, and how many notifications that frame took.
    private var end: UInt16?
    private var perFrame = 1

    public init() {}

    /// Returns the frame that this notification completes, which is the one before it.
    /// A repeated or late notification is ignored.
    public mutating func append(_ packet: Data) -> Frame? {
        let bytes = [UInt8](packet)
        guard bytes.count > 3 else { return nil }
        let id = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
        let index = bytes[2]
        let step = lastID.map { id &- $0 } ?? 1
        guard step != 0, step <= 0x8000 else { return nil }
        lastID = id
        longest = max(longest, bytes.count - 3)
        if index != 0 { fragmented = true }

        var finished: Frame?
        if index == 0 {
            finished = take(mayBeCut: step != 1)
            (building, firstID, fragments) = (Data(bytes.dropFirst(3)), id, 1)
        } else if step == 1, index == lastIndex &+ 1, building != nil {
            building?.append(contentsOf: bytes.dropFirst(3))
            fragments += 1
        } else if index < step {
            // The start of a new frame was lost, so the frame before it is finished.
            finished = take(mayBeCut: step != UInt16(index) + 1)
            building = nil
        } else {
            building = nil // a fragment is missing, so the frame is unusable
        }
        (lastIndex, lastLength) = (index, bytes.count - 3)
        return finished
    }

    /// The last frame, when nothing more is coming and it is known to be whole.
    public mutating func flush() -> Frame? {
        take(mayBeCut: true)
    }

    /// A frame whose end may be missing is given up: a cut frame is never decoded.
    private mutating func take(mayBeCut: Bool) -> Frame? {
        guard let opus = building else { return nil }
        building = nil
        if mayBeCut, fragmented, lastLength >= longest { return nil }
        let lost = end.map { Int(firstID &- $0) } ?? 0
        // Frames vary in size. The larger neighbour keeps one lost frame from counting as two.
        let each = max(perFrame, fragments)
        let frame = Frame(opus: opus, missing: (lost + each - 1) / each)
        (end, perFrame) = (firstID &+ UInt16(truncatingIfNeeded: fragments), fragments)
        return frame
    }
}

/// Decodes the pendant's Opus frames with Apple's decoder into 16 kHz mono samples.
public final class OmiOpusDecoder {
    private let converter: AVAudioConverter
    private let input: AVAudioFormat
    private let output: AVAudioFormat

    public init?() {
        var description = AudioStreamBasicDescription(
            mSampleRate: 16_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(OmiProtocol.samplesPerFrame), mBytesPerFrame: 0,
            mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0
        )
        guard let input = AVAudioFormat(streamDescription: &description),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        self.converter = converter
        self.input = input
        self.output = output
    }

    /// Returns exactly one frame of samples, or nil when the frame cannot be decoded.
    public func decode(_ frame: Data) -> [Float]? {
        var samples = [Float](repeating: 0, count: OmiProtocol.samplesPerFrame)
        guard !frame.isEmpty,
              let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(samples.count))
        else { return nil }
        let packet = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: frame.count)
        frame.withUnsafeBytes { packet.data.copyMemory(from: $0.baseAddress!, byteCount: frame.count) }
        packet.byteLength = UInt32(frame.count)
        packet.packetCount = 1
        packet.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(frame.count)
        )
        let source = OneShot(packet)
        var error: NSError?
        _ = converter.convert(to: pcm, error: &error) { _, status in
            let next = source.take()
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard error == nil, pcm.frameLength > 0, let channel = pcm.floatChannelData?[0] else {
            converter.reset()
            return nil
        }
        for index in 0..<min(samples.count, Int(pcm.frameLength)) { samples[index] = channel[index] }
        return samples
    }

    private final class OneShot: @unchecked Sendable {
        private var buffer: AVAudioBuffer?
        init(_ buffer: AVAudioBuffer) { self.buffer = buffer }
        func take() -> AVAudioBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }
}
