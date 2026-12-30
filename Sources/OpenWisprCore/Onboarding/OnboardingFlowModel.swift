import Combine
import Foundation

/// PTT key choices shown during onboarding. Wired to `PTTKey` in STEP-03.
public enum OnboardingPTTKey: String, CaseIterable, Identifiable, Sendable {
    case fn
    case rightCommand
    case rightOption
    case f13, f14, f15, f16, f17, f18, f19

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fn: return "fn (Globe)"
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        default: return rawValue.uppercased()
        }
    }

    /// ISO keyboards map Right Option to AltGr; surface a warning in Settings/onboarding.
    public var isISOAltGrRisk: Bool { self == .rightOption }

    public static let externalKeyboardOptions: [OnboardingPTTKey] = [
        .rightCommand, .rightOption, .f13, .f14, .f15, .f16, .f17, .f18, .f19
    ]
}

public enum SystemAudioVerificationState: Equatable, Sendable {
    case notRun
    case verifying
    case verified(peak: Float)
    case silentZero
    case failed(String)
}

public enum DownloadPhase: Equatable, Sendable {
    case idle
    case downloading(ModelDownloadProgress)
    case complete
    case error(String)
}

/// Persists whether guided onboarding was finished.
public struct OnboardingStateStore {
    public static let completedKey = "com.openwispr.onboardingComplete"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isComplete: Bool {
        get { defaults.bool(forKey: Self.completedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.completedKey) }
    }
}

/// VIEW-01 flow logic: TCC checklist, self-tap verification, disk guard, resumable
/// model download, launch-at-login, and practice box (REQ-001 / REQ-002 / REQ-018).
@MainActor
public final class OnboardingFlowModel: ObservableObject {
    @Published public private(set) var tcc: TCCPreflightResult
    @Published public private(set) var selectedTier: ModelBundleTier = .full
    @Published public private(set) var diskStatus: DiskSpaceStatus?
    @Published public private(set) var diskError: String?
    @Published public private(set) var downloadPhase: DownloadPhase = .idle
    @Published public private(set) var systemAudioVerification: SystemAudioVerificationState = .notRun
    @Published public private(set) var launchAtLoginEnabled: Bool
    @Published public private(set) var rawASRRecommended = false
    @Published public var practiceText: String = ""
    @Published public var primaryPTTKey: OnboardingPTTKey = .fn {
        didSet { if oldValue != primaryPTTKey { onHotkeySelectionChanged?() } }
    }
    @Published public var externalKeyboardFallback: OnboardingPTTKey = .rightCommand {
        didSet { if oldValue != externalKeyboardFallback { onHotkeySelectionChanged?() } }
    }
    /// Live status of the event tap so the wizard shows whether the shortcut is
    /// actually armed (not just whether TCC reports Granted).
    @Published public var listenerActive: Bool = false
    @Published public private(set) var isComplete: Bool
    @Published public var lastError: String?
    /// Called after TCC state refreshes so the app can start the event tap as soon
    /// as permissions are granted during onboarding.
    public var onPermissionsChanged: (@MainActor () -> Void)?
    /// Called immediately when the user picks a different PTT key so the listener
    /// matches the shortcut shown in the practice box before setup finishes.
    public var onHotkeySelectionChanged: (@MainActor () -> Void)?

    public let manifest: ModelManifest?
    public let dataRoot: URL
    public let permissionService: any PermissionsProviding
    public let diskSpaceProvider: any DiskSpaceProviding
    public let downloader: ModelDownloader?
    public let launchAtLogin: any LaunchAtLoginControlling
    public let tapVerifier: any SystemAudioTapVerifying
    public let stateStore: OnboardingStateStore

    private let logger = PrivacyLogger(category: .onboarding)
    private var downloadTask: Task<Void, Never>?

