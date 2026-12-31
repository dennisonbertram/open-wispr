// Types everyday sentences with sloppy fingers and counts the words that end up wrong.
// cd iOS && swiftc -O -swift-version 5 -o /tmp/typing Shared/Predictor.swift TypingCheck/main.swift && /tmp/typing Keyboard/words.txt TypingCheck
import AppKit
struct RNG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
var rng = RNG(s: 7)
func unit() -> Float { Float.random(in: 0..<1, using: &rng) }
func gauss() -> Float { (-2 * log(max(1e-7, unit()))).squareRoot() * cos(2 * .pi * unit()) }
let table = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let here = CommandLine.arguments[2]
let new = Predictor(table: table)
let checker = NSSpellChecker.shared
var spelled: [String: Bool] = [:]
func isSpelled(_ w: String) -> Bool { if let k = spelled[w] { return k }; let r = checker.checkSpelling(of: w, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound; spelled[w] = r; return r }
let short = ["i": "I", "im": "I'm", "ive": "I've", "cant": "can't", "wont": "won't", "thats": "that's", "whats": "what's"]
let letters: [(Character, Predictor.Tap)] = "qwertyuiopasdfghjklzxcvbnm".map { ($0, Predictor.Tap($0)!) }
/// The key that a tap lands on. The space bar lies under c to m.
func key(_ t: Predictor.Tap) -> Character {
    if t.y > 2.5, t.x > 1.6, t.x < 7 { return " " }
    return letters.min { hypot($0.1.x - t.x, ($0.1.y - t.y) * 1.4) < hypot($1.1.x - t.x, ($1.1.y - t.y) * 1.4) }!.0
}
struct Noise { var sx: Float, sy: Float, skip: Float, twice: Float, swap: Float }
func type(_ text: String, _ n: Noise) -> [(Character, Predictor.Tap?)] {
    var chars = Array(text)
    var i = 0
    while i + 1 < chars.count { if chars[i].isLetter, chars[i + 1].isLetter, unit() < n.swap { chars.swapAt(i, i + 1); i += 1 }; i += 1 }
    var out: [(Character, Predictor.Tap?)] = []
    for c in chars {
        if unit() < n.skip { continue }
        for _ in 0..<(unit() < n.twice ? 2 : 1) {
            if c == "'" { out.append((c, nil)); continue }
            var t = c == " " ? Predictor.Tap(x: 4.2 + gauss() * 0.8, y: 3) : Predictor.Tap(c)!
            t.x += gauss() * n.sx; t.y += gauss() * n.sy + 0.05
            out.append((key(t), t))
        }
    }
    return out
}
struct Result { var text = "", bar = 0, words = 0, slowest = 0.0, total = 0.0, calls = 0 }
/// Runs the keyboard: a word is corrected by the space after it.
func run(_ keys: [(Character, Predictor.Tap?)], _ mode: Int) -> Result {
    var r = Result(); var word: [(Character, Predictor.Tap?)] = []
    func close() {
        guard !word.isEmpty else { return }
        let typed = String(word.map(\.0)); let context = Predictor.context(r.text)
        var put = typed
        let start = Date()
        if mode == 1 {
            if let s = short[typed] { put = s }
            else if typed.count > 1 {
                let taps: [Predictor.Tap?]? = word.map(\.1)
                let known = isSpelled(typed) && (typed.count > 3 || new.knows(typed))
                if !known || taps != nil, let c = new.correction(of: typed, taps: taps, among: new.guesses(for: typed, taps: taps, after: context), after: context, isKnown: known) { put = c }
            }
        }
        let t = Date().timeIntervalSince(start); r.slowest = max(r.slowest, t); r.total += t; r.calls += 1
        r.text += put; word = []
    }
    for k in keys { if k.0 == " " { close(); r.text += " " } else { word.append(k) } }
    close(); return r
}
func distance(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for i in 0..<a.count { var prev = row[0]; row[0] = i + 1; for j in 0..<b.count { let c = min(row[j + 1] + 1, row[j] + 1, prev + (a[i] == b[j] ? 0 : 1)); prev = row[j + 1]; row[j + 1] = c } }
    return row[b.count]
}
func split(_ s: String) -> [String] { s.lowercased().split(separator: " ").map(String.init) }
let chat = try! String(contentsOfFile: here + "/chat.txt", encoding: .utf8).split(separator: "\n").map(String.init)
let levels: [(String, Noise)] = [("exact", Noise(sx: 0, sy: 0, skip: 0, twice: 0, swap: 0)), ("careful", Noise(sx: 0.16, sy: 0.13, skip: 0.002, twice: 0.002, swap: 0.002)), ("sloppy", Noise(sx: 0.26, sy: 0.2, skip: 0.008, twice: 0.006, swap: 0.006)), ("very sloppy", Noise(sx: 0.34, sy: 0.25, skip: 0.012, twice: 0.01, swap: 0.01))]
for (name, noise) in levels {
    var wrong = [0, 0], words = 0, times = [Result(), Result()], shown: [String] = []
    for round in 0..<(name == "exact" ? 1 : 3) { for s in chat { _ = round
        let keys = type(s, noise); words += split(s).count
        for m in 0..<2 { let r = run(keys, m); wrong[m] += distance(split(r.text), split(s)); times[m].slowest = max(times[m].slowest, r.slowest); times[m].total += r.total; times[m].calls += r.calls
            if m == 1, shown.count < 12, split(r.text) != split(s) { shown.append("   \(s)\n     typed \(String(keys.map(\.0)))\n     got   \(r.text)") } }
    } }
    print(name, "| words", words, "| wrong words: raw", wrong[0], String(format: "%.1f%%", 100 * Double(wrong[0]) / Double(words)), "| corrected", wrong[1], String(format: "%.1f%%", 100 * Double(wrong[1]) / Double(words)))
    if name == "exact" { precondition(wrong[1] == 0) }
    if name == "sloppy" { precondition(wrong[1] * 4 < wrong[0], "Correction got worse") }
    if CommandLine.arguments.count > 3, name != "careful" { print(shown.joined(separator: "\n")) }
}
var b = 0, n = 0, bad: [String] = []
for line in try! String(contentsOfFile: here + "/misspellings.txt", encoding: .utf8).split(separator: "\n") {
    let p = line.split(separator: " ").map(String.init); n += 1
    let g = new.correction(of: p[0], among: new.guesses(for: p[0], taps: p[0].map { Predictor.Tap($0) }, after: []), after: [])
    if g == p[1] { b += 1 } else { bad.append("\(p[0])->\(g ?? "-")") }
}
print("misspellings", n, "| corrected", b, bad)
// Words the table does not hold must stay: names, slang, products.
let strange = "dennison tauri kubernetes yolo lmk nvm rizz venmo zelle sriracha kombucha pilates doordash uber airbnb tiktok bestie bruh yall finna lowkey deets mateo saoirse nguyen priya xiomara tauri vercel figma zoom slack codex claude".split(separator: " ").map(String.init)
var cb: [String] = []
for w in strange where !isSpelled(w) { let t = w.map { Predictor.Tap($0) }
    if let c = new.correction(of: w, among: new.guesses(for: w, taps: t, after: ["the"]), after: ["the"]) { cb.append("\(w)->\(c)") } }
print("unknown words changed: ", cb.count, cb)
var changed: [String] = [], tried = 0
let listed = String(decoding: table[..<table.range(of: Data("\n\n".utf8))!.lowerBound], as: UTF8.self).split(separator: "\n").map(String.init)
for w in listed.dropFirst(300) where w.count > 2 && w.allSatisfy({ $0.isLowercase }) && isSpelled(w) && unit() < 0.3 {
    let k = type(w, levels[1].1); guard String(k.map(\.0)) == w else { continue }; tried += 1
    for c in [["the"], ["i", "want"]] { if let x = new.correction(of: w, taps: k.map(\.1), among: new.guesses(for: w, taps: k.map(\.1), after: c), after: c, isKnown: true) { changed.append("\(w)->\(x)"); break } }
}
print("unusual words typed right but changed:", changed.count, "of", tried, changed.prefix(25))
for (w, c) in [("thea", []), ("se", []), ("fir", ["is"]), ("form", ["the"])] as [(String, [String])] { let t = w.map { Predictor.Tap($0) }
    let x = new.correction(of: w, taps: t, among: new.guesses(for: w, taps: t, after: c), after: c, isKnown: true); print("centred \(w):", x ?? "stays"); precondition(x == nil) }
print("starts with a slip:")
for w in ["tomprr", "resyau", "appoin", "defini", "birhd", "becau", "congrsy", "wensd", "goung", "howbare", "thankyou", "seeyou", "onnthe", "interest", "thinkinganbouttheinterest"] {
    let t0 = Date(); let g = new.guesses(for: w, taps: w.map { Predictor.Tap($0) }, after: []); print("  ", w, g.prefix(4).map { "\($0.word)\($0.isWhole ? "" : "…") \($0.score)" }, String(format: "%.1f ms", Date().timeIntervalSince(t0) * 1000)) }
