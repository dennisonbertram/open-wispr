# Open Wispr — Interactive v1 Prototype

Plain HTML/CSS/JS prototype demonstrating all 10 v1 user stories (`STORY-001`–`STORY-015`) and all 6 v1 views (`VIEW-01`–`VIEW-06`) in the **Editorial Paper** design direction.

## Run Command

```bash
python3 -m http.server 8765 -d /Users/dennison/develop/product-specs/open-wispr/prototype
```

Open: **http://127.0.0.1:8765/**

## Reachable States (via top-bar `Simulate App State` dropdown)

- **Normal (Seeded):** 3 seeded meetings (Google Meet, Slack Huddle, Zoom), Personal Dictionary, live Flow Bar, Clipboard Inspector (`PROD_KEY_9921`).
- **First-Run Onboarding (`VIEW-01`):** Sequential TCC permission grants, CoreAudio verification chime, Full vs Light model download progress, and live `fn` practice box.
- **Empty Meetings:** Zero-meeting empty state with "Record Meeting Now" CTA.
- **Loading / Model Warming:** Simulates cold ANE model wake-up while buffering `fn` speech in parallel.
- **TCC Permission Reset (`STORY-015`):** Displays targeted amber recovery banner + `tccutil` hint and blocks dictation until re-verified.
- **Crash-Interrupted Meeting (`STORY-015`):** Displays WAL recovery banner with 1-click "Finalize & Transcribe".
- **Long 60-Min Transcript:** Appends 25 turns to test long-content scroll and speaker pill scanning.

## Everything Faked in the Prototype

- **CoreAudio Process Taps & Meeting Auto-Detection:** Triggered via top-bar buttons (`Simulate Google Meet`, `Simulate Slack Huddle`, `Simulate Zoom`).
- **Local ML Inference (`FluidAudio` Parakeet v3, PyAnnote/WeSpeaker, `mlx-swift-lm` Qwen3-4B):** Simulated via short timers and deterministic text cleanup (applying real Personal Dictionary rules from `VIEW-05`).
- **`AXUIElement` / `NSPasteboard` Clipboard Preservation:** Simulated by inserting text into the active sandbox textarea while keeping the top-bar Clipboard Inspector (`PROD_KEY_9921`) untouched.
- **SQLite FTS5 & Keychain:** Stored in browser memory (`state` object in `app.js`).
