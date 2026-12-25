# UX Path Catalog: Open Wispr

Generated: 2026-12-25
Total Stories: 10

## Coverage Matrix

| Feature Area | Stories | Gaps |
|---|---|---|
| Onboarding & Setup | STORY-001, STORY-002 | Multi-language model switcher (Later: STORY-014) |
| Push-to-Talk Dictation | STORY-003, STORY-008 | Hands-free lock & 14-day audio retry (Later: STORY-004, STORY-005) |
| Meeting Auto-Detection & Capture | STORY-006, STORY-008 | In-person conference room multi-mic (handled via single-mic toggle in STORY-009) |
| Speaker Identification & Review | STORY-009, STORY-010, STORY-011 | Cross-meeting Q&A & MCP server (Later: STORY-017) |
| Personalization & Resilience | STORY-012, STORY-015 | Snippets, Styles, Command Mode, Vibe Coding (Later: STORY-016) |

## Story Dependency Graph
- `STORY-001` (First-run permissions & model download) must complete before `STORY-003` (Dictation) and `STORY-006` (Meeting auto-detect & capture).
- `STORY-006` (Meeting capture) must complete before `STORY-008` (Mid-meeting private dictation), `STORY-009` (Speaker identification & 1-click rename), `STORY-010` (Meeting summary & Markdown export), and `STORY-011` (Search past meetings).
- `STORY-008` depends on both `STORY-003` and `STORY-006`.
- `STORY-012` (Personal dictionary) feeds vocabulary biasing into both `STORY-003` and `STORY-006`.
- `STORY-015` (Recovery) guards `STORY-001`, `STORY-003`, and `STORY-006` across macOS updates, crashes, and sleep/wake cycles.

## All Stories

## STORY-001: Complete First-Run Permissions & Local Model Setup

**Type**: medium
**Topic**: Onboarding & Setup
**Persona**: Mac developer installing Open Wispr (Apple Silicon, macOS 14.2+) for the first time
**Goal**: Grant only the required macOS permissions and download the local Apple Silicon models so Open Wispr works 100% offline immediately
**Preconditions**: App launched for the first time; no permissions granted and no models downloaded
**Ideal path**: 5 steps — review privacy guarantee, grant Mic/Accessibility/Input Monitoring/System Audio (optional Calendar), download local models, test `fn` in sandbox, finish
**Alternate paths**: Skip System Audio and Calendar to use dictation-only (skips downloading diarization models); choose `Right Command` or `F13–F19` instead of `fn` for external keyboards

### Steps
1. Launch Open Wispr → Welcome screen states the 100% local offline guarantee and displays a sequential permission checklist
2. Click Grant on **Microphone**, **Input Monitoring**, and **Accessibility** → Each card links directly to macOS System Settings and auto-advances when granted
3. Click Grant on **System Audio Recording** (and optionally **Calendar**) → Plays a short local verification chime and confirms non-zero tap buffers (catching silent macOS TCC denial); Calendar remains optional
4. Click **Download Local Models** (Parakeet-TDT-0.6B-v3 + PyAnnote/WeSpeaker + Qwen3-4B 4-bit) → Checks for ≥8 GB free disk space, shows per-model progress bars with SHA-256 verification, and offers a "Light Install (ASR only, ~1.3 GB)" option
5. Hold `fn` (or click Tap-to-Toggle) inside the built-in practice box and speak → Floating pill expands with live waveform and cleaned text inserts into the box; user toggles Launch at Login and enters the app

### Variations
- Globe key conflict: Onboarding guides user to set `System Settings → Keyboard → Press 🌐 key to → Do Nothing`
- External non-Apple keyboard: User binds `Right Command` or `F13–F19` (with an ISO `AltGr` warning if attempting `Right Option`)
- Interrupted onboarding: Quitting mid-setup resumes cleanly at the incomplete step on next launch

### Edge Cases
- Insufficient disk space (<8 GB): Blocks full bundle with clear free-space requirement and offers Light Install (~1.3 GB)
- Offline or dropped connection mid-download: Cleans partial temp files or resumes cleanly with a Retry button
- Silent System Audio TCC denial: Verification chime returns bit-exact zero buffers; card warns user and opens System Settings → System Audio Recording

## STORY-002: Configure Hotkey, Audio Devices, AI Provider & Storage

