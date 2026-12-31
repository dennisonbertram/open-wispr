import AppKit

/// The menu that opens from the pill: paste the last dictation or one of the few before it, or open the app.
@MainActor
final class RecentDictationsMenu: NSMenu {
    private let paste: (Dictation) -> Void
    private let copyLast: () -> Void
    private let open: (AppModel.SidebarSection) -> Void

    init(dictations: [Dictation], paste: @escaping (Dictation) -> Void, copyLast: @escaping () -> Void, open: @escaping (AppModel.SidebarSection) -> Void) {
        self.paste = paste
        self.copyLast = copyLast
        self.open = open
        super.init(title: "")
        autoenablesItems = false

        if let last = dictations.first {
            add("Paste Last Dictation", "text.insert", #selector(pasteChosen), last)
            if #available(macOS 14.4, *) { items.last?.subtitle = Self.preview(last.text) }
            add("Copy Last Dictation", "doc.on.doc", #selector(copyChosen))
        } else {
            add("No dictations yet", nil, nil)
            items.last?.isEnabled = false
        }
        let earlier = dictations.dropFirst().prefix(4)
        if !earlier.isEmpty {
            addItem(.separator())
            addItem(.sectionHeader(title: "Paste Earlier"))
            for dictation in earlier { add(Self.preview(dictation.text), nil, #selector(pasteChosen), dictation) }
        }
        addItem(.separator())
        add("Open History", "clock", #selector(historyChosen))
        add("Open OpenWispr", "macwindow", #selector(appChosen))
    }

    required init(coder: NSCoder) { fatalError("not used") }

    /// One line, short enough for a menu.
    static func preview(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 48 ? line.prefix(47).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    private func add(_ title: String, _ symbol: String?, _ action: Selector?, _ dictation: Dictation? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = dictation
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        addItem(item)
    }

    @objc private func pasteChosen(_ item: NSMenuItem) {
        if let dictation = item.representedObject as? Dictation { paste(dictation) }
    }
    @objc private func copyChosen() { copyLast() }
    @objc private func historyChosen() { open(.history) }
    @objc private func appChosen() { open(.meetings) }
}
