import XCTest
@testable import OpenWisprCore

/// Regression tests for the meeting audio streaming resampler: fractional source
/// positions must carry across callbacks so many small callbacks at a non-integer
/// ratio do not lose sub-sample remainders and drift over a long meeting, and no
/// duplicate or discontinuous samples may appear at callback boundaries.
final class MeetingResampleTests: XCTestCase {
    private func stream(
        _ samples: [Float],
        inputRate: Double,
        chunkSizes: [Int]
    ) -> [Float] {
        var resampler = StreamingResampler(inputRate: inputRate)
        var output: [Float] = []
        var index = 0
        var chunkIndex = 0
        while index < samples.count {
            let size = max(1, chunkSizes[chunkIndex % chunkSizes.count])
            let end = min(samples.count, index + size)
            output.append(contentsOf: resampler.process(Array(samples[index..<end])))
            index = end
            chunkIndex += 1
        }
        return output
    }

    func testManySmallCallbacksAt44100To16000HaveNoDriftAndAreContinuous() {
        let inputRate = 44_100.0
        let totalInput = 44_100 * 30 // 30 s meeting at 44.1 kHz
        // Strictly increasing ramp: every output sample must increase by exactly one
        // resampled step, so a dropped remainder or duplicated boundary sample is
        // immediately visible as a delta anomaly.
        let input = (0..<totalInput).map { Float($0) / Float(totalInput) }
        let chunkSizes = [137, 512, 480, 1, 1024, 64] // odd, tiny, and typical callback sizes
        let output = stream(input, inputRate: inputRate, chunkSizes: chunkSizes)

        let expectedCount = Double(totalInput) * 16_000.0 / inputRate
        XCTAssertLessThanOrEqual(
            abs(Double(output.count) - expectedCount),
            2.0,
            "30 s of 44.1 kHz audio must yield \(expectedCount) ± 2 output samples, got \(output.count)"
        )

        let expectedStep = Float(inputRate / 16_000.0) / Float(totalInput)
        var maxDeviation: Float = 0
        for index in 1..<output.count {
            let delta = output[index] - output[index - 1]
            XCTAssertGreaterThan(delta, 0, "duplicate or reversed sample at output index \(index)")
            maxDeviation = max(maxDeviation, abs(delta - expectedStep))
        }
        XCTAssertLessThan(
            maxDeviation,
            expectedStep * 0.1,
            "discontinuity at a callback boundary: max step deviation \(maxDeviation), expected step \(expectedStep)"
        )
    }

    func testManySmallCallbacksAt44100To16000MatchOneShotPrefix() {
        let inputRate = 44_100.0
        let totalInput = 44_100 * 10
        let input = (0..<totalInput).map { index in
            Float(sin(2.0 * Double.pi * 440.0 * Double(index) / inputRate)) * 0.5
        }
        let chunkSizes = [441, 173, 512, 64, 1024]
        let streamed = stream(input, inputRate: inputRate, chunkSizes: chunkSizes)
        var oneShotResampler = StreamingResampler(inputRate: inputRate)
        let oneShot = oneShotResampler.process(input)

        let expectedCount = Double(totalInput) * 16_000.0 / inputRate
        XCTAssertLessThanOrEqual(abs(Double(streamed.count) - expectedCount), 2.0)

        let shared = min(streamed.count, oneShot.count)
        XCTAssertGreaterThan(shared, Int(expectedCount) - 3)
        for index in 0..<shared {
            XCTAssertEqual(
                streamed[index],
                oneShot[index],
                accuracy: 1e-5,
                "streamed output diverged from one-shot resample at frame \(index)"
            )
        }

        // 440 Hz sine at 16 kHz: consecutive samples never repeat and never jump.
        let maxSineStep = Float(0.5 * 2.0 * Double.pi * 440.0 / 16_000.0) * 1.05
        for index in 1..<streamed.count {
            let delta = streamed[index] - streamed[index - 1]
            XCTAssertNotEqual(streamed[index], streamed[index - 1], "duplicate sample at \(index)")
            XCTAssertLessThanOrEqual(abs(delta), maxSineStep, "jump/discontinuity at \(index)")
        }
    }

