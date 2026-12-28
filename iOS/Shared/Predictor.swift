import Foundation

/// Which words come next, from a table of everyday English and from the person's own dictations.
struct Predictor: Sendable {
    /// What the person said before: word pairs and unusual words. Made by the app, kept on this iPhone.
    struct Learned: Codable, Sendable {
        var next: [String: [String]] = [:]
        var words: [String] = []

        init() {}
        init(texts: [String]) {
            var pairs: [String: [String: Int]] = [:], seen: [String: Int] = [:]
            for text in texts {
                for sentence in text.split(whereSeparator: { ".?!\n".contains($0) }) {
                    let list = Predictor.words(in: String(sentence))
                    for (index, word) in list.enumerated() {
                        // The first word has a capital only because of its place.
                        if index > 0 { seen[word, default: 0] += 1 }
                        pairs[index == 0 ? "^" : list[index - 1].lowercased(), default: [:]][word, default: 0] += 1
                    }
                }
            }
            func ranked(_ counts: [String: Int]) -> [String] { counts.filter { $0.value > 1 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key) }
            next = pairs.mapValues { Array(ranked($0).prefix(3)) }.filter { !$0.value.isEmpty }
            words = Array(ranked(seen).prefix(2000))
        }
    }

    private let table: Data
    private let common: [String]
    private let rank: [String: Int]
    private let learned: Learned

    /// `table` is `words.txt`: common words, a blank line, then sorted lines of context, tab, next words.
    init(table: Data, learned: Learned = Learned()) {
        let gap = table.range(of: Data("\n\n".utf8)) ?? table.endIndex..<table.endIndex
        common = String(decoding: table[..<gap.lowerBound], as: UTF8.self).split(separator: "\n").map(String.init)
        self.table = table[gap.upperBound...]
        self.learned = learned
        rank = Dictionary((common + learned.words).enumerated().map { ($1.lowercased(), $0) }, uniquingKeysWith: min)
    }

    func knows(_ word: String) -> Bool { rank[word.lowercased()] != nil }
    func rank(of word: String) -> Int { rank[word.lowercased()] ?? .max }

    /// The word being typed, which is empty right after a space.
    static func partial(_ text: String) -> String {
        String(text.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
    }

    static func words(in text: String) -> [String] {
        text.replacingOccurrences(of: "’", with: "'").split { !($0.isLetter || $0 == "'") }.map(String.init)
    }

    /// The words of the unfinished sentence before the one being typed.
    static func context(_ text: String) -> [String] {
        let done = text.dropLast(partial(text).count)
        return words(in: String(done.split(omittingEmptySubsequences: false) { ".?!\n".contains($0) }.last ?? "")).map { $0.lowercased() }
    }

    func next(after context: [String], startingWith start: String = "", count: Int) -> [String] {
        let one = context.last ?? "^"
        let two = context.isEmpty ? nil : (context.count > 1 ? context[context.count - 2] : "^") + " " + one
        var found: [String] = []
        func add(_ words: [String]) {
            for word in words where found.count < count && word.lowercased().hasPrefix(start.lowercased()) && word.count > start.count
                && !found.contains(where: { $0.lowercased() == word.lowercased() }) { found.append(word) }
        }
        add(learned.next[one] ?? [])
        if let two { add(line(two)) }
        add(line(one))
        if !start.isEmpty { add(learned.words) }
        add(common)
        return found
    }

    /// Binary search, so the table never has to be unpacked into the little memory a keyboard has.
    private func line(_ context: String) -> [String] {
        let wanted = Array(context.utf8)
        var low = table.startIndex, high = table.endIndex
        while low < high {
            let middle = low + (high - low) / 2
            let start = (table[low..<middle].lastIndex(of: 10) ?? low - 1) + 1
            let end = table[middle...].firstIndex(of: 10) ?? table.endIndex
            let line = table[start..<end]
            guard let tab = line.firstIndex(of: 9) else { return [] }
            let key = line[..<tab]
            if key.elementsEqual(wanted) { return String(decoding: line[(tab + 1)...], as: UTF8.self).split(separator: " ").map(String.init) }
            if key.lexicographicallyPrecedes(wanted) { low = end + 1 } else { high = start }
        }
        return []
    }
}
