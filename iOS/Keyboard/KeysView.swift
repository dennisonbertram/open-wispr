import UIKit

/// The letter, number and symbol keys. One view takes every touch, so fast typing with two thumbs
/// never loses a letter: a new touch finishes the one before it.
final class KeysView: UIView, UIInputViewAudioFeedback {
    enum Key: Equatable { case text(String), shift, delete, page(Page), globe, space, microphone, newLine }
    enum Microphone { case off, on, busy }
    enum Page { case letters, numbers, symbols }
    enum Shift { case off, on, locked }

    /// The text of a key, and for a letter where the finger was.
    var insert: (String, Predictor.Tap?) -> Void = { _, _ in }
    var deleteBack: () -> Void = {}
    var nextKeyboard: () -> Void = {}
    var talk: () -> Void = {}
    var microphone = Microphone.off { didSet { if microphone != oldValue { restyle() } } }
    /// The text before the cursor, for capital letters and the double-space full stop.
    var before: () -> String? = { nil }
    var capitalization = UITextAutocapitalizationType.sentences
    var needsGlobe = false { didSet { if needsGlobe != oldValue { rebuild() } } }
    var returnTitle = "return" { didSet { if returnTitle != oldValue { rebuild() } } }

    private(set) var page = Page.letters
    private var shift = Shift.off
    private var caps: [(key: Key, view: UILabel)] = []
    private var active: (touch: UITouch, index: Int, point: CGPoint)?
    private var repeating: Timer?
    private var lastShiftTap = Date.distantPast

