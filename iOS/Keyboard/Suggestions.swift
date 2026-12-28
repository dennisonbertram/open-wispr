import UIKit

/// Fills the three places above the keys, and corrects slips when the person goes on to the next word.
@MainActor
final class Suggestions {
    struct Item: Equatable {
        var text: String
        /// Shown in quotation marks: exactly what was typed.
        var isTyped = false
        /// Put in place by the next space.
        var isCorrection = false
    }

    private var predictor: Predictor?
    private let checker = UITextChecker()
    private var kept: Set<String> = []
    private let languages: [String]

    init(shared: SharedSession?) {
        let known = UITextChecker.availableLanguages
        languages = Set(UITextInputMode.activeInputModes.compactMap(\.primaryLanguage) + ["en-US"]).compactMap { name in
            let name = name.replacingOccurrences(of: "-", with: "_")
            return known.contains(name) ? name : known.first { $0.hasPrefix(name.prefix(2)) }
        }
        Task {
            predictor = await Task.detached {
                Bundle.main.url(forResource: "words", withExtension: "txt").flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                    .map { Predictor(table: $0, learned: shared?.learned ?? .init()) }
            }.value
        }
    }

    func items(before text: String, corrects: Bool) -> [Item] {
        guard let predictor else { return [] }
        let typed = Predictor.partial(text), context = Predictor.context(text)
        func shaped(_ word: String) -> String {
            let capital = typed.first?.isUppercase ?? context.isEmpty
            return capital ? word.prefix(1).uppercased() + word.dropFirst() : word
        }
        if typed.isEmpty { return predictor.next(after: context, count: 3).map { Item(text: shaped($0)) } }
        var items = [Item(text: typed, isTyped: true)]
        if let better = correction(typed, context) { items.append(Item(text: shaped(better), isCorrection: corrects)) }
        for word in predictor.next(after: context, startingWith: typed, count: 3).map(shaped) where items.count < 3 && !items.contains(where: { $0.text == word }) {
            items.append(Item(text: word))
        }
        return items
    }

    /// The person chose their own spelling, so it stays.
    func keep(_ word: String) { kept.insert(word.lowercased()) }

    /// Careful on purpose: one slip, a common word, and only between English words.
    private func correction(_ typed: String, _ context: [String]) -> String? {
        let word = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        guard let predictor, !kept.contains(word), context.last.map(predictor.knows) ?? true else { return nil }
        if let short = ["i": "I", "im": "I'm", "ive": "I've"][word], typed != short { return short }
        guard word.count > 2, typed.dropFirst().allSatisfy({ !$0.isUppercase }), !predictor.knows(word) else { return nil }
        let range = NSRange(location: 0, length: (word as NSString).length)
        guard languages.allSatisfy({ checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: $0).location != NSNotFound }) else { return nil }
        let guesses = checker.guesses(forWordRange: range, in: word, language: "en_US") ?? []
        if let joined = guesses.first(where: { $0.lowercased().replacingOccurrences(of: "'", with: "") == word }) { return joined }
        let best = guesses.filter { Self.isOneSlip(word, $0.lowercased()) && predictor.rank(of: $0) < 15_000 }
            .min { predictor.rank(of: $0) < predictor.rank(of: $1) }
        // A word still being typed may be the start of a longer one. The more common word wins.
        let longer = predictor.next(after: context, startingWith: word, count: 3).map(predictor.rank).min() ?? .max
        return best.flatMap { predictor.rank(of: $0) < longer ? $0 : nil }
    }

    /// One letter missing, extra, wrong, or two letters the wrong way round.
    static func isOneSlip(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard a != b, abs(a.count - b.count) <= 1 else { return false }
        let start = zip(a, b).prefix { $0 == $1 }.count
        let x = a[start...], y = b[start...]
        if a.count != b.count { return a.count > b.count ? x.dropFirst().elementsEqual(y) : y.dropFirst().elementsEqual(x) }
        if x.dropFirst().elementsEqual(y.dropFirst()) { return true }
        return x.count > 1 && x.first == y.dropFirst().first && y.first == x.dropFirst().first && x.dropFirst(2).elementsEqual(y.dropFirst(2))
    }
}
