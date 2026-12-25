# Decisions, Assumptions & Open Items

## Decisions

| # | Question | Options considered | Choice | Decided by | Why |
|---|---|---|---|---|---|
| D-01 | Target platform and hardware for v1 | macOS Apple Silicon native (Swift/AppKit + MLX/CoreAudio); macOS Intel+AS (Tauri/Electron); Cross-platform | macOS Apple Silicon native (Swift/AppKit + MLX/CoreAudio) | user | Best `fn`-key capture, clipboard preservation, native system audio capture, and fast local Apple Silicon inference. |
| D-02 | AI post-processing (filler removal, formatting, meeting summaries) | 100% local default + optional BYO API key; Strictly local only; Raw transcription only | 100% local & offline by default, with optional BYO API key for summaries/cleanup | user | Zero cost and full privacy out of the box, with an escape hatch for higher-quality cloud summaries when desired. |
| D-03 | Speaker identification without meeting bots | Local voiceprints + optional macOS Calendar read + 1-click rename; Local voiceprints + manual rename only; Diarization labels only | Local voiceprints + optional macOS Calendar read + 1-click rename | user | Automatically separates You vs Others, learns recurring speakers locally, and suggests real names from calendar attendees. |
| D-04 | Target audience and polish bar for v1 | Open-source personal Mac app (SQLite + Markdown, Homebrew/DMG); Barebones CLI/menu-bar tool; Consumer-grade release | Open-source personal Mac app (single-user, local SQLite + Markdown export, installable via Homebrew/DMG) | user | Matches personal daily driver needs while staying clean enough for other developers to install and contribute. |

## Assumptions

_(Populated during Research, Riskiest Assumptions, and Interpretation Check.)_

## Open Items

_(None yet.)_