**Type**: short
**Topic**: Onboarding & Setup
**Persona**: Power user with an external keyboard, AirPods, or an optional BYO LLM API key
**Goal**: Customize push-to-talk trigger, microphone priority, local vs optional BYO cloud LLM, paste restore delay, and local data/model storage
**Preconditions**: Onboarding complete; Settings view open
**Ideal path**: 3 steps — open Settings, update desired preference, verify saved
**Alternate paths**: Quick-switch active microphone or dictation mode from the menu bar popover

### Steps
1. Open **Settings** from the left sidebar (`⌘,`) → Displays tabs/sections for **Shortcuts**, **Audio**, **AI & Models**, and **Privacy & Storage**
2. Under **Shortcuts & Audio**, configure PTT key (`fn` or fallback), activation mode (**Hold to Talk** or **Tap to Toggle**), ordered microphone priority (with *"Prefer built-in mic for PTT"* to avoid AirPods HFP lag), and Electron paste-restore delay (default 400 ms, range 150–800 ms) → Changes apply immediately
3. Under **AI & Models**, keep 100% Local (`Qwen3-4B` MLX) or optionally configure a BYO API key (Anthropic, OpenAI, or `http://localhost` Ollama) separately for **Meeting Summaries** and **Dictation Cleanup** → Non-local endpoints enforce `https://`, key saves to macOS Keychain, and "Test Connection" validates it
4. Under **Privacy & Storage**, toggle **"Delete raw meeting audio after transcription"**, reveal storage folder (`~/Library/Application Support/OpenWispr`), or click **Uninstall / Wipe All Data** → Displays exact disk footprint (models, audio, SQLite DB) and safely clears local files, Keychain, and Login Item on confirmation

### Variations
- Disable LLM cleanup for dictation: Toggle **"Raw ASR only"** for <200 ms verbatim dictation on 8 GB Macs
- Hide Flow Bar while screen sharing: Visual privacy toggle (`NSWindow.sharingType = .none` for Flow Bar only; menu bar `● REC` stays visible)

### Edge Cases
- Invalid or expired BYO API key (401/429/offline): Displays non-blocking fallback banner and automatically falls back to local `Qwen3-4B` so neither dictation nor summaries break
- User enters `http://` for a remote BYO host: Rejected with inline validation error (`https://` required except `localhost`/`127.0.0.1`)

## STORY-003: Push-to-Talk Dictation at Cursor Without Overwriting Clipboard

**Type**: short
**Topic**: Push-to-Talk Dictation
**Persona**: Developer or knowledge worker writing in Slack, Cursor, Chrome, Gmail, or Terminal
**Goal**: Hold `fn`, speak naturally, and insert cleaned text at the active cursor without losing their clipboard or polluting clipboard managers (Raycast, Paste, Maccy, Alfred)
**Preconditions**: Onboarding complete; user has text/image/file copied on clipboard; cursor is focused in any app
**Ideal path**: 3 steps — hold `fn`, speak, release `fn`
**Alternate paths**: Use Tap-to-Toggle mode (configured in STORY-002) for motor accessibility; use `Ctrl + Cmd + C` to copy last dictation if cursor was unfocused

### Steps
1. Focus any text input (e.g., Slack, Cursor, Gmail, Terminal) and hold `fn` → Subtle start chime plays, non-activating floating pill expands at bottom-center of the focused display (including macOS Full-Screen Spaces) with live waveform, and audio buffering starts immediately even if the local model is warming up from idle
2. Speak naturally (including fillers like "um" or self-corrections) and release `fn` → Pill shows processing spinner; local Parakeet v3 ASR + optional local `Qwen3-4B` (`/no_think`) cleanup runs in <700 ms
3. Processing finishes → Text inserts directly at cursor: native AppKit fields use `AXUIElement` (`kAXSelectedTextAttribute`) with zero clipboard touch; Electron/browser/terminal apps snapshot `NSPasteboard`, wait for PTT key-up, write text with `org.nspasteboard.TransientType` + `org.nspasteboard.AutoGeneratedType` (+ optional `ConcealedType`), post clean `Cmd+V`, and restore the original clipboard after the configured delay (default 400 ms) if `changeCount` is unchanged

### Variations
- Clipboard holds >25 MB payload or Finder file promise: Avoids destructive raw snapshot; falls back to direct `AXUIElement` or prompts user with `Ctrl+Cmd+C` copy pill so Finder/Figma items are never destroyed
- Whisper Mode toggle: Boosts mic gain sensitivity for quiet open-office dictation

