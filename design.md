# Design System: Open Wispr

> **Voice landscape (2026-12-27).** The main window has a landscape behind its glass, drawn from the meeting itself: left to right is time, each colour is a person, height is loudness. Dark appearance is Night, light appearance is First Light. Loudness is measured four times a second from both audio channels and stored in `meeting_levels`, so it outlives the audio. Older meetings without audio use only who spoke when. On other screens each hill is one recent dictation, and longer ones are higher. The drift stops when the window is not in front, with Reduce Motion, and in Low Power Mode. Code: `Audio/VoiceLevels.swift`, `Design/Landscape.swift`.

> **Design update (2026-12-26): Liquid Glass adopted.** The app now follows Apple's macOS Liquid Glass design system: translucent functional glass for navigation, controls, Flow Bar, banners, and modals; standard translucent materials for content cards and transcripts; native SF typography; adaptive light/dark appearance; and material fallbacks on macOS 14–15. The original Editorial Paper tokens remain the canonical light palette and WCAG contrast source, and the brand teal (`#034F46`) is retained as the glass tint. See [docs/liquid-glass-design.md](docs/liquid-glass-design.md) for the full review and before/after mapping. The section below is kept for historical context.

## Chosen Direction: Editorial Paper ("Warm Studio", inspired by Wispr Flow)

We explored three directions in [mockups/directions.html](mockups/directions.html):
- **Direction A — Editorial Paper (Chosen):** Warm paper surfaces (`#FAF9F5` / `#FFFFFF`), deep charcoal ink (`#1A1A19`), deep forest teal primary (`#034F46`), terracotta recording/accent (`#D95D39`), editorial serif display titles (`New York` / `Georgia`) paired with native macOS sans (`-apple-system` / `SF Pro`) and monospace timestamps (`SF Mono`), plus Wispr Flow's signature jet-black floating dictation pill (`#141413`).
- **Direction B — Native macOS Vibrancy:** Standard translucent gray sidebar + Apple Blue. Rejected because long transcripts feel clinical and the frosted pill blends into light apps.
- **Direction C — Quiet Dark Precision:** Obsidian surfaces + mint accents. Rejected because 45-minute transcripts are harder to scan in daylight and it departs from Wispr Flow's recognizable warm editorial craft.

**Why Direction A wins:** It honors Wispr Flow's calm, high-craft editorial identity while staying 100% native macOS (using Apple system `ui-serif` / `New York`, `SF Pro`, and `SF Mono` with zero webfont dependencies), makes long transcripts effortless to read, and ensures the jet-black Flow Bar pill has instant visual contrast over every app (Slack, Cursor, Chrome, Terminal) in both light and dark macOS themes.

---

## Design Tokens

### Colors (WCAG 2.2 AA verified)

| Token | Hex | Contrast on `#FAF9F5` / `#FFFFFF` | Usage |
|---|---|---|---|
| `--bg-canvas` | `#FAF9F5` | — | Main window & sidebar warm paper surface |
| `--bg-surface` | `#FFFFFF` | — | Cards, meeting detail pane, popovers, inputs |
| `--bg-subtle` | `#F2F0E8` | — | Hover rows, inactive chips, subtle dividers |
| `--border-hairline` | `#E4E1D6` | — | 1px borders, section separators |
| `--text-primary` | `#1A1A19` | **16.7:1** (AAA) | Headings, transcript body, primary labels |
| `--text-secondary` | `#57564F` | **7.1:1** (AAA) | Metadata, secondary descriptions, timestamps |
| `--text-muted` | `#6E6D64` | **4.9:1** (AA) | Placeholders, captions, disabled hints |
| `--brand-teal` | `#034F46` | **9.4:1** (AAA) | Primary CTA buttons, active nav, `You` speaker pill |
| `--brand-teal-hover` | `#023B34` | **11.9:1** (AAA) | Primary button hover |
| `--brand-teal-tint` | `#E6F2F0` | — | Active nav fill, `You` pill background |
| `--accent-coral` | `#C84B28` | **5.0:1** (AA) | Recording dot (`● REC`), audio waveform highlight on white/paper |
| `--accent-danger-text` | `#B3202E` | **5.9:1** on `#FDEEE9` (AA) | Destructive button text (`Stop Recording`, `Delete`, `Uninstall / Wipe`) on tinted backgrounds |
| `--accent-amber` | `#9A6300` | **5.1:1** (AA) | Unidentified speaker pill (`Speaker 2`), recovery warning |
| `--accent-amber-tint` | `#FEF6E4` | — | Recovery banner & unidentified speaker pill bg |
| `--pill-bg` | `#141413` | — | Floating Flow Bar capsule (always dark for universal contrast) |
| `--pill-text` | `#FAF9F5` | **17.5:1** (AAA) | Text & waveform bars inside Flow Bar |

