import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private lazy var model = PanelModel(controller: self)
    private let keys = KeysView()
    private lazy var height = view.heightAnchor.constraint(equalToConstant: 265)

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: PanelView(model: model))
        host.view.backgroundColor = .clear
        // iOS ignores touches where a keyboard is fully clear, such as between the keys.
        view.backgroundColor = .white.withAlphaComponent(0.01)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        keys.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keys)
        keys.insert = { [weak self] in self?.model.type($0, $1) }
        keys.talk = { [weak self] in self?.model.pressMicrophone() }
        model.stateChanged = { [weak self] in self?.keys.microphone = $0 }
        model.typed = { [weak self] in self?.keys.refreshShift() }
        keys.deleteBack = { [weak self] in self?.model.deleteBack() }
        keys.before = { [weak self] in self?.textDocumentProxy.documentContextBeforeInput }
        keys.nextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        height.priority = .init(999)
        let fill = keys.widthAnchor.constraint(equalTo: view.widthAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            keys.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -Self.strip),
            host.view.leadingAnchor.constraint(equalTo: keys.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: keys.trailingAnchor),
            keys.topAnchor.constraint(equalTo: host.view.bottomAnchor, constant: 4),
            keys.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            keys.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            keys.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            keys.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            fill,
        ])
        host.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.appear()
        textDidChange(nil)
    }

    /// The space above the keys. iOS adds a few points of its own, which makes Apple's 52.
    private static let strip: CGFloat = if #available(iOS 27, *) { 47 } else { 38 }

    /// Apple's keys are taller on wide iPhones.
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        height.constant = Self.strip + (view.bounds.width > 420 ? 213 : 205)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        keys.needsGlobe = needsInputModeSwitchKey
        keys.capitalization = textDocumentProxy.autocapitalizationType ?? .sentences
        keys.returnTitle = switch textDocumentProxy.returnKeyType {
        case .go: "go"
        case .search, .google, .yahoo: "search"
        case .send: "send"
        case .next: "next"
        case .done: "done"
        case .join: "join"
        default: "return"
        }
        keys.refreshShift()
        model.suggest()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.disappear()
    }

    /// Extensions have no direct way to open their app, so the request goes up the responder chain.
    func open(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}