    public init(
        manifest: ModelManifest? = try? ModelManifest.loadBundled(),
        permissions: any PermissionsProviding = SystemPermissionsService(),
        diskSpaceProvider: any DiskSpaceProviding = SystemDiskSpaceProvider(),
        downloader: ModelDownloader? = nil,
        launchAtLogin: any LaunchAtLoginControlling = SystemLaunchAtLogin(),
        tapVerifier: any SystemAudioTapVerifying = CoreAudioTapVerifier(),
        stateStore: OnboardingStateStore = OnboardingStateStore(),
        dataRoot: URL = DatabaseManager.defaultDataDirectory()
    ) {
        self.manifest = manifest
        self.dataRoot = dataRoot
        self.permissionService = permissions
        self.diskSpaceProvider = diskSpaceProvider
        if let downloader {
            self.downloader = downloader
        } else if let manifest {
            self.downloader = ModelDownloader(
                manifest: manifest,
                dataRoot: dataRoot,
                diskGuard: DiskSpaceGuard(provider: diskSpaceProvider)
            )
        } else {
            self.downloader = nil
        }
        self.launchAtLogin = launchAtLogin
        self.tapVerifier = tapVerifier
        self.stateStore = stateStore
        self.tcc = permissions.currentStatus()
        self.launchAtLoginEnabled = launchAtLogin.isEnabled
        self.isComplete = stateStore.isComplete

        let guardInstance = DiskSpaceGuard(provider: diskSpaceProvider)
        self.diskStatus = guardInstance.evaluate(tier: .full, destination: dataRoot)
        if let downloader = self.downloader, let manifest {
            let expected = manifest.models(for: .full)
            if !expected.isEmpty, downloader.installedModels(for: .full).count == expected.count {
                self.downloadPhase = .complete
            } else if isComplete {
                // Someone who set up with Light must not be sent the Full download on reopening.
                let light = manifest.models(for: .light)
                if !light.isEmpty, downloader.installedModels(for: .light).count == light.count { selectTier(.light) }
            }
        }
    }

    // MARK: - Derived state

    public var coreGrantedCount: Int { tcc.coreGrantedCount }
    public var coreStepLabel: String { "\(coreGrantedCount) of 3 done" }
    /// Accessibility is on, but macOS 27.3+ only allows controlling the apps in
    /// the allowlist (Choose Apps). Never counts as a granted core permission.
    public var accessibilityLimited: Bool { tcc.accessibility == .limited }
    public var systemAudioVerified: Bool {
        if case .verified = systemAudioVerification { return true }
        return false
    }
    public var isDownloading: Bool {
        if case .downloading = downloadPhase { return true }
        return false
    }
    public var isDownloadComplete: Bool { downloadPhase == .complete }
    public var canFinish: Bool { coreGrantedCount == 3 && downloadPhase == .complete }
    public var isAltGrWarningVisible: Bool {
        primaryPTTKey.isISOAltGrRisk || externalKeyboardFallback.isISOAltGrRisk
    }

    // MARK: - Permissions

    public func refreshPermissions() {
        tcc = permissionService.currentStatus()
        launchAtLoginEnabled = launchAtLogin.isEnabled
        onPermissionsChanged?()
    }

    public func requestPermission(_ kind: PermissionKind) async {
        switch kind {
        case .microphone:
            let granted = await permissionService.requestMicrophone()
            if !granted { permissionService.openSystemSettings(for: .microphone) }
        case .inputMonitoring:
            let granted = permissionService.requestInputMonitoring()
            // On recent macOS the request call may not surface the pane; always open it.
            if !granted { permissionService.openSystemSettings(for: .inputMonitoring) }
        case .accessibility:
            let granted = permissionService.requestAccessibility(prompt: true)
            if !granted { permissionService.openSystemSettings(for: .accessibility) }
        case .calendar:
            let granted = await permissionService.requestCalendar()
            if !granted { permissionService.openSystemSettings(for: .calendar) }
        case .systemAudio:
            await verifySystemAudio()
            return
        }
        refreshPermissions()
        logger.log(.onboardingStep, detail: "requested \(kind.rawValue)")
    }

    public func openSystemSettings(for kind: PermissionKind) {
        permissionService.openSystemSettings(for: kind)
    }

