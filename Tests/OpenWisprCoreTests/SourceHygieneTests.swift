import AppKit
import XCTest
@testable import OpenWisprCore

/// Automated security/privacy/compliance audit used by TEST-016 and the final review.
final class SourceHygieneTests: XCTestCase {
    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func sourceFiles() throws -> [URL] {
        let sources = repoRoot().appendingPathComponent("Sources", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return []
        }
        var urls: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            urls.append(url)
        }
        return urls.sorted { $0.path < $1.path }
    }

    private func stripLineComments(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { line -> String in
                if let range = line.range(of: "//") {
                    return String(line[..<range.lowerBound])
                }
                return line
            }
            .joined(separator: "\n")
    }

    // MARK: - Test-016: no sensitive logging

    func testOnlyPrivacyLoggerUsesOSLogAndNoStdoutPrinting() throws {
        let files = try sourceFiles()
        XCTAssertGreaterThan(files.count, 30)
        var loggerFiles: [String] = []
        for url in files {
            let text = try String(contentsOf: url, encoding: .utf8)
            let code = stripLineComments(text)
            for forbidden in ["os_log(", "NSLog(", "debugPrint("] {
                XCTAssertFalse(code.contains(forbidden), "\(url.lastPathComponent) uses \(forbidden)")
            }
            let printPattern = "(^|[^A-Za-z_.])print\\("
            let hasPrint = code.range(of: printPattern, options: .regularExpression) != nil
            // The benchmark is a developer tool that is not part of the app. It prints made-up sentences.
            if url.pathComponents.contains("DictationBench") { continue }
            XCTAssertFalse(hasPrint, "\(url.lastPathComponent) writes to stdout via print(")
            if text.contains("Logger(subsystem:") {
                loggerFiles.append(url.lastPathComponent)
            }
        }
        XCTAssertEqual(loggerFiles, ["PrivacyLogger.swift"], "os.Logger must only be used through PrivacyLogger")

        let privacy = try String(contentsOf: repoRoot().appendingPathComponent("Sources/OpenWisprKit/Privacy/PrivacyLogger.swift"), encoding: .utf8)
        XCTAssertTrue(privacy.contains("\\(detail, privacy: .private)"), "Dynamic detail must be .private")
        XCTAssertFalse(privacy.contains("\\(detail, privacy: .public)"), "Dynamic detail must never be .public")
        XCTAssertEqual(PrivacyLogger.subsystem, "com.openwispr.app")
    }

    // MARK: - TEST-016: 0-byte default network guarantee

    func testNetworkingIsConfinedToOptionalBYOAndManualModelDownload() throws {
        let networkAllowed: Set<String> = ["OptionalBYOClient.swift", "BYOContracts.swift", "ModelDownloader.swift"]
        let httpsAllowed: Set<String> = ["BYOContracts.swift", "ModelManifest.swift"]
        for url in try sourceFiles() {
            let code = stripLineComments(try String(contentsOf: url, encoding: .utf8))
            let name = url.lastPathComponent
            let networkTokens = ["URLSession(", "URLSessionConfiguration", ".data(for:", ".download(for:"]
            let usesNetworkAPI = networkTokens.contains { token in code.contains(token) }
            if usesNetworkAPI {
                XCTAssertTrue(networkAllowed.contains(name), "Network API used outside allowed files: \(name)")
            }
            XCTAssertFalse(code.contains("URLSession.shared"), "Shared URLSession must never be used: \(name)")
            if code.contains("\"https://") {
                XCTAssertTrue(httpsAllowed.contains(name), "Unexpected https:// literal in \(name)")
            }
            // http:// literals may only mention exact loopback hosts.
            for line in code.components(separatedBy: .newlines) where line.contains("\"http://") {
                let isLoopback = line.contains("localhost") || line.contains("127.0.0.1") || line.contains("[::1]") || line.contains("::1")
                XCTAssertTrue(isLoopback, "Insecure remote http:// literal in \(name): \(line)")
            }
        }
        // No analytics, crash uploaders, or automatic update frameworks.
        let package = try String(contentsOf: repoRoot().appendingPathComponent("Package.swift"), encoding: .utf8).lowercased()
        let allSource = try sourceFiles().map { stripLineComments(try String(contentsOf: $0, encoding: .utf8)).lowercased() }.joined(separator: "\n")
        for marker in ["sentry", "firebase", "mixpanel", "amplitude.com", "segment.io", "telemetrydecks", "google-analytics", "googletagmanager", "posthog", "datadog", "sparkle.framework"] {
            XCTAssertFalse(package.contains(marker), "Package.swift references \(marker)")
            XCTAssertFalse(allSource.contains(marker), "Sources reference \(marker)")
        }
        // Required locked dependencies (D-09 storage + ML stack).
        XCTAssertTrue(package.contains("grdb.swift"))
        XCTAssertTrue(package.contains("fluidaudio"))
        XCTAssertTrue(package.contains("mlx-swift-lm"))
    }

    func testInfoPlistAndEntitlementsMatchLockedDecisions() throws {
        let root = repoRoot()
        let plist = try String(contentsOf: root.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)
        XCTAssertTrue(plist.contains("<string>com.openwispr.app</string>"))
        XCTAssertTrue(plist.contains("<string>14.2</string>"))
        XCTAssertTrue(plist.contains("NSMicrophoneUsageDescription"))
        XCTAssertTrue(plist.contains("NSAudioCaptureUsageDescription"))
        XCTAssertTrue(plist.contains("NSCalendarsUsageDescription"))
        XCTAssertTrue(plist.contains("NSAppleEventsUsageDescription"))
        XCTAssertFalse(plist.contains("NSAllowsArbitraryLoads"), "ATS must not allow arbitrary loads")
        XCTAssertFalse(plist.contains("NSScreenCaptureUsageDescription"), "Screen Recording permission is deliberately not requested")
        XCTAssertTrue(plist.contains("NSAllowsLocalNetworking"))

        let entitlements = try String(contentsOf: root.appendingPathComponent("Resources/OpenWispr.entitlements"), encoding: .utf8)
        XCTAssertTrue(entitlements.contains("com.apple.security.app-sandbox"))
        XCTAssertTrue(entitlements.contains("com.apple.security.device.audio-input"))
        XCTAssertTrue(entitlements.contains("com.apple.security.personal-information.calendars"))
        XCTAssertTrue(entitlements.contains("com.apple.security.automation.apple-events"))
        // app-sandbox must be false.
        let sandboxFalse = entitlements.range(of: "com.apple.security.app-sandbox</key>\\s*<false/>", options: .regularExpression) != nil
        XCTAssertTrue(sandboxFalse, "App must be non-sandboxed for CGEventTap/AXUIElement/Process Taps")
    }

    func testNoScreenCaptureKitOrCloudMeetingBotsInSources() throws {
        let all = try sourceFiles().map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        XCTAssertFalse(all.contains("import ScreenCaptureKit"))
        XCTAssertFalse(all.contains("SCStream"))
        XCTAssertFalse(all.contains("SCShareableContent"))
        XCTAssertTrue(all.contains("AudioHardwareCreateProcessTap"), "CoreAudio Process Taps are required (D-08)")
        XCTAssertTrue(all.contains("CATapDescription"))
        XCTAssertTrue(all.contains("stereoGlobalTapButExcludeProcesses"))
    }

    // MARK: - VIEW-02 non-activating overlays (REQ-020)

    @MainActor
    func testFlowBarTakesClicksOnlyWhenTheyOpenTheMenu() throws {
        let controller = FlowBarController()
        defer { controller.hide() }
        var clicks = 0
        controller.panel.onClick = { clicks += 1 }
        controller.render(.listening)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        controller.render(.idle)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        controller.panel.sendEvent(click)
        XCTAssertEqual(clicks, 1)
        controller.render(.processing)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
    }

    @MainActor
    func testPillMenuPastesTheChosenDictation() throws {
        let dictations = (1...7).map { Dictation(text: "number \($0)\nline", createdAt: Int64(100 - $0)) }
        var pasted: [String] = []
        var opened: [AppModel.SidebarSection] = []
        let menu = RecentDictationsMenu(dictations: dictations, paste: { pasted.append($0.text) }, copyLast: {}, open: { opened.append($0) })
        menu.performActionForItem(at: 0)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "number 5 line" }))
        XCTAssertEqual(pasted, ["number 1\nline", "number 5\nline"])
        XCTAssertFalse(menu.items.contains { $0.title.hasPrefix("number 6") }, "Only the last five are offered")
        for title in ["Open History", "Open OpenWispr"] {
            menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }))
        }
        XCTAssertEqual(opened, [.history, .meetings])

        let empty = RecentDictationsMenu(dictations: [], paste: { _ in }, copyLast: {}, open: { _ in })
        XCTAssertFalse(try XCTUnwrap(empty.items.first).isEnabled)
    }

    @MainActor
    func testFlowBarPanelIsNonActivatingAndJoinsAllSpaces() {
        let panel = FlowBarPanel(size: CGSize(width: 196, height: 48))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.hidesOnDeactivate, "Flow Bar must stay visible over full-screen Spaces when inactive")
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.level, .statusBar)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.backgroundColor.alphaComponent, 0)
        XCTAssertFalse(panel.isOpaque)

        // Deterministic Flow Bar metrics from design.md / VIEW-02.
        XCTAssertEqual(FlowBarMetrics.size(for: .idle), CGSize(width: 56, height: 8))
        XCTAssertEqual(FlowBarMetrics.size(for: .listening), CGSize(width: 196, height: 48))
        XCTAssertEqual(FlowBarMetrics.size(for: .toast(String(repeating: "x", count: 100))).width, FlowBarMetrics.maxWidth)
        XCTAssertEqual(FlowBarMetrics.maxWidth, 340)
        let origin = FlowBarMetrics.origin(
            for: CGSize(width: 196, height: 48),
            in: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertEqual(origin.x, 622)
        XCTAssertEqual(origin.y, 24)
        XCTAssertEqual(FlowBarState.listening.accessibilityLabel, "Listening")
        XCTAssertTrue(FlowBarState.hidden.accessibilityLabel.contains("hidden"))
        XCTAssertTrue(FlowBarState.midMeetingPaused.accessibilityLabel.contains("paused"))
    }

    @MainActor
    func testMeetingBannerPanelIsNonActivatingOverlay() {
        let panel = MeetingBannerPanel()
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.level, .statusBar)
    }

    @MainActor
    func testMenuBarPopoverExposesRequiredShortcutAndActions() throws {
        let root = repoRoot()
        let menuBar = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/UI/MenuBarPopoverView.swift"), encoding: .utf8)
        XCTAssertTrue(menuBar.contains("⌃⌘C"))
        XCTAssertTrue(menuBar.contains("Copy Last Dictation"))
        XCTAssertTrue(menuBar.contains("Record Meeting"))
        XCTAssertTrue(menuBar.contains("Stop Recording"))
        XCTAssertTrue(menuBar.contains("PrivacyPillView"))
        XCTAssertTrue(menuBar.contains("TCCHealthBadge"))
        XCTAssertTrue(menuBar.contains("Active mic"))
        let appMenu = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/App/AppMenu.swift"), encoding: .utf8)
        XCTAssertTrue(appMenu.contains("keyEquivalent: \"k\""), "⌘K search")
        XCTAssertTrue(appMenu.contains("keyEquivalent: \",\""), "⌘, settings")
        XCTAssertTrue(appMenu.contains("Onboarding & Permissions"))
        let palette = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/Design/EditorialPaper.swift"), encoding: .utf8)
        XCTAssertTrue(palette.contains("rgba") == false)
        for hex in ["#FAF9F5", "#034F46", "#0B201D", "#C84B28", "#B3202E", "#9A6300", "#141413"] {
            XCTAssertTrue(palette.contains(hex), "Missing Editorial Paper token \(hex)")
        }
    }

    func testPostMicVoiceOverAnnouncementsAndControlContrast() throws {
        let root = repoRoot()
        let announcer = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/App/AccessibilityAnnouncer.swift"), encoding: .utf8)
        XCTAssertTrue(announcer.contains("NSAccessibility.post"))
        XCTAssertTrue(announcer.contains(".announcementRequested"))
        XCTAssertTrue(announcer.contains("announcementRequested"))
        let coordinator = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/App/HotkeyCoordinator.swift"), encoding: .utf8)
        XCTAssertTrue(coordinator.contains("AccessibilityAnnouncer.announcePostMic"))
        XCTAssertTrue(coordinator.contains("AccessibilityAnnouncer.post(\"No speech detected.\")"))
        // Unfocused fallback announcement matches REQ-006/VIEW-02 copy.
        let unfocused = AccessibilityAnnouncer.announcement(for: .unfocusedFallback)
        XCTAssertTrue(unfocused.contains("Control Command C"))
        XCTAssertTrue(AccessibilityAnnouncer.announcement(for: .directAX).contains("inserted"))
        XCTAssertTrue(AccessibilityAnnouncer.announcement(for: .transientPaste).contains("inserted"))
        XCTAssertTrue(AccessibilityAnnouncer.announcement(for: .largeClipboardFallback).contains("Control Command C"))

        // WCAG 1.4.11: control outlines use borderControl >= 3:1, inputs are not hairline-only.
        let palette = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/Design/EditorialPaper.swift"), encoding: .utf8)
        XCTAssertTrue(palette.contains("borderControl = RGBColor(hex: \"#8A877D\")"))
        XCTAssertTrue(DesignTokens.borderControl.contrastRatio(against: DesignTokens.bgSurface) >= 3.0)
        XCTAssertTrue(DesignTokens.borderControl.contrastRatio(against: DesignTokens.bgCanvas) >= 3.0)
        XCTAssertTrue(DesignTokens.textMuted.contrastRatio(against: DesignTokens.bgSubtle) >= 4.5)
        let components = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/UI/Components.swift"), encoding: .utf8)
        XCTAssertTrue(components.contains("EditorialPaper.borderControl"))
    }

    func testRemainingImportantFixesAreWired() throws {
        let root = repoRoot()
        let audioEngine = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/Audio/MeetingAudioEngine.swift"), encoding: .utf8)
        XCTAssertTrue(audioEngine.contains("setVoiceProcessingEnabled(true)"), "Echo cancellation should be enabled for meeting mic")
        let dictationCapture = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/ML/DictationAudioCapture.swift"), encoding: .utf8)
        XCTAssertFalse(dictationCapture.contains("setVoiceProcessingEnabled(true)"), "Dictation must capture raw mic input: VPIO returns silent buffers on macOS 27.x")
        let parakeet = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprKit/ML/FluidAudioTranscriber.swift"), encoding: .utf8)
        XCTAssertTrue(parakeet.contains("unloadIfIdle()"))
        XCTAssertTrue(parakeet.contains("defaultIdleTimeoutMs"))
        let diarizer = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprKit/ML/DiarizationService.swift"), encoding: .utf8)
        XCTAssertTrue(diarizer.contains("unloadIfIdle()"))
        let appDelegate = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/App/AppDelegate.swift"), encoding: .utf8)
        XCTAssertTrue(appDelegate.contains("FlowBarVisibilityPolicy.effectiveState"))
        XCTAssertTrue(appDelegate.contains("setDraftTranscriber"))

        // Policy behavior: idle bar hidden only while recording with the setting enabled.
        XCTAssertEqual(FlowBarVisibilityPolicy.effectiveState(.idle, isMeetingRecording: true, hideDuringScreenShare: true), .hidden)
        XCTAssertEqual(FlowBarVisibilityPolicy.effectiveState(.idle, isMeetingRecording: true, hideDuringScreenShare: false), .idle)
        XCTAssertEqual(FlowBarVisibilityPolicy.effectiveState(.idle, isMeetingRecording: false, hideDuringScreenShare: true), .idle)
        XCTAssertEqual(FlowBarVisibilityPolicy.effectiveState(.listening, isMeetingRecording: true, hideDuringScreenShare: true), .listening)
        XCTAssertEqual(FlowBarVisibilityPolicy.effectiveState(.toast("saved"), isMeetingRecording: true, hideDuringScreenShare: true), .toast("saved"))
        XCTAssertTrue(FlowBarVisibilityPolicy.shouldHide(.idle, isMeetingRecording: true, hideDuringScreenShare: true))
        XCTAssertFalse(FlowBarVisibilityPolicy.shouldHide(.processing, isMeetingRecording: true, hideDuringScreenShare: true))
    }

    func testSetupNavigationAndShortcutPickerAreDiscoverable() throws {
        let root = repoRoot()
        let settings = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/UI/SettingsView.swift"), encoding: .utf8)
        XCTAssertTrue(settings.contains("Setup & Permissions"))
        XCTAssertTrue(settings.contains("actions.openOnboarding()"))
        let popover = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/UI/MenuBarPopoverView.swift"), encoding: .utf8)
        XCTAssertTrue(popover.contains("actions.openMainWindow(.settings)"), "Setup is one step away, in Settings")
        XCTAssertTrue(popover.contains("actions.openMainWindow(.history)"))
        let onboarding = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/UI/OnboardingView.swift"), encoding: .utf8)
        XCTAssertTrue(onboarding.contains("Push-to-talk key"))
        let appMenu = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/App/AppMenu.swift"), encoding: .utf8)
        XCTAssertTrue(appMenu.contains("Onboarding & Permissions"))
    }

    // MARK: - TEST-001/HEM: clipboard & prompt-injection guards in source

    func testClipboardAndPromptInjectionGuardsAreWired() throws {
        let root = repoRoot()
        let insertion = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/Hotkey/CursorInsertionService.swift"), encoding: .utf8)
        XCTAssertTrue(insertion.contains(".tooLarge"))
        XCTAssertTrue(insertion.contains(".promisedFile"))
        XCTAssertTrue(insertion.contains(".unfocusedFallback"))
        XCTAssertFalse(insertion.contains("org.nspasteboard.TransientType"), "Transient markers live in PasteboardClient")
        let pasteboard = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/Hotkey/PasteboardClient.swift"), encoding: .utf8)
        XCTAssertTrue(pasteboard.contains("org.nspasteboard.TransientType"))
        XCTAssertTrue(pasteboard.contains("org.nspasteboard.AutoGeneratedType"))
        XCTAssertTrue(pasteboard.contains("com.apple.pasteboard.promised-file-url"))
        XCTAssertTrue(pasteboard.contains("maxSnapshotBytes = 25 * 1024 * 1024"))
        let insertionNormalized = insertion.replacingOccurrences(of: " ", with: "")
        XCTAssertTrue(insertionNormalized.contains("pasteboard.changeCount==ourWriteChangeCount"))
        XCTAssertTrue(insertionNormalized.contains("awaitwaitForModifierRelease()"))
        XCTAssertTrue(insertion.contains("AXDirectInserter.isAllowlisted(bundleID:"))
        let guardrail = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprKit/ML/PromptInjectionGuardrail.swift"), encoding: .utf8)
        XCTAssertTrue(guardrail.contains("maxTokenRatio: Double = 1.5"))
        XCTAssertTrue(guardrail.contains("minimumRawTokensForRatioCheck = 5"))
        XCTAssertTrue(guardrail.contains("As an AI"))
        let summarizer = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprKit/ML/MeetingSummarizer.swift"), encoding: .utf8)
        XCTAssertTrue(summarizer.contains("<untrusted_transcript>"))
        XCTAssertTrue(summarizer.contains("</untrusted_transcript>"))
        XCTAssertTrue(summarizer.contains("<untrusted_metadata>"))
        XCTAssertTrue(summarizer.contains("</untrusted_metadata>"))
        let markdown = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprKit/Storage/MarkdownExporter.swift"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("<script"))
        XCTAssertTrue(markdown.contains("<iframe"))
        XCTAssertTrue(markdown.contains("javascript|data|vbscript"))
    }
}