### Edge Cases
- Accidental tap (<0.4s): Ignored with brief non-intrusive toast (`"Hold fn while speaking"`)
- No text field focused: Pill shows `"No text field focused — press ⌃⌘C to copy"` and stores text in menu bar **Copy Last Dictation** without touching clipboard
- Prompt injection / reading a question aloud: Cleanup guardrail falls back to raw ASR if LLM output expands >1.5x raw length or emits AI refusal phrases
- `CGEventTap` timeout or screen lock while `fn` is held: Lock-free tap auto-re-enables on `kCGEventTapDisabledByTimeout`; screen lock / Secure Event Input auto-finalizes cleanly so `fn` never sticks

## STORY-006: Auto-Detect & Transcribe Live Meetings (Zoom, Google Meet, Slack Huddles)

**Type**: long
**Topic**: Meeting Auto-Detection & Capture
**Persona**: User joining a Zoom call, Google Meet browser tab, or spontaneous Slack Huddle
**Goal**: Automatically detect the meeting and locally capture/transcribe both sides with zero bots joining the call, or start manually in one click
**Preconditions**: Microphone and System Audio permissions granted; auto-detection enabled
**Ideal path**: 4 steps — join call, click Start on detection banner (or auto-start), monitor live transcript, leave call to auto-stop
**Alternate paths**: Click **Record Meeting** in menu bar or Meetings sidebar for listen-only/unscheduled calls; click **Dismiss** or **Ignore App** on the detection banner

### Steps
1. User joins a Zoom call (`us.zoom.xos`/`CptHost`), Slack Huddle (`com.tinyspeck.slackmacgap`), or Google Meet in Chrome/Safari/Brave/Edge/Dia → CoreAudio per-process monitor (`kAudioProcessPropertyIsRunningInput == 1`) detects the active call (with optional AppleScript tab check for `meet.google.com` and Calendar match for meeting title) and shows a non-intrusive **Meeting detected** banner with app icon, title, and a **Start Transcribing** button (plus a 1-click **"Copy recording notice"** button for two-party consent)
2. User clicks **Start Transcribing** (or optional 10s auto-start countdown completes) → Dual-channel capture begins: Physical Mic → `You` channel, CoreAudio Process Tap → `Remote` channel; audio streams incrementally to 16 kHz compressed/segmented local CAF files and transcript turns commit to SQLite WAL; menu bar shows unmistakable `● REC` indicator
3. Live Meeting window (or compact menu-bar view) streams real-time turns labeled `You` and `Speaker 1 / 2` with elapsed timer and **Stop** button
4. User leaves the call → Process input stops; after a 15-second grace period, recording auto-stops, audio finalizes, and post-meeting speaker identification (STORY-009) + summary (STORY-010) run automatically

### Variations
- Manual recording: Start/stop any meeting on demand via menu bar **Record Meeting**
- Bluetooth headset disconnect / AirPods HFP sample-rate switch: Audio engine rebuilds tap with monotonic `mach_absolute_time` sync and drift compensation, falls back to MacBook mic with toast, and engages AEC echo gating if output falls back to speakers

### Edge Cases
- Passive media (YouTube/Spotify): Output-only processes (`IsRunningInput == 0`) never trigger meeting detection
- Silent CoreAudio TCC denial/revocation mid-call: If target app has active output (`IsRunningOutput == 1`) while tap receives bit-exact `0.0` buffers, shows live warning banner linking to System Audio settings while preserving `You` channel
- Disk space drops during a long call: Polls every 30s; warns at <300 MB and gracefully closes audio capture at <100 MB while preserving SQLite transcript text

## STORY-008: Dictate Privately During a Recorded Meeting

**Type**: short
**Topic**: Meeting Auto-Detection & Capture
**Persona**: User on a Zoom, Google Meet, or Slack Huddle who wants to send a quick Slack DM or jot a private note using `fn` dictation
**Goal**: Hold `fn` mid-meeting to dictate into another app without leaking the private words into the meeting transcript or interrupting remote participant capture
**Preconditions**: Active meeting recording in progress (`STORY-006`)
**Ideal path**: 3 steps — focus target app and hold `fn`, speak private note, release `fn`
**Alternate paths**: Type directly instead of dictating

### Steps
1. While a meeting is actively recording, focus another app (e.g., Slack DM or Cursor) and hold `fn` → Open Wispr routes microphone frames exclusively to the dictation buffer while muting the meeting's `You` channel; CoreAudio Process Tap continues recording `Remote` participants uninterrupted, and media auto-mute is suppressed
2. Speak private note and release `fn` → Cleaned text inserts at the cursor without touching clipboard history; the meeting transcript inserts a subtle `[Dictation pause — 4s]` marker and excludes the private words
3. Microphone frames automatically resume feeding the meeting's `You` channel → Zero gap in remote participant transcription

