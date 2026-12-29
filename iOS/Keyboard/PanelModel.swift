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
    /// A space that came with a chosen word. Punctuation takes its place.
    @ObservationIgnored private var hasOwnSpace = false
    /// The last automatic correction, so that Delete can bring back what was typed.
    @ObservationIgnored private var corrected: (from: String, to: String)?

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
            here.done = { [weak self] in self?.finished($0, $1) }
            Task { await here.prepare(in: view) }
        }
        controller?.requestSupplementaryLexicon { @Sendable [weak self] lexicon in // Answers on another thread.
            Task { @MainActor in self?.engine.learn(lexicon.entries.map { ($0.userInput, $0.documentText) }) }
        }
        // Reading small files ten times a second also covers a stopped app, which can send no signal.
        timer = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
        if here?.isBusy == true {
            if !live.isEmpty { proxy?.unmarkText() }
            return here?.remove() ?? ()
        }
        here?.rest()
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
        guard let proxy, proxy.documentIdentifier == document else { return true }
        let before = proxy.documentContextBeforeInput ?? ""
        return !live.isEmpty && before != origin && !before.hasSuffix(origin.suffix(20) + live)
    }

    private func show(_ words: String) {
        guard timer != nil, !hasMoved, !words.isEmpty, let proxy else { return }
        if isElsewhere {
            hasMoved = true // iOS left the words where they were.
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
        guard let text else {
            // After a failure the words that were heard are better than none.
            if !live.isEmpty { proxy?.unmarkText(); live = "" }
            return
        }
        guard !text.isEmpty else { return hideLive() }
        if timer != nil, !hasMoved, !isElsewhere { insert(text) }
        else if timer != nil || live.isEmpty { waiting = text } // After closing the keyboard the words are in the text already.
        live = ""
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
            // The app started listening when the keyboard opened it. The text belongs where the person is now.
            if request == nil, let id = info.commandID, let command = shared.command, command.action == .open, command.id == id, let proxy {
                request = (id, proxy.documentIdentifier)
            }
        }
        if let request, let result = shared.result(for: request.id) {
            self.request = nil
            if proxy?.documentIdentifier == request.document {
                insert(result.text)
                shared.clearResult()
            } else {
                waiting = result.text
            }
        }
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
        let new = proxy.map { engine.items(before: $0.documentContextBeforeInput ?? "", corrects: corrects) } ?? []
        if new != suggestions { suggestions = new }
    }

    func type(_ text: String) {
        note = nil
        hideLive()
        let ends = text == " " || text == "\n" || text == ". " || (text.count == 1 && ".,?!;:".contains(text))
        if ends, let better = suggestions.first(where: \.isCorrection), let before = proxy?.documentContextBeforeInput {
            let word = Predictor.partial(before)
            if !word.isEmpty {
                replace(word, with: better.text)
                corrected = (word, better.text + text)
            }
        } else {
            corrected = nil
        }
        if hasOwnSpace, text.count == 1, ".,?!;:".contains(text), proxy?.documentContextBeforeInput?.hasSuffix(" ") == true { proxy?.deleteBackward() }
        hasOwnSpace = false
        proxy?.insertText(text)
        suggest()
    }

    func deleteBack() {
        hideLive()
        hasOwnSpace = false
        if let corrected, proxy?.documentContextBeforeInput?.hasSuffix(corrected.to) == true {
            replace(corrected.to, with: corrected.from)
            engine.keep(corrected.from)
        } else {
            proxy?.deleteBackward()
        }
        corrected = nil
        suggest()
    }

    func choose(_ item: Suggestions.Item) {
        UIDevice.current.playInputClick()
        let word = Predictor.partial(proxy?.documentContextBeforeInput ?? "")
        if item.isTyped { engine.keep(word) } else { replace(word, with: item.text) }
        proxy?.insertText(" ")
        hasOwnSpace = true
        corrected = nil
        suggest()
        typed()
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
        if here?.stage == .ready, info.state != .listening {
            document = proxy.documentIdentifier
            hasMoved = false
            here?.start()
        } else if here?.isBusy == true {
            here?.finish()
        } else if info.state == .listening, let id = info.commandID {
            stopped = id
            try? shared?.send(SessionCommand(id: id, action: .stop))
        } else if info.state == .ready {
            let command = SessionCommand(action: .start)
            request = (command.id, proxy.documentIdentifier)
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
