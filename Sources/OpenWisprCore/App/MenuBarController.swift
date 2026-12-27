import AppKit
import Combine
import SwiftUI

/// Owns the `NSStatusItem` and `VIEW-03` popover.
@MainActor
public final class MenuBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let model: AppModel
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        if let button = statusItem.button {
            button.image = Self.statusImage()
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.setAccessibilityLabel("OpenWispr menu bar")
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        }

        popover.contentSize = NSSize(width: 300, height: 330)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(model: model, actions: actions)
        )

        // Refresh the `● REC MM:SS` title every second while recording.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateStatusItem()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        model.$isRecordingMeeting
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)
        model.$recordingStartedAt
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)

        updateStatusItem()
    }

    public func invalidate() {
        timer?.invalidate()
        timer = nil
    }

    public var isPopoverShown: Bool { popover.isShown }

    public func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    public func showPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    public func closePopover() {
        popover.performClose(nil)
    }

    @objc private func togglePopover(_ sender: Any?) {
        togglePopover()
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        if model.isRecordingMeeting {
            let elapsed: Int64
            if let started = model.recordingStartedAt {
                elapsed = Int64(Date().timeIntervalSince(started) * 1000)
            } else {
                elapsed = 0
            }
            button.image = Self.statusImage()
            button.imagePosition = .imageLeading
            button.title = " ● REC \(DurationFormatter.clock(elapsed))"
            button.setAccessibilityLabel("OpenWispr — recording \(DurationFormatter.clock(elapsed))")
        } else {
            button.title = ""
            button.image = Self.statusImage()
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("OpenWispr menu bar")
        }
    }

    private static func statusImage() -> NSImage? {
        // Copied into the app by Scripts/dev-bundle.sh; a bare `swift run` has no bundle resources.
        if let url = Bundle.main.url(forResource: "menu-bar", withExtension: "svg"),
           let mark = NSImage(contentsOf: url), mark.size.height > 0 {
            let height: CGFloat = 14
            mark.size = NSSize(width: height * mark.size.width / mark.size.height, height: height)
            mark.isTemplate = true
            mark.accessibilityDescription = "OpenWispr"
            return mark
        }
        let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "OpenWispr")
        image?.isTemplate = true
        return image
    }
}
