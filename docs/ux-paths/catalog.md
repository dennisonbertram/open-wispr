# UX Path Catalog: Open Wispr

Generated: 2026-12-25
Total Stories: 14

## Coverage Matrix

| Feature Area | Stories | Gaps |
|---|---|---|
| Onboarding & Setup | STORY-001, STORY-002 | External keyboard hotkey fallback tested in STORY-002 |
| Push-to-Talk Dictation | STORY-003, STORY-004, STORY-005 | Multi-language model switch (later) |
| Meeting Auto-Detection & Capture | STORY-006, STORY-007, STORY-008 | In-person single-mic room meeting (later) |
| Speaker Identification & Review | STORY-009, STORY-010, STORY-011 | Cross-meeting Q&A chat (later) |
| Personalization & Data Control | STORY-012, STORY-013, STORY-014 | Snippets & Command Mode (later) |

## Story Dependency Graph
- `STORY-001` (First-run permissions & model download) must complete before `STORY-003` (Dictation) and `STORY-006` (Meeting auto-detect).
- `STORY-006` or `STORY-007` (Meeting capture) must complete before `STORY-009` (Speaker identification & 1-click rename), `STORY-010` (Meeting summary & Markdown export), and `STORY-011` (Search & browse history).
- `STORY-008` (Mid-meeting private dictation) depends on both `STORY-003` and `STORY-006`.

## All Stories

## STORY-001: Complete First-Run Permissions & Local Model Setup

**Type**: medium
**Topic**: Onboarding & Setup
**Persona**: Mac developer installing Open Wispr for the first time
**Goal**: Grant only the required macOS permissions and download the local ASR/diarization models so Open Wispr works offline immediately
**Preconditions**: App launched for the first time; no permissions granted and no models downloaded yet
**Ideal path**: 5 steps — grant Mic, Input Monitoring, Accessibility, System Audio, and complete default model download
**Alternate paths**: Skip System Audio / Calendar if user only wants dictation first (can enable later in Settings)

### Steps
1. Launch Open Wispr → Welcome screen explains 100% local privacy guarantee and shows sequential permission checklist
2. Click Grant Microphone & Grant Accessibility & Grant Input Monitoring → Each card shows exact macOS System Settings location and auto-advances when granted
3. Click Grant System Audio (for bot-free meetings) and optionally Grant Calendar (for meeting titles & attendee suggestions) → Permissions verify with green checks
4. Click Download Local Models (Parakeet v3 + PyAnnote/WeSpeaker + Qwen3-4B) → Progress bar downloads models locally with size/ETA; user can test dictation as soon as ASR finishes
5. Hold `fn` in the built-in practice box and speak a sentence → Floating pill animates and clean text appears in the sandbox box

### Variations
- Globe key conflict detected: Onboarding prompts user to set `System Settings → Keyboard → Press 🌐 key to → Do Nothing`
- External keyboard without `fn`: User clicks "Use another key" and binds Right Option

### Edge Cases
- Offline during first run: Clear error with retry button; allows importing local model folder
- System Audio silently denied (macOS TCC returns zero buffers): Verification check warns user and links to Privacy & Security → System Audio Recording

## STORY-002: Configure Push-to-Talk Hotkey, Audio Device & AI Processing Mode

**Type**: short
**Topic**: Onboarding & Setup
**Persona**: Power user with external mechanical keyboard or BYO LLM API key
**Goal**: Customize the push-to-talk key, preferred microphone, and local vs optional BYO cloud cleanup/summary provider
**Preconditions**: App is installed and open to Settings
**Ideal path**: 3 steps — open Settings, change hotkey or provider, verify saved
**Alternate paths**: Access quick mic/hotkey switch from menu bar popover

### Steps
1. Open Open Wispr window and navigate to Settings → Displays Shortcuts, Audio, AI Models, and Privacy sections
2. Click Push-to-Talk shortcut recorder and press Right Option (or keep `fn`) → Binding updates immediately and updates Flow Bar tooltip
3. Under AI Processing, keep Local MLX (Qwen3-4B) or optionally select BYO API key (Anthropic/OpenAI/Ollama) for meeting summaries → Key is stored in macOS Keychain and connection test confirms validity

### Variations
- Disable LLM cleanup for dictation: Toggle "Raw ASR only" for ultra-fast (<200ms) verbatim dictation

