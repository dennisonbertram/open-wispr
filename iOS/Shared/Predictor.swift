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
    /// Every word in small letters, for comparing with a mistyped one.
    private let spellings: [[UInt8]]

    /// `table` is `words.txt`: common words, a blank line, then sorted lines of context, tab, next words.
    init(table: Data, learned: Learned = Learned()) {
        let gap = table.range(of: Data("\n\n".utf8)) ?? table.endIndex..<table.endIndex
        common = String(decoding: table[..<gap.lowerBound], as: UTF8.self).split(separator: "\n").map(String.init)
        self.table = table[gap.upperBound...]
        self.learned = learned
        rank = Dictionary((common + learned.words).enumerated().map { ($1.lowercased(), $0) }, uniquingKeysWith: min)
        spellings = (common + learned.words).map { Array($0.lowercased().utf8) }
    }

    /// True for the person's own words, which stay as they are.
    func isOwn(_ word: String) -> Bool { rank[word.lowercased()].map { $0 >= common.count } ?? false }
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
        var found: [String] = []
        func add(_ words: [String]) {
            for word in words where found.count < count && word.lowercased().hasPrefix(start.lowercased()) && word.count > start.count
                && !found.contains(where: { $0.lowercased() == word.lowercased() }) { found.append(word) }
        }
        add(expected(after: context))
        if !start.isEmpty { add(learned.words) }
        add(common)
        return found
    }

    // MARK: Correcting

    /// The word that was probably meant: near on the keyboard, common, and fitting after the words before it.
    /// `namesOnly` is for a word with a capital in the middle of a sentence.
    func correction(of word: String, after context: [String], namesOnly: Bool = false) -> String? {
        let typed = Array(word.lowercased().utf8)
        guard typed.count > 1, typed.count < 25 else { return nil }
        // Unknown names look like slips of other names, so those need the smallest slip, as do short words.
        let limit: Float = namesOnly ? 0.8 : typed.count < 3 ? 0.7 : typed.count < 4 ? 1.1 : typed.count < 7 ? 1.7 : 2.6
        let fitting = Set(expected(after: context).map { $0.lowercased() })
        var best: (word: String, score: Float)?
        for (index, spelling) in spellings.enumerated() where abs(spelling.count - typed.count) <= 2 {
            let slips = Self.slips(typed, spelling, limit: limit)
            guard slips <= limit else { continue }
            let own = index >= common.count
            let name = own ? learned.words[index - common.count] : common[index]
            let isName = name.first?.isUppercase == true
            if namesOnly && !isName || isName && !own && slips > 1 { continue } // Never one name for another.
            var score = slips * 3.2 + log(Float(own ? 1500 : index) + 30) * 0.55
            if fitting.contains(name.lowercased()) { score -= 1.6 }
            // A far or rare word is only a guess. What was typed may be a name.
            if score < 9.2, score < best?.score ?? .infinity { best = (name, score) }
        }
        // A missing space, only between two words that belong together.
        if !namesOnly, typed.count > 3 || word.lowercased() == "alot" {
            let letters = word.lowercased()
            for cut in letters.indices.dropFirst() {
                let first = String(letters[..<cut]), second = String(letters[cut...])
                guard rank(of: first) < 300, rank(of: second) < 3000, second.count > 1, line(first).contains(second) else { continue }
                let score = 3.4 + log(Float(rank(of: first) + rank(of: second)) + 30) * 0.55
                if score < best?.score ?? .infinity { best = (first + " " + second, score) }
            }
        }
        return best?.word
    }

    private func expected(after context: [String]) -> [String] {
        let one = context.last ?? "^"
        let two = context.isEmpty ? nil : (context.count > 1 ? context[context.count - 2] : "^") + " " + one
        return (learned.next[one] ?? []) + (two.map(line) ?? []) + line(one)
    }

    private static let keys: [(x: Float, y: Float)] = {
        var places = [(x: Float, y: Float)](repeating: (99, 99), count: 256)
        for (y, row) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            for (x, key) in row.utf8.enumerated() { places[Int(key)] = (Float(x) + [0, 0.5, 1.5][y], Float(y)) }
        }
        return places
    }()

    private static func areNear(_ a: UInt8, _ b: UInt8) -> Bool {
        let a = keys[Int(a)], b = keys[Int(b)]
        return abs(a.x - b.x) <= 1 && abs(a.y - b.y) <= 1 && a.x < 90
    }

    /// How far `typed` is from `word`. A neighbouring key, swapped letters or a doubled one cost less than other slips.
    static func slips(_ typed: [UInt8], _ word: [UInt8], limit: Float) -> Float {
        let apostrophe = UInt8(ascii: "'")
        let width = word.count + 1
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: width * 3) { rows in
            var older = 0, old = width, new = width * 2
            rows[old] = 0
            for j in 1..<width { rows[old + j] = rows[old + j - 1] + (word[j - 1] == apostrophe ? 0.2 : j == 1 ? 1.4 : 1) }
            for i in 1...typed.count {
                let letter = typed[i - 1]
                rows[new] = rows[old] + 1.2
                var lowest = rows[new]
                for j in 1..<width {
                    let wanted = word[j - 1]
                    let wrong: Float = letter == wanted ? 0 : areNear(letter, wanted) ? 0.75 : i == 1 ? 2 : 1.3
                    let extra: Float = i > 1 && typed[i - 2] == letter ? 0.5 : areNear(letter, wanted) || i > 1 && areNear(letter, typed[i - 2]) ? 0.9 : 1.2
                    let missing: Float = wanted == apostrophe ? 0.2 : j > 1 && word[j - 2] == wanted ? 0.5 : j == 1 ? 1.4 : 1
                    var cost = min(rows[old + j - 1] + wrong, rows[old + j] + extra, rows[new + j - 1] + missing)
                    if i > 1, j > 1, letter == word[j - 2], typed[i - 2] == wanted, letter != wanted { cost = min(cost, rows[older + j - 2] + 0.7) }
                    rows[new + j] = cost
                    lowest = min(lowest, cost)
                }
                if lowest > limit + 0.7 { return .infinity }
                (older, old, new) = (old, new, older)
            }
            return rows[old + width - 1]
        }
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
