import AppKit
import Combine
import SwiftUI

/// `VIEW-01` — Guided Onboarding & Permissions Wizard (REQ-001, REQ-002).
public struct OnboardingView: View {
    @ObservedObject private var model: OnboardingFlowModel
    private let onFinished: () -> Void
    @State private var autoDownloadStarted = false

    public init(model: OnboardingFlowModel, onFinished: @escaping () -> Void) {
        self.model = model
        self.onFinished = onFinished
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                permissionsSection
                keyboardSection
                modelsSection
                practiceSection
                footer
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 680, minHeight: 620)
        .background { AppWindowGlassBackground() }
        .onAppear {
            model.refreshPermissions()
            startInitialModelDownloadIfNeeded()
        }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            model.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
    }

    /// Model downloads are part of initial setup and begin immediately when the
    /// onboarding window opens (the chosen tier can still be cancelled/switched).
    private func startInitialModelDownloadIfNeeded() {
        guard !autoDownloadStarted, !model.isDownloadComplete, !model.isDownloading else { return }
        autoDownloadStarted = true
        model.startDownload()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Welcome to Open Wispr")
                .font(EditorialPaper.displayTitle(28))
                .foregroundStyle(EditorialPaper.textPrimary)
            Text("Free, 100% local voice dictation and bot-free meeting transcription on Apple Silicon. Zero bytes leave your Mac by default.")
                .font(EditorialPaper.body)
                .foregroundStyle(EditorialPaper.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Permissions")
                    .font(EditorialPaper.sectionHeading)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Spacer()
                Text(model.coreStepLabel)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .accessibilityLabel("Permission progress: \(model.coreStepLabel)")
            }
            permissionCard(kind: .microphone, state: model.tcc.microphone, isCore: true)
            permissionCard(kind: .inputMonitoring, state: model.tcc.inputMonitoring, isCore: true)
            permissionCard(kind: .accessibility, state: model.tcc.accessibility, isCore: true)
            systemAudioCard
            calendarCard
            VStack(alignment: .leading, spacing: 10) {
                Text(systemSettingsHint)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(systemSettingsAddHint)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if model.coreGrantedCount < 3 {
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
            }
        }
    }

    private var systemSettingsHint: String {
        if ControlPermission.usesProtectionOverride {
            return "Open System Settings → Privacy & Security → System & App Protection Override for accessibility (and Input Monitoring for the shortcut). Open Wispr is installed at \(Bundle.main.bundleURL.path). If it is listed under “Choose Apps”, change it to “Control your entire Mac and all apps” — macOS applies Input Monitoring and System & App Protection Override changes only to a newly launched process."
        }
        return "If OpenWispr is missing from the System Settings list, click “+” there and choose it from your Applications folder — this build is installed at \(Bundle.main.bundleURL.path). Then toggle the switch on and restart Open Wispr; macOS applies Input Monitoring and Accessibility only to a newly launched process."
    }

    private var systemSettingsAddHint: String {
        if ControlPermission.usesProtectionOverride {
            return "To change the setting, remove Open Wispr from the System & App Protection Override list with the “−” button, then re-add it with “+” and choose “Control your entire Mac and all apps” (or add each app you dictate into). If Open Wispr isn't listed, click Show App in Finder and drag the app into the list."
        }
        return "If OpenWispr still isn't listed after clicking “+”, click Show App in Finder and drag the app into the System Settings list."
    }

    @ViewBuilder
    private func permissionCard(kind: PermissionKind, state: PermissionState, isCore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if state == .limited {
                limitedPermissionBody(kind: kind)
            } else {
                standardPermissionHeader(kind: kind, state: state)
            }
        }
        .padding(14)
        .paperCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title): \(stateLabel(state))")
    }

    private func standardPermissionHeader(kind: PermissionKind, state: PermissionState) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: stateIcon(state))
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(stateIconColor(state))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(EditorialPaper.bodyEmphasis)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text(subtitle(for: kind))
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Text(stateLabel(state))
                .font(EditorialPaper.caption)
                .foregroundStyle(stateLabelColor(state))
            if state.isGranted {
                Image(systemName: "checkmark")
                    .foregroundStyle(EditorialPaper.brandTeal)
                    .accessibilityHidden(true)
            } else {
                GlassCluster(spacing: 8) {
                    HStack(spacing: 8) {
                        if state == .denied {
                            PaperButton("Open Settings", role: .secondary) {
                                model.openSystemSettings(for: kind)
                            }
                        }
                        PaperButton(grantTitle(for: kind), role: .primary) {
                            Task { await model.requestPermission(kind) }
                        }
                        .accessibilityLabel("Grant \(kind.title)")
                    }
                }
            }
        }
    }

    /// Full-width vertical layout for the macOS 27.3+ “Choose Apps” state so the
    /// title, summary, structured steps, and action each get their own room.
    private func limitedPermissionBody(kind: PermissionKind) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: stateIcon(.limited))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(stateIconColor(.limited))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(kind.title)
                            .font(EditorialPaper.bodyEmphasis)
                            .foregroundStyle(EditorialPaper.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        OnboardingStatusTag(
                            text: stateLabel(.limited),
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
                    model.openSystemSettings(for: kind)
                }
                .accessibilityLabel("Allow all apps for \(kind.title)")
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stateIcon(_ state: PermissionState) -> String {
        switch state {
        case .granted: return "checkmark.circle.fill"
        case .limited: return "exclamationmark.triangle.fill"
        default: return "circle"
        }
    }

    private func stateIconColor(_ state: PermissionState) -> Color {
        switch state {
        case .granted: return EditorialPaper.brandTeal
        case .limited: return EditorialPaper.accentAmber
        default: return EditorialPaper.textMuted
        }
    }

    private func stateLabelColor(_ state: PermissionState) -> Color {
        switch state {
        case .granted: return EditorialPaper.brandTeal
        case .limited: return EditorialPaper.accentAmber
        default: return EditorialPaper.accentDangerText
        }
    }

    private var systemAudioCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: systemAudioIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(systemAudioColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PermissionKind.systemAudio.title)
                        .font(EditorialPaper.bodyEmphasis)
                        .foregroundStyle(EditorialPaper.textPrimary)
                    Text("Captures meeting audio with CoreAudio process taps — no Screen Recording permission and no bot.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PaperButton("Verify System Audio", role: .secondary) {
                    Task { await model.verifySystemAudio() }
                }
                .disabled(model.systemAudioVerification == .verifying)
            }
            systemAudioStatus
        }
        .padding(14)
        .paperCard()
    }

    @ViewBuilder
    private var systemAudioStatus: some View {
        switch model.systemAudioVerification {
        case .notRun:
            Text("Plays a 250 ms local verification chime and checks the tap isn't silently zeroed.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Verifying system audio…")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
        case let .verified(peak):
            Text("Verified — captured the verification chime (peak \(String(format: "%.2f", peak))).")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.brandTeal)
        case .silentZero:
            VStack(alignment: .leading, spacing: 6) {
                Text("System audio returned silence. Check that output isn't muted, then grant access in System Settings → Privacy & Security → System Audio Recording.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .fixedSize(horizontal: false, vertical: true)
                PaperButton("Open System Audio Settings", role: .secondary) {
                    model.openSystemSettings(for: .systemAudio)
                }
            }
        case let .failed(reason):
            Text("System audio verification failed: \(reason)")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.accentDangerText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var calendarCard: some View {
        permissionCard(kind: .calendar, state: model.tcc.calendar, isCore: false)
    }

    private var systemAudioIcon: String {
        if case .verified = model.systemAudioVerification { return "checkmark.circle.fill" }
        if case .verifying = model.systemAudioVerification { return "waveform.badge.magnifyingglass" }
        return "speaker.wave.2"
    }

    private var systemAudioColor: Color {
        switch model.systemAudioVerification {
        case .verified: return EditorialPaper.brandTeal
        case .silentZero, .failed: return EditorialPaper.accentDangerText
        case .notRun, .verifying: return EditorialPaper.textMuted
        }
    }

    private func subtitle(for kind: PermissionKind) -> String {
        switch kind {
        case .microphone: return "Records your voice only while holding push-to-talk or during a meeting."
        case .inputMonitoring: return "Listens for the fn key and your external keyboard shortcut."
        case .accessibility: return "\(ControlPermission.settingsName) enables pasting your dictation into other apps at the cursor."
        case .systemAudio: return "Captures meeting audio from Zoom, Google Meet, and Slack Huddles."
        case .calendar: return "Optional — suggests meeting titles and attendee names for speaker identification."
        }
    }

    private func stateLabel(_ state: PermissionState) -> String {
        switch state {
        case .granted: return "Granted"
        case .limited: return "Limited"
        case .denied: return "Not granted"
        case .notDetermined: return "Not requested"
        case .restricted: return "Restricted"
        case .unknown: return "Unknown"
        }
    }

    private func grantTitle(for kind: PermissionKind) -> String {
        switch kind {
        case .microphone: return "Grant Microphone"
        case .inputMonitoring: return "Grant Input Monitoring"
        case .accessibility: return "Grant \(ControlPermission.settingsName)"
        case .systemAudio: return "Verify System Audio"
        case .calendar: return "Grant Calendar"
        }
    }

    private var listenerStatusText: String {
        if model.listenerActive {
            if model.accessibilityLimited {
                return "Shortcut listener armed — hold \(model.primaryPTTKey.title) to dictate, but insertion only works in your chosen apps. Change Open Wispr to “Control your entire Mac and all apps” in System & App Protection Override to paste anywhere."
            }
            return "Shortcut listener armed — hold \(model.primaryPTTKey.title) to dictate."
        }
        return "Shortcut listener not armed yet — grant Input Monitoring and \(ControlPermission.settingsName) above, then click Restart Open Wispr."
    }

    private var listenerStatusColor: Color {
        if model.listenerActive && !model.accessibilityLimited { return EditorialPaper.brandTeal }
        return EditorialPaper.accentAmber
    }

    // MARK: - Keyboard

    private var keyboardSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keyboard")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose the key you press and hold to dictate. The default is Globe / fn — set “Press 🌐 key to” to “Do Nothing” in System Settings → Keyboard so macOS doesn't intercept it. If your keyboard has no fn key, pick another key below.")
                    .font(EditorialPaper.body)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text("Push-to-talk key")
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .frame(minWidth: 150, alignment: .leading)
                    Picker("Push-to-talk key", selection: $model.primaryPTTKey) {
                        ForEach(OnboardingPTTKey.allCases) { key in
                            Text(key.title).tag(key)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    .accessibilityLabel("Primary push-to-talk key")
                    Text("Hold this key to talk")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
                HStack(spacing: 10) {
                    Text("Second external key")
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .frame(minWidth: 150, alignment: .leading)
                    Picker("Second external key", selection: $model.externalKeyboardFallback) {
                        ForEach(OnboardingPTTKey.externalKeyboardOptions.filter { $0 != model.primaryPTTKey }) { key in
                            Text(key.title).tag(key)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    .accessibilityLabel("Second external push-to-talk key")
                    Text("Optional")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textMuted)
                }
                HStack(spacing: 8) {
                    Text("Selected shortcut:")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    keycap(model.primaryPTTKey.title)
                    Text("+")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textMuted)
                    keycap(model.externalKeyboardFallback.title)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Selected push-to-talk shortcut: \(model.primaryPTTKey.title), or \(model.externalKeyboardFallback.title)")
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.listenerActive ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(listenerStatusColor)
                        .accessibilityHidden(true)
                    Text(listenerStatusText)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(listenerStatusColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(listenerStatusText)
                if model.isAltGrWarningVisible {
                    Text("On ISO keyboards, Right Option is AltGr and may type special characters. Pick Right ⌘ or F13–F19 instead if you use AltGr layouts.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
        }
    }

    // MARK: - Models

    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Local Models")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)

            if let status = model.diskStatus {
                Text(status.message)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(status.isSufficient ? EditorialPaper.textSecondary : EditorialPaper.accentDangerText)
                    .accessibilityLabel(status.message)
            }

            HStack(alignment: .top, spacing: 12) {
                ForEach(ModelBundleTier.allCases, id: \.self) { tier in
                    tierCard(tier)
                }
            }

            if let diskError = model.diskError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(diskError)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentDangerText)
                        .fixedSize(horizontal: false, vertical: true)
                    PaperButton("Choose Light Install (1.3 GB)", role: .secondary) {
                        model.selectTier(.light)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    OnboardingInsetSurface(
                        cornerRadius: EditorialPaper.radiusCard,
                        tint: EditorialPaper.accentDangerTint
                    )
                }
            }

            Text("Downloads start automatically when setup opens. You can cancel and switch to Light ASR-Only if you prefer a smaller download.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textMuted)
                .fixedSize(horizontal: false, vertical: true)

            downloadControls

            if model.rawASRRecommended {
                Text("Light Install auto-enables “Raw ASR only” for fast dictation. You can download Qwen3-4B and diarization models later in Settings.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tierCard(_ tier: ModelBundleTier) -> some View {
        let isSelected = model.selectedTier == tier
        return Button {
            model.selectTier(tier)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tier.title)
                        .font(EditorialPaper.bodyEmphasis)
                        .foregroundStyle(EditorialPaper.textPrimary)
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textMuted)
                }
                Text("\(tier.sizeLabel) download")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                Text(tier.summary)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassContentSurface(
                cornerRadius: EditorialPaper.radiusCard,
                tint: isSelected ? EditorialPaper.brandTeal : nil
            )
            .overlay {
                RoundedRectangle(cornerRadius: EditorialPaper.radiusCard, style: .continuous)
                    .strokeBorder(isSelected ? EditorialPaper.brandTeal : Color.clear, lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tier.title), \(tier.sizeLabel)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var downloadControls: some View {
        switch model.downloadPhase {
        case .idle:
            PaperButton("Download \(model.selectedTier.title) (\(model.selectedTier.sizeLabel))", systemImage: "arrow.down.circle", role: .primary) {
                model.startDownload()
            }
            .accessibilityLabel("Download \(model.selectedTier.title)")
        case let .downloading(progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fraction)
                    .tint(EditorialPaper.brandTeal)
                    .accessibilityLabel("Downloading models")
                HStack {
                    Text("Downloading \(progress.filePath.isEmpty ? "models" : progress.filePath)")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(Int(progress.fraction * 100))%")
                        .font(EditorialPaper.timestamp)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
                Text("Verifying SHA-256 for every file before it moves into place.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                PaperButton("Cancel Download", role: .secondary) {
                    model.cancelDownload()
                }
            }
            .padding(12)
            .paperCard()
        case .complete:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(EditorialPaper.brandTeal)
                Text("Models ready · SHA-256 verified")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.brandTeal)
            }
            .accessibilityLabel("Models ready, SHA-256 verified")
        case let .error(message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .fixedSize(horizontal: false, vertical: true)
                PaperButton("Retry Download", systemImage: "arrow.clockwise", role: .secondary) {
                    model.startDownload()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
        }
    }

    // MARK: - Practice + footer

    private func keycap(_ title: String) -> some View {
        Text(title)
            .font(EditorialPaper.timestamp)
            .foregroundStyle(EditorialPaper.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .glassChromeSurface(cornerRadius: 6)
    }

    private var practiceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Practice & Launch")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)
            VStack(alignment: .leading, spacing: 10) {
                Text("Hold \(model.primaryPTTKey.title) (or \(model.externalKeyboardFallback.title)) and say “ship CoreAudio tomorrow” — or type here to test the box.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                PaperTextField(placeholder: "Hold \(model.primaryPTTKey.title) and speak…", text: $model.practiceText)
                    .accessibilityLabel("Dictation practice box")
                Toggle(isOn: Binding(
                    get: { model.launchAtLoginEnabled },
                    set: { model.setLaunchAtLogin($0) }
                )) {
                    Text("Launch at Login")
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .toggleStyle(.switch)
                .tint(EditorialPaper.brandTeal)
                .accessibilityLabel("Launch at Login")
                if let lastError = model.lastError {
                    Text(lastError)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentDangerText)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
        }
    }

    private var footerBlockedText: String {
        if model.accessibilityLimited {
            return "Setup isn’t complete: \(ControlPermission.settingsName) is limited to chosen apps, so Open Wispr can’t paste into other apps. Follow “\(ControlPermission.guidanceHeading)” above to allow all apps."
        }
        if model.coreGrantedCount < 3 {
            return "Grant Microphone, Input Monitoring, and \(ControlPermission.settingsName) to continue."
        }
        return "Download local models to finish setup."
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if !model.canFinish {
                    Text(footerBlockedText)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(model.accessibilityLimited ? EditorialPaper.accentAmber : EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Everything stays on this Mac.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
            }
            Spacer()
            PaperButton("Finish Setup", systemImage: "checkmark", role: .primary) {
                if model.finishSetup() {
                    onFinished()
                }
            }
            .disabled(!model.canFinish)
            .opacity(model.canFinish ? 1 : 0.5)
            .accessibilityLabel("Finish Setup")
        }
        .padding(.top, 4)
    }
}

// MARK: - Glass helpers

/// Translucent glass capsule used for inline status tags (e.g. `Limited`).
private struct OnboardingStatusTag: View {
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

/// Translucent inset surface for inline callouts inside content cards.
private struct OnboardingInsetSurface: View {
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