    var enableInputClicksWhenVisible: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        rebuild()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: KeysView, _: UITraitCollection) in view.restyle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var rows: [[Key]] {
        func keys(_ text: String) -> [Key] { text.map { .text(String($0)) } }
        let bottom: [Key] = [.page(page == .letters ? .numbers : .letters)] + (needsGlobe ? [.globe] : []) + [.space, .microphone, .newLine]
        switch page {
        case .letters: return [keys("qwertyuiop"), keys("asdfghjkl"), [.shift] + keys("zxcvbnm") + [.delete], bottom]
        case .numbers: return [keys("1234567890"), keys("-/:;()$&@\""), [.page(.symbols)] + keys(".,?!'") + [.delete], bottom]
        case .symbols: return [keys("[]{}#%^*+="), keys("_\\|~<>€£¥•"), [.page(.numbers)] + keys(".,?!'") + [.delete], bottom]
        }
    }

    private func rebuild() {
        stop()
        caps.forEach { $0.view.removeFromSuperview() }
        caps = rows.joined().map { key in
            let label = UILabel()
            label.textAlignment = .center
            label.layer.cornerRadius = 10
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            label.adjustsFontSizeToFitWidth = true
            label.isAccessibilityElement = true
            addSubview(label)
            return (key, label)
        }
        restyle()
        setNeedsLayout()
    }

    private func restyle() {
        for (index, cap) in caps.enumerated() {
            let pressed = active?.index == index
            let dark = traitCollection.userInterfaceStyle == .dark
            let plain: UIColor = dark ? .white.withAlphaComponent(0.28) : .white
            let down: UIColor = dark ? .white.withAlphaComponent(0.14) : .black.withAlphaComponent(0.10)
            var color = pressed ? down : plain
            cap.view.textColor = .label
            cap.view.font = .systemFont(ofSize: 18)
            cap.view.accessibilityTraits = .keyboardKey
            switch cap.key {
            case let .text(text):
                let shown = page == .letters && shift != .off ? text.uppercased() : text
                cap.view.text = shown
                cap.view.font = .systemFont(ofSize: shown == text ? 25 : 22.5)
                cap.view.accessibilityLabel = shown
            case .space:
                cap.view.text = nil
                cap.view.accessibilityLabel = "Space"
            case .shift:
                symbol(cap.view, shift == .locked ? "capslock.fill" : shift == .on ? "shift.fill" : "shift")
                cap.view.accessibilityLabel = shift == .locked ? "Caps lock on" : shift == .on ? "Shift on" : "Shift"
            case .delete:
                symbol(cap.view, pressed ? "delete.left.fill" : "delete.left")
                cap.view.accessibilityLabel = "Delete"
            case .globe:
                symbol(cap.view, "globe")
                cap.view.accessibilityLabel = "Next keyboard"
            case .microphone:
                symbol(cap.view, microphone == .on ? "stop.fill" : "mic", microphone == .on ? .white : microphone == .busy ? .tertiaryLabel : .label)
                if microphone == .on { color = UIColor(Theme.recording).withAlphaComponent(pressed ? 0.7 : 1) }
                cap.view.accessibilityLabel = microphone == .on ? "Finish dictation" : "Dictate"
            case .newLine:
                if returnTitle == "return" { symbol(cap.view, "return") } else { cap.view.text = returnTitle }
                cap.view.accessibilityLabel = returnTitle
            case let .page(target):
                cap.view.text = target == .letters ? "ABC" : target == .numbers ? "123" : "#+="
                cap.view.accessibilityLabel = target == .letters ? "Letters" : target == .numbers ? "Numbers" : "Symbols"
            }
            cap.view.backgroundColor = color
        }
    }

    private func symbol(_ label: UILabel, _ name: String, _ color: UIColor = .label) {
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))?.withTintColor(color, renderingMode: .alwaysOriginal)
        let attachment = NSTextAttachment()
        attachment.image = image
        label.attributedText = NSAttributedString(attachment: attachment)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Measured on Apple's keyboard. iOS sets this view in from the screen's edge on some iPhones.
        let gap: CGFloat = 6, rowGap: CGFloat = 11
        let side = max(0, 6.67 - ((window?.windowScene?.screen.bounds.width ?? bounds.width) - bounds.width) / 2)
        let width = bounds.width - side * 2, unit = (width - gap * 9) / 10
        let height = (bounds.height - rowGap * 3) / 4
        let wide = unit * 1.5 + gap / 2, edge = unit * 1.35
        var index = 0
        for (rowIndex, row) in rows.enumerated() {
            let sizes: [CGFloat] = row.map { key in
                switch key {
                case .text: rowIndex == 2 && page != .letters ? (width - 2 * edge - 2 * 15 - gap * 4) / 5 : unit
                case .shift, .delete: edge
                case .page: rowIndex == 2 ? edge : wide
                case .globe, .microphone: unit
                case .newLine: wide
                case .space: width - wide * 2 - unit * (needsGlobe ? 2 : 1) - gap * CGFloat(row.count - 1)
                }
            }
            // Shift and delete sit at the edges, with the letters in the middle.
            let extra = rowIndex == 2 ? (width - sizes.reduce(0, +) - gap * CGFloat(row.count - 1)) / 2 : 0
            var x = rowIndex == 2 ? side : side + (width - sizes.reduce(0, +) - gap * CGFloat(row.count - 1)) / 2
            for (place, size) in sizes.enumerated() {
                if place == row.count - 1 { x += extra }
                caps[index].view.frame = CGRect(x: x, y: CGFloat(rowIndex) * (height + rowGap), width: size, height: height)
                x += size + gap + (place == 0 ? extra : 0)
                index += 1
            }
        }
    }

    // MARK: Touches

    /// The nearest key, so the gaps between keys work too.
    private func key(at point: CGPoint) -> Int? {
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
        }
        return caps.indices.min { distance(caps[$0].view.frame) < distance(caps[$1].view.frame) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            finish()
            guard let index = key(at: touch.location(in: self)) else { continue }
            UIDevice.current.playInputClick()
            // Recording starts and ends as the finger goes down.
            if caps[index].key == .microphone { talk(); continue }
            active = (touch, index, touch.location(in: self))
            restyle()
            if caps[index].key == .delete {
                deleteBack()
                refreshShift()
                var count = 0
                let timer = Timer(fire: Date().addingTimeInterval(0.45), interval: 0.09, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        count += 1
                        // After two seconds whole words go.
                        let word = self?.before()?.split(separator: " ", omittingEmptySubsequences: false).last?.count ?? 0
                        for _ in 0..<(count > 22 ? max(1, word + 1) : 1) { self?.deleteBack() }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                repeating = timer
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let current = active, touches.contains(current.touch), caps[current.index].key != .delete,
              let index = key(at: current.touch.location(in: self)), index != current.index, ![.delete, .microphone].contains(caps[index].key) else { return }
        active = (current.touch, index, current.touch.location(in: self))
        restyle()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let active, touches.contains(active.touch) { finish() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        stop()
        restyle()
    }

    private func stop() {
        repeating?.invalidate()
        repeating = nil
        active = nil
    }

    private func finish() {
        guard let active else { return }
        let key = caps[active.index].key, tap = tap(at: active.point)
        stop()
        press(key, tap)
        restyle()
    }

    /// A place on the letter keys, counted in keys from the middle of Q.
    private func tap(at point: CGPoint) -> Predictor.Tap? {
        guard page == .letters, caps.count > 10 else { return nil }
        let q = caps[0].view.frame, w = caps[1].view.frame, a = caps[10].view.frame
        guard w.minX > q.minX, a.minY > q.minY else { return nil }
        return .init(x: Float((point.x - q.midX) / (w.minX - q.minX)), y: Float((point.y - q.midY) / (a.minY - q.minY)))
    }

    func press(_ key: Key, _ tap: Predictor.Tap? = nil) {
        switch key {
        case let .text(text):
            insert(page == .letters && shift != .off ? text.uppercased() : text, tap)
            if shift == .on { shift = .off }
            // An apostrophe belongs to a word, so the letters come back.
            if text == "'" { show(.letters) }
        case .space:
            let text = before() ?? ""
            if text.hasSuffix(" "), let last = text.dropLast().last, last.isLetter || last.isNumber {
                insert(". ", nil) // Takes the place of the space.
            } else {
                insert(" ", nil)
            }
            show(.letters)
            refreshShift()
        case .newLine:
            insert("\n", nil)
            refreshShift()
        case .shift:
            let doubleTap = Date().timeIntervalSince(lastShiftTap) < 0.35
            lastShiftTap = Date()
            shift = doubleTap ? .locked : shift == .off ? .on : .off
        case .delete: break // Done when the finger went down.
        case .globe: nextKeyboard()
        case .microphone: talk()
        case let .page(page): show(page)
        }
    }

    private func show(_ new: Page) {
        guard new != page else { return }
        page = new
        rebuild()
    }

    /// Starts sentences with a capital letter, when the text field wants that.
    func refreshShift() {
        guard shift != .locked else { return }
        let text = before() ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let starts = switch capitalization {
        case .allCharacters: true
        case .words: text.isEmpty || text.last?.isWhitespace == true
        case .sentences: trimmed.isEmpty || trimmed.last == "\n" || (text.last == " " && ".?!".contains(trimmed.last ?? " "))
        default: false
        }
        shift = starts ? .on : .off
        restyle()
    }

    /// VoiceOver activates a key by double tap.
    override func accessibilityActivate() -> Bool { false }
    override var accessibilityElements: [Any]? {
        get {
            // iOS holds these weakly, so the view has to keep them.
            while elements.count < caps.count { elements.append(KeyElement(accessibilityContainer: self)) }
            return zip(caps.indices, zip(caps, elements)).map { index, pair in
                let (cap, element) = pair
                element.accessibilityLabel = cap.view.accessibilityLabel
                element.accessibilityTraits = .keyboardKey
                element.accessibilityFrameInContainerSpace = cap.view.frame
                element.run = { [weak self] in
                    guard let self, self.caps.indices.contains(index) else { return }
                    if cap.key == .delete { self.deleteBack() } else { self.press(cap.key) }
                    self.restyle()
                }
                return element
            }
        }
        set {}
    }

    private var elements: [KeyElement] = []

    private final class KeyElement: UIAccessibilityElement {
        var run: () -> Void = {}
        override func accessibilityActivate() -> Bool { run(); return true }
    }
}
