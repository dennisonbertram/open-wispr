# Liquid Glass visual review

Date: 2026-12-26. Base commit: c5be6d7. Changes committed on branch `glass-opus-polish` (CI-tested, merged to `main`).

## Status

| Check | Result |
|---|---|
| `swift build --scratch-path .build-opus` | Passes |
| `./Scripts/dev-bundle.sh` | Passes with xcodebuild; signed, installed to `/Applications/OpenWispr.app`, and running |
| Swift tests | **Passed** — 157 tests, 0 failures in GitHub Actions on the `macos-26` arm64 runner with Xcode 26.3 ([run 51990277265](https://github.com/dennisonbertram/open-wispr/actions/runs/51990277265)). Local MacBook test runs were intentionally skipped per the Mac Studio rule (Studio offline); `.github/workflows/tests.yml` now runs the suite in CI. |
| Token spot check with grep | `EditorialPaper.swift` has all seven required hex values and no `rgba`; `Components.swift` contains `EditorialPaper.borderControl`. This does not replace the tests |
| Live app, dark appearance | Inspected: Meetings (empty), Settings, onboarding (top), Flow Bar (idle and listening) |
| Live Flow Bar while listening | Inspected in dark appearance from one still: nine distinct white bars, a readable `fn` keycap, and an unclipped, vertically centered capsule. No fix needed |

## Critique of the base commit and what changed

1. **The window hid the desktop.** The window tint was 62% (light) and 72% (dark). It is now 20% and 12% over a behind-window `NSVisualEffectView`.
2. **Glass was imitated on content.** Cards had drawn rims, gradients and shadows. They are now plain translucent fills. Native glass is used only for the sidebar, controls and overlays.
3. **The sidebar was a flat column.** It is now an inset floating glass panel with the traffic lights inside it.
4. **Window chrome differed between windows.** `GlassWindowChrome` now sets up both the main and setup windows, with a unified toolbar and the larger window corners.
5. **The Flow Bar was a dark painted capsule.** It now uses adaptive native glass, with a tint for label contrast and a window-server shadow that is not clipped.
6. **Muted dark text was dim on translucent surfaces.** The token is now `#B8B8BE`.

## Defects found and fixed in this pass

In `OnboardingView.swift`:

- The two shortcut pickers started at different x positions. They now share a leading edge.
- "Not requested" and "Unknown" permissions, including optional Calendar, were shown in error red. They now use secondary text. Denied and restricted permissions stay red.
- The title sat too far below the traffic lights. The gap is now 16 pt smaller.

In the main window:

- The sidebar and menu bar badge said "TCC Not Checked" until onboarding was finished. It now follows the live core permissions and reads "Permissions OK" or "Permissions Needed" (amber). It refreshes at launch, when the app becomes active, and while onboarding is open. Recovery banner rules are unchanged.
- In an inactive window macOS removes the teal tint from prominent buttons, which left near-black labels on dark gray. Those labels now switch to primary text, and the selected filter chip switches to teal.
- A restored window frame could come back mostly off-screen after a display change or automation move; `MainWindowController` now re-centers any frame that is less than 75% visible.

## Evidence

Round 1 used offscreen renders and exposed the two defects. Round 2 repeated the renders after the fixes and then captured the live app. There are no screenshots of the base commit, so there is no before/after pair for it.

Live captures, in `docs/glass-visual-review/`:

- `live-meetings.png`: the sidebar and window pick up amber and teal from the setup window behind them, which confirms real behind-window blending.
- `live-settings.png`: glass buttons, readable cards, floating sidebar.
- `live-onboarding.png`: limited-permission callout and glass buttons.
- `live-flowbar-idle.png`: the 56 x 8 idle capsule.
- `live-flowbar-listening.png`: the 36 pt listening pill. It has no background content, so it shows contrast and layout but not translucency. A still also cannot show whether the bars follow the microphone or the fallback animation.
- `live-meetings-inactive.png`: readable buttons in an inactive window, and the "Permissions Needed" badge. `live-meetings.png` and `live-settings.png` predate the badge change.

`live-settings.png` and `live-onboarding.png` were captured by window ID, so they do not show content behind the window.

Offscreen renders (`offscreen-*.png`) check layout and text only. They cannot draw glass, so primary buttons look like bare text. Their meetings are sample data, and the missing-manifest error comes from the test renderer.

## Remaining issues

- Inspect the Flow Bar in its processing, toast and error states. The offscreen renderer produced blank images for them, so there is no visual evidence either way.
- Inspect the live app in light appearance, plus live Dictionary, a populated Meetings view, the menu bar popover, the meeting banner, Reduce Transparency and Increase Contrast.

## Files changed

- `Sources/OpenWisprCore/App/AppDelegate.swift`
- `Sources/OpenWisprCore/App/FlowBarPanel.swift`
- `Sources/OpenWisprCore/App/MainWindowController.swift`
- `Sources/OpenWisprCore/App/MeetingBannerController.swift`
- `Sources/OpenWisprCore/Design/EditorialPaper.swift`
- `Sources/OpenWisprCore/Design/GlassDesign.swift`
- `Sources/OpenWisprCore/UI/Components.swift`
- `Sources/OpenWisprCore/UI/DictionaryView.swift`
- `Sources/OpenWisprCore/UI/FlowBarView.swift`
- `Sources/OpenWisprCore/UI/IdentifySpeakerModal.swift`
- `Sources/OpenWisprCore/UI/MainWindowView.swift`
- `Sources/OpenWisprCore/UI/MeetingDetailPane.swift`
- `Sources/OpenWisprCore/UI/MeetingDetectionBannerView.swift`
- `Sources/OpenWisprCore/UI/MeetingsShellView.swift`
- `Sources/OpenWisprCore/UI/MeetingsWorkspaceView.swift`
- `Sources/OpenWisprCore/UI/MenuBarPopoverView.swift`
- `Sources/OpenWisprCore/UI/OnboardingView.swift`
- `Sources/OpenWisprCore/UI/RecoveryBannersView.swift`
- `Sources/OpenWisprCore/UI/SettingsBYOSection.swift`
- `Sources/OpenWisprCore/UI/SettingsView.swift`
- `Sources/OpenWisprCore/UI/SidebarView.swift`
- `.github/workflows/tests.yml`
- `docs/liquid-glass-design.md`
- `docs/glass-visual-review.md` and `docs/glass-visual-review/`
