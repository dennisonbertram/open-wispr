import AVFoundation
import Foundation
import OpenWisprCore

// Speaks Bench/cases.tsv with Mac voices, runs the audio through the app's real dictation code, and
// scores the words and the time. Tune on the "dev" lines; use "held-out" only to confirm a change.
//
//   Scripts/bench.sh [dev|held-out|all] [raw|clean] [-v]
//
// "raw" skips the cleanup model. "-v" lists every wrong answer.

struct Case {
    let set, kind, spoken: String
    let accepted: [String]
    let dictionary: [DictionaryEntry]
}

func loadCases(_ path: String) throws -> [Case] {
    try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").dropFirst().map { line in
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        return Case(set: f[0], kind: f[1], spoken: f[2], accepted: f[3].components(separatedBy: "||"),
                    dictionary: f[4].split(separator: ";").map { term in
                        let pair = term.components(separatedBy: "->")
                        return DictionaryEntry(misspelling: pair.count == 2 ? pair[0] : "", replacement: pair.last!, updatedAt: 0)
                    })
    }
}

/// 16 kHz mono audio of `text`, kept in `cache` between runs.
func speak(_ text: String, voice: String, cache: URL, index: Int) throws -> [Float] {
    let url = cache.appendingPathComponent("\(index)-\(voice)-\(text.utf8.reduce(5381) { ($0 &* 33) &+ Int($1) }).wav")
    // `say` sometimes hangs, so give it ten seconds and try again.
    var attempts = 0
    while (try? AVAudioFile(forReading: url).length) ?? 0 == 0 {
        try? FileManager.default.removeItem(at: url)
        attempts += 1
        guard attempts <= 5 else { fatalError("say cannot speak with the voice \(voice)") }
        let partial = cache.appendingPathComponent("partial.wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "--data-format=LEF32@16000", "-o", partial.path, text]
        try say.run()
        let deadline = Date().addingTimeInterval(10)
        while say.isRunning, Date() < deadline { usleep(20_000) }
        if say.isRunning { say.terminate(); say.waitUntilExit() } else if say.terminationStatus == 0 {
            try FileManager.default.moveItem(at: partial, to: url)
        }
    }
    let file = try AVAudioFile(forReading: url)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

let numbers = ["one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8",
               "nine": "9", "ten": "10", "eleven": "11", "twelve": "12", "twenty": "20", "forty": "40", "fifty": "50"]

/// Lowercase words without punctuation. "Three thirty" and "3:30" count as the same.
func words(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "$", with: "")
        .replacingOccurrences(of: "o'clock", with: "").replacingOccurrences(of: "dollars", with: "")
        .replacingOccurrences(of: ":00", with: "").replacingOccurrences(of: "thirty", with: "30")
        .split { !($0.isLetter || $0.isNumber || $0 == "'") }.map { numbers[String($0)] ?? String($0) }
}

/// Fewest word insertions, deletions and replacements that turn `a` into `b`.
func distance(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for (i, x) in a.enumerated() {
        var previous = row[0]
        row[0] = i + 1
        for (j, y) in b.enumerated() {
            let cost = min(previous + (x == y ? 0 : 1), row[j] + 1, row[j + 1] + 1)
            previous = row[j + 1]
            row[j + 1] = cost
        }
    }
    return row[b.count]
}

func percent(_ part: Int, _ whole: Int) -> String { String(format: "%.1f%%", 100 * Double(part) / Double(max(1, whole))) }

let arguments = CommandLine.arguments.dropFirst()
if arguments.first == "summaries" {
    try await benchSummaries(Array(arguments.dropFirst()))
    exit(0)
}
let set = arguments.first { ["dev", "held-out", "blind", "blind2", "all"].contains($0) } ?? "dev"
let rawOnly = arguments.contains("raw")
let cases = try loadCases("Bench/cases.tsv").enumerated().filter { set == "all" || $0.element.set == set }
let voices = ["Samantha", "Daniel", "Karen", "Moira", "Rishi"]
let cache = URL(fileURLWithPath: ".build/bench-audio")
try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

let models = DatabaseManager.defaultDataDirectory().appendingPathComponent("models")
let transcriber = FluidAudioParakeetTranscriber(modelsRoot: models)
let cleaner = MLXQwenCleaner(modelDirectory: MLXQwenCleaner.modelDirectory(modelsRoot: models))
await DictationPipeline(transcriber: transcriber, cleaner: cleaner).prepare(rawOnly: rawOnly)

var kinds: [String: (right: Int, total: Int)] = [:]
var errors = 0, wordCount = 0, right = 0, punctuated = 0, milliseconds: [Double] = []
for (index, item) in cases {
    let samples = try speak(item.spoken, voice: voices[index % voices.count], cache: cache, index: index)
    let entries = item.dictionary
    let pipeline = DictationPipeline(transcriber: transcriber, cleaner: cleaner, dictionaryProvider: { entries })
    let start = ContinuousClock.now
    let result = try await pipeline.process(samples: samples, rawOnly: rawOnly)
    let time = start.duration(to: .now) / .milliseconds(1)
    milliseconds.append(time)

    let best = item.accepted.map { (distance(words(result.cleanedText), words($0)), $0) }.min { $0.0 < $1.0 }!
    // A dictionary word must also have the exact spelling.
    let spelled = item.dictionary.allSatisfy { result.cleanedText.contains($0.replacement) }
    let isRight = best.0 == 0 && spelled
    errors += best.0
    wordCount += words(best.1).count
    right += isRight ? 1 : 0
    punctuated += item.accepted.contains(result.cleanedText) ? 1 : 0
    kinds[item.kind, default: (0, 0)].right += isRight ? 1 : 0
    kinds[item.kind, default: (0, 0)].total += 1
    if !isRight, arguments.contains("-v") {
        print("✗ \(item.kind) \(Int(time)) ms\n    heard  \(result.rawText)\n    wrote  \(result.cleanedText)\n    wanted \(best.1)")
    }
}
milliseconds.sort()
print("\(set) \(rawOnly ? "raw" : "clean"): \(right)/\(cases.count) right, word errors \(percent(errors, wordCount)), exact punctuation \(punctuated)/\(cases.count)")
print("time: median \(Int(milliseconds[milliseconds.count / 2])) ms, slowest tenth \(Int(milliseconds[milliseconds.count * 9 / 10])) ms")
print(kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.right)/\($0.value.total)" }.joined(separator: ", "))
