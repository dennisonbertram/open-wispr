import AppKit
import Combine
import SwiftUI

/// AppKit lifecycle owner: opens the database, builds the shell (Flow Bar, menu bar,
/// main window), and wires `AppActions`.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var database: DatabaseManager?
    private(set) public var model: AppModel!
    private var actions = AppActions()
    private var flowBar: FlowBarController!
    private var menuBar: MenuBarController!
    private var mainWindow: MainWindowController!
    private var cancellables = Set<AnyCancellable>()
    private let logger = PrivacyLogger(category: .app)

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)

        let openedDatabase: DatabaseManager?
        do {
            openedDatabase = try DatabaseManager()
        } catch {
            logger.log(.databaseOpened, detail: "open failed")
            openedDatabase = nil
        }
        database = openedDatabase

        model = AppModel(database: openedDatabase)
        actions = makeActions()

        flowBar = FlowBarController(initialState: .idle)
        menuBar = MenuBarController(model: model, actions: actions)
        mainWindow = MainWindowController(model: model, actions: actions)
        AppMenu.install(target: self)

        // Keep the Flow Bar in sync with model state.
        model.$flowBarState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.flowBar.render(state)
            }
            .store(in: &cancellables)
        flowBar.onAutoDismiss = { [weak self] in
            self?.model.flowBarState = .idle
        }
        flowBar.render(model.flowBarState)

        logger.log(.appLaunched, detail: "schema v\(openedDatabase?.appliedSchemaVersion ?? 0)")

        // STEP-01 shell: open the Editorial Paper window on launch.
        mainWindow.show()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow?.show()
        return true
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        try? database?.close()
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        true
    }

    // MARK: - Menu actions

    @objc public func openSettingsMenu(_ sender: Any?) {
        model.selectedSection = .settings
        mainWindow.show()
    }

    @objc public func showMeetingsMenu(_ sender: Any?) {
        model.selectedSection = .meetings
        mainWindow.show()
    }

    @objc public func showDictionaryMenu(_ sender: Any?) {
        model.selectedSection = .dictionary
        mainWindow.show()
    }

    @objc public func focusSearchMenu(_ sender: Any?) {
        model.selectedSection = .meetings
        mainWindow.show()
        model.requestSearchFocus()
    }

    // MARK: - Actions

    private func makeActions() -> AppActions {
        var actions = AppActions()
        actions.startRecording = { [weak self] in
            guard let self, let model = self.model else { return }
            _ = model.startManualRecording()
        }
        actions.stopRecording = { [weak self] in
            self?.model?.stopRecording()
        }
        actions.openMainWindow = { [weak self] section in
            guard let self, let model = self.model else { return }
            if let section {
                model.selectedSection = section
            }
            self.mainWindow.show()
        }
        actions.closePopover = { [weak self] in
            self?.menuBar?.closePopover()
        }
        actions.copyLastDictation = { [weak self] in
            self?.copyLastDictationToPasteboard()
        }
        actions.deleteMeeting = { [weak self] id in
            self?.model?.deleteMeeting(id: id)
        }
        actions.requestSearchFocus = { [weak self] in
            self?.model?.requestSearchFocus()
        }
        return actions
    }

    private func copyLastDictationToPasteboard() {
        guard let text = model?.lastDictation else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        logger.log(.insertionOutcome, detail: "copyLastDictation")
    }
}
