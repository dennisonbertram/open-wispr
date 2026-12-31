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
    private var kept = Set(UserDefaults.standard.stringArray(forKey: "kept") ?? [])
    /// The text replacements in the iPhone's settings.
    private var replacements: [String: String] = [:]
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

    func items(before text: String, taps: [(letter: String, tap: Predictor.Tap?)], corrects: Bool) -> [Item] {
        guard let predictor else { return [] }
        let typed = Predictor.partial(text), context = Predictor.context(text)
        func shaped(_ word: String) -> String {
            let capital = typed.first?.isUppercase ?? context.isEmpty
            return capital ? word.prefix(1).uppercased() + word.dropFirst() : word
        }
        if typed.isEmpty { return predictor.next(after: context, count: 3).map { Item(text: shaped($0)) } }
        let isName = typed.first?.isUppercase == true && !context.isEmpty
        let word = Self.plain(typed)
        let places = aligned(taps, with: word)
        let guesses = predictor.guesses(for: word, taps: places, after: context, namesOnly: isName)
        var items = [Item(text: typed, isTyped: true)]
        if let better = correction(typed, word, guesses, places, isName, context) { items.append(Item(text: shaped(better), isCorrection: corrects)) }
        // The likeliest word first, even if the typed letters have a slip in them.
        let near = guesses.filter { $0.score < 10 }.map(\.word)
        for word in (near.prefix(1) + predictor.next(after: context, startingWith: typed, count: 3) + near).map(shaped)
        where items.count < 3 && !items.contains(where: { $0.text.lowercased() == word.lowercased() }) { items.append(Item(text: word)) }
        return items
    }

    /// Small letters, with the straight apostrophe of the word table.
    static func plain(_ word: String) -> String { word.lowercased().replacingOccurrences(of: "’", with: "'") }

    /// One place for each letter of `word`. Letters that were there before have none.
    private func aligned(_ taps: [(letter: String, tap: Predictor.Tap?)], with word: String) -> [Predictor.Tap?]? {
        guard word.utf8.count == taps.count, word == taps.map(\.letter).joined(), taps.contains(where: { $0.tap != nil }) else { return nil }
        return taps.map { $0.tap.map { .init(x: $0.x - drift.x, y: $0.y - drift.y) } }
    }

    // MARK: Learning

    /// How far from the middle of the keys this person usually taps.
    private var drift: Predictor.Tap = UserDefaults.standard.data(forKey: "drift").flatMap { try? JSONDecoder().decode(Predictor.Tap.self, from: $0) } ?? .init(x: 0, y: 0)

    /// `word` is what was meant in the end.
    func learnDrift(_ word: String, _ taps: [Predictor.Tap?]) {
        guard word.count == taps.count, taps.count > 2 else { return }
        for (letter, tap) in zip(word, taps) {
            guard let tap, let key = Predictor.Tap(letter), abs(tap.x - key.x) < 1, abs(tap.y - key.y) < 1 else { continue }
            drift.x = max(-0.25, min(0.25, drift.x + 0.01 * (tap.x - key.x - drift.x)))
            drift.y = max(-0.25, min(0.25, drift.y + 0.01 * (tap.y - key.y - drift.y)))
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(drift), forKey: "drift")
    }

    /// Names from Contacts stay as they are, and text replacements work as on Apple's keyboard.
    func learn(_ entries: [(typed: String, text: String)]) {
        for entry in entries {
            if entry.typed.lowercased() == entry.text.lowercased() { kept.formUnion(Predictor.words(in: entry.text).map { $0.lowercased() }) }
            else if Predictor.partial(entry.typed) == entry.typed { replacements[entry.typed.lowercased()] = entry.text }
        }
    }

    /// The person wants their own spelling, so it stays. Remembered for good if they chose it, or took a correction back twice.
    func keep(_ word: String, isChosen: Bool) {
        let word = Self.plain(word), store = UserDefaults.standard
        if isChosen || kept.contains(word) || undone.contains(word) {
            store.set(((store.stringArray(forKey: "kept") ?? []).filter { $0 != word } + [word]).suffix(500).map { $0 }, forKey: "kept")
        } else {
            undone.append(word)
            store.set(Array(undone.suffix(200)), forKey: "undone")
        }
        kept.insert(word)
    }
    private lazy var undone = UserDefaults.standard.stringArray(forKey: "undone") ?? []

    private func correction(_ typed: String, _ word: String, _ guesses: [Predictor.Guess], _ taps: [Predictor.Tap?]?, _ isName: Bool, _ context: [String]) -> String? {
        // Only unknown words before it are probably another language.
        guard let predictor, !kept.contains(word), context.count < 2 || context.suffix(3).contains(where: predictor.knows) else { return nil }
        if let short = replacements[word] ?? Self.short[word], typed != short { return short }
        guard word.count > 1, typed.dropFirst().allSatisfy({ !$0.isUppercase }), !predictor.isOwn(word), !Self.casual.contains(word) else { return nil }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let spelled = languages.filter { checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: $0).location == NSNotFound }
        // The checker takes many pairs of letters for abbreviations.
        let isKnown = !spelled.isEmpty && (word.count > 3 || predictor.knows(word))
        // A correct word gives way only to clear signs, and never in another language or as a name.
        if isKnown, isName { return nil }
        if !spelled.isEmpty, !spelled.contains(where: { $0.hasPrefix("en") }) { return nil }
        return predictor.correction(of: word, taps: taps, among: guesses, after: context, isKnown: isKnown)
    }

    private static let short = ["i": "I", "im": "I'm", "ive": "I've", "cant": "can't", "wont": "won't", "thats": "that's", "whats": "what's"]

    /// Words of everyday messages that the spelling checker does not know.
    private static let casual: Set<String> = Set("lol lmao omg omw brb btw idk imo tbh ngl fyi asap haha hahaha hehe gonna wanna gotta kinda sorta dunno yeah yep yup nah hmm hm mm ugh ooh aww thx pls plz ok okay vs app apps wifi emoji selfie vlog async github ios figma ur rn np jk ty tysm nvm lmk hbu wbu wya ily ofc bc smh fr yo ya em insta venmo zelle uber lyft".split(separator: " ").map(String.init))
}
