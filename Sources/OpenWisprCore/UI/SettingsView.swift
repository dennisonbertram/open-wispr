import AppKit
import Combine
import SwiftUI

/// `VIEW-06` — Settings (REQ-016, REQ-017).
public struct SettingsView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions
    @StateObject private var viewModel: SettingsViewModel
    @State private var permissions = TCCPreflightResult()
    @State private var showsAdvanced = false
    @State private var connectionsOn = false
    @State private var connectionDictationsOn = false
    @State private var copiedSetup = false
    @EnvironmentObject private var landscape: LandscapeState
    private let permissionTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
        _viewModel = StateObject(wrappedValue: SettingsViewModel(
            database: model.database,
            meetExtension: MeetExtension(),
            onHotkeysChanged: { config in
                actions.applyHotkeyConfiguration(config)
            },
            onPreferencesChanged: {
                actions.applyPreferences()
            },
            onWipeWillBegin: {
                actions.prepareForWipe()
            },
            onWipeCompleted: { summary in
                actions.wipeDidComplete(summary)
            }
        ))
    }

    public var body: some View {
        Form {
            Section {} footer: {
                VStack(alignment: .leading, spacing: 0) {
                    LandscapeSpace(state: landscape, height: 104)
                    talkKey
                }
            }
            // Permissions come first only while something still needs a decision.
            if needsPermissionHelp { permissionsSection }
            shortcutsSection
            if !needsPermissionHelp { permissionsSection }
            audioSection
            meetSection
            connectionsSection
            OmiSettingsSection(pendant: model.pendant)
            aiSection
            storageSection
            uninstallSection
        }
        .hairlineForm()
        .navigationTitle("Settings")
        .toolbar {
            WindowTools {
                Button("Setup & Permissions", systemImage: "checklist") { actions.openOnboarding() }
                    .buttonStyle(ToolButtonStyle())
                    .accessibilityLabel("Open setup and permissions")
            }
        }
        .sheet(isPresented: Binding(
            get: { viewModel.showWipeConfirmation },
            set: { if !$0 { viewModel.cancelWipe() } }
        )) {
            WipeConfirmationSheet(viewModel: viewModel, waitForModelLoading: actions.waitForModelLoading)
        }
        .onAppear {
            landscape.start = 0
            landscape.show(VoiceMap(dictations: model.dictations))
            // Reflect the live app privacy state (e.g. after onboarding or validation).
            viewModel.privacyStatus = model.privacyStatus
            viewModel.refresh()
            model.privacyStatus = viewModel.privacyStatus
            permissions = SystemPermissionsService().currentStatus()
            connectionsOn = UserDefaults.standard.bool(forKey: MCPServer.enabledKey)
            connectionDictationsOn = UserDefaults.standard.bool(forKey: MCPServer.dictationsKey)
            copiedSetup = false
        }
        .onReceive(permissionTimer) { _ in
            permissions = SystemPermissionsService().currentStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions = SystemPermissionsService().currentStatus()
        }
        .onChange(of: viewModel.privacyStatus) { _, newValue in
            model.privacyStatus = newValue
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        Section {
            Label(listenerStatusText, systemImage: listenerIcon)
                .foregroundStyle(listenerStatusColor)
                .fixedSize(horizontal: false, vertical: true)
            // Granted permissions need no row; only what still needs a decision is listed.
            ForEach(PermissionKind.allCases.filter { permissions.state(for: $0) != .granted }) { kind in
                let state = permissions.state(for: kind)
                if state == .limited {
                    limitedPermissionRow(kind: kind, state: state)
                } else {
                    LabeledContent(kind.title) {
                        if kind == .systemAudio {
                            Button("Test in Setup") { actions.openOnboarding() }
                        } else if state == .notDetermined {
                            Button("Set Up") { actions.openOnboarding() }
                                .accessibilityLabel("Set up \(kind.title)")
                        } else {
                            Button("Open Settings") { NSWorkspace.shared.open(kind.settingsDeepLink) }
                                .accessibilityLabel("Open \(kind.title) settings")
                        }
                    }
                }
            }
            if needsPermissionHelp {
                LabeledContent("After changing a permission") {
                    HStack(spacing: 8) {
                        Button("Show App in Finder") { AppRelauncher.revealAppInFinder() }
                            .accessibilityLabel("Show OpenWispr in Finder to add it in System Settings")
                        Button("Restart OpenWispr") { AppRelauncher.restartIfAppBundle() }
                            .fixedSize()
                            .accessibilityLabel("Restart OpenWispr to apply permissions")
                    }
                }
            }
        } header: {
            Text("Permissions")
        } footer: {
            if needsPermissionHelp { footer(systemSettingsHint) }
        }
    }

    /// Recovery help only matters while the shortcut is not fully working.
    private var needsPermissionHelp: Bool { !model.hotkeyListenerActive || accessibilityLimited }
    private var accessibilityLimited: Bool { permissions.accessibility == .limited }

    /// Full-width vertical layout for the macOS 27.3+ “Choose Apps” state so the
    /// title, summary, structured steps, and action are never squeezed into one row.
    private func limitedPermissionRow(kind: PermissionKind, state: PermissionState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(EditorialPaper.accentAmber)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(kind.title)
                            .font(EditorialPaper.label)
                            .foregroundStyle(EditorialPaper.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(permissionLabel(kind: kind, state: state))
                                .statusCapsule(EditorialPaper.accentAmber)
                    }
                    Text(ControlPermission.limitedSummary)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            GuidanceStepsCallout(accessibilityLabel: "How to allow all apps: \(ControlPermission.guidance)")
            HStack(spacing: 8) {
                PaperButton("Allow All Apps", role: .primary) {
                    NSWorkspace.shared.open(kind.settingsDeepLink)
                }
                .accessibilityLabel("Allow all apps for \(kind.title)")
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title): \(permissionLabel(kind: kind, state: state))")
    }

    private var listenerStatusText: String {
        if model.hotkeyListenerActive {
            if accessibilityLimited {
                return "The shortcut works, but only in the apps you chose. To dictate anywhere, choose “Override System Protections” for OpenWispr in System & App Protection Override."
            }
            return "Ready. Hold your push-to-talk key and speak."
        }
        return "The shortcut is off. Allow Input Monitoring and \(ControlPermission.settingsName), then click Restart OpenWispr."
    }

    private var listenerIcon: String {
        if model.hotkeyListenerActive && !accessibilityLimited { return "checkmark.circle.fill" }
        return "exclamationmark.circle"
    }

    private var listenerStatusColor: Color {
        if model.hotkeyListenerActive && !accessibilityLimited { return EditorialPaper.brandTeal }
        return EditorialPaper.accentAmber
    }

    private var systemSettingsHint: String {
        if ControlPermission.usesProtectionOverride {
            return "\(ControlPermission.guidance) OpenWispr is installed at \(Bundle.main.bundleURL.path)."
        }
        return "If OpenWispr is missing from a System Settings list, click “+” and choose it at \(Bundle.main.bundleURL.path). Toggle the switch on, then click Restart OpenWispr so the change takes effect."
    }

    private func permissionLabel(kind: PermissionKind, state: PermissionState) -> String {
        if kind == .systemAudio {
            return state == .granted ? "Working" : "Test in Setup"
        }
        switch state {
        case .granted: return "Granted"
        case .limited: return "Limited"
        case .denied: return "Not granted"
        case .notDetermined: return "Not requested"
        case .restricted: return "Restricted"
        case .unknown: return "Unknown"
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Row title with secondary explanatory text, as in System Settings.
    @ViewBuilder
    private func rowLabel(_ title: String, _ detail: String) -> some View {
        Text(title)
        Text(detail)
    }

    // MARK: - Shortcuts & Dictation

    /// The push-to-talk key, drawn as a key. Clicking it offers the others.
    private var talkKey: some View {
        HStack(spacing: 26) {
            Menu {
                Picker("Push-to-talk key", selection: Binding(
                    get: { viewModel.primaryKey },
                    set: { viewModel.setPrimaryKey($0) }
                )) {
                    ForEach(PTTKey.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(viewModel.primaryKey == .fn ? "fn" : viewModel.primaryKey.displayName)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .frame(width: 112, height: 112)
                    .contentShape(.rect(cornerRadius: 28))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .glassChromeSurface(cornerRadius: 28, interactive: true)
            .accessibilityLabel("Push-to-talk key")
            .accessibilityValue(viewModel.primaryKey.displayName)
            VStack(alignment: .leading, spacing: 5) {
                Text(viewModel.activationMode == .hold ? "Hold and talk" : "Press and talk").pageTitle()
                    .accessibilityAddTraits(.isHeader)
                Text("Your push-to-talk key. Click it to choose another.")
                    .font(.system(size: 16))
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
        }
    }

    private var shortcutsSection: some View {
        Section {
            MenuPicker("Activation mode", value: viewModel.activationMode.title, selection: Binding(
                get: { viewModel.activationMode },
                set: { viewModel.setActivationMode($0) }
            )) {
                ForEach(ActivationMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            MenuPicker("Second key", value: viewModel.secondaryKey?.displayName ?? "None", selection: Binding(
                get: { viewModel.secondaryKey },
                set: { viewModel.setSecondaryKey($0) }
            )) {
                Text("None").tag(PTTKey?.none)
                ForEach(PTTKey.allCases.filter { $0 != viewModel.primaryKey }) { key in
                    Text(key.displayName).tag(PTTKey?.some(key))
                }
            }
            if viewModel.isAltGrWarningVisible {
                Label("Right Option is AltGr on ISO keyboards and may type special characters. Prefer Right ⌘ or F13–F19 if you use AltGr layouts.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(EditorialPaper.accentAmber)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("ISO AltGr warning for Right Option")
            }
            toggle("Start meeting recordings automatically", "Starts as soon as a call is detected, without asking.", isOn: viewModel.instantAutoStart) { viewModel.setInstantAutoStart($0) }
            toggle("Hide the Flow Bar while recording a meeting", "Keeps it out of view when you share your screen.", isOn: viewModel.hideFlowBarDuringScreenShare) { viewModel.setHideFlowBarDuringScreenShare($0) }
            DisclosureRow(title: "Advanced", isExpanded: $showsAdvanced)
            if showsAdvanced {
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(viewModel.pasteRestoreDelayMs) },
                                set: { viewModel.setPasteRestoreDelay(Int($0.rounded())) }
                            ),
                            in: 150...800,
                            step: 50
                        )
                        .frame(width: 160)
                        .accessibilityLabel("Restore clipboard after")
                        Text(String(format: "%.2f s", Double(viewModel.pasteRestoreDelayMs) / 1000))
                            .monospacedDigit()
                            .frame(width: 52, alignment: .trailing)
                    }
                } label: {
                    rowLabel("Restore clipboard after", "Raise this if an app pastes your old clipboard instead of your words.")
                }
            }
        } header: {
            Text("Shortcuts & Dictation")
        } footer: {
            footer(viewModel.activationMode == .hold
                ? "Tap the key twice to keep listening, and once more to finish. Tap it three times right after dictating to delete what you said."
                : "Tap the key three times right after dictating to delete what you said.")
        }
    }

    private func toggle(_ title: String, _ detail: String, isOn: Bool, onChange: @escaping @MainActor (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { newValue in onChange(newValue) })) {
            rowLabel(title, detail)
        }
    }

    // MARK: - Audio & Microphones

    private var audioSection: some View {
        Section {
            toggle("Prefer the built-in microphone for dictation", "Used for push-to-talk even when a headset is connected.", isOn: viewModel.preferBuiltInMicForPTT) { viewModel.setPreferBuiltInMic($0) }
            if viewModel.micPriorityOrder.count < 2 {
                LabeledContent("Microphone", value: viewModel.micPriorityOrder.first ?? "System Default")
            } else {
                ForEach(Array(viewModel.micPriorityOrder.enumerated()), id: \.offset) { index, name in
                    LabeledContent("\(index + 1). \(name)") {
                        HStack(spacing: 4) {
                            Button("Move \(name) up", systemImage: "chevron.up") {
                                viewModel.moveMicDevice(at: index, offset: -1)
                            }
                            .disabled(index == 0)
                            Button("Move \(name) down", systemImage: "chevron.down") {
                                viewModel.moveMicDevice(at: index, offset: 1)
                            }
                            .disabled(index == viewModel.micPriorityOrder.count - 1)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("Microphones")
        } footer: {
            if viewModel.micPriorityOrder.count > 1 { footer("OpenWispr uses the first one that is connected.") }
        }
    }

    // MARK: - AI Processing & Optional BYO API

    @ViewBuilder
    private var aiSection: some View {
        Section {
            toggle("Skip AI cleanup for dictation", "Faster. Your dictionary still applies.", isOn: viewModel.rawASROnly) { viewModel.setRawASROnly($0) }
            MenuPicker("Meeting summaries", value: viewModel.summaryProviderSelection.title, selection: Binding(
                get: { viewModel.summaryProviderSelection },
                set: { viewModel.setSummaryProviderSelection($0) }
            )) {
                ForEach(BYOProviderSelection.allCases) { selection in
                    Text(selection.title).tag(selection)
                }
            }
            MenuPicker("Dictation cleanup", value: viewModel.dictationProviderSelection.title, selection: Binding(
                get: { viewModel.dictationProviderSelection },
                set: { viewModel.setDictationProviderSelection($0) }
            )) {
                ForEach(BYOProviderSelection.allCases) { selection in
                    Text(selection.title).tag(selection)
                }
            }
        } header: {
            Text("AI Processing")
        } footer: {
            footer("Everything runs on this Mac unless you add your own AI provider.")
        }
        BYOSettingsSection(viewModel: viewModel)
    }

    // MARK: - Google Meet

    private var meetSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    if viewModel.meetNamesOn {
                        Button("Turn Off") { viewModel.turnOffMeetNames() }
                            .accessibilityLabel("Turn off names from Google Meet")
                        Button("Show Folder") { showMeetFolder() }
                            .accessibilityLabel("Show the Chrome extension folder")
                    } else {
                        Button("Set Up") { showMeetFolder() }
                            .accessibilityLabel("Set up names from Google Meet")
                    }
                }
            } label: {
                rowLabel("Use names from Google Meet", "Transcripts show who spoke in calls you join in Chrome.")
            }
        } header: {
            Text("Google Meet")
        } footer: {
            if let error = viewModel.meetNamesError {
                Text(error).foregroundStyle(EditorialPaper.accentDangerText)
            } else if viewModel.meetNamesOn {
                footer("To add the extension, open chrome://extensions in Chrome, turn on Developer mode, click Load unpacked and choose the MeetExtension folder.")
            }
        }
    }

    private func showMeetFolder() {
        guard let folder = viewModel.setUpMeetNames() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    // MARK: - Connections

    private var connectionsSection: some View {
        Section {
            toggle("Let other apps read your meetings", "Claude, Cursor and similar apps can search and read them.", isOn: connectionsOn) {
                connectionsOn = $0
                UserDefaults.standard.set($0, forKey: MCPServer.enabledKey)
            }
            if connectionsOn {
                toggle("Include dictation history", "They can also search what you have dictated.", isOn: connectionDictationsOn) {
                    connectionDictationsOn = $0
                    UserDefaults.standard.set($0, forKey: MCPServer.dictationsKey)
                }
            }
            LabeledContent {
                Menu(copiedSetup ? "Copied" : "Copy Setup") {
                    Button("Command for Claude Code") { copySetup(MCPServer.claudeCodeCommand) }
                    Button("JSON for Claude Desktop and Cursor") { copySetup(MCPServer.jsonConfiguration) }
                }
                .fixedSize()
            } label: {
                rowLabel("Add OpenWispr to an app", "Run the command in Terminal, or paste the JSON into the app's MCP settings.")
            }
        } header: {
            Text("Connections")
        } footer: {
            footer("A connected app may send what it reads to its own AI service.")
        }
    }

    private func copySetup(_ setup: (String) -> String) {
        guard let executable = Bundle.main.executableURL?.path else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(setup(executable), forType: .string)
        copiedSetup = true
    }

    // MARK: - Storage

    @ViewBuilder
    private var storageSection: some View {
        Section("Storage") {
            MenuPicker("Keep meeting audio", detail: "Transcripts stay until you delete them.", value: viewModel.audioRetention.title, selection: Binding(
                get: { viewModel.audioRetention },
                set: { viewModel.setAudioRetention($0) }
            )) {
                ForEach(AudioRetentionPolicy.allCases) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    TextField("Obsidian auto-export folder path", text: Binding(
                        get: { viewModel.obsidianFolder },
                        set: { viewModel.setObsidianFolder($0) }
                    ), prompt: Text("None"))
                    .labelsHidden()
                    .frame(width: 180)
                    if !viewModel.obsidianFolder.isEmpty {
                        Button("Clear") { viewModel.clearObsidianFolder() }
                    }
                    Button("Choose") { chooseObsidianFolder() }
                }
            } label: {
                rowLabel("Obsidian export folder", "Finished meetings are saved here as Markdown.")
            }
            LabeledContent("Storage used") {
                HStack(spacing: 10) {
                    Text(viewModel.footprintLabel)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([viewModel.dataRoot]) }
                }
            }
        }
        if !viewModel.savedVoiceprints.isEmpty {
            Section("Saved Voices") {
                ForEach(viewModel.savedVoiceprints) { voiceprint in
                    LabeledContent(voiceprint.displayName) {
                        Button("Forget") { viewModel.forgetVoiceprint(id: voiceprint.id) }
                            .accessibilityLabel("Forget the voice of \(voiceprint.displayName)")
                    }
                }
            }
        }
    }

    private var uninstallSection: some View {
        Section {
            LabeledContent {
                Button("Erase", role: .destructive) { viewModel.requestWipe() }
                    .tint(EditorialPaper.accentDangerText)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .accessibilityLabel("Uninstall OpenWispr and wipe all data")
            } label: {
                rowLabel("Uninstall and erase all data", "Removes models, meetings, audio, saved API keys, preferences and the login item.")
            }
        } footer: {
            if let error = viewModel.errorMessage {
                Text(error).foregroundStyle(EditorialPaper.accentDangerText)
            }
        }
    }

    private func chooseObsidianFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Obsidian Auto-Export Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.setObsidianFolder(url.path)
        }
    }
}