    public func verifySystemAudio() async {
        systemAudioVerification = .verifying
        let result = await tapVerifier.verifySystemAudioTap(timeoutMs: 1500)
        switch result {
        case let .success(peak):
            systemAudioVerification = .verified(peak: peak)
        case .silentZero:
            systemAudioVerification = .silentZero
        case let .failed(reason):
            systemAudioVerification = .failed(reason)
        }
        logger.log(.onboardingStep, detail: "systemAudio verified=\(result.isSuccess)")
    }

    // MARK: - Models

    public func refreshDiskStatus() {
        diskStatus = DiskSpaceGuard(provider: diskSpaceProvider).evaluate(tier: selectedTier, destination: dataRoot)
    }

    public func selectTier(_ tier: ModelBundleTier) {
        selectedTier = tier
        rawASRRecommended = tier == .light
        diskError = nil
        refreshDiskStatus()
        guard !isDownloading else { return }
        let expected = manifest?.models(for: tier).count ?? 0
        if expected > 0, downloader?.installedModels(for: tier).count == expected {
            downloadPhase = .complete
        } else if downloadPhase == .complete || diskStatus?.isSufficient == true {
            downloadPhase = .idle
        }
    }

    /// Starts a download in a cancellable background task (used by the view).
    public func startDownload() {
        let previous = downloadTask
        previous?.cancel()
        downloadTask = Task { [weak self] in
            // A cancelled download removes its files last, and the new one uses the same folder.
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.performDownload()
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloader?.purgeTempFiles()
        if isDownloading {
            downloadPhase = .idle
        }
    }

    /// Awaited download entry point (used by tests and `startDownload()`).
    public func performDownload() async {
        guard let downloader, let manifest else {
            let message = ModelManifestError.resourceMissing.errorDescription ?? "Model manifest unavailable."
            downloadPhase = .error(message)
            return
        }

        // Disk-space guard runs before any temp directory/file is created.
        let status = DiskSpaceGuard(provider: diskSpaceProvider).evaluate(tier: selectedTier, destination: dataRoot)
        diskStatus = status
        guard status.isSufficient else {
            let error = DiskSpaceError.insufficientSpace(
                tier: selectedTier,
                availableBytes: status.availableBytes,
                requiredBytes: status.requiredBytes
            )
            diskError = error.errorDescription
            downloadPhase = .idle
            return
        }
        diskError = nil

        let expected = manifest.models(for: selectedTier)
        let totalBytes = max(1, manifest.totalDownloadBytes(for: selectedTier))
        downloadPhase = .downloading(ModelDownloadProgress(
            modelID: expected.first?.id ?? "",
            filePath: expected.first?.files.first?.path ?? "",
            bytesDownloaded: 0,
            totalBytes: totalBytes,
            fileIndex: 0,
            fileCount: manifest.totalFileCount(for: selectedTier)
        ))

        do {
            try await downloader.download(tier: selectedTier) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.downloadPhase else { return }
                    self.downloadPhase = .downloading(progress)
                }
            }
            downloadPhase = .complete
            logger.log(.modelDownload, detail: "tier complete=\(selectedTier.rawValue)")
        } catch where error is CancellationError || Task.isCancelled {
            // A cancelled transfer reports a URLError. Leave a download that was started since then alone.
            guard downloadTask == nil || !Task.isCancelled else { return }
            downloader.purgeTempFiles()
            downloadPhase = .idle
        } catch {
            if let diskError = error as? DiskSpaceError {
                self.diskError = diskError.errorDescription
            }
            downloadPhase = .error(error.localizedDescription)
        }
    }

    // MARK: - Launch at login & completion

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLogin.setEnabled(enabled)
            launchAtLoginEnabled = enabled
            lastError = nil
        } catch {
            launchAtLoginEnabled = launchAtLogin.isEnabled
            lastError = "Launch at Login couldn’t be turned on. Move OpenWispr to the Applications folder, or turn it on in System Settings → General → Login Items."
        }
    }

    public func updatePracticeText(_ text: String) {
        practiceText = text
    }

    public func appendPracticeText(_ text: String) {
        if practiceText.isEmpty {
            practiceText = text
        } else {
            practiceText += " " + text
        }
    }

    @discardableResult
    public func finishSetup() -> Bool {
        guard canFinish else { return false }
        stateStore.isComplete = true
        isComplete = true
        return true
    }
}
