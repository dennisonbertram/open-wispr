import Observation
import UIKit

@MainActor @Observable
final class PanelModel {
    private(set) var info = SessionInfo()
    private(set) var levels = [Float](repeating: 0, count: SharedSession.levelCount)
    private(set) var hasAccess = true
    private(set) var note: String?
    /// Text that was ready after the person had moved on.
    private(set) var waiting: String?
    private(set) var canUndo = false
    private(set) var suggestions: [Suggestions.Item] = []

    @ObservationIgnored var stateChanged: (KeysView.Microphone) -> Void = { _ in }
    @ObservationIgnored var typed: () -> Void = {}
    @ObservationIgnored private lazy var engine = Suggestions(shared: shared)
    /// The field and the text before the cursor. A remembered edit is only taken back where it was made.
    private typealias Place = (document: UUID, before: String)
    /// Where a space that came with a chosen word stands. Punctuation takes its place.
    @ObservationIgnored private var ownSpace: Place?
    /// Where the finger was for the last letters of the word being typed.
    @ObservationIgnored private var taps: [(letter: String, tap: Predictor.Tap?)] = []
    /// The last finished word and its taps. The keyboard learns from them once the person goes on typing.
    @ObservationIgnored private var finished: (word: String, taps: [Predictor.Tap?])?
    /// The last automatic correction, so that Delete can bring back what was typed.
    @ObservationIgnored private var corrected: (from: String, to: String, place: Place)?

    @ObservationIgnored private weak var controller: KeyboardViewController?
    @ObservationIgnored private let shared = SharedSession.live
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var request: (id: UUID, document: UUID)?
    @ObservationIgnored private var inserted: String?

    init(controller: KeyboardViewController) { self.controller = controller }

    /// Dictation without the app. The app is used where this is unavailable.
    @ObservationIgnored private(set) lazy var here = shared.map { KeyboardDictation(shared: $0) }
    @ObservationIgnored private var document: UUID?