/// A row with its current choice in the accent colour, as in the iPhone app. A plain `Picker` draws a grey box.
private struct MenuPicker<Value: Hashable, Options: View>: View {
    let title: String
    let detail: String?
    let value: String
    let selection: Binding<Value>
    let options: Options

    init(_ title: String, detail: String? = nil, value: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        (self.title, self.detail, self.value, self.selection) = (title, detail, value, selection)
        self.options = options()
    }

    var body: some View {
        LabeledContent {
            Menu {
                Picker(title, selection: selection) { options }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 5) {
                    Text(value).fontWeight(.medium)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(EditorialPaper.brandTeal)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel(title)
            .accessibilityValue(value)
        } label: {
            Text(title)
            if let detail { Text(detail) }
        }
    }
}

/// The pendant in Settings, under Accessories.
struct OmiSettingsSection: View {
    @ObservedObject var pendant: OmiPendant

    var body: some View {
        Section("Accessories") {
            LabeledContent {
                if pendant.state == .off || pendant.state == .noAnswer {
                    Button("Connect Omi") { pendant.connect() }
                } else {
                    HStack(spacing: 8) {
                        if pendant.state == .notAllowed {
                            Button("Open Settings") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                            }
                        }
                        Button(pendant.isRemembered ? "Forget" : "Cancel") { pendant.forget() }
                            .disabled(pendant.isRecording)
                    }
                }
            } label: {
                Text(pendant.name ?? "Omi pendant")
                Text(status)
            }
        }
    }

    private var status: String {
        switch pendant.state {
        case .off: "Record meetings with the pendant as the microphone."
        case .bluetoothOff: "Bluetooth is off."
        case .notAllowed: "OpenWispr is not allowed to use Bluetooth."
        case .searching: "Searching. Switch the pendant on and keep it close."
        case .connecting: "Connecting."
        case .lost: "Disconnected. It reconnects when the pendant is back in range."
        case .unknownFormat: "This pendant sends audio in a format OpenWispr cannot read."
        case .noAnswer: "Your Omi pendant did not answer. Switch it off and on, then try again."
        case .connected: details("Recording")
        case .idle: details(pendant.nearby ? "Nearby" : "Not nearby")
        }
    }

    private func details(_ first: String) -> String {
        [first, pendant.battery.map { "battery \($0)%" }, pendant.firmware.map { "firmware \($0)" }]
            .compactMap { $0 }.joined(separator: ", ")
    }
}