### Variations
- Tap-to-Toggle mode active: First tap pauses meeting `You` channel and starts dictation; second tap inserts text and resumes meeting `You` channel

### Edge Cases
- Accidental short tap (<0.4s): Resumes `You` channel immediately without inserting a `[Dictation pause]` marker
- Meeting ends while `fn` is held: Finishes the dictation cleanly and triggers meeting finalization right after

## STORY-009: Identify Speakers Automatically & Rename in One Click

**Type**: medium
**Topic**: Speaker Identification & Review
**Persona**: User reviewing a completed multi-person Zoom, Meet, or Slack Huddle transcript
**Goal**: See real names for each speaker (`You`, `Priya Patel`, `Alex Rivera`) automatically via local voiceprints and calendar context, and assign any unknown speaker in one click
**Preconditions**: Meeting recording finished; post-meeting PyAnnote + WeSpeaker diarization pass completed
**Ideal path**: 3 steps — open finished meeting, inspect auto-matched speaker pills, click an unknown speaker pill and assign name
**Alternate paths**: Merge two speaker clusters belonging to the same person; toggle "Multiple speakers in room" to diarize the Mic channel for in-person/hybrid meetings

### Steps
1. Open completed meeting in **Meetings** → `You` is attributed deterministically from the Mic channel; remote speakers are matched against local WeSpeaker voiceprints (showing confidence indicator) and paired with attendee suggestions from the linked Calendar event
2. Click an unlabeled speaker pill (`Speaker 2`) → Popover displays Calendar attendees, saved local voiceprints, a free-text name field, a **"Merge with..."** option, and an opt-in **"Remember voice locally"** checkbox (unchecked by default for biometric consent)
3. Select `"Priya Patel"` (optionally checking "Remember voice locally") → Every `Speaker 2` turn in the transcript updates immediately in 1 click, and if opted in, Priya's embedding saves to local SQLite for future calls

### Variations
- Forget a saved voiceprint: Remove any voiceprint in Settings → Privacy & Storage → Saved Voices (existing transcripts keep the text name)

### Edge Cases
- Speaker bleed on laptop speakers: Cross-channel energy gating prevents remote voices bleeding into the Mic channel from being misattributed to `You`
- No Calendar permission granted: Popover gracefully omits attendee suggestions and shows saved voiceprints + free-text input

## STORY-010: Review Meeting Summary, Transcript & Export to Markdown

**Type**: short
**Topic**: Speaker Identification & Review
**Persona**: User wrapping up a call and pasting notes into Slack, Notion, or Obsidian
**Goal**: Read a clean local summary with action items alongside the full speaker-attributed transcript, and export as clean Markdown
**Preconditions**: Meeting finished and persisted in local SQLite
**Ideal path**: 2 steps — review Summary/Transcript tabs, click Copy Markdown or Export `.md`
**Alternate paths**: Enable optional Auto-Export `.md` to a chosen local folder (e.g., Obsidian vault) in Settings; delete a sensitive meeting permanently

### Steps
1. Select a meeting from the chronological **Meetings** list → Detail view shows meeting header (title, date, platform badge, duration, attendees) and two tabs: **Summary** (Key Topics, Decisions, Action Items with owners) and **Transcript** (timestamped `[MM:SS] Speaker: text` turns)
2. Click **Copy as Markdown** (or **Export `.md`**) → Copies or atomically writes sanitized Markdown (`# Title`, metadata, Summary, Action Items, Transcript) with untrusted HTML/script stripped
3. Optionally click **`⋯` → Delete Meeting** → Prompts confirmation and permanently deletes SQLite rows and raw local audio files

### Variations
- Regenerate summary: Switch between Local `Qwen3-4B` and configured BYO API key (with explicit external-send indicator when BYO is selected)

### Edge Cases
- Meeting shorter than 30 seconds: Skips auto-summary and displays a manual **Generate Summary** button
- Spoken or calendar-title prompt injection: Transcript and calendar metadata are wrapped in strict `<untrusted_transcript>` XML delimiters so spoken instructions cannot hijack summary generation or inject malicious Markdown links

## STORY-011: Search Past Meetings Locally

**Type**: short
**Topic**: Speaker Identification & Review
**Persona**: User looking up a decision or commitment from a past meeting
**Goal**: Instantly find any past meeting by keyword, speaker name, or platform using local SQLite FTS5 search
**Preconditions**: At least one completed meeting exists in local SQLite
**Ideal path**: 2 steps — press `⌘K` or focus search bar and type query, click matching meeting
**Alternate paths**: Filter meetings list by platform badge (Zoom, Google Meet, Slack Huddle)