### Typography

| Role | Font Stack | Size / Line Height | Weight |
|---|---|---|---|
| Display / Meeting Title | `ui-serif, "New York", Georgia, serif` | `26px / 1.2` | `600` |
| Section Heading | `-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif` | `15px / 1.35` | `600` |
| Body / Transcript | `-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif` | `14px / 1.6` | `400` |
| UI Control / Label | `-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif` | `13px / 1.35` | `500` |
| Caption / Badge | `-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif` | `12px / 1.3` | `500` |
| Timestamp / Shortcut | `ui-monospace, "SF Mono", Menlo, monospace` | `11.5px / 1.3` | `500` |

### Spacing, Radius & Elevation
- **Base grid:** `4px` (`4, 8, 12, 16, 20, 24, 32`).
- **Radii:** Cards `12px`, Buttons/Inputs `8px`, Badges/Speaker Pills `999px` (capsule), Flow Bar `999px`.
- **Elevation:** Flat hairline borders inside the main window; floating Flow Bar and Detection Banner use `0 10px 30px rgba(20,20,19,0.22)` + `1px solid rgba(255,255,255,0.12)` rim so they stay crisp over dark IDEs and light browsers alike.

---

## Core Components

1. **Flow Bar (Floating Dictation Pill — `VIEW-02`):**
   - Non-activating `NSPanel` (`.nonactivatingPanel`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`), anchored bottom-center (`24px` above dock/bottom edge) on the focused display.
   - **Idle:** `56px × 8px` quiet dark capsule (optionally hidden in Settings).
   - **Listening:** Expands smoothly (`196px × 48px`) with live audio-reactive vertical bars from one end to the other.
   - **Warming:** Shows subtle pulse + `"Getting ready"`, while audio capture runs immediately in parallel.
   - **Processing:** 3 animated dots + `"Tidying up"`. Buttons, menus and status text never end in "…".
   - **Mid-Meeting Pause:** Shows `fn` waveform + tiny `"Meeting mic paused"` tag.
   - **Toast / Error:** Expands to fit concise 1-line message (`"Hold the key to speak, or tap it twice"` or `"No text field — ⌃⌘C to copy"`), auto-dismisses after 3.5s.
2. **Meeting Detection Banner (`VIEW-02`):**
   - Floating warm-surface card (`340px` wide) at top-right: platform icon (Zoom / Meet / Slack Huddle), detected or Calendar title, 10-second radial/linear countdown bar, primary **Start Transcribing** button, secondary **Copy Notice** (1-click consent text), and **Dismiss** (`✕`).
3. **Speaker Pill (`VIEW-04`):**
   - `You`: Deep teal tint (`#E6F2F0`) + `#034F46` text, locked icon (deterministic mic channel).
   - `Named Remote Speaker` (e.g. `Priya Patel`): Soft indigo/slate tint (`#EEF1F8` / `#2A3B6B`) with voiceprint check icon if auto-matched.
   - `Unidentified Speaker` (e.g. `Speaker 2`): Warm amber tint (`#FEF6E4` / `#9A6300`) with subtle edit caret (`▾`), signaling 1-click rename.
4. **Local-Only Privacy Pill (`VIEW-03`, `VIEW-04`, `VIEW-06`):**
   - Compact status pill in sidebar footer & menu bar: green dot + `"100% Local · 0 B cloud"` when BYO is off; switches to amber dot + `"BYO Summaries (Anthropic)"` when BYO is enabled so network state is never hidden.
5. **Recovery Banner (`VIEW-04`):**
   - Full-width warm amber strip pinned at top of main window when an interrupted meeting (`STORY-015`) or broken TCC permission is detected, with direct 1-click action buttons.

---

## Content & Voice Rules

- **Tone:** Calm, direct, developer-respecting, zero marketing hype or AI buzzwords.
- **Privacy honesty:** Never say "100% local" if a BYO cloud API key is active; always reflect exact active routing.
- **No-jargon errors:** Pair every macOS permission or audio failure with the exact System Settings path and a 1-click deep link.
- **Actionable labels:** Verb-first buttons (`Start Transcribing`, `Copy Markdown`, `Copy Recording Notice`, `Finish & Transcribe`, `Grant Microphone`).
- **Accessibility:** Full keyboard navigation (`⌘K` search, `⌘,` settings, `⌃⌘C` copy last dictation, Escape closes popovers), visible `2px solid #034F46` focus rings, WCAG 2.2 AA contrast on every state, and post-mic VoiceOver announcements (never speaking while the mic is open).