    func testManySmallCallbacksAt48000To16000ProduceExactFrameCount() {
        let inputRate = 48_000.0
        let totalInput = 48_000 * 20 // 20 s at 48 kHz
        let input = (0..<totalInput).map { Float($0) / Float(totalInput) }
        // 441 is not a multiple of the 3x decimation ratio, so every callback lands
        // on a different fractional phase.
        let output = stream(input, inputRate: inputRate, chunkSizes: [441, 480, 511])

        XCTAssertLessThanOrEqual(abs(output.count - 16_000 * 20), 1, "48 kHz → 16 kHz must yield 320000 ± 1 frames, got \(output.count)")

        let expectedStep = Float(3.0) / Float(totalInput)
        var maxDeviation: Float = 0
        for index in 1..<output.count {
            let delta = output[index] - output[index - 1]
            XCTAssertGreaterThan(delta, 0, "duplicate or reversed sample at output index \(index)")
            maxDeviation = max(maxDeviation, abs(delta - expectedStep))
        }
        XCTAssertLessThan(maxDeviation, expectedStep * 0.1)

        // A single non-integer multiple chunk still matches the full-frame count.
        let oneShot = ProcessTapCapture.resampleTo16k(input, inputRate: inputRate)
        XCTAssertEqual(oneShot.count, output.count)
    }

    func testOneSampleCallbacksAt44100To16000StayContinuous() {
        let inputRate = 44_100.0
        let totalInput = 4_410 // 100 ms, split into 4410 one-sample callbacks
        let input = (0..<totalInput).map { Float($0) / Float(totalInput) }
        let output = stream(input, inputRate: inputRate, chunkSizes: [1])

        let expectedCount = Double(totalInput) * 16_000.0 / inputRate
        XCTAssertLessThanOrEqual(abs(Double(output.count) - expectedCount), 2.0)

        let expectedStep = Float(inputRate / 16_000.0) / Float(totalInput)
        for index in 1..<output.count {
            let delta = output[index] - output[index - 1]
            XCTAssertGreaterThan(delta, 0, "duplicate or reversed sample at \(index)")
            XCTAssertEqual(delta, expectedStep, accuracy: expectedStep * 0.1, "boundary artifact at \(index)")
        }
    }

    func testEmptyChunksAndPassthroughDoNotDisturbState() {
        var resampler = StreamingResampler(inputRate: 44_100.0)
        let input = (0..<4410).map { Float($0) / 4410.0 }
        var streamed: [Float] = []
        var index = 0
        while index < input.count {
            // Interleave empty callbacks between tiny real ones.
            XCTAssertTrue(resampler.process([]).isEmpty)
            streamed.append(contentsOf: resampler.process(Array(input[index..<min(input.count, index + 97)])))
            index += 97
        }
        XCTAssertLessThanOrEqual(abs(Double(streamed.count) - 1600.0), 2.0)

        // 16 kHz input passes through byte-for-byte.
        var passthrough = StreamingResampler(inputRate: 16_000.0)
        XCTAssertEqual(passthrough.process([0.1, 0.2]), [0.1, 0.2])
        XCTAssertTrue(passthrough.process([]).isEmpty)

        // Reset restarts the fractional phase at zero.
        var resetResampler = StreamingResampler(inputRate: 48_000.0)
        let first = resetResampler.process([Float](repeating: 0.25, count: 10))
        resetResampler.reset()
        let afterReset = resetResampler.process([Float](repeating: 0.25, count: 6))
        XCTAssertEqual(first.count, 4) // positions 0, 3, 6, 9
        XCTAssertEqual(afterReset.count, 2) // positions 0, 3 after reset
    }
}
