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

    /// Names from Contacts stay as they are, and text replacements work as on Apple's keyboard.
    func learn(_ entries: [(typed: String, text: String)]) {
        for entry in entries {
            if entry.typed.lowercased() == entry.text.lowercased() { kept.formUnion(Predictor.words(in: entry.text).map { $0.lowercased() }) }
            else if Predictor.partial(entry.typed) == entry.typed { replacements[entry.typed.lowercased()] = entry.text }
        }
    }

    /// The person chose their own spelling, so it stays.
    func keep(_ word: String) { kept.insert(word.lowercased()) }

    /// Never changes a word that is spelled correctly in one of the person's languages, or that is their own.
    private func correction(_ typed: String, _ context: [String]) -> String? {
        let word = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        // Only unknown words before it are probably another language.
        guard let predictor, !kept.contains(word), context.count < 2 || context.suffix(3).contains(where: predictor.knows) else { return nil }
        if let short = replacements[word] ?? Self.short[word], typed != short { return short }
        guard word.count > 1, typed.dropFirst().allSatisfy({ !$0.isUppercase }), !predictor.isOwn(word), !Self.casual.contains(word) else { return nil }
        let range = NSRange(location: 0, length: (word as NSString).length)
        guard languages.allSatisfy({ checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: $0).location != NSNotFound }) else { return nil }
        let isName = typed.first?.isUppercase == true && !context.isEmpty
        return predictor.correction(of: word, after: context, namesOnly: isName)
    }

    private static let short = ["i": "I", "im": "I'm", "ive": "I've", "cant": "can't", "wont": "won't", "thats": "that's", "whats": "what's"]

    /// Words of everyday messages that the spelling checker does not know.
    private static let casual: Set<String> = Set("lol lmao omg omw brb btw idk imo tbh ngl fyi asap haha hahaha hehe gonna wanna gotta kinda sorta dunno yeah yep yup nah hmm hm mm ugh ooh aww thx pls plz ok okay vs app apps wifi emoji selfie vlog async github ios figma".split(separator: " ").map(String.init))
}