### Edge Cases
- Invalid BYO API key: Inline error badge; automatically falls back to local model so dictation never breaks

## STORY-003: Push-to-Talk Dictation at Cursor Without Overwriting Clipboard

**Type**: short
**Topic**: Push-to-Talk Dictation
**Persona**: Developer or knowledge worker writing in Slack, Cursor, Gmail, or Terminal
**Goal**: Hold `fn`, speak naturally, and have cleaned text inserted at the active cursor without losing their clipboard or polluting their clipboard manager
**Preconditions**: Onboarding complete; user has important text/image copied on their clipboard; cursor is focused in any app
**Ideal path**: 3 steps — hold `fn`, speak, release `fn`
**Alternate paths**: Trigger hands-free lock (`fn + Space`) for multi-paragraph dictation (STORY-004)

### Steps
1. Focus any text field (e.g., Slack message box or VS Code editor) and press & hold `fn` → Subtle start chime plays, floating pill expands at bottom-center with live waveform, and active media optionally ducks
2. Speak naturally (including filler words like "um" or a self-correction) and release `fn` → Pill transitions to processing spinner; local ASR + optional local LLM cleanup runs in <700ms
3. Processing finishes → Cleaned text is inserted directly at the cursor (via `AXUIElement` or `nspasteboard.org` Transient/AutoGenerated paste + 200ms restore); user's previous clipboard item remains intact and clipboard manager history has no dictation entry

### Variations
- Native Cocoa app (Notes, Mail): Direct `AXUIElement` insertion touches clipboard zero times
- Electron/Browser/Terminal app (Slack, Chrome, Cursor, iTerm2): Transient pasteboard write + `Cmd+V` + 200ms restore

### Edge Cases
- Tap shorter than 0.4s: Ignored with brief non-intrusive toast ("Hold fn while speaking")
- No text field focused: Pill shows "No text field focused — click Copy" and saves to Dictation History without clobbering clipboard unless clicked
- macOS Secure Event Input (password field): Pill shows lock icon "Cannot dictate into password fields"

## STORY-004: Hands-Free Long Dictation, Cancel & Undo Recovery

**Type**: short
**Topic**: Push-to-Talk Dictation
**Persona**: User dictating a long email, PR description, or prompt hands-free
**Goal**: Lock recording on without holding `fn`, and safely cancel or recover if interrupted
**Preconditions**: Onboarding complete; cursor focused in target app
**Ideal path**: 3 steps — press `fn + Space`, speak, click Stop or press `fn + Space`
**Alternate paths**: Double-tap `fn` within 0.5s or click the resting Flow Bar

### Steps
1. Press `fn + Space` → Pill locks into Hands-Free mode with live timer, waveform, Stop (`■`), and Cancel (`✕`) controls
2. Speak for several minutes and press `fn + Space` (or click `■`) → Audio transcribes locally and inserts at cursor
3. If user accidentally clicks `✕` (Cancel) → Toast appears for 6 seconds with **Undo** button; clicking Undo transcribes the retained audio buffer and pastes it

### Variations
- Paste Last Dictation (`Ctrl + Cmd + V`): Re-inserts the most recent dictation if the cursor moved before insertion

