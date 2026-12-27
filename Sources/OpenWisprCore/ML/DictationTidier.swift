import Foundation
import NaturalLanguage

/// Fixes the everyday slips in spoken English without a language model: filler words and
/// words said twice. The model then runs only for text that needs judgement, so most
/// dictations are instant and can never be answered or reworded.
enum DictationTidier {
    /// The tidied text, and whether it still needs the model.
    static func tidy(_ raw: String, dictionary: [DictionaryEntry] = []) -> (text: String, needsModel: Bool) {
        // "um" is a real word in German and Portuguese.
        guard isEnglish(raw) else { return (raw, true) }
        let text = resolveRestarts(removeRepeats(removeFillers(raw)))
        return (text, needsJudgement(text) || mayHoldMisheardTerm(text, dictionary: dictionary))
    }

    static func isEnglish(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        // Short text is hard to place, so lean towards English among the languages the speech model knows.
        recognizer.languageHints = [
            .english: 0.7, .german: 0.05, .french: 0.05, .spanish: 0.05, .italian: 0.03, .portuguese: 0.05, .dutch: 0.03, .polish: 0.02
        ]
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 1)[.english, default: 0] > 0.5
    }

    // MARK: - Rules

    private static let filler = "(?:u+m+|u+h+|uhm+|erm+)"
    /// Words that lead straight into the next one, so a pause after them is no comma.
    private static let starters = "the|a|an|to|at|in|on|of|and|but|or|so|for|with|is|are|was|it|I|we|you|he|she|they|my|our|your|this|that|if|can|will|should"

    static func removeFillers(_ text: String) -> String {
        var result = text
        // "Um, can you" and "Okay. Um, first" start with the next word, in a capital.
        result = replace("(^|[.?!…]\\s+)(?:\(filler)[,.…]*\\s+)+(\\p{L})", in: result) { $0[1] + $0[2].uppercased() }
        // "Yes, um, nothing": an answer keeps its comma.
        result = replace("\\b(yes|no|yeah|okay|well),\\s+\(filler)\\b,?", in: result) { $0[1] + "," }
        result = replace(",?\\s+\(filler)\\b,?(?=\\s)", in: result) { _ in "" }
        result = replace(",?\\s+\(filler)\\b,?(?=[.?!]|$)", in: result) { _ in "" }
        return result
    }

    static func removeRepeats(_ text: String) -> String {
        var result = text
        // "I want to I want to book" and "can you, can you send". Starting with one of these words
        // keeps "over and over and over" whole.
        result = replace("\\b((?:I|we|you|he|she|they|it|the|a|my|our|can|will|should|is|are|let's)(?:\\s+[\\p{L}']+){1,3}),?\\s+\\1\\b", in: result) { $0[1] }
        // "the the". Words that people double on purpose, such as "very very" and "had had", stay.
        result = replace("\\b(\(starters))(?:,?\\s+\\1\\b)+(?!-)", in: result) {
            $0[1].lowercased() == "that" ? $0[0] : $0[1]
        }
        // "that that" is right in "I think that that is fine" but not before these.
        result = replace("\\b(that) that(?= (?:the|a|an|my|our|your|we|you|he|she|they|I)\\b)", in: result) { $0[1] }
        return result
    }

    /// "On Monday, no, on Tuesday": the correction starts with a word that was just said, which
    /// shows where the wrong part begins. Corrections without such a word are left to the model.
    static func resolveRestarts(_ text: String) -> String {
        let phrase = "(?:no,? wait|wait,? no|sorry,? I mean|I meant?|or rather|no|sorry|wait)"
        let anchor = "to|at|in|on|for|from|with|by|the|a|an|my|our|your|his|her|their"
        // The wrong part is at most four words and stays inside one clause.
        let pattern = "([^.?!,;:]*?)\\b((\(anchor))(?: [\\p{L}\\d':]+){1,4}), \(phrase),? (?=\\3\\b)"
        return replace(pattern, in: text) { match in
            // "It is not the red one, no, the blue one" says both on purpose.
            match[1].range(of: "\\bnot\\b|n['’]t\\b", options: [.regularExpression, .caseInsensitive]) == nil ? match[1] : match[0]
        }
    }

    /// Signs that the speaker changed their mind, or that the speech model left out punctuation.
    private static let corrections = [
        "\\bno,? wait\\b", "\\bwait,? no\\b", "[,.] wait,", "\\bI mean(?:t)?,? ", "\\bor rather\\b", "\\b(?:scratch|strike) that\\b",
        "[\\p{L}\\d][,.?] (?:oh,? )?(?:no|sorry|actually)\\b", "\\bmake (?:that|it)\\b", "\\bcorrection\\b", "\\blet me rephrase\\b",
        ", (?:like|you know),"
    ].joined(separator: "|")

    static func needsJudgement(_ text: String) -> Bool {
        if text.range(of: corrections, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last, ".?!…\"”)".contains(last) else { return true }
        // A long stretch without a pause mark was probably several sentences.
        return text.split(whereSeparator: { ".,?!;:".contains($0) })
            .contains { $0.split(whereSeparator: \.isWhitespace).count > 30 }
    }

    /// True if some words sound roughly like a dictionary term that is not there yet, such as
    /// "cooper netties" for "Kubernetes". The model decides; a needless call only costs time.
    static func mayHoldMisheardTerm(_ text: String, dictionary: [DictionaryEntry]) -> Bool {
        let words = text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(Array.init)
        let known = PersonalDictionaryEngine.apply(to: text, entries: dictionary)
        return dictionary.contains { entry in
            let term = Array(entry.replacement.lowercased().filter { $0.isLetter || $0.isNumber })
            guard term.count > 4, !known.contains(entry.replacement) else { return false }
            return words.indices.contains { start in
                (1...3).contains { length in
                    guard start + length <= words.count else { return false }
                    let heard = words[start..<(start + length)].flatMap { $0 }
                    return abs(heard.count - term.count) <= term.count / 2
                        && editDistance(heard, term) * 2 <= max(heard.count, term.count)
                }
            }
        }
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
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

    /// Replaces every match with what `change` makes of its groups. Group 0 is the whole match.
    private static func replace(_ pattern: String, in text: String, _ change: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let source = text as NSString
        var result = text
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let groups = (0..<match.numberOfRanges).map {
                match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0))
            }
            result = (result as NSString).replacingCharacters(in: match.range, with: change(groups))
        }
        return result
    }
}
