# Open Wispr — Liquid Glass Design System

**Status:** Adopted (2026-12-26) — supersedes Editorial Paper surfaces, chrome, and controls while preserving the brand's deep teal and WCAG-verified ink/accent values.

## 1. Review of Apple's macOS Liquid Glass

Sources reviewed:
- Apple Human Interface Guidelines — *Materials* (Liquid Glass vs. standard materials)
- Apple Technology Overviews — *Adopting Liquid Glass* and *Liquid Glass*
- WWDC25 — *Meet Liquid Glass* and *Build an AppKit app with the new design*
- SwiftUI API docs — `glassEffect(_:in:)`, `GlassEffectContainer`, `GlassEffectContainer(spacing:content:)`, `glassEffectID(_:in:)`, `Glass.tint(_:)`, `.buttonStyle(.glass)` / `.glassProminent`

Principles applied to Open Wispr:

1. **Two visual layers, not one.**
   - **Functional layer (Liquid Glass):** navigation, sidebar selection, controls, floating Flow Bar, meeting detection banner, modal actions, menu bar popover chrome. These float above content and let it peek through.
   - **Content layer (standard materials):** meeting lists, transcripts, settings sections, onboarding cards, callouts. These use `.regularMaterial` / `NSVisualEffectView` with subtle specular borders so long transcripts stay highly legible. Liquid Glass is intentionally *not* applied to content cards.
2. **Lensing over decoration.** Rounded, floating forms with translucent depth, soft specular rim highlights, and restrained shadows — not flat opaque white cards or heavy borders.
3. **Adaptivity.** Native system appearance (light/dark), Reduce Transparency, Increase Contrast, and keyboard focus visibility. The app no longer forces `.aqua` or `.light`.
4. **Brand restraint.** Liquid Glass is neutral by default; the app tints functional glass with deep forest teal (`#034F46`) for selection/primary actions, danger red for destructive actions, and amber for warnings. Content ink stays high-contrast.
5. **Native system typography.** SF Pro replaces the editorial serif display face; timestamps use SF monospaced digits. No web fonts or custom typefaces.
6. **Platform fallback.** Deployment target remains macOS 14.2+. On macOS 26+ the app uses native SwiftUI Liquid Glass; on macOS 14–15 it falls back to `NSVisualEffectView` / standard materials with the same visual hierarchy.

## 2. Rules

1. Use the system component first: split view, toolbar, `.searchable`, `List`, `Table`, grouped `Form`, sheet. It brings Liquid Glass on macOS 26+ and the standard look on macOS 14–15.
2. Draw glass by hand only for surfaces with no system equivalent: the Flow Bar and the meeting banner.
3. No glass in content. Buttons there are `PaperButton` (standard bordered styles).
4. One tinted control per toolbar.
5. Show status only when something needs attention. The privacy pill is the exception: it is always visible.

See [native-glass-review.md](native-glass-review.md) for the review behind these rules, with before and after images.

## 3. Tokens & files

- `Design/EditorialPaper.swift`: colors. `DesignTokens` holds the WCAG-tested values. `brandFill` and `dangerFill` sit behind white button labels.
- `Design/GlassDesign.swift`: `.glassChromeSurface` / `.glassCapsuleChrome` for floating surfaces, `.glassContentSurface` for grouped fills and callouts, `.statusCapsule`.
- `UI/Components.swift`: `PaperButton`, `PaperTextField`, `FilterChip`, status pills, callouts and the empty state.

## 4. Accessibility

- WCAG 2.2 AA contrast pairs continue to be validated by `StorageTests.testEditorialPaperContrastMeetsWCAG22AA`; light and dark token pairs meet AA.
- Liquid Glass effects fall back to solid/material surfaces when `accessibilityReduceTransparency` is enabled.
- On macOS 14–15, `accessibilityDisplayShouldIncreaseContrast` strengthens specular borders via `GlassDesign.specularBorder(increaseContrast:)`.
- Buttons use the system focus ring; `PaperTextField` draws a 2px brand-teal ring.
- All copy and VoiceOver labels from the existing flows are preserved; the limited-permission layout remains a vertical card with numbered guidance steps.
