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
        .tint(EditorialPaper.brandTeal)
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
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("Welcome to OpenWispr")
                .font(EditorialPaper.displayTitle(28))
                .foregroundStyle(EditorialPaper.textPrimary)
            Text("Hold a key and talk, and clean text appears at your cursor. Meetings get notes with no bot in the call.")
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
            if model.coreGrantedCount < 3 {
                DisclosureGroup("OpenWispr isn’t in the list, or a change had no effect") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("In System Settings, remove OpenWispr with “−” if it is there. Add it again with “+”, or drag it in from Finder. Then restart OpenWispr.")
                            .foregroundStyle(EditorialPaper.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            PaperButton("Show App in Finder", role: .secondary) {
                                AppRelauncher.revealAppInFinder()
                            }
                            .accessibilityLabel("Show OpenWispr in Finder to add it in System Settings")
                            PaperButton("Restart OpenWispr", role: .secondary) {
                                AppRelauncher.restartIfAppBundle()
                            }
                            .accessibilityLabel("Restart OpenWispr to apply permissions")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
                .font(EditorialPaper.caption)
            }
        }
    }

    /// The one required permission to handle next. Only its button is filled.
    private var nextPermission: PermissionKind? {
        if !model.tcc.microphone.isGranted { return .microphone }
        if !model.tcc.inputMonitoring.isGranted { return .inputMonitoring }
        return model.tcc.accessibility.isGranted ? nil : .accessibility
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
                .frame(width: 24)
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
            if state.isGranted || state == .restricted {
                Text(stateLabel(state))
                    .font(EditorialPaper.caption)
                    .foregroundStyle(stateLabelColor(state))
            } else {
                PaperButton("Allow", role: kind == nextPermission ? .primary : .secondary) {
                    Task { await model.requestPermission(kind) }
                }
                .accessibilityLabel("Allow \(kind.title)")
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
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(kind.title)
                            .font(EditorialPaper.bodyEmphasis)
                            .foregroundStyle(EditorialPaper.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(stateLabel(.limited))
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
                PaperButton("Allow All Apps", systemImage: "gearshape", role: kind == nextPermission ? .primary : .secondary) {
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
        case .notDetermined, .unknown: return EditorialPaper.textSecondary
        default: return EditorialPaper.accentDangerText
        }
    }

    private var systemAudioCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: systemAudioIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(systemAudioColor)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PermissionKind.systemAudio.title)
                        .font(EditorialPaper.bodyEmphasis)
                        .foregroundStyle(EditorialPaper.textPrimary)
                    Text("Hears the other people in your call. The test plays a short chime.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PaperButton("Test", role: .secondary) {
                    Task { await model.verifySystemAudio() }
                }
                .disabled(model.systemAudioVerification == .verifying)
            }
            if model.systemAudioVerification != .notRun {
                systemAudioStatus
                    .padding(.leading, 36)
            }
        }
        .padding(14)
        .paperCard()
    }

    @ViewBuilder
    private var systemAudioStatus: some View {
        switch model.systemAudioVerification {
        case .notRun:
            EmptyView()
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Listening for the chime")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
        case .verified:
            Text("Working. OpenWispr heard the chime.")
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.brandTeal)
        case .silentZero:
            VStack(alignment: .leading, spacing: 6) {
                Text("OpenWispr heard nothing. Check that your sound isn’t muted, then allow access in System Settings → Privacy & Security → System Audio Recording.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .fixedSize(horizontal: false, vertical: true)
                PaperButton("Open System Audio Settings", role: .secondary) {
                    model.openSystemSettings(for: .systemAudio)
                }
            }
        case let .failed(reason):
            Text("The sound test didn’t work: \(reason)")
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
        case .microphone: return "Used only while you hold the key or record a meeting."
        case .inputMonitoring: return "Notices when you hold your push-to-talk key."
        case .accessibility: return "Puts your words at the cursor in other apps."
        case .systemAudio: return "Hears the other people in your call."
        case .calendar: return "Optional. Suggests meeting titles and names."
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

    private var listenerStatusText: String {
        if model.listenerActive {
            if model.accessibilityLimited {
                return "Hold \(model.primaryPTTKey.title) and speak. This works only in the apps you chose. To dictate anywhere, choose “Override System Protections” for OpenWispr in System & App Protection Override."
            }
            return "Ready. Hold \(model.primaryPTTKey.title) and speak."
        }
        return "The shortcut is off. Allow Input Monitoring and \(ControlPermission.settingsName) above, then click Restart OpenWispr."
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
                    .buttonBorderShape(.capsule)
                    .labelsHidden()
                    .frame(width: 170, alignment: .leading)
                    .accessibilityLabel("Primary push-to-talk key")
                }
                HStack(spacing: 10) {
                    Text("Second key")
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .frame(minWidth: 150, alignment: .leading)
                    Picker("Second key", selection: $model.externalKeyboardFallback) {
                        ForEach(OnboardingPTTKey.externalKeyboardOptions.filter { $0 != model.primaryPTTKey }) { key in
                            Text(key.title).tag(key)
                        }
                    }
                    .buttonBorderShape(.capsule)
                    .labelsHidden()
                    .frame(width: 170, alignment: .leading)
                    .accessibilityLabel("Second push-to-talk key")
                }
                if model.primaryPTTKey == .fn {
                    Text("In System Settings → Keyboard, set “Press 🌐 key to” to “Do Nothing”.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Until the permissions are done, the cards above already say what is missing.
                if model.listenerActive || model.coreGrantedCount == 3 {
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
                }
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
            Text("Models")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)

            if let status = model.diskStatus, !status.isSufficient, model.diskError == nil {
                Text(status.message)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.accentDangerText)
                    .accessibilityLabel(status.message)
            }

            HStack(alignment: .top, spacing: 12) {
                ForEach(ModelBundleTier.allCases, id: \.self) { tier in
                    tierCard(tier)
                }
            }
            .fixedSize(horizontal: false, vertical: true) // both cards take the taller one's height

            if let diskError = model.diskError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(diskError)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentDangerText)
                        .fixedSize(horizontal: false, vertical: true)
                    PaperButton("Choose Light (1.3 GB)", role: .secondary) {
                        model.selectTier(.light)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassContentSurface(cornerRadius: GlassDesign.calloutRadius, tint: EditorialPaper.accentDangerText)
            }

            downloadControls

            if model.rawASRRecommended {
                Text("To add cleanup and summaries later, choose Full here and turn off “Skip AI cleanup for dictation” in Settings.")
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassContentSurface(
                cornerRadius: GlassDesign.calloutRadius,
                tint: isSelected ? EditorialPaper.brandTeal : nil
            )
            .overlay {
                RoundedRectangle(cornerRadius: GlassDesign.calloutRadius, style: .continuous)
                    .strokeBorder(isSelected ? EditorialPaper.brandTeal : Color.clear, lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
        .disabled(model.isDownloading)
        .accessibilityLabel("\(tier.title), \(tier.sizeLabel)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var downloadControls: some View {
        switch model.downloadPhase {
        case .idle:
            PaperButton("Download \(model.selectedTier.title) (\(model.selectedTier.sizeLabel))", systemImage: "arrow.down.circle", role: nextPermission == nil ? .primary : .secondary) {
                model.startDownload()
            }
            .accessibilityLabel("Download \(model.selectedTier.title)")
        case let .downloading(progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fraction)
                    .tint(EditorialPaper.brandTeal)
                    .accessibilityLabel("Downloading models")
                HStack {
                    Text("Downloading")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(Int(progress.fraction * 100))%")
                        .font(EditorialPaper.timestamp)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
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
                Text("Models ready")
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.brandTeal)
            }
            .accessibilityLabel("Models ready")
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

    private var practiceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Try It")
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)
            VStack(alignment: .leading, spacing: 10) {
                Text("Hold \(model.primaryPTTKey.title) (or \(model.externalKeyboardFallback.title)) and say “ship CoreAudio tomorrow”.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
                PaperTextField(placeholder: "Your words appear here", text: $model.practiceText)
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
            return "Setup isn’t complete: \(ControlPermission.settingsName) is limited to chosen apps, so OpenWispr can’t paste into other apps. Follow “\(ControlPermission.guidanceHeading)” above to allow all apps."
        }
        if model.coreGrantedCount < 3 {
            return "Allow Microphone, Input Monitoring and \(ControlPermission.settingsName) to continue."
        }
        return "Finish the download to continue."
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if !model.canFinish {
                    Text(footerBlockedText)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(model.accessibilityLimited ? EditorialPaper.accentAmber : EditorialPaper.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            PaperButton("Finish Setup", systemImage: "checkmark", role: model.canFinish ? .primary : .secondary) {
                if model.finishSetup() {
                    onFinished()
                }
            }
            .disabled(!model.canFinish)
            .accessibilityLabel("Finish Setup")
        }
        .padding(.top, 4)
    }
}