### Steps
1. Press `⌘K` (or click the search field in **Meetings**) and type a keyword or speaker name (e.g., `"Priya"` or `"CoreAudio"`) → Local SQLite FTS5 returns matching meetings in <50 ms with highlighted snippet preview
2. Click a result → Opens the meeting detail view scrolled to and highlighting the matching transcript turn

### Variations
- Clear search or filter by platform chip (`All`, `Zoom`, `Google Meet`, `Slack Huddle`)

### Edge Cases
- Empty state (0 meetings recorded): Displays clean onboarding-friendly empty card explaining automatic call detection plus a **Record Meeting Now** button
- No search matches: Shows clear "No meetings matching '{query}'" state with a **Clear Search** button

## STORY-012: Manage Personal Dictionary Terms

**Type**: short
**Topic**: Personalization & Resilience
**Persona**: Engineer using domain acronyms, library names, and teammate names
**Goal**: Maintain a personal list of custom terms and spelling overrides so local ASR and LLM cleanup spell them accurately
**Preconditions**: App installed
**Ideal path**: 3 steps — open Dictionary, add term or `Misspelling → Correct` rule, save
**Alternate paths**: Delete or edit an existing term inline

### Steps
1. Open **Dictionary** in the left sidebar → Lists custom words and `Misspelling → Correct` rules
2. Click **Add Term**, enter `CoreAudio` (or `whisper flow → Wispr Flow`), and press Enter → Validates length (≤60 chars, no control/newline characters) and saves to local SQLite
3. Subsequent dictations and meeting cleanups bias toward the saved spelling and exact casing

### Variations
- Filter dictionary entries by typing in the inline filter box

### Edge Cases
- Duplicate term: Updates existing entry cleanly instead of creating duplicates
- Secret/newline injection attempt: Rejects multi-line strings or >60-char entries to protect LLM prompt framing

## STORY-015: Recover Interrupted Meetings & Post-Update Permissions

**Type**: short
**Topic**: Personalization & Resilience
**Persona**: User whose Mac crashed/slept mid-meeting, or who ran a macOS update / `brew upgrade` that reset TCC permissions
**Goal**: Recover unfinalized meeting recordings without data loss, and quickly fix silently invalidated macOS permissions
**Preconditions**: App relaunched after an unexpected termination/sleep or OS/app upgrade
**Ideal path**: 2 steps — see targeted recovery banner on launch, click Recover or Fix Permissions
**Alternate paths**: Dismiss and discard an unwanted orphaned recording

### Steps
1. On launch, Open Wispr checks (a) SQLite for any `status = recording` orphaned meeting sessions and (b) live TCC status (`AXIsProcessTrusted`, `CGPreflightListenEventAccess`, Mic auth) → If an orphaned recording exists, shows a non-blocking banner: `"Interrupted meeting recovered (42m) — Finalize & Transcribe | Discard"`
2. If any previously granted TCC permission was invalidated after a macOS or Homebrew upgrade, shows a targeted **"Permissions Need Refresh"** banner naming only the broken permission(s) with direct System Settings links and a copyable `tccutil reset` hint for self-signed builds
3. User clicks **Finalize & Transcribe** (or re-enables the broken toggle) → Recovered chunked audio runs through diarization & summary into a complete meeting note, and `fn` push-to-talk resumes immediately

### Variations
- Mac sleeps mid-meeting: Subscribes to `NSWorkspace.willSleepNotification`/`didWakeNotification`, flushes buffers cleanly, and prompts **Resume** or **Finalize** on wake

### Edge Cases
- SQLite schema migration on Homebrew upgrade: Automatically snapshots `openwispr.sqlite.bak-<version>` before migrating; halts safely with rollback guidance if migration fails

## Redundancy Candidates
- Starting a meeting manually is available in both the menu bar popover and the Meetings view; both are intentional (menu bar for 1-click capture while inside Zoom/Slack/Chrome, Meetings view when browsing past calls).

## Gaps & Recommendations
- All 9 v1 stories map directly to the user's two core jobs (clipboard-safe `fn` dictation + bot-free Zoom/Meet/Slack Huddle auto-detected transcription with local speaker ID) plus essential onboarding, dictionary, search, and macOS resilience.
- Postponed Wispr Flow parity features (Hands-Free lock, Snippets, Styles, Command Mode, Vibe Coding, Multi-Engine Switcher, MCP Server) are documented in `scope.md` for v2+.
