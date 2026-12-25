# Research: Open Wispr

Date: 2026-12-25

## 1. Complete Enumeration of Wispr Flow Product Stories & User Journeys

Wispr Flow ([wisprflow.ai](https://wisprflow.ai)) is a cloud-first AI voice dictation and bot-free meeting assistant. Below is the complete inventory of its product stories and user journeys on macOS (plus cross-platform/team journeys for completeness), mapped to what users do today and where it fails them.

### A. Onboarding & System Setup
1. **Account Sign-In & Data Control Opt-In/Out:** User signs in via OAuth/email and sees `"Improve the model for everyone"` (preselected on Free/Pro unless opted out) ([Data Controls](https://wisprflow.ai/data-controls)).
2. **Guided macOS Permission Setup (*Poka-Yoke* Checklist):** Sequential permission cards with inline visual guides and real-time auto-advancement (no restart needed on macOS 14.4+) for **Microphone**, **Input Monitoring**, **Accessibility**, **System Audio Recording** (macOS 14.4+) / Screen Recording (13–14.3), and optional **Calendar/Slack/Gmail** ([Notetaker Setup](https://docs.wisprflow.ai/articles/3665250541-getting-started-with-notetaker-beta), [Growth Dives](https://growthdives.substack.com/p/how-wispr-flow-nails-onboarding)).
3. **Interactive First-Dictation Sandbox:** Guided test box to hold `fn`, speak, and verify text insertion + 500-word onboarding milestone ([Built for Mars](https://builtformars.com/ux-examples/wispr-flow)).
4. **Hotkey & Flow Bar Configuration:** Customize push-to-talk (default `fn`), hands-free (`fn + Space`), cancel (`Esc`), and dock/hide the floating Flow Bar ([Flow Bar Docs](https://docs.wisprflow.ai/article/move-and-dock-the-flow-bar-on-desktop)).

### B. System-Wide Dictation (Core)
5. **Push-to-Talk Dictation (`fn` Hold):** Hold `fn` in any app (Slack, Chrome, Cursor, Terminal, Mail), speak naturally, release → floating pill shows waveform → spinner → cleaned text injected at cursor ([Hands-Free](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free)).
6. **Hands-Free Long Dictation:** Press `fn + Space`, double-tap `fn` (<0.5s), or click the Flow Bar to lock recording on (up to 20 min, warning at 19 min); press again or click `■` to finish ([Hands-Free](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free)).
7. **Whisper Mode:** Dictate softly (~1 cm from mic/headset) in open offices with high-sensitivity capture ([Whisper Workflow](https://wisprflow.ai/workflow/whispering-in-an-open-office)).
8. **Smart AI Cleanup:** Automatic filler-word removal (*"um"*, *"uh"*), mid-sentence self-correction/backtracking (*"2pm, actually 3pm"* → *"3pm"*), auto-punctuation, and spoken list formatting across 100+ languages ([Features](https://wisprflow.ai/features)).
9. **Clipboard-Preserving Cursor Insertion:** Injects text at the cursor via synthetic `Cmd+V` and attempts to restore prior clipboard contents. *(Pain point: frequently clobbers non-text clipboard items or pollutes Mac clipboard managers like Raycast/Paste/Maccy/Alfred.)* ([IDE Guide](https://docs.wisprflow.ai/articles/6434410694-use-flow-with-cursor-vs-code-and-other-ides)).
10. **Cancel, Undo & Failed-Paste Recovery:** Cancel via `Esc`, `X`, or rapid re-tap (<0.5s) with an **Undo** toast that re-transcribes saved audio; recover last dictation via `Ctrl+Cmd+V` (Paste Last) or `Ctrl+Cmd+C` (Copy Last); retry failed/empty dictations from 14-day local audio history ([Retry Docs](https://docs.wisprflow.ai/articles/2503460374-retry-failed-transcriptions)).
11. **Media Auto-Mute:** Automatically ducks/mutes playing music or videos while dictating ([Flow Docs](https://docs.wisprflow.ai/)).

### C. Bot-Free Meeting Transcription (Wispr Notetaker) (Core)
12. **Automatic Meeting Detection:** Detects active calls across **Zoom**, **Google Meet**, **Slack Huddles**, Teams, Webex, etc. without joining as a bot; pops a `Meeting detected` banner with a 10-second countdown (or auto-starts if toggled) and auto-stops when the call ends ([Notetaker Settings](https://docs.wisprflow.ai/articles/9319084321-notetaker-settings-explained-beta)).
13. **Calendar-Linked Pre-Call Awareness:** Optional menu-bar countdown (*"Next meeting in 2m"*), pre-call reminders (15s before start), and pre-call briefs pulling attendee lists and context ([Notetaker Settings](https://docs.wisprflow.ai/articles/9319084321-notetaker-settings-explained-beta)).
14. **Manual / Ad-Hoc Meeting Recording:** One-click start for unscheduled calls, Slack Huddles, or in-person room meetings ([Voice Notes](https://wisprflow.ai/notetaker/take-meeting-notes-by-speaking)).
15. **Live Transcript & Companion Notepad:** Live streaming transcript showing `You` vs `Them` alongside a personal typed-notes pane; optional screen-share slide capture and live *"What did I miss?"* catch-up ([AI Notetaker](https://wisprflow.ai/notetaker/ai-notetaker)).
16. **Mid-Meeting Private Dictation:** Invoking `fn` dictation during a recorded meeting borrows the mic to paste private notes into another app while system audio keeps recording the call; private dictation never enters the transcript (logs a pause marker instead) ([Voice Notes](https://wisprflow.ai/notetaker/take-meeting-notes-by-speaking)).
17. **Post-Meeting Refinement & Speaker Identification:** Runs a post-call accuracy pass, resolves `You` / `Speaker 1` / `Speaker 2` to real names using calendar attendees, dictionary, and conversational clues; **1-click speaker rename** cascades across the full transcript ([AI Notetaker](https://wisprflow.ai/notetaker/ai-notetaker)).
18. **Meeting Summaries, Action Items & Ask Anything:** Topic-based summary, decisions, per-owner action items, and cross-meeting Q&A with clickable timestamps ([Voice Notes](https://wisprflow.ai/notetaker/take-meeting-notes-by-speaking)).
19. **Export & Ecosystem Integration:** Copy as structured Markdown (`# Title`, attendees, notes, summary, `[M:SS] Speaker: text`), shareable link/email, and read-only MCP server for Claude/Cursor ([Sharing Notes](https://docs.wisprflow.ai/articles/5073796184-sharing-meeting-notes-from-notetaker-beta), [Wispr MCP](https://github.com/Wispr-AI/wispr-flow-plugin)).

### D. Power Features & Personalization
20. **Personal & Shared Dictionary:** Add jargon/acronyms/proper names (up to 60 chars) + `Misspelling → Correct` rules; auto-add watches post-paste user corrections ([Dictionary](https://docs.wisprflow.ai/articles/4052411709-teach-flow-your-words-with-the-dictionary)).
21. **Snippets (Voice Shortcuts):** Trigger phrase → up to 4,000-char rich text expansion inline ([Snippets](https://docs.wisprflow.ai/articles/5784437944-create-and-use-snippets)).
22. **Styles (App-Aware Tone):** Automatically switches tone/casing by active app (formal in Mail, casual in Slack, structured in Docs; English desktop only) ([Features](https://wisprflow.ai/features)).
23. **Command Mode (Pro):** Hold `Fn + Ctrl` (or say *"Hey Flow"*) to edit highlighted text in-place (*"Make this concise"*) or query Perplexity when nothing is selected ([Command Mode](https://docs.wisprflow.ai/articles/4816967992-how-to-use-command-mode)).
24. **Vibe Coding (IDE Integration):** Reads visible variable/function names and attaches `@filename` tags in Cursor, Windsurf, Devin, and VS Code ([IDE Guide](https://docs.wisprflow.ai/articles/6434410694-use-flow-with-cursor-vs-code-and-other-ides)).
25. **Scratchpad, History & Usage Insights:** 5-tab rich-text Scratchpad with AI transforms, 14-day audio retry history, and WPM / Flow Fixes / lifetime words / streak heatmap dashboard ([Scratchpad](https://docs.wisprflow.ai/articles/9618237082-using-the-scratchpad-to-save-and-edit-notes), [Usage Tab](https://docs.wisprflow.ai/articles/8760230576-your-usage-tab-track-your-dictation-stats-in-wispr-flow)).
26. **Privacy, Retention & Cross-Platform/Enterprise:** 24h auto-delete or "Never store" for dictation (Notetaker still forces cloud storage), SOC 2/ISO 27001/HIPAA BAA on Growth/Enterprise, iOS/Android/Windows/Linux sync ([Notetaker Privacy](https://docs.wisprflow.ai/articles/4497184932-notetaker-privacy-and-security-overview)).

---

## 2. Wispr Flow Design & UX Reference

- **Floating Dictation Pill ("Flow Bar"):** Minimalist **black capsule/pill** anchored bottom-center (or edge-dockable left/right, follows active display). Non-activating overlay (`NSPanel` with `.nonactivatingPanel`) so it **never steals focus**. States:
  - *Idle:* Thin resting bar/capsule (hideable in settings or hidden during screen share).
  - *Listening:* Expands with live audio-reactive waveform; hands-free adds `■` Stop and `✕` Cancel buttons.
  - *Processing:* Waveform morphs into animated dots/spinner.
  - *Error/Too-Short (<0.5s):* Inline toast (*"Hold fn while speaking"* or *"Cancelled — Undo"*).
- **Desktop App Aesthetic ("Voice in Motion"):** Editorial, warm "quiet luxury" light palette — pale cream/paper surfaces (`#FFFFEB`, `#FFFDFA`), deep charcoal ink (`#1A1A1A`), deep teal primary (`#034F46`), coral/terracotta accents (`#FF6C4C`). Editorial serif headings (**EB Garamond**) paired with geometric sans UI (**Figtree**) ([Rebrand](https://www.wisprflow.ai/post/rebranding-flow)).
- **Navigation:** Fixed left sidebar (`Home`, `Notes/Meetings`, `Dictionary`, `Snippets`, `Style`, `Settings`).
- **Notetaker UX:** Non-intrusive `Meeting detected` banner with 10s countdown; meeting detail view with `Transcript` and `Summary` tabs, clickable speaker pills with 1-click cascade rename, and Markdown copy button.
- **Audio/Micro-interactions:** Subtle start/stop chimes prevent blind activation; immediate waveform expansion masks latency; sequential *poka-yoke* permission cards auto-advance on OS grant.

---

## 3. Users, Pain Points & Competitive Landscape

### Top User Complaints with Wispr Flow
1. **Recurring $12–$15/mo subscription & 2,000-word/week free cap** when Apple Silicon Macs can run Whisper/Parakeet locally for free ([r/ClaudeAI](https://www.reddit.com/r/ClaudeAI/comments/1tczjvp/replaced_my_15mo_wispr_flow_subscription_with_a/), [HN](https://news.ycombinator.com/item?id=45923353)).
2. **Cloud-only & privacy skepticism:** Audio + active window context/screenshots leave the device; outages/latency stalls completely break dictation ([HN](https://news.ycombinator.com/item?id=50042333)).
3. **Clipboard clobbering & manager pollution:** Synthetic `Cmd+V` without proper `nspasteboard.org` transient markers pollutes Raycast/Paste/Maccy/Alfred history and strips non-text clipboard items ([r/WisprFlow](https://www.reddit.com/r/WisprFlow/comments/1sp2qb8/wisprflow_clipboard_bug_on_windows_desktop/)).
4. **`fn` key freezes & `Esc` hijacking:** `CGEventTap` stalls freeze push-to-talk; defaulting `Esc` to cancel loses dictations when users close popups ([r/WisprFlow Fn](https://www.reddit.com/r/WisprFlow/comments/1rx3rjj/how_i_fixed_wispr_flow_from_freezing_randomly/), [r/WisprFlow Esc](https://www.reddit.com/r/WisprFlow/comments/1rh8yrx/wispr_flow_hijacking_the_escape_key_is_infuriating/)).
5. **Heavy Electron RAM/battery usage** during long meetings ([r/ProductivityApps](https://www.reddit.com/r/ProductivityApps/comments/1owpzkr/warning_wispr_flow_is_a_clunky_electron_resource/)).

### Competitor Comparison

| Product | Price | Local vs Cloud | Dictation + Clipboard | Bot-Free Meeting Auto-Detect | Local Speaker ID |
|---|---|---|---|---|---|
| **Wispr Flow** ([wisprflow.ai](https://wisprflow.ai)) | Free (2k w/wk) / **$15/mo** ($12/mo yr) | Cloud-only | Smart AI paste; clipboard manager bugs | Yes (Zoom, Meet, Slack Huddles) | Cloud named speakers |
| **Superwhisper** ([superwhisper.com](https://superwhisper.com)) | Free / **$8.49/mo** or **$249.99 life** | Hybrid (local Whisper, cloud LLM) | Best-in-class restore/keypress modes | Pro system audio only (not meeting-first) | No native multi-speaker meeting ID |
| **MacWhisper** ([macwhisper.com](https://macwhisper.com)) | Free / **€64–€69 one-time** | Local-first | Direct build only; restore/history bugs | Manual recording (Pro) | Local diarization (Pro only) |
| **Granola** ([granola.ai](https://www.granola.ai)) | Free (30d) / **$14/mo** | Local capture → Cloud STT/LLM | None | Calendar pop-ups + Huddle mic prompt | Desktop **"Me vs Them"** only |
| **Meetily** ([meetily.ai](https://meetily.ai)) | Free MIT / **$10/mo Pro** | Local-first (Tauri) | None | **Paywalled in Pro** | **Paywalled in Pro** |
| **Anarlog (ex-Hyprnote)** ([anarlog.so](https://anarlog.so)) | Free MIT / **~$15/mo Pro** | Local-first (Rust/GPUI) | **Paywalled in Pro** | OS system audio capture | On-device batch diarization |
| **OSS Dictation** (Handy, VoiceInk, FluidVoice) | Free OSS ($25–49 prebuilt for VoiceInk) | Local-first | Push-to-talk paste | Absent or unstable on long calls | Absent |

**Open Wispr's Whitespace:** The **only free, open-source, Apple Silicon-native** Mac app uniting (1) `fn`-key clipboard-safe dictation and (2) bot-free auto-detected meeting transcription (Zoom, Google Meet, Slack Huddles) with free local speaker identification and voiceprints.

---

## 4. macOS Apple Silicon Technical Feasibility (macOS 14.2+ / 15+)

**Verdict: Fully Feasible** — requires **non-sandboxed Developer ID distribution** (Homebrew Cask / signed DMG; Mac App Store sandbox blocks `CGEventTap`, `AXUIElement`, AppleEvents, and system-wide audio taps).

### 1. Bot-Free Dual-Channel Audio Capture (`CoreAudio Process Taps`)
- Use `AudioHardwareCreateProcessTap` (macOS 14.2+, [Apple Docs](https://developer.apple.com/documentation/coreaudio/audiohardwarecreateprocesstap)) instead of `ScreenCaptureKit`.
- **Why:** Requires only **System Audio Recording Only** (`NSAudioCaptureUsageDescription`), completely avoiding **Screen Recording** permission and macOS 15 Sequoia's monthly screen-capture nag prompts.
- **Deterministic 2-Channel Attribution:** Physical mic captures `You` on Channel A; CoreAudio Process Tap captures remote participants on Channel B (`CATapDescription` targeting meeting process object IDs or global tap excluding Open Wispr).
- **Key Risks to Engineer Around:**
  - *Silent TCC Denial:* `AudioHardwareCreateProcessTap` returns `noErr` even when permission is denied, delivering zero-filled buffers. Must monitor RMS/peak amplitude (`vDSP_maxmgv`) to detect denied permission.
  - *Bluetooth HFP Switching:* AirPods drop from 48kHz to 16kHz/8kHz when a call activates mic. Must observe `kAudioHardwarePropertyDefaultOutputDevice` / sample-rate changes and rebuild the tap/aggregate device with `kAudioSubTapDriftCompensationKey`.
  - *Speaker Bleed:* Use `kAudioUnitSubType_VoiceProcessingIO` (AEC) or cross-channel energy gating when user is on laptop speakers without headphones.

### 2. Automatic Meeting Detection (Zoom, Google Meet, Slack Huddles)
- **Layer 1 (Zero extra permissions):** Observe `kAudioHardwarePropertyProcessObjectList` + `kAudioProcessPropertyIsRunningInput` (`== 1`) per process. Excludes YouTube/Spotify (output-only) and Open Wispr's own PID.
- **Layer 2 (Target Matching):**
  - **Zoom:** `us.zoom.xos` or `CptHost` with `IsRunningInput == 1`.
  - **Slack Huddles:** `com.tinyspeck.slackmacgap` (and helpers) with sustained `IsRunningInput == 1`.
  - **Google Meet:** Chrome (`com.google.Chrome`), Safari (`com.apple.Safari`), Brave, Edge, Arc/Dia with `IsRunningInput == 1`.
- **Layer 3 (Optional Browser URL Verification):** `NSAppleScript` (`NSAppleEventsUsageDescription`) confirms `meet.google.com` tab URL and extracts meeting title; falls back cleanly to generic browser-call detection if Automation permission is declined. Avoid `CGWindowListCopyWindowInfo` for titles (triggers Screen Recording TCC).

### 3. Global `fn` (Globe) Key Push-to-Talk
- Use `CGEventTapCreate` (`.cgSessionEventTap`, `.listenOnly` or `.defaultTap`) watching `.flagsChanged` for `CGEventFlags.maskSecondaryFn` (`0x800000`) ([Apple Docs](https://developer.apple.com/documentation/coregraphics/quartz_event_services)).
- **Quirks:**
  - Onboarding must guide users to set `System Settings → Keyboard → Press 🌐 key to → Do Nothing` to prevent Emoji picker / Apple Dictation hijacking.
  - **External Non-Apple Keyboards:** Most 3rd-party keyboards handle `Fn` in firmware and never send `maskSecondaryFn`. Must support configurable fallback PTT keys (**Right Option**, **Right Command**, **F13–F19**).
  - Watchdog timer must re-enable the event tap on `kCGEventTapDisabledByTimeout` so `fn` never silently freezes.

### 4. Clipboard-Safe Cursor Text Insertion
- **Primary (Zero Clipboard Touch):** `AXUIElement` (`kAXFocusedUIElementAttribute` → `kAXSelectedTextAttribute`) for native AppKit text fields ([Apple Docs](https://developer.apple.com/documentation/applicationservices/kaxselectedtextattribute)).
- **Universal Fallback (Electron/Browsers/Terminals):**
  1. Snapshot all `NSPasteboard.general.pasteboardItems` (every UTI + raw `Data`) and `changeCount`.
  2. Write dictated text alongside `nspasteboard.org` suppression markers (`org.nspasteboard.TransientType` + `org.nspasteboard.AutoGeneratedType`) ([nspasteboard.org](https://nspasteboard.org/)).
  3. Post synthetic `Cmd+V` via `CGEvent`.
  4. After configurable delay (default **200 ms**), if `changeCount` matches our write, restore original pasteboard items.
- **Clipboard Manager Compatibility:** Confirmed respected by **Maccy**, **Raycast**, **Alfred**, and **Paste** (when Paste's Privacy toggles are enabled).

### 5. Local Apple Silicon ML Stack (ANE + Metal GPU Split)
- **ASR + Diarization + Voiceprints on ANE:** `FluidAudio` ([GitHub](https://github.com/FluidInference/FluidAudio), **Apache 2.0**) running **Parakeet-TDT-0.6B-v3** (CoreML, CC-BY-4.0, ~1.2 GB download, **120x–200x real-time**, 25 European languages) + **PyAnnote + WeSpeaker** CoreML diarization/embeddings (~300 MB, persistent voiceprint vectors). Optional **WhisperKit** ([GitHub](https://github.com/argmaxinc/WhisperKit), MIT) fallback for 99+ languages.
- **Local LLM Cleanup & Summaries on Metal GPU:** `mlx-swift-lm` ([GitHub](https://github.com/ml-explore/mlx-swift-lm), **MIT**) running **Qwen3-4B (4-bit MLX)** (**Apache 2.0**, ~2.5 GB RAM, 30–85 tok/s, `/no_think` mode for sub-second dictation cleanup). *(Avoid Qwen2.5-3B due to non-commercial Qwen Research license.)*
- **Optional BYO API Key:** User-configured Anthropic / OpenAI / OpenRouter / local Ollama endpoint for meeting summaries or cleanup; 100% disabled by default.
- **Compute Contention Advantage:** CoreML executes on the **Apple Neural Engine (ANE)** while MLX executes on the **Metal GPU**, preventing resource contention during simultaneous live meeting transcription and push-to-talk dictation.
