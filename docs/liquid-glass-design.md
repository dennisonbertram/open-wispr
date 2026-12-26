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

## 2. Before → After mapping

| Area | Editorial Paper (before) | Liquid Glass (after) |
|---|---|---|
| Window | Opaque `#FAF9F5`, forced light appearance | Translucent clear window + `AppWindowGlassBackground()`, transparent titlebar, adaptive appearance |
| Sidebar | Opaque canvas + 1px divider | `.sidebar` vibrancy (`SidebarGlassBackground`), selected nav row rendered as interactive tinted glass pill |
| Cards/content | Flat white fill + hairline border | `GlassContentBackground`: `.regularMaterial`, adaptive tint, specular gradient border, soft shadow (`paperCard()` / `glassContentSurface()`) |
| Buttons | Custom flat fill + border | macOS 26: native `.buttonStyle(.glass)` / `.glassProminent` tinted brand/danger; macOS 14–15: capsule material fallback with hover/press scale, specular rim, 2px focus ring |
| Text fields | Opaque white + border | Translucent material field with adaptive tint, visible `borderControl` boundary, 2px teal focus ring |
| Pills/badges | Opaque tint fills | Translucent material capsules with semantic tint + specular rim (privacy pill, TCC badge, platform badge, limited status, speaker pills) |
| Flow Bar | Jet-black opaque capsule | Dark-tinted floating Liquid Glass capsule with specular rim/shadow; geometry unchanged (56×8 idle, ~160×36 active) |
| Meeting banner | Opaque warm card | Liquid Glass floating card (radius 20) with amber/coral countdown accent |
| Popover | Opaque surface, forced light | Native popover vibrancy + fallback `VisualEffectView(.popover)`; no forced appearance |
| Onboarding / Settings | Opaque background, flat cards | Glass window background, content-material cards, glass button clusters, limited-permission numbered callout preserved |
| Meetings / Dictionary | Opaque panes and rows | Transparent roots over window glass; full-height material panes for transcript readability; translucent selectable rows; glass modal |
| Typography | SF system + New York serif display + SF Mono | SF Pro display/headings/body/labels; SF monospaced digits for timestamps |

## 3. Tokens & files

- `Sources/OpenWisprCore/Design/EditorialPaper.swift`
  - `DesignTokens`: original WCAG-tested light values preserved as single source of truth; dark counterparts added (`darkBgCanvas`, `darkTextPrimary`, …); `requiredContrastPairs` unchanged.
  - `EditorialPaper`: facade colors are now dynamic `NSColor` providers for light/dark; new glass tokens (`glassHighlight`, `glassStroke`, `glassShadow`, `glassChromeTint`, `windowTint`, `sidebarTint`, `contentSurfaceTint`, `controlSurfaceTint`, `onBrand`).
- `Sources/OpenWisprCore/Design/GlassDesign.swift`
  - `VisualEffectView`, `AppWindowGlassBackground`, `SidebarGlassBackground`
  - `GlassContentBackground` / `.glassContentSurface(cornerRadius:tint:)` — content layer
  - `GlassChromeBackground` / `.glassChromeSurface(...)` / `.glassCapsuleChrome(...)` — functional layer (`glassEffect` on macOS 26+, material + tint fallback below)
  - `GlassCluster` — `GlassEffectContainer` wrapper for adjacent glass controls
  - focus ring and hover scale helpers
- `Sources/OpenWisprCore/UI/Components.swift` — shared restyled controls (`PaperButton`, `PaperTextField`, `paperCard()`, `PrivacyPillView`, `PlatformBadge`, `TCCHealthBadge`, `GuidanceStepsCallout`, `EmptyStateView`) keep their public API so screens stay consistent.

## 4. Accessibility

- WCAG 2.2 AA contrast pairs continue to be validated by `StorageTests.testEditorialPaperContrastMeetsWCAG22AA`; light and dark token pairs meet AA.
- Liquid Glass effects fall back to solid/material surfaces when `accessibilityReduceTransparency` is enabled.
- `accessibilityDisplayShouldIncreaseContrast` strengthens specular borders via `GlassDesign.specularBorder(increaseContrast:)`.
- Keyboard focus remains visible with a 2px brand-teal ring on buttons/fields/controls.
- All copy and VoiceOver labels from the existing flows are preserved; the limited-permission layout remains a vertical card with numbered guidance steps.

## 5. Verification

- `swift test` — 157 tests pass after the restyle (including WCAG contrast and source-hygiene checks).
- `Scripts/dev-bundle.sh` — Xcode build succeeds, MLX Metal library bundled, installed to `/Applications/OpenWispr.app`.
- Verified open-launched app UI: translucent main window + meeting workspace, redesigned onboarding permission card, Flow Bar listening geometry preserved (`161×36` during hold, `56×8` idle).
