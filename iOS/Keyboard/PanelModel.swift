import Observation
import UIKit

@MainActor @Observable
final class PanelModel {
    private(set) var info = SessionInfo()
    private(set) var levels = [Float](repeating: 0, count: SharedSession.levelCount)
    private(set) var hasAccess = true
    /// False where iOS draws its own globe under the panel.
    private(set) var needsGlobe = true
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

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func appear() {
        hasAccess = controller?.hasFullAccess ?? false
        if hasAccess { shared?.write(KeyboardSeen(fullAccess: true)) }
        needsGlobe = controller?.needsInputModeSwitchKey ?? true
        refresh()
        // Reading small files ten times a second also covers a stopped app, which can send no signal.
        timer = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
        if info.state == .listening { cancel() }
    }

    func refresh() {
        guard let shared else { return }
        let new = shared.session.trusted()
        if new.state != info.state || new.message != info.message {
            if new.state != .off || new.message != nil { note = new.message }
            info = new
        }
        if info.state == .listening { levels = shared.levels }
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
        if info.state == .listening, let id = info.commandID {
            try? shared?.send(SessionCommand(id: id, action: .stop))
        } else if info.state == .ready {
            let command = SessionCommand(action: .start)
            request = (command.id, proxy.documentIdentifier)
            try? shared?.send(command)
        }
    }

    func cancel() {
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

    func space() { proxy?.insertText(" ") }
    func newLine() { proxy?.insertText("\n") }
    func delete() { proxy?.deleteBackward() }
    func nextKeyboard() { controller?.advanceToNextInputMode() }

    private func insert(_ text: String) {
        let before = proxy?.documentContextBeforeInput?.last
        let full = before.map { $0.isWhitespace } ?? true ? text : " " + text
        proxy?.insertText(full)
        inserted = full
    }
}
