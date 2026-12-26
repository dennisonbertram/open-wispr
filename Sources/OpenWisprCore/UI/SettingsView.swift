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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                permissionsCard
                shortcutsCard
                audioCard
                aiSectionCard
                storageCard
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { AppWindowGlassBackground() }
        .overlay { WipeConfirmationOverlay(viewModel: viewModel) }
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(EditorialPaper.displayTitle(26))
                        .foregroundStyle(EditorialPaper.textPrimary)
                    Text("Everything runs locally on this Mac unless you explicitly validate and enable a BYO provider.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PaperButton("Setup & Permissions…", systemImage: "checklist", role: .secondary) {
                    actions.openOnboarding()
                }
                .accessibilityLabel("Open setup and permissions")
            }
            PrivacyPillView(status: viewModel.privacyStatus)
                .accessibilityLabel("Privacy status: \(viewModel.privacyStatus.pillText)")
        }
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Permissions")
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: listenerIcon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(listenerStatusColor)
                    .accessibilityHidden(true)
                Text(listenerStatusText)
                    .font(EditorialPaper.label)
                    .foregroundStyle(listenerStatusColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            ForEach(PermissionKind.allCases) { kind in
                let state = permissions.state(for: kind)
                if state == .limited {
                    limitedPermissionRow(kind: kind, state: state)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: state == .granted ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(state == .granted ? EditorialPaper.brandTeal : EditorialPaper.textMuted)
                            .accessibilityHidden(true)
                        Text(kind.title)
                            .font(EditorialPaper.label)
                            .foregroundStyle(EditorialPaper.textPrimary)
                        Spacer(minLength: 8)
                        Text(permissionLabel(kind: kind, state: state))
                            .font(EditorialPaper.caption)
                            .foregroundStyle(state == .granted ? EditorialPaper.brandTeal : EditorialPaper.textSecondary)
                        PaperButton("Open Settings", role: .secondary) {
                            NSWorkspace.shared.open(kind.settingsDeepLink)
                        }
                        .accessibilityLabel("Open \(kind.title) settings")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(kind.title): \(permissionLabel(kind: kind, state: state))")
                }
            }
            Text(systemSettingsHint)
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            GlassCluster(spacing: 8) {
                HStack(spacing: 8) {
                    PaperButton("Show App in Finder", systemImage: "folder", role: .secondary) {
                        AppRelauncher.revealAppInFinder()
                    }
                    .accessibilityLabel("Show Open Wispr in Finder to add it in System Settings")
                    PaperButton("Restart Open Wispr", systemImage: "arrow.clockwise", role: .secondary) {
                        AppRelauncher.restartIfAppBundle()
                    }
                    .accessibilityLabel("Restart Open Wispr to apply permissions")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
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
                        SettingsStatusTag(
                            text: permissionLabel(kind: kind, state: state),
                            color: EditorialPaper.accentAmber,
                            fill: EditorialPaper.accentAmberTint
                        )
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
                PaperButton("Allow All Apps…", systemImage: "gearshape", role: .primary) {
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

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(EditorialPaper.sectionHeading)
            .foregroundStyle(EditorialPaper.textPrimary)
    }

    private func row(_ label: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(EditorialPaper.label)
                .foregroundStyle(EditorialPaper.textPrimary)
                .frame(minWidth: 230, alignment: .leading)
            control()
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Shortcuts & Dictation

    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Shortcuts & Dictation")
            row("Activation mode") {
                Picker("Activation mode", selection: Binding(
                    get: { viewModel.activationMode },
                    set: { viewModel.setActivationMode($0) }
                )) {
                    ForEach(ActivationMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 180)
                .accessibilityLabel("Activation mode")
            }
            row("Push-to-talk key") {
                Picker("Push-to-talk key", selection: Binding(
                    get: { viewModel.primaryKey },
                    set: { viewModel.setPrimaryKey($0) }
                )) {
                    ForEach(PTTKey.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .labelsHidden()
                .frame(width: 180)
                .accessibilityLabel("Primary push-to-talk key")
            }
            row("Second external key") {
                Picker("Second external key", selection: Binding(
                    get: { viewModel.secondaryKey },
                    set: { viewModel.setSecondaryKey($0) }
                )) {
                    Text("None").tag(PTTKey?.none)
                    ForEach(PTTKey.allCases.filter { $0 != viewModel.primaryKey }) { key in
                        Text(key.displayName).tag(PTTKey?.some(key))
                    }
                }
                .labelsHidden()
                .frame(width: 180)
                .accessibilityLabel("Second external push-to-talk key")
            }
            if viewModel.isAltGrWarningVisible {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(EditorialPaper.accentAmber)
                    Text("Right Option is AltGr on ISO keyboards and may type special characters. Prefer Right ⌘ or F13–F19 if you use AltGr layouts.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    SettingsInsetSurface(
                        cornerRadius: EditorialPaper.radiusCard,
                        tint: EditorialPaper.accentAmberTint
                    )
                }
                .accessibilityLabel("ISO AltGr warning for Right Option")
            }
            row("Paste-restore delay") {
                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { Double(viewModel.pasteRestoreDelayMs) },
                            set: { viewModel.setPasteRestoreDelay(Int($0.rounded())) }
                        ),
                        in: 150...800,
                        step: 50
                    )
                    .frame(width: 200)
                    .tint(EditorialPaper.brandTeal)
                    .accessibilityLabel("Paste restore delay in milliseconds")
                    Text("\(viewModel.pasteRestoreDelayMs) ms")
                        .font(EditorialPaper.timestamp)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
            }
            Text("After pasting, Open Wispr waits this long before restoring your clipboard — only if nothing else copied in the meantime. Default 400 ms (Electron/browser safe range 150–800 ms).")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            toggleRow("Instant zero-click meeting auto-start", isOn: viewModel.instantAutoStart) { viewModel.setInstantAutoStart($0) }
            toggleRow("Hide Flow Bar during screen sharing", isOn: viewModel.hideFlowBarDuringScreenShare) { viewModel.setHideFlowBarDuringScreenShare($0) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    private func toggleRow(_ label: String, isOn: Bool, onChange: @escaping @MainActor (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { newValue in onChange(newValue) })) {
            Text(label)
                .font(EditorialPaper.label)
                .foregroundStyle(EditorialPaper.textPrimary)
        }
        .toggleStyle(.switch)
        .tint(EditorialPaper.brandTeal)
        .accessibilityLabel(label)
    }

    // MARK: - Audio & Microphones

    private var audioCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Audio & Microphones")
            toggleRow("Prefer built-in Mac mic for push-to-talk", isOn: viewModel.preferBuiltInMicForPTT) { viewModel.setPreferBuiltInMic($0) }
            VStack(alignment: .leading, spacing: 6) {
                Text("Ordered mic priority")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.textPrimary)
                if viewModel.micPriorityOrder.isEmpty {
                    Text("No input devices detected right now. System Default will be used.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textMuted)
                } else {
                    ForEach(Array(viewModel.micPriorityOrder.enumerated()), id: \.offset) { index, name in
                        HStack(spacing: 8) {
                            Text("\(index + 1).")
                                .font(EditorialPaper.timestamp)
                                .foregroundStyle(EditorialPaper.textSecondary)
                            Text(name)
                                .font(EditorialPaper.body)
                                .foregroundStyle(EditorialPaper.textPrimary)
                            Spacer(minLength: 8)
                            PaperButton("Up", systemImage: "arrow.up", role: .ghost) {
                                viewModel.moveMicDevice(at: index, offset: -1)
                            }
                            .disabled(index == 0)
                            .opacity(index == 0 ? 0.4 : 1)
                            .accessibilityLabel("Move \(name) up")
                            PaperButton("Down", systemImage: "arrow.down", role: .ghost) {
                                viewModel.moveMicDevice(at: index, offset: 1)
                            }
                            .disabled(index == viewModel.micPriorityOrder.count - 1)
                            .opacity(index == viewModel.micPriorityOrder.count - 1 ? 0.4 : 1)
                            .accessibilityLabel("Move \(name) down")
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                SettingsInsetSurface(cornerRadius: EditorialPaper.radiusCard)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    // MARK: - AI Processing & Optional BYO API

    private var aiSectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("AI Processing & Optional BYO API")
            toggleRow("Raw ASR only for dictation", isOn: viewModel.rawASROnly) { viewModel.setRawASROnly($0) }
            Text("Skips Qwen3-4B cleanup for the fastest dictation (< 200 ms) and still applies your Personal Dictionary.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            row("Meeting Summary provider") {
                Picker("Meeting Summary provider", selection: Binding(
                    get: { viewModel.summaryProviderSelection },
                    set: { viewModel.setSummaryProviderSelection($0) }
                )) {
                    ForEach(BYOProviderSelection.allCases) { selection in
                        Text(selection.title).tag(selection)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
                .accessibilityLabel("Meeting Summary provider")
            }
            row("Dictation Cleanup provider") {
                Picker("Dictation Cleanup provider", selection: Binding(
                    get: { viewModel.dictationProviderSelection },
                    set: { viewModel.setDictationProviderSelection($0) }
                )) {
                    ForEach(BYOProviderSelection.allCases) { selection in
                        Text(selection.title).tag(selection)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
                .accessibilityLabel("Dictation Cleanup provider")
            }
            BYOSettingsSection(viewModel: viewModel)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    // MARK: - Privacy, Retention & Storage

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Privacy, Retention & Storage")
            row("Audio retention") {
                Picker("Audio retention", selection: Binding(
                    get: { viewModel.audioRetention },
                    set: { viewModel.setAudioRetention($0) }
                )) {
                    ForEach(AudioRetentionPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
                .accessibilityLabel("Raw meeting audio retention policy")
            }
            Text("SQLite transcripts always stay until you delete them. Raw audio (16 kHz CAF chunks) is removed automatically according to this policy.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("Obsidian auto-export folder (optional)")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.textPrimary)
                HStack(spacing: 8) {
                    PaperTextField(placeholder: "Choose a folder for one-way .md export", text: Binding(
                        get: { viewModel.obsidianFolder },
                        set: { viewModel.setObsidianFolder($0) }
                    ))
                    .accessibilityLabel("Obsidian auto-export folder path")
                    PaperButton("Choose…", systemImage: "folder", role: .secondary) {
                        chooseObsidianFolder()
                    }
                    if !viewModel.obsidianFolder.isEmpty {
                        PaperButton("Clear", role: .ghost) {
                            viewModel.clearObsidianFolder()
                        }
                    }
                }
                Text("Finished meetings write sanitized Markdown here on completion. One-way only — SQLite stays authoritative.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Saved local voiceprints")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.textPrimary)
                if viewModel.savedVoiceprints.isEmpty {
                    Text("No saved voices. Opt in with “Remember voice locally” when naming a speaker.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textMuted)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(viewModel.savedVoiceprints) { voiceprint in
                            HStack(spacing: 6) {
                                Text(voiceprint.displayName)
                                    .font(EditorialPaper.caption)
                                    .foregroundStyle(EditorialPaper.namedFg)
                                Text("· \(voiceprint.sampleCount) sample\(voiceprint.sampleCount == 1 ? "" : "s")")
                                    .font(EditorialPaper.caption)
                                    .foregroundStyle(EditorialPaper.textMuted)
                                PaperButton("Forget ×", role: .ghost) {
                                    viewModel.forgetVoiceprint(id: voiceprint.id)
                                }
                                .accessibilityLabel("Forget voiceprint \(voiceprint.displayName)")
                            }
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Text("Local storage: \(viewModel.footprintLabel)")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Spacer()
                PaperButton("Reveal Storage Folder", systemImage: "folder", role: .secondary) {
                    NSWorkspace.shared.activateFileViewerSelecting([viewModel.dataRoot])
                }
            }
            .padding(10)
            .background {
                SettingsInsetSurface(cornerRadius: EditorialPaper.radiusCard)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Uninstall / Wipe All Data")
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                    Text("Removes downloaded models, SQLite database, meeting audio, BYO keys in Keychain, preferences, and the Login Item.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PaperButton("Uninstall / Wipe All Data", systemImage: "trash", role: .danger) {
                    viewModel.requestWipe()
                }
                .accessibilityLabel("Uninstall Open Wispr and wipe all data")
            }
            .padding(12)
            .background {
                SettingsInsetSurface(
                    cornerRadius: EditorialPaper.radiusCard,
                    tint: EditorialPaper.accentDangerTint
                )
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.accentDangerText)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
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

// MARK: - Glass helpers

/// Translucent glass capsule used for inline status tags (e.g. `Limited`).
private struct SettingsStatusTag: View {
    let text: String
    let color: Color
    let fill: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Text(text)
            .font(EditorialPaper.caption)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                ZStack {
                    if reduceTransparency {
                        Capsule().fill(fill)
                    } else {
                        Capsule().fill(.regularMaterial)
                        Capsule().fill(fill.opacity(0.65))
                    }
                }
            }
            .overlay {
                Capsule().strokeBorder(
                    GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                    lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                )
            }
            .overlay {
                Capsule().strokeBorder(color.opacity(0.20), lineWidth: GlassDesign.borderWidth)
            }
    }
}

/// Translucent inset surface for rows and callouts inside content cards.
private struct SettingsInsetSurface: View {
    let cornerRadius: CGFloat
    let tint: Color?
    let fallback: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(cornerRadius: CGFloat = EditorialPaper.radiusCard, tint: Color? = nil, fallback: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.fallback = fallback ?? tint ?? EditorialPaper.bgSubtle
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if reduceTransparency {
                shape.fill(fallback)
            } else {
                shape.fill(.regularMaterial)
                shape.fill((tint ?? EditorialPaper.bgSubtle).opacity(0.45))
            }
            shape.strokeBorder(
                GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
        }
        .compositingGroup()
        .accessibilityHidden(true)
    }
}
