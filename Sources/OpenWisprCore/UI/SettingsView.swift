import AppKit
import Combine
import SwiftUI

/// `VIEW-06` — Settings (REQ-016, REQ-017).
public struct SettingsView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions
    @StateObject private var viewModel: SettingsViewModel
    @State private var permissions = TCCPreflightResult()
    private let permissionTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
        _viewModel = StateObject(wrappedValue: SettingsViewModel(
            database: model.database,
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
            privacySection
            permissionsSection
            shortcutsSection
            audioSection
            aiSection
            storageSection
            uninstallSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Setup & Permissions…", systemImage: "checklist") { actions.openOnboarding() }
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel("Open setup and permissions")
            }
        }
        .sheet(isPresented: Binding(
            get: { viewModel.showWipeConfirmation },
            set: { if !$0 { viewModel.cancelWipe() } }
        )) {
            WipeConfirmationSheet(viewModel: viewModel)
        }
        .onAppear {
            // Reflect the live app privacy state (e.g. after onboarding or validation).
            viewModel.privacyStatus = model.privacyStatus
            viewModel.refresh()
            model.privacyStatus = viewModel.privacyStatus
            permissions = SystemPermissionsService().currentStatus()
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

    private var privacySection: some View {
        Section {
            LabeledContent("Processing") { PrivacyPillView(status: viewModel.privacyStatus) }
        } footer: {
            footer("Everything runs on this Mac unless you add and validate your own provider below.")
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        Section {
            Label(listenerStatusText, systemImage: listenerIcon)
                .foregroundStyle(listenerStatusColor)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(PermissionKind.allCases) { kind in
                let state = permissions.state(for: kind)
                if state == .limited {
                    limitedPermissionRow(kind: kind, state: state)
                } else {
                    LabeledContent(kind.title) {
                        HStack(spacing: 10) {
                            Text(permissionLabel(kind: kind, state: state))
                            if state == .granted {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(EditorialPaper.brandTeal)
                                    .accessibilityHidden(true)
                            } else {
                                Button("Open Settings") { NSWorkspace.shared.open(kind.settingsDeepLink) }
                                    .accessibilityLabel("Open \(kind.title) settings")
                            }
                        }
                    }
                }
            }
            LabeledContent("After changing a permission") {
                HStack(spacing: 8) {
                    Button("Show App in Finder") { AppRelauncher.revealAppInFinder() }
                        .accessibilityLabel("Show Open Wispr in Finder to add it in System Settings")
                    Button("Restart Open Wispr") { AppRelauncher.restartIfAppBundle() }
                        .accessibilityLabel("Restart Open Wispr to apply permissions")
                }
            }
        } header: {
            Text("Permissions")
        } footer: {
            // The long recovery instructions only matter while something is missing.
            if !model.hotkeyListenerActive || accessibilityLimited {
                footer(systemSettingsHint)
            }
        }
    }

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
                PaperButton("Allow All Apps…", role: .primary) {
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
                return "Shortcut listener: Armed — but dictation insertion is limited to your chosen apps. Change Open Wispr to “Control your entire Mac and all apps” in System & App Protection Override to paste anywhere."
            }
            return "Shortcut listener: Active — hold your push-to-talk key to dictate."
        }
        return "Shortcut listener: Not active — grant Input Monitoring and \(ControlPermission.settingsName), then click Restart Open Wispr."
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
            return "Open System Settings → Privacy & Security → System & App Protection Override for accessibility (and Input Monitoring for the shortcut). Open Wispr is installed at \(Bundle.main.bundleURL.path). If it is listed under “Choose Apps”, change it to “Control your entire Mac and all apps” by removing it with “−” and re-adding it with “+” (choosing all apps) — or add each app you dictate into. Click Restart Open Wispr: macOS applies Input Monitoring and System & App Protection Override changes only to a newly launched process."
        }
        return "If OpenWispr is missing from a System Settings list, click “+” and choose it at \(Bundle.main.bundleURL.path). Toggle the switch on, then click Restart Open Wispr — macOS applies Input Monitoring and Accessibility only to a newly launched process. Builds are signed with a stable identity so grants persist across rebuilds."
    }

    private func permissionLabel(kind: PermissionKind, state: PermissionState) -> String {
        if kind == .systemAudio {
            return state == .granted ? "Verified" : "Verify in Setup"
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

    private var shortcutsSection: some View {
        Section("Shortcuts & Dictation") {
            Picker("Activation mode", selection: Binding(
                get: { viewModel.activationMode },
                set: { viewModel.setActivationMode($0) }
            )) {
                ForEach(ActivationMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .accessibilityLabel("Activation mode")
            Picker("Push-to-talk key", selection: Binding(
                get: { viewModel.primaryKey },
                set: { viewModel.setPrimaryKey($0) }
            )) {
                ForEach(PTTKey.allCases) { key in
                    Text(key.displayName).tag(key)
                }
            }
            .accessibilityLabel("Primary push-to-talk key")
            Picker("Second external key", selection: Binding(
                get: { viewModel.secondaryKey },
                set: { viewModel.setSecondaryKey($0) }
            )) {
                Text("None").tag(PTTKey?.none)
                ForEach(PTTKey.allCases.filter { $0 != viewModel.primaryKey }) { key in
                    Text(key.displayName).tag(PTTKey?.some(key))
                }
            }
            .accessibilityLabel("Second external push-to-talk key")
            if viewModel.isAltGrWarningVisible {
                Label("Right Option is AltGr on ISO keyboards and may type special characters. Prefer Right ⌘ or F13–F19 if you use AltGr layouts.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(EditorialPaper.accentAmber)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("ISO AltGr warning for Right Option")
            }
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
                    .accessibilityLabel("Paste restore delay in milliseconds")
                    Text("\(viewModel.pasteRestoreDelayMs) ms")
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
            } label: {
                rowLabel("Restore clipboard after", "How long to wait after pasting before your previous clipboard comes back. The default is 400 ms.")
            }
            toggle("Start meeting recordings automatically", "Skips the 10-second countdown when a meeting is detected.", isOn: viewModel.instantAutoStart) { viewModel.setInstantAutoStart($0) }
            toggle("Hide the Flow Bar while recording a meeting", "Keeps it out of view when you share your screen.", isOn: viewModel.hideFlowBarDuringScreenShare) { viewModel.setHideFlowBarDuringScreenShare($0) }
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
            if viewModel.micPriorityOrder.isEmpty {
                LabeledContent("Microphone", value: "System Default")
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
            footer("Open Wispr uses the first microphone in this list that is connected.")
        }
    }

    // MARK: - AI Processing & Optional BYO API

    @ViewBuilder
    private var aiSection: some View {
        Section("AI Processing") {
            toggle("Skip AI cleanup for dictation", "Fastest option. Text is inserted as transcribed, and your dictionary still applies.", isOn: viewModel.rawASROnly) { viewModel.setRawASROnly($0) }
            Picker("Meeting summaries", selection: Binding(
                get: { viewModel.summaryProviderSelection },
                set: { viewModel.setSummaryProviderSelection($0) }
            )) {
                ForEach(BYOProviderSelection.allCases) { selection in
                    Text(selection.title).tag(selection)
                }
            }
            .accessibilityLabel("Meeting Summary provider")
            Picker("Dictation cleanup", selection: Binding(
                get: { viewModel.dictationProviderSelection },
                set: { viewModel.setDictationProviderSelection($0) }
            )) {
                ForEach(BYOProviderSelection.allCases) { selection in
                    Text(selection.title).tag(selection)
                }
            }
            .accessibilityLabel("Dictation Cleanup provider")
        }
        BYOSettingsSection(viewModel: viewModel)
    }

    // MARK: - Storage

    @ViewBuilder
    private var storageSection: some View {
        Section("Storage") {
            Picker(selection: Binding(
                get: { viewModel.audioRetention },
                set: { viewModel.setAudioRetention($0) }
            )) {
                ForEach(AudioRetentionPolicy.allCases) { policy in
                    Text(policy.title).tag(policy)
                }
            } label: {
                rowLabel("Keep meeting audio", "Transcripts stay until you delete them.")
            }
            .accessibilityLabel("Raw meeting audio retention policy")
            LabeledContent {
                HStack(spacing: 8) {
                    TextField("Obsidian auto-export folder path", text: Binding(
                        get: { viewModel.obsidianFolder },
                        set: { viewModel.setObsidianFolder($0) }
                    ), prompt: Text("None"))
                    .labelsHidden()
                    if !viewModel.obsidianFolder.isEmpty {
                        Button("Clear") { viewModel.clearObsidianFolder() }
                    }
                    Button("Choose…") { chooseObsidianFolder() }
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
        Section("Saved Voices") {
            if viewModel.savedVoiceprints.isEmpty {
                Text("No saved voices. Turn on “Remember voice locally” when you name a speaker.")
                    .foregroundStyle(.secondary)
            }
            ForEach(viewModel.savedVoiceprints) { voiceprint in
                LabeledContent {
                    Button("Forget") { viewModel.forgetVoiceprint(id: voiceprint.id) }
                        .accessibilityLabel("Forget voiceprint \(voiceprint.displayName)")
                } label: {
                    rowLabel(voiceprint.displayName, "\(voiceprint.sampleCount) sample\(voiceprint.sampleCount == 1 ? "" : "s")")
                }
            }
        }
    }

    private var uninstallSection: some View {
        Section {
            LabeledContent {
                Button("Erase…", role: .destructive) { viewModel.requestWipe() }
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .accessibilityLabel("Uninstall Open Wispr and wipe all data")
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