### Edge Cases
- User presses `Esc` while dictating: Does NOT silently cancel by default (avoids Wispr Flow's accidental-cancel pain point); `Esc` cancel is opt-in in Settings
- Recording approaches 20 minutes: Gentle warning at 19:00; auto-finalizes at 20:00 so no audio is lost

## STORY-005: Review Dictation History & Retry Failed Transcriptions

**Type**: short
**Topic**: Push-to-Talk Dictation
**Persona**: User whose dictation pasted into the wrong window or failed
**Goal**: Find a recent dictation, copy it, or re-run transcription on the saved local audio
**Preconditions**: At least one dictation has been recorded
**Ideal path**: 2 steps — open Home/History, click Copy or Retry
**Alternate paths**: Use menu bar popover "Recent Dictations" for 1-click copy

### Steps
1. Open Open Wispr → Home shows recent dictations with timestamp, target app icon, word count, and text preview
2. Click Copy on an entry (or click Retry on a failed/empty entry) → Text copies to clipboard, or local audio (retained 14 days by default) re-transcribes cleanly

### Variations
- Search history by keyword or filter by app

### Edge Cases
- Audio retention set to "Never store audio": Retry button is disabled with tooltip explaining audio wasn't retained

## STORY-006: Auto-Detect & Transcribe a Live Meeting (Google Meet, Zoom, Slack Huddle)

**Type**: long
**Topic**: Meeting Auto-Detection & Capture
**Persona**: User joining a scheduled Google Meet, Zoom call, or spontaneous Slack Huddle
**Goal**: Have Open Wispr automatically detect the call and capture/transcribe both sides locally with zero bots joining the call
**Preconditions**: System Audio & Mic permissions granted; auto-detect enabled
**Ideal path**: 4 steps — join call, click Start on detection banner (or auto-start), view live transcript, end call to auto-stop
**Alternate paths**: Dismiss banner ("Not a meeting") or snooze for this call

### Steps
1. User joins a Google Meet in Chrome/Safari/Arc, a Zoom meeting, or a Slack Huddle → CoreAudio process monitor detects active mic input (`kAudioProcessPropertyIsRunningInput`) on the meeting app and pops a non-intrusive `Meeting detected` banner (showing app icon + matched calendar title if available)
2. User clicks **Start Transcribing** (or 10-second countdown completes if Auto-Start is enabled) → Dual-channel capture begins (Mic = `You`, Process Tap = `Remote`); menu bar shows subtle recording indicator
3. Live Meeting Notepad opens (or stays minimized in menu bar) streaming real-time transcript separated into `You` and `Speaker 1 / 2` alongside a personal scratchpad for typed notes
4. User leaves the call → Process mic/audio activity stops; after a 15-second grace period, Open Wispr auto-stops recording and kicks off post-meeting speaker refinement & summary

### Variations
- Listen-only call (user never unmutes/grants browser mic): User starts recording manually from menu bar (STORY-007)
- Bluetooth headset switch (AirPods HFP 48kHz → 16kHz): Audio engine seamlessly rebuilds tap with drift compensation without dropping the meeting

### Edge Cases
- YouTube/Spotify playing: Output-only audio never triggers meeting detection
- False positive (e.g., Loom recording): Clicking "Ignore this app" suppresses future banners for that bundle ID
- System Audio permission revoked/silent buffers: Live banner warns "No remote audio detected — check System Audio permission" while still preserving mic audio

## STORY-007: Manually Start, Pause & Stop a Meeting Recording

**Type**: short
**Topic**: Meeting Auto-Detection & Capture
**Persona**: User starting an unscheduled call, listen-only webinar, or browser call not auto-detected
**Goal**: Start and stop a local meeting transcription on demand in one click
**Preconditions**: Microphone and System Audio permissions granted
**Ideal path**: 2 steps — click "Record Meeting" in menu bar/Notes, click Stop when done
**Alternate paths**: Global shortcut to start/stop meeting recording

### Steps
1. Click Open Wispr menu bar icon (or Notes → New Meeting) and click **Record Meeting** → Immediately begins dual-channel capture and opens the live Meeting Notepad
2. Click **Pause** (optional) or **Stop** → Recording finalizes, audio saves locally, and post-meeting diarization + summary runs

### Variations
- Attach to an active calendar event from dropdown to pre-fill title and attendees

### Edge Cases
- Disk space critically low (<500 MB): Warns user before recording and prevents silent corruption

## STORY-008: Dictate Privately During a Recorded Meeting

**Type**: short
**Topic**: Meeting Auto-Detection & Capture
**Persona**: User on a Zoom/Meet/Slack Huddle who wants to send a quick Slack DM or jot a private note by voice
**Goal**: Use `fn` push-to-talk mid-meeting without leaking the private dictation into the meeting transcript or interrupting remote audio recording
**Preconditions**: Active meeting recording in progress
**Ideal path**: 3 steps — hold `fn`, speak private note, release `fn`
**Alternate paths**: Type in the Meeting Notepad's personal notes pane instead

### Steps
1. While a meeting is recording, focus Slack or a scratchpad and hold `fn` → Open Wispr temporarily routes mic frames to dictation while keeping system-audio capture of remote participants uninterrupted
2. Speak private note and release `fn` → Cleaned text inserts at cursor; meeting transcript inserts a subtle `[Private dictation — 4s]` marker and excludes the private words
3. Mic automatically resumes feeding the meeting's `You` channel → Zero gap in remote participant transcription

### Variations
- User is unmuted on the actual call: Brief subtle hint reminds user if call mic is live (best-effort)

### Edge Cases
- User cancels private dictation (`✕`): Returns mic to meeting immediately without inserting a marker

## STORY-009: Identify Speakers Automatically & Rename in One Click

**Type**: medium
**Topic**: Speaker Identification & Review
**Persona**: User reviewing a finished multi-person meeting transcript
**Goal**: See accurate real names for every speaker ("You", "Sarah Chen", "Alex Rivera") instead of generic "Speaker 1/2", and fix any unknown speaker in one click
**Preconditions**: Meeting recording finished and post-meeting WeSpeaker diarization pass completed
**Ideal path**: 3 steps — open meeting transcript, review auto-matched speakers, click an unknown speaker pill to assign a name
**Alternate paths**: Merge two speaker clusters that belong to the same person; manage saved voiceprints in Speakers settings

### Steps
1. Open finished meeting in Notes → Post-meeting diarization shows `You` (deterministic from mic channel) plus auto-matched speakers from local WeSpeaker voiceprints (with confidence badge) and suggested names from the linked calendar event's attendee list
2. Click an unlabeled pill (`Speaker 2`) → Popover lists calendar attendees, known saved voiceprints, and a free-text name input
3. Select "Priya Patel" (with "Remember Priya's voice locally" checked by default) → Every `Speaker 2` utterance in the transcript updates instantly in 1 click, and Priya's local voiceprint embedding is saved for future meetings

### Variations
- Split/reassign a single misattributed turn: Click a single utterance's speaker badge to reassign just that turn
- Merge speakers: Select "Merge with..." in the speaker pill popover to combine `Speaker 2` and `Speaker 3`

### Edge Cases
- Acoustic echo (user on laptop speakers): Cross-channel energy gating suppresses remote voice bleeding into the `You` mic channel
- User wants to forget a speaker's voiceprint: Delete voiceprint in Settings → Speakers (existing transcripts keep the text name)

## STORY-010: Review Meeting Summary, Action Items & Export to Markdown

**Type**: short
**Topic**: Speaker Identification & Review
**Persona**: User wrapping up a meeting and sharing notes or saving to Obsidian/Notion
**Goal**: Read a clean topic-organized summary and action items, and copy/export the full note as Markdown
**Preconditions**: Meeting finished; local Qwen3-4B (or optional BYO LLM) summary generated
**Ideal path**: 2 steps — view Summary tab, click Copy Markdown (or Save `.md`)
**Alternate paths**: Regenerate summary with a different template (General, 1:1, Standup, Engineering) or switch between Local/BYO model

### Steps
1. Open completed meeting → Default view shows **Summary** tab (key topics, decisions, action items with owners) alongside **Transcript** tab (timestamped, speaker-attributed) and **My Notes**
2. Click **Copy as Markdown** (or **Export `.md`**) → Clean Markdown (`# Title`, Date, Attendees, Summary, Action Items, `[MM:SS] Speaker: text`) copies to clipboard or writes to disk

### Variations
- Edit summary or action items inline before exporting
- Click any timestamp in Summary/Transcript to play back the exact local audio clip

### Edge Cases
- Meeting shorter than 30 seconds: Skips auto-summary with a manual "Generate Summary" button
- Local LLM still loading or BYO API offline: Transcript is immediately readable; Summary shows clear progress/retry state

## STORY-011: Search & Browse Past Meetings and Dictations

**Type**: short
**Topic**: Speaker Identification & Review
**Persona**: User looking up what a teammate committed to in a meeting last week
**Goal**: Quickly find any past meeting or dictation by keyword, speaker name, or date
**Preconditions**: Multiple meetings and dictations stored in local SQLite (FTS5)
**Ideal path**: 2 steps — press `⌘K` (or click Search), type query, click matching meeting snippet
**Alternate paths**: Filter Meetings list by speaker or platform (Zoom / Google Meet / Slack Huddle)

### Steps
1. Press `⌘K` in Open Wispr (or type in the Notes search bar) → Instant local full-text search across meeting titles, summaries, transcripts, speaker names, and dictations
2. Click a matching result → Opens the meeting scrolled directly to the highlighted transcript turn

### Variations
- Filter by speaker ("Show all meetings with Priya Patel")

### Edge Cases
- Empty state (no meetings yet): Shows clean empty card explaining how auto-detection works + "Record a test meeting" button

## STORY-012: Manage Personal Dictionary & Auto-Learn Corrections

**Type**: short
**Topic**: Personalization & Data Control
**Persona**: Engineer using domain jargon, project codenames, and teammates' names
**Goal**: Teach Open Wispr custom terms and spelling corrections so local ASR and LLM cleanup spell them right every time
**Preconditions**: App installed
**Ideal path**: 3 steps — open Dictionary, add term or `Misspelling → Correct` rule, save
**Alternate paths**: Auto-suggest adding a word when user edits a just-pasted dictation

### Steps
1. Navigate to **Dictionary** in the sidebar → Lists custom words, misspelling rules, and speaker names
2. Click **Add Word**, enter `CoreAudio` or `Whisper → Wispr` → Saves locally and immediately injects into ASR vocabulary biasing / LLM cleanup prompt
3. Next dictation containing the term outputs exact casing and spelling

### Variations
- Bulk import terms from a text/CSV list

### Edge Cases
- Duplicate entry: Updates existing rule instead of creating duplicates

## STORY-013: Control Local Data Retention, Audio Cleanup & Full Deletion

**Type**: short
**Topic**: Personalization & Data Control
**Persona**: Privacy-conscious user working under NDA
**Goal**: Verify zero cloud telemetry, configure auto-deletion of raw audio files, and permanently delete any meeting or all data
**Preconditions**: App installed
**Ideal path**: 2 steps — open Settings → Privacy & Storage, adjust retention or delete meeting
**Alternate paths**: Delete an individual meeting directly from its detail menu (`⋯ → Delete Meeting`)

### Steps
1. Open Settings → **Privacy & Storage** → Displays local-only status badge ("0 bytes sent externally"), disk usage breakdown (models, audio, database), and retention dropdowns (Keep audio: 7 days / 14 days / 30 days / Delete immediately after transcription)
2. Click **Delete Meeting** on a sensitive call (or **Purge All Audio**) → Permanently deletes SQLite rows and raw WAV/CAF audio files from disk with confirmation dialog

### Variations
- Screen-share stealth toggle: "Hide Flow Bar and Notepad during screen sharing" (`NSWindow.sharingType = .none`)

### Edge Cases
- BYO API key enabled: Privacy badge clearly changes to "BYO Cloud Summaries Active (Anthropic)" so the user is never misled about network traffic

## STORY-014: Handle Model Management & Low-Memory / Offline Resilience

**Type**: short
**Topic**: Personalization & Data Control
**Persona**: User on an 8 GB MacBook Air or switching between fast English (Parakeet) and 99-language (WhisperKit) models
**Goal**: Switch, download, or delete local models and understand memory impact without crashes
**Preconditions**: App installed
**Ideal path**: 3 steps — open Settings → Models, pick model, activate
**Alternate paths**: Prompted automatically if system memory pressure is high

### Steps
1. Navigate to Settings → **Models** → Shows installed and available ASR models (Parakeet v3 default, WhisperKit Large-v3-Turbo for 99+ languages), Diarization bundle, and Local LLM (Qwen3-4B 4-bit) with disk size and RAM estimate
2. Click **Download** or **Switch Active** → Downloads with resumable progress bar, verifies SHA-256 checksum, and hot-swaps active model
3. Click **Unload Idle Models** (or enable auto-unload after 15 min idle) → Frees GPU/ANE memory when not actively dictating or in a meeting

### Variations
- 8 GB Mac recommendation: Automatically suggests "Raw ASR + on-demand LLM summary" to stay under 2.5 GB RAM

### Edge Cases
- Corrupted download or network drop mid-download: Resumes cleanly or deletes partial file with clear retry message

## Redundancy Candidates
- Starting a meeting manually is available in both the menu bar popover and the Notes sidebar; both are intentional (menu bar for quick access while in Zoom/Slack, Notes view when already in the app).

## Gaps & Recommendations
- Run 4 adversarial reviewers (Missing users, Lifecycle, Failure & abuse, Skeptic) to validate whether any stories should be cut, merged, or added before locking `scope.md`.
