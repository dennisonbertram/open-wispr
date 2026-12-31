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
    /// Every word in small letters, for comparing with a mistyped one. In alphabetical order, so that words with
    /// the same start are compared once: `shared` letters are the same as in the word before.
    private let spellings: [(letters: [UInt8], index: Int, shared: Int)]

    /// `table` is `words.txt`: common words, a blank line, then sorted lines of context, tab, next words.
    init(table: Data, learned: Learned = Learned()) {
        let gap = table.range(of: Data("\n\n".utf8)) ?? table.endIndex..<table.endIndex
        common = String(decoding: table[..<gap.lowerBound], as: UTF8.self).split(separator: "\n").map(String.init)
        self.table = table[gap.upperBound...]
        self.learned = learned
        rank = Dictionary((common + learned.words).enumerated().map { ($1.lowercased(), $0) }, uniquingKeysWith: min)
        var sorted: [(letters: [UInt8], index: Int, shared: Int)] = []
        for (index, word) in (common + learned.words).enumerated() { sorted.append((Array(word.lowercased().utf8), index, 0)) }
        sorted.sort { $0.letters == $1.letters ? $0.index < $1.index : $0.letters.lexicographicallyPrecedes($1.letters) }
        for place in sorted.indices.dropFirst() {
            sorted[place].shared = zip(sorted[place].letters, sorted[place - 1].letters).prefix { $0 == $1 }.count
        }
        spellings = sorted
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

    /// Where a finger came down, counted in keys: Q is at 0, 0 and A at 0.5, 1.
    struct Tap: Codable, Sendable {
        var x: Float, y: Float
        /// The middle of a letter's key.
        init?(_ letter: Character) {
            guard let byte = letter.lowercased().utf8.first, Predictor.keys[Int(byte)].x < 90 else { return nil }
            (x, y) = Predictor.keys[Int(byte)]
        }
        init(x: Float, y: Float) { (self.x, self.y) = (x, y) }
    }

    struct Guess: Sendable {
        var word: String
        /// Lower is better.
        var score: Float
        /// False if the person has yet to type the end of it.
        var isWhole: Bool
    }

    /// The words that were probably meant, best first: near on the keyboard, common, and fitting after the words before them.
    /// `taps` has one place for each letter of `word`. `namesOnly` is for a word with a capital in the middle of a sentence.
    func guesses(for word: String, taps: [Tap?]? = nil, after context: [String], namesOnly: Bool = false) -> [Guess] {
        let lower = word.lowercased(), typed = Array(lower.utf8)
        guard typed.count > 1, typed.count < 25 else { return [] }
        let taps = taps?.count == typed.count ? taps : nil
        var found = matches(typed, Self.costs(typed, taps), after: context, namesOnly: namesOnly)
        if !namesOnly, typed.count > 3 || lower == "alot" { found += splits(typed, taps) }
        return found.sorted { $0.score < $1.score }
    }

    /// The word for the next space to put in. Nil if what was typed is as likely.
    /// `isKnown` is for a correctly spelled word. It gives way only if each changed letter was tapped near the edge of the
    /// other key, and the other word is much more likely.
    func correction(of word: String, taps: [Tap?]? = nil, among guesses: [Guess], after context: [String], isKnown: Bool = false) -> String? {
        let lower = word.lowercased()
        guard let best = guesses.first(where: \.isWhole), best.word != word else { return nil }
        // A far or rare word is only a guess. What was typed may be a name.
        guard isKnown else { return best.score < 9.2 ? best.word : nil }
        let typed = Array(lower.utf8), other = Array(best.word.lowercased().utf8)
        guard typed != other, typed.count == other.count, let taps, taps.count == typed.count else { return nil }
        let costs = Self.costs(typed, taps)
        guard typed.indices.allSatisfy({ typed[$0] == other[$0] || taps[$0] != nil && other[$0] < 128 && costs[$0 * 128 + Int(other[$0])] < 0.75 }) else { return nil }
        let own = rarity(min(rank(of: lower), 30_000)) - (fit(after: context)[Array(lower.utf8)] ?? 0)
        return best.score + 1.6 < own ? best.word : nil
    }

    private func rarity(_ rank: Int) -> Float { log(Float(rank) + 30) * 0.55 }

    /// How well words fit after the ones before, the most usual first.
    private func fit(after context: [String]) -> [[UInt8]: Float] {
        var found: [[UInt8]: Float] = [:]
        for (place, word) in expected(after: context).enumerated() {
            let key = Array(word.lowercased().utf8)
            if found[key] == nil { found[key] = max(1.2, 2.2 - 0.08 * Float(place)) }
        }
        return found
    }

    /// Two words with no space between them, or with a letter from just above the space bar in its place.
    /// The second one may have a slip of its own.
    private func splits(_ typed: [UInt8], _ taps: [Tap?]?) -> [Guess] {
        var found: [Guess] = []
        for cut in 1..<typed.count - 1 {
            let first = String(decoding: typed[..<cut], as: UTF8.self), place = rank(of: first)
            guard place < 1500 else { continue }
            let following = Set(line(first).map { $0.lowercased() })
            func add(from start: Int, _ slip: Float) {
                let rest = Array(typed[start...]), second = String(decoding: rest, as: UTF8.self)
                func offer(_ word: String, _ more: Float) {
                    let other = rank(of: word), belong = following.contains(word.lowercased())
                    guard other < 3000, word.count > 1 || word == "I" || word == "a" else { return }
                    guard belong || first.utf8.count > 1 && word.count > 1 && place < 300 && other < 1000 else { return }
                    found.append(Guess(word: common[place] + " " + word, score: slip + more + (belong ? 0 : 1.5) + rarity(place + other), isWhole: true))
                }
                if rank(of: second) < common.count { offer(common[rank(of: second)], 0) }
                else if rest.count > 2, place < 300 {
                    let costs = Self.costs(rest, taps.map { Array($0[start...]) })
                    matches(rest, costs, after: [first], namesOnly: false).filter(\.isWhole).min { $0.score < $1.score }
                        .map { offer($0.word, max(0, $0.score - rarity(rank(of: $0.word)) + (following.contains($0.word.lowercased()) ? 1.2 : 0)) + 0.8) }
                }
            }
            add(from: cut, 3.4)
            if "cvbnm".utf8.contains(typed[cut]), cut + 1 < typed.count {
                // The space bar is one row below these letters.
                let low = taps?[cut].map { max(0, min(1, ($0.y - 2) * 2)) } ?? 0.4
                add(from: cut + 1, 3.6 - 2.2 * low)
            }
        }
        return found.filter { rank(of: $0.word) == .max }
    }

    private func expected(after context: [String]) -> [String] {
        let one = context.last ?? "^"
        let two = context.isEmpty ? nil : (context.count > 1 ? context[context.count - 2] : "^") + " " + one
        return (learned.next[one] ?? []) + (two.map(line) ?? []) + line(one)
    }

    fileprivate static let keys: [(x: Float, y: Float)] = {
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

    /// What it costs to read each typed letter as each other one. A tap near the edge of its key says little about which key was meant.
    private static func costs(_ typed: [UInt8], _ taps: [Tap?]?) -> [Float] {
        let vowels = Array("aeiouy".utf8)
        var costs = [Float](repeating: 1.3, count: typed.count * 128)
        for (i, letter) in typed.enumerated() where letter < 128 {
            func distance(_ key: Int) -> Float {
                guard let tap = taps?[i] ?? nil, keys[key].x < 90 else { return .infinity }
                let x = (tap.x - keys[key].x) / 0.32, y = (tap.y - keys[key].y) / 0.27
                return (x * x + y * y) / 2
            }
            let hit = distance(Int(letter))
            for key in 0..<128 {
                let wanted = UInt8(key)
                var cost: Float = letter == wanted ? 0 : i == 0 ? 2 : vowels.contains(letter) && vowels.contains(wanted) ? 1 : 1.3
                if letter != wanted, areNear(letter, wanted) { cost = taps?[i] == nil ? 0.75 : min(1.15, max(0.12, (distance(key) - hit) / 3.2)) }
                costs[i * 128 + key] = cost
            }
        }
        return costs
    }

    /// Every word that is near `typed`, and those that start with something near it.
    /// A neighbouring key, swapped letters or a doubled one cost less than other slips.
    private func matches(_ typed: [UInt8], _ costs: [Float], after context: [String], namesOnly: Bool) -> [Guess] {
        let count = typed.count, width = count + 1, deepest = count + 2, apostrophe = UInt8(ascii: "'")
        // Unknown names look like slips of other names, so those need the smallest slip, as do short words.
        let limit: Float = namesOnly ? 0.8 : count < 3 ? 1 : count < 4 ? 1.2 : count < 7 ? 1.9 : 2.8
        let fitting = fit(after: context)
        var found: [Guess] = []
        // One row for each letter of a word: what it costs to get from the typed letters so far to it.
        withUnsafeTemporaryAllocation(of: Float.self, capacity: width * (deepest + 1)) { rows in
            rows[0] = 0
            for i in 1...count { rows[i] = rows[i - 1] + 1.2 }
            var done = 0, dead = Int.max // Words that share `dead` letters with a hopeless one are hopeless too.
            for (word, index, shared) in spellings {
                if shared >= dead { continue }
                dead = .max
                done = min(done, shared)
                let end = min(word.count, deepest)
                while done < end {
                    let j = done + 1, new = j * width, old = new - width, wanted = word[j - 1]
                    let missing: Float = wanted == apostrophe ? 0.2 : j > 1 && word[j - 2] == wanted ? 0.5 : j == 1 ? 1.4 : 1
                    rows[new] = rows[old] + missing
                    var lowest = rows[new]
                    for i in 1...count {
                        let letter = typed[i - 1]
                        let wrong: Float = letter == wanted ? 0 : wanted < 128 ? costs[(i - 1) * 128 + Int(wanted)] : 1.3
                        let extra: Float = i > 1 && typed[i - 2] == letter ? 0.5 : Self.areNear(letter, wanted) || i > 1 && Self.areNear(letter, typed[i - 2]) ? 0.9 : 1.2
                        var cost = min(rows[old + i - 1] + wrong, rows[new + i - 1] + extra, rows[old + i] + missing)
                        if i > 1, j > 1, letter == word[j - 2], typed[i - 2] == wanted, letter != wanted { cost = min(cost, rows[old - width + i - 2] + 0.7) }
                        rows[new + i] = cost
                        lowest = min(lowest, cost)
                    }
                    done = j
                    if j <= count, lowest > limit + 0.7 { dead = j; break } // Later letters are the end that is yet to be typed.
                }
                if dead != .max { continue }
                let whole = word.count <= deepest ? rows[word.count * width + count] : .infinity
                var slip = whole
                let isWhole = whole <= limit
                if !isWhole {
                    guard count > 2, word.count > count else { continue }
                    slip = (count - 1...min(word.count, deepest)).map { rows[$0 * width + count] }.min() ?? .infinity
                    guard slip <= limit * 0.7 else { continue }
                }
                let own = index >= common.count
                let name = own ? learned.words[index - common.count] : common[index]
                let isName = name.first?.isUppercase == true
                if namesOnly && !isName || isName && !own && slip > 1 { continue } // Never one name for another.
                var score = slip * 3.2 + rarity(own ? 1500 : index) - (fitting[word] ?? 0)
                if !isWhole { score += 1.2 + 0.15 * Float(max(0, word.count - count)) }
                found.append(Guess(word: name, score: score, isWhole: isWhole))
            }
        }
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
