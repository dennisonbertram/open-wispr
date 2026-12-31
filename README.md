<picture>
  <source media="(prefers-color-scheme: dark)" srcset="brand/logo/lockup-lilac.svg">
  <img src="brand/logo/lockup-teal.svg" alt="OpenWispr" width="360">
</picture>

# OpenWispr

**Local-first macOS push-to-talk dictation and bot-free meeting transcription. Voice in. Text out. Nothing leaves your Mac.**

[![Website](https://img.shields.io/badge/website-open--wispr-034F46?style=flat-square)](https://dennisonbertram.github.io/open-wispr/)
[![Platform](https://img.shields.io/badge/platform-Apple%20Silicon%20%7C%20macOS%2014.2%2B-0b3d38?style=flat-square)](#requirements)
[![Cloud](https://img.shields.io/badge/outbound%20by%20default-0%20bytes-0e9a8a?style=flat-square)](#privacy)

[![OpenWispr meetings workspace](site/assets/app-main.png)](https://dennisonbertram.github.io/open-wispr/)

OpenWispr is a native Swift/AppKit/SwiftUI macOS app for two things:

- **Hold `fn` to dictate anywhere.** Speak while holding the key; a Flow Bar appears above your Dock, on-device transcription and cleanup run, and the text is pasted at your cursor without clobbering clipboard history.
- **Tap twice to go hands-free.** OpenWispr keeps listening until you press the key again. Three quick taps right after a dictation delete it from the text field.
- **Capture meetings without a bot or Screen Recording permission.** CoreAudio Process Taps capture your microphone and call audio directly. Turns are diarized, speakers can be named, and summaries are generated locally.

**Website:** https://dennisonbertram.github.io/open-wispr/

## Highlights

- **Fully local by default** — FluidAudio Parakeet on the Apple Neural Engine, Qwen3-4B cleanup and summaries on Metal via MLX, SQLite storage and FTS5 search. **0 bytes outbound by default**, no account, no telemetry.
- **Push-to-talk that behaves** — Hold `fn` or a custom shortcut. Cold-start capture keeps the first words while the model wakes. Clipboard-preserving insertion restores your pasteboard, and clipboard managers stay untouched.
- **Meetings without Screen Recording** — CoreAudio Process Taps capture mic + remote call audio; no bot joins, no screen capture. Zoom, Google Meet, and Slack Huddle are detected automatically with a countdown banner, or start a manual recording.
- **Speaker-aware transcripts** — `You` is always the microphone channel; remote speakers are separated on-device. Rename speakers and voiceprints reconnect them next time.
- **Names from Google Meet** — A small Chrome extension passes on who Meet shows as speaking, so transcripts say “Ana” in place of “Speaker 2”. Turn it on in Settings → Google Meet.
- **Summaries, search, export** — Local Qwen summaries for key topics, decisions, and action items; SQLite FTS5 search across meetings; Markdown export.
- **Personal dictionary** — Teach names, products, and acronyms; corrections apply after transcription.
- **BYO cloud only when you ask** — Optionally route cleanup or summaries to Anthropic, an OpenAI-compatible endpoint, or Ollama. Keys stay in macOS Keychain, and the privacy pill always shows the exact active routing.
- **Native Liquid Glass design** — The interface adopts the macOS Liquid Glass design system on macOS 26+ (translucent functional controls, floating Flow Bar, glass sidebar and overlays), with material-based fallbacks on macOS 14–15 and support for light/dark appearances and Reduce Transparency.

## Requirements

- Apple silicon Mac (`arm64`) — Intel Macs are not supported.
- macOS 14.2 Sonoma or later.
- About 1.3 GB of disk space for the **Light** model tier, or about 3.9 GB for the **Full** tier.
- Microphone, Input Monitoring, and Accessibility permission (shown as **System & App Protection Override** on newer macOS releases).

## Install

1. [Download OpenWispr 1.0.0](https://github.com/dennisonbertram/open-wispr/releases/download/v1.0.0/OpenWispr-1.0.0.dmg). It is signed, and notarized by Apple.
2. Open the file and drag OpenWispr to Applications.
3. Open OpenWispr. It walks you through the permissions and downloads the speech models.

## Build from source

OpenWispr is built with Swift Package Manager and Xcode 26. To build the app bundle, sign it, and install it into `/Applications`:

```sh
git clone https://github.com/dennisonbertram/open-wispr.git
cd open-wispr
./Scripts/dev-bundle.sh
open /Applications/OpenWispr.app
```

`Scripts/dev-bundle.sh` uses `xcodebuild` so the MLX Metal library is bundled, signs with the best available identity (Developer ID / Apple Development / ad-hoc) so TCC permissions persist across rebuilds, and installs `/Applications/OpenWispr.app`. Launch that installed copy via Finder or `open` so macOS permission entries match the app.

Source builds require Xcode with Swift 6 and network access to resolve Swift packages; the app itself makes no outbound network requests unless you explicitly enable BYO cloud providers.

## Privacy & data

- Local data lives in `~/Library/Application Support/OpenWispr/`:
  - `openwispr.sqlite` — meetings, turns, dictionary, voiceprints, ignored apps, FTS5 index
  - `models/` — Parakeet ASR, speaker diarization, and optional Qwen3-4B cleanup models
- Set `OPEN_WISPR_DATA_DIR=/path` to use a different data directory.
- No telemetry, analytics SDKs, or accounts.
- BYO cloud providers are opt-in; API keys are stored in macOS Keychain. The privacy pill switches to the exact provider name when cloud routing is active.
- In-app **Uninstall / Wipe All Data** removes the app's local data.

## Development

```sh
swift build
swift test
```

Run a focused suite:

```sh
swift test --filter OnboardingAndRecoveryTests
```

`Sources/OpenWisprKit/` holds the code shared with the iPhone app:

| Area | Path |
|---|---|
| Recording files, voice levels, meeting capture | `Audio/` |
| Transcription, dictation pipeline, diarization, summaries | `ML/` |
| Model download | `Onboarding/` |
| SQLite/FTS5 storage, export | `Storage/` |

`Sources/OpenWisprCore/` holds the rest of the Mac app:

| Area | Path |
|---|---|
| App lifecycle, windows, menu bar, Flow Bar | `App/` |
| Microphone and system audio, meeting detection | `Audio/` |
| Hotkey event tap, insertion, clipboard | `Hotkey/` |
| MLX cleanup, AI providers | `ML/` |
| Onboarding, permissions | `Onboarding/` |
| Liquid Glass design system & SwiftUI screens | `Design/`, `UI/` |

The marketing site lives in [`site/`](site/) and deploys to GitHub Pages via [`.github/workflows/pages.yml`](.github/workflows/pages.yml). Preview it locally with:

```sh
python3 -m http.server 8080 --directory site
```

## Links

- [Website](https://dennisonbertram.github.io/open-wispr/)
- [Releases](https://github.com/dennisonbertram/open-wispr/releases)
- [Issues](https://github.com/dennisonbertram/open-wispr/issues)

Built for macOS. Local by default.

## License

[MIT](LICENSE)

The iPhone keyboard's word table (`iOS/Keyboard/words.txt`) is made from sentences by [Tatoeba](https://tatoeba.org) contributors, [CC BY 2.0 FR](https://creativecommons.org/licenses/by/2.0/fr/).