    var state: SessionInfo.State {
        if info.state == .listening, info.commandID == stopped { return .working } // The app has yet to answer.
        if info.state == .meeting || info.state == .listening || info.state == .working { return info.state }
        return switch here?.stage {
        case .ready: .ready
        case .starting, .listening: .listening
        case .writing: .working
        default: info.state
        }
    }
    private var stopped: UUID?
    var isStarting: Bool { here?.stage == .starting }
    var voice: [Float] { here?.stage == .listening ? here?.levels ?? [] : levels }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func appear() {
        hasAccess = controller?.hasFullAccess ?? false
        if hasAccess { shared?.write(KeyboardSeen(fullAccess: true)) }
        if shared?.command?.action == .open { request = nil }
        refresh()
        if hasAccess, let here, let view = controller?.view {
            here.heard = { [weak self] in self?.show($0) }
            here.replaced = { [weak self] in self?.close() }
            here.takeOver()
            here.done = { [weak self] in self?.finished($0, $1) }
            Task { await here.prepare(in: view) }
        }
        controller?.requestSupplementaryLexicon { @Sendable [weak self] lexicon in // Answers on another thread.
            Task { @MainActor in self?.engine.learn(lexicon.entries.map { ($0.userInput, $0.documentText) }) }
        }
        // Reading small files ten times a second also covers a stopped app, which can send no signal.
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Stops everything that belongs to this keyboard. True if it was dictating.
    @discardableResult
    private func close() -> Bool {
        timer?.invalidate()
        timer = nil
        returns = false
        stopReturn()
        let wasBusy = here?.isBusy == true
        if wasBusy, !live.isEmpty {
            proxy?.unmarkText()
            live = ""
            isPlaced = true
        }
        if wasBusy { here?.remove() }
        here?.rest()
        return wasBusy
    }

    func disappear() {
        guard timer != nil, !close() else { return } // Without a timer another keyboard is in use by now.
        // Opening the app hides the keyboard as well. That dictation has only just begun.
        let isOpening = shared?.command.map { $0.action == .open && Date().timeIntervalSince($0.issuedAt) < 5 } ?? false
        if info.state == .listening, !isOpening { cancel() }
    }

    /// Words of the running dictation that stand in the text field, underlined until the end.
    @ObservationIgnored private var live = ""

    /// The text before them. If it changes, the person has gone elsewhere.
    @ObservationIgnored private var origin = ""
    @ObservationIgnored private var hasMoved = false

    /// Some apps count the underlined words as text before the cursor.
    private var isElsewhere: Bool {
        guard let proxy, proxy.documentID == document else { return true }
        let before = proxy.documentContextBeforeInput ?? ""
        let all = String(origin.suffix(20)) + live
        return !live.isEmpty && before != origin && !before.hasSuffix(all) && !isLastSentence(before, of: all)
    }

    /// Some apps give only the sentence at the cursor. Any other shortened text may be another place.
    private func isLastSentence(_ before: String, of all: String) -> Bool {
        guard !before.allSatisfy(\.isWhitespace), all.hasSuffix(before),
              let end = all.dropLast(before.count).last(where: { $0 != " " }) else { return false }
        return ".!?\n".contains(end)
    }

    private func show(_ words: String) {
        guard timer != nil, !hasMoved, !isPlaced, !isEmptied, !words.isEmpty, let proxy else { return }
        if isElsewhere {
            hasMoved = true // iOS left the words where they were.
            proxy.unmarkText() // Words still underlined would give way to the next key.
            live = ""
            return
        }
        if live.isEmpty { origin = proxy.documentContextBeforeInput ?? "" }
        live = spaced(words)
        proxy.setMarkedText(live, selectedRange: NSRange(location: live.utf16.count, length: 0))
    }

    /// Takes the unfinished words away. They come back with the next ones.
    private func hideLive() {
        guard !live.isEmpty else { return }
        live = ""
        proxy?.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        proxy?.unmarkText()
    }

    private func finished(_ text: String?, _ message: String?) {
        note = message
        if isPlaced { returns = false; return } // All of the words are in History.
        guard let text else {
            returns = false
            // After a failure the words that were heard are better than none.
            if !live.isEmpty { proxy?.unmarkText(); live = "" }
            return
        }
        let isHere = timer != nil && !hasMoved && !isElsewhere
        if text.isEmpty { hideLive(); if isHere { finishReturn() } }
        else if isHere { insert(text); finishReturn() }
        else if timer != nil || live.isEmpty { // After closing the keyboard the words are in the text already.
            proxy?.unmarkText()
            waiting = text
        }
        live = ""
        returns = false
    }

    func refresh() {
        guard let shared else { return }
        let new = shared.session.trusted()
        if new.state != info.state || new.message != info.message {
            if new.state != .off || new.message != nil { note = new.message }
            info = new
        }
        if info.state == .listening {
            levels = shared.levels
            // The keyboard that asked for this dictation is gone. The text belongs where the person is now.
            if request == nil, let id = info.commandID, let command = shared.command, command.action != .cancel, command.id == id, let proxy {
                request = (id, proxy.documentID)
            }
        }
        if let request, let result = shared.result(for: request.id) {
            self.request = nil
            if proxy?.documentID == request.document {
                insert(result.text)
                finishReturn()
                shared.clearResult()
            } else {
                waiting = result.text
            }
            returns = false
        }
        noticeSending()
        if returns, state != .listening, state != .working { returns = false } // Nothing came of that dictation.
        stateChanged(state == .listening ? .on : state == .working || state == .meeting ? .busy : .off)
        if suggestions.isEmpty { suggest() } // The word table loads just after the keyboard appears.
        canUndo = inserted.map { proxy?.documentContextBeforeInput?.hasSuffix($0) ?? false } ?? false
    }

    // MARK: Typing

    private var corrects: Bool {
        // Not where the cursor stands inside a word.
        proxy?.documentContextAfterInput?.first?.isLetter != true && proxy?.autocorrectionType != .no && ![.URL, .emailAddress, .webSearch, .numberPad, .asciiCapable].contains(proxy?.keyboardType ?? .default)
    }

    func suggest() {
        guard live.isEmpty else { return }
        let new = proxy.map { engine.items(before: $0.documentContextBeforeInput ?? "", taps: taps, corrects: corrects) } ?? []
        if new != suggestions { suggestions = new }
    }

    func type(_ text: String, _ tap: Predictor.Tap? = nil) {
        if text == "\n" {
            if returning != nil { return }
            if isStarting { cancel() }
            // Return ends the dictation. Its words must be in place before a message is sent.
            else if state == .listening { returns = true; return talk() }
            else if state == .working { returns = true; return }
        }
        stopReturn()
        note = nil
        hideLive()
        if text == ". " { proxy?.deleteBackward() } // The first of two spaces.
        let word = Predictor.partial(proxy?.documentContextBeforeInput ?? "")
        // After the cursor has moved, nothing is known about the letters before it.
        if Suggestions.plain(word) != taps.map(\.letter).joined() { taps = word.count < 25 ? Suggestions.plain(word).map { (String($0), nil) } : [] }
        var replaced: (from: String, to: String)?
        let ends = text == " " || text == "\n" || text == ". " || (text.count == 1 && ".,?!;:".contains(text))
        let better = ends && !word.isEmpty ? suggestions.first(where: \.isCorrection) : nil
        if let better {
            replace(word, with: better.text)
            replaced = (word, better.text + text)
        }
        if ends || Predictor.partial(text).isEmpty {
            if ends, !word.isEmpty { finished = (better?.text ?? word, taps.map(\.tap)) }
            taps = []
        } else {
            if let finished { engine.learnDrift(finished.word, finished.taps) }
            finished = nil
            taps.append((Suggestions.plain(text), tap))
        }
        if text.count == 1, ".,?!;:".contains(text), proxy?.documentContextBeforeInput?.hasSuffix(" ") == true, isAt(ownSpace) { proxy?.deleteBackward() }
        ownSpace = nil
        proxy?.insertText(text)
        corrected = replaced.flatMap { new in place.map { (from: new.from, to: new.to, place: $0) } }
        suggest()
    }

    func deleteBack() {
        stopReturn()
        hideLive()
        ownSpace = nil
        if let corrected, proxy?.documentContextBeforeInput?.hasSuffix(corrected.to) == true, isAt(corrected.place) {
            replace(corrected.to, with: corrected.from)
            engine.keep(corrected.from, isChosen: false)
            finished = nil
            taps = []
        } else {
            proxy?.deleteBackward()
            _ = taps.popLast()
        }
        corrected = nil
        suggest()
    }

    func choose(_ item: Suggestions.Item) {
        UIDevice.current.playInputClick()
        let word = Predictor.partial(proxy?.documentContextBeforeInput ?? "")
        if item.isTyped { engine.keep(word, isChosen: true) } else { replace(word, with: item.text) }
        taps = []
        proxy?.insertText(" ")
        ownSpace = place
        corrected = nil
        suggest()
        typed()
    }

    private var place: Place? {
        proxy.map { ($0.documentID, String(($0.documentContextBeforeInput ?? "").suffix(20))) }
    }

    private func isAt(_ remembered: Place?) -> Bool {
        guard let remembered, let proxy, proxy.documentID == remembered.document else { return false }
        return (proxy.documentContextBeforeInput ?? "").hasSuffix(remembered.before)
    }

    private func replace(_ old: String, with new: String) {
        for _ in old { proxy?.deleteBackward() }
        proxy?.insertText(new)
    }

    // MARK: Dictating

    func pressMicrophone() {
        if !hasAccess { note = "To dictate, allow Full Access in Settings" }
        else if state == .off || state == .failed { turnOn() }
        else { talk() }
    }

    func turnOn() {
        note = nil
        try? shared?.send(SessionCommand(action: .open))
        if controller?.open(SharedSession.microphoneURL) != true { note = "Open OpenWispr, then come back." }
    }

    func talk() {
        guard let proxy else { return }
        defer { refresh() }
        note = nil
        // While the app records or writes, it has the microphone.
        if here?.stage == .ready, ![.listening, .meeting, .working].contains(info.state) {
            document = proxy.documentID
            hasMoved = false
            isPlaced = false
            hadText = false
            here?.start()
        } else if here?.isBusy == true {
            here?.finish()
        } else if info.state == .listening, let id = info.commandID {
            stopped = id
            try? shared?.send(SessionCommand(id: id, action: .stop))
        } else if info.state == .ready {
            let command = SessionCommand(action: .start)
            request = (command.id, proxy.documentID)
            try? shared?.send(command)
        }
    }

    func cancel() {
        defer { refresh() }
        if here?.isBusy == true {
            here?.cancel()
            return hideLive()
        }
        guard let id = info.commandID else { return }
        request = nil
        stopped = id
        try? shared?.send(SessionCommand(id: id, action: .cancel))
    }

    func turnOff() { try? shared?.send(SessionCommand(action: .end)) }

    func insertWaiting() {
        guard let waiting else { return }
        insert(waiting)
        self.waiting = nil
        shared?.clearResult()
    }

    func undo() {
        guard canUndo, let inserted else { return }
        for _ in inserted { proxy?.deleteBackward() }
        self.inserted = nil
        suggest()
        typed()
    }

    /// Return was pressed while the person was dictating.
    @ObservationIgnored private var returns = false

    private func finishReturn() {
        guard returns else { return }
        returns = false
        let document = proxy?.documentID
        returning = Task { // Without a pause the field takes the words and Return as one text, and sends nothing.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            returning = nil
            guard proxy?.documentID == document else { return }
            proxy?.insertText("\n")
            suggest()
            typed()
        }
    }
    @ObservationIgnored private var returning: Task<Void, Never>?
    private func stopReturn() {
        returning?.cancel()
        returning = nil
    }

    /// An app's own Send button empties the field while the person is dictating. That ends the dictation too.
    /// Fields that always look empty to a keyboard are left alone.
    private func noticeSending() {
        guard here?.stage == .listening else { return emptyChecks = 0 }
        if !live.isEmpty, !isEmpty { hadText = true }
        emptyChecks = isEmptied ? emptyChecks + 1 : 0
        guard emptyChecks >= 3 else { return }
        emptyChecks = 0
        isPlaced = true
        live = ""
        here?.finish()
    }

    /// The same field had words in it, and now it has none.
    private var isEmptied: Bool {
        !live.isEmpty && hadText && proxy?.documentID == document && isEmpty
    }

    /// Many fields hide the underlined words, but say that they have text.
    private var isEmpty: Bool {
        guard let proxy, !proxy.hasText else { return false }
        return [proxy.documentContextBeforeInput, proxy.selectedText, proxy.documentContextAfterInput].allSatisfy { $0?.isEmpty ?? true }
    }
    @ObservationIgnored private var emptyChecks = 0
    @ObservationIgnored private var hadText = false
    /// The words are in the text or were sent already, so the final ones must not be added.
    @ObservationIgnored private var isPlaced = false

    private func insert(_ text: String) {
        let full = spaced(text)
        proxy?.insertText(full) // Takes the place of the underlined words.
        live = ""
        inserted = full
        suggest()
        typed()
    }

    private func spaced(_ text: String) -> String {
        let before = live.isEmpty ? proxy?.documentContextBeforeInput : origin
        return before?.last.map { $0.isWhitespace } ?? true ? text : " " + text
    }
}

private extension UITextDocumentProxy {
    /// iOS gives no identifier while the text field goes away, although `documentIdentifier` is not optional,
    /// and reading that crashes the keyboard. A new identifier equals no other: the person is elsewhere.
    var documentID: UUID {
        perform(#selector(getter: UITextDocumentProxy.documentIdentifier))?.takeUnretainedValue() as? UUID ?? UUID()
    }
}
