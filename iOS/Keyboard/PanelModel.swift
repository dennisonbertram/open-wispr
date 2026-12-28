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
        if info.state == .meeting || info.state == .listening || info.state == .working { return info.state }
        return switch here?.stage {
        case .ready: .ready
        case .starting, .listening: .listening
        case .writing: .working
        default: info.state
        }
    }
    var isStarting: Bool { here?.stage == .starting }
    var voice: [Float] { here?.stage == .listening ? here?.levels ?? [] : levels }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func appear() {
        hasAccess = controller?.hasFullAccess ?? false
        if hasAccess { shared?.write(KeyboardSeen(fullAccess: true)) }
        if shared?.command?.action == .open { request = nil }
        refresh()
        if hasAccess, let here, let view = controller?.view {
            here.done = { [weak self] in self?.finished($0, $1) }
            Task { await here.prepare(in: view) }
        }
        // Reading small files ten times a second also covers a stopped app, which can send no signal.
        timer = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
        if here?.isBusy == true { return here?.remove() ?? () }
        // Opening the app hides the keyboard as well. That dictation has only just begun.
        let isOpening = shared?.command.map { $0.action == .open && Date().timeIntervalSince($0.issuedAt) < 5 } ?? false
        if info.state == .listening, !isOpening { cancel() }
    }

    private func finished(_ text: String?, _ message: String?) {
        note = message
        guard let text else { return }
        if timer != nil, proxy?.documentIdentifier == document { insert(text) } else { waiting = text }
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
        canUndo = inserted.map { proxy?.documentContextBeforeInput?.hasSuffix($0) ?? false } ?? false
    }

    func turnOn() {
        note = nil
        try? shared?.send(SessionCommand(action: .open))
        if controller?.open(SharedSession.microphoneURL) != true { note = "Open OpenWispr, then come back." }
    }

    func talk() {
        guard let proxy else { return }
        note = nil
        if here?.stage == .ready, info.state != .listening {
            document = proxy.documentIdentifier
            here?.start()
        } else if here?.isBusy == true {
            here?.finish()
        } else if info.state == .listening, let id = info.commandID {
            try? shared?.send(SessionCommand(id: id, action: .stop))
        } else if info.state == .ready {
            let command = SessionCommand(action: .start)
            request = (command.id, proxy.documentIdentifier)
            try? shared?.send(command)
        }
    }

    func cancel() {
        if here?.isBusy == true { return here?.cancel() ?? () }
        guard let id = info.commandID else { return }
        request = nil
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
    }

    private func insert(_ text: String) {
        let before = proxy?.documentContextBeforeInput?.last
        let full = before.map { $0.isWhitespace } ?? true ? text : " " + text
        proxy?.insertText(full)
        inserted = full
    }
}
