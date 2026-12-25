// Open Wispr — Interactive v1 Prototype (in-memory state + fake local ML/macOS services)

const state = {
  view: 'meetings',
  selectedMeetingId: 'm1',
  detailTab: 'summary',
  platformFilter: 'all',
  searchQuery: '',
  clipboard: 'PROD_KEY_9921',
  lastDictation: 'Let us ship CoreAudio Process Taps on Friday.',
  isRecordingMeeting: false,
  recordingSeconds: 0,
  recordingTimer: null,
  detectTimer: null,
  detectPlatform: null,
  activeMeetingId: null,
  isDictating: false,
  dictationStartMs: 0,
  tccBroken: false,
  crashPending: false,
  warming: false,
  byoProvider: 'local',
  activationMode: 'hold',
  autoStartMeetings: false,
  rawAsrOnly: false,
  savedVoices: ['Alex Rivera'],
  dictionary: [
    { id: 'd1', from: '', to: 'CoreAudio' },
    { id: 'd2', from: 'whisper flow', to: 'Wispr Flow' },
    { id: 'd3', from: '', to: 'WeSpeaker' }
  ],
  meetings: [
    {
      id: 'm1',
      title: 'Q1 API Architecture Sync',
      platform: 'Google Meet',
      date: 'Today · 10:00 AM',
      duration: '34 min',
      status: 'completed',
      roomDiarize: false,
      attendees: ['Priya Patel', 'Alex Rivera', 'Marcus Lin'],
      summary: {
        topics: [
          'Adopted CoreAudio Process Taps (macOS 14.2+) to eliminate Screen Recording permission and Sequoia re-prompts.',
          'Split compute across ANE (FluidAudio Parakeet v3 + WeSpeaker) and Metal GPU (Qwen3-4B 4-bit).'
        ],
        decisions: [
          'Default clipboard restore delay set to 400 ms for Electron apps (Slack, Cursor, Notion).',
          'Speaker voiceprint enrollment stays opt-in per person.'
        ],
        actions: [
          'Priya Patel: Benchmark Parakeet-TDT-0.6B-v3 cold start on 8 GB MacBook Air.',
          'Alex Rivera: Verify nspasteboard.org TransientType against Raycast, Maccy, and Paste.'
        ]
      },
      turns: [
        { id: 't1', time: '00:14', speaker: 'You', kind: 'you', text: 'Let us use CoreAudio Process Taps instead of ScreenCaptureKit so we never ask for Screen Recording.' },
        { id: 't2', time: '00:31', speaker: 'Alex Rivera', kind: 'named', matched: true, text: 'Agreed—that also avoids the monthly macOS Sequoia screen-capture nag.' },
        { id: 't3', time: '00:48', speaker: 'Speaker 2', kind: 'unk', text: 'Sounds great. I will benchmark Parakeet v3 latency on an 8 GB MacBook Air tonight.' },
        { id: 't4', time: '01:12', speaker: 'Speaker 2', kind: 'unk', text: 'Should we keep voiceprint saving opt-in when someone renames a speaker?' },
        { id: 't5', time: '01:25', speaker: 'You', kind: 'you', text: 'Yes, unchecked by default and only cascading within the current meeting.' }
      ]
    },
    {
      id: 'm2',
      title: 'Design Huddle: Flow Bar States',
      platform: 'Slack Huddle',
      date: 'Yesterday · 3:15 PM',
      duration: '14 min',
      status: 'completed',
      roomDiarize: false,
      attendees: ['Alex Rivera', 'Elena Gomez'],
      summary: {
        topics: ['Reviewed Editorial Paper theme and jet-black floating Flow Bar contrast over dark IDEs.'],
        decisions: ['Anchor Flow Bar bottom-center on active focus display with Full-Screen Space support.'],
        actions: ['Elena Gomez: Finalize amber unidentified-speaker pill contrast at WCAG AA.']
      },
      turns: [
        { id: 't6', time: '00:08', speaker: 'You', kind: 'you', text: 'The dark Flow Bar pill reads clearly over both Cursor dark mode and Gmail light mode.' },
        { id: 't7', time: '00:24', speaker: 'Alex Rivera', kind: 'named', matched: true, text: 'And keeping the menu bar REC dot always visible prevents accidental background recording.' }
      ]
    },
    {
      id: 'm3',
      title: 'Customer Discovery Call',
      platform: 'Zoom',
      date: 'Dec 23 · 11:00 AM',
      duration: '28 min',
      status: 'completed',
      roomDiarize: false,
      attendees: ['Jordan Lee'],
      summary: {
        topics: ['Discussed local privacy requirements for NDA engineering teams switching off cloud notetakers.'],
        decisions: ['Ship 0-byte outbound guarantee when BYO API is disabled.'],
        actions: ['You: Share signed DMG + Homebrew Cask install instructions for beta test.']
      },
      turns: [
        { id: 't8', time: '00:19', speaker: 'Jordan Lee', kind: 'named', matched: true, text: 'We cannot use cloud bots in Zoom or send screenshots of our IDE to external servers.' },
        { id: 't9', time: '00:42', speaker: 'You', kind: 'you', text: 'Open Wispr runs 100% locally on Apple Silicon with CoreAudio taps and zero bots.' }
      ]
    }
  ]
};

const $ = (sel) => document.querySelector(sel);
const $$ = (sel) => Array.from(document.querySelectorAll(sel));

let toastTimeout;
function showToast(msg) {
  const el = $('#toast');
  el.textContent = msg;
  el.classList.add('open');
  clearTimeout(toastTimeout);
  toastTimeout = setTimeout(() => el.classList.remove('open'), 3200);
}

function setView(viewName) {
  state.view = viewName;
  $$('.view').forEach((v) => v.classList.toggle('active', v.id === `view-${viewName}`));
  $$('.nav-btn').forEach((b) => b.classList.toggle('active', b.dataset.view === viewName));
}

function updatePrivacyBadges() {
  const isLocal = state.byoProvider === 'local' || state.byoProvider === 'ollama';
  $('#sidebar-privacy-dot').className = isLocal ? 'dot-green' : 'dot-amber';
  $('#sidebar-privacy-label').textContent = isLocal
    ? (state.byoProvider === 'ollama' ? 'Local Ollama · 0 B external' : '100% Local · 0 B cloud')
    : 'BYO Summaries (Anthropic)';
  $('#pop-privacy-text').textContent = isLocal ? '● 0 bytes cloud' : '● BYO Cloud Summaries';
  $('#pop-privacy-text').style.color = isLocal ? 'var(--brand-teal)' : 'var(--accent-amber)';
  $('#saved-voices-list').textContent = state.savedVoices.length ? state.savedVoices.join(', ') : 'None saved';
}

function renderMeetingsList() {
  const list = $('#meetings-list');
  const q = state.searchQuery.trim().toLowerCase();
  const filtered = state.meetings.filter((m) => {
    if (state.platformFilter !== 'all' && m.platform !== state.platformFilter) return false;
    if (!q) return true;
    const hay = [m.title, m.platform, ...m.turns.map((t) => `${t.speaker} ${t.text}`)].join(' ').toLowerCase();
    return hay.includes(q);
  });
  $('#nav-count').textContent = state.meetings.length;

  if (!state.meetings.length) {
    list.innerHTML = `<div class="card"><strong style="font-size:13px;">No meetings yet</strong><p style="font-size:12px;color:var(--text-secondary);">Join a Zoom, Google Meet, or Slack Huddle and Open Wispr will auto-detect it locally.</p><button id="empty-rec-btn" class="btn">Record Meeting Now</button></div>`;
    $('#empty-rec-btn')?.addEventListener('click', () => startMeetingRecording('Manual Meeting', 'Manual Recording'));
    $('#meeting-detail').innerHTML = `<div style="margin:auto;text-align:center;max-width:340px;"><h2 class="detail-title" style="font-size:22px;">Ready when you are</h2><p style="color:var(--text-secondary);margin-top:8px;font-size:13.5px;">Your transcripts, summaries, and local voiceprints stay 100% on this Mac.</p></div>`;
    return;
  }

  if (!filtered.length) {
    list.innerHTML = `<div class="card"><p style="font-size:12.5px;">No meetings matching "${state.searchQuery}"</p><button id="clear-search-btn" class="btn-sec">Clear Search</button></div>`;
    $('#clear-search-btn')?.addEventListener('click', () => {
      state.searchQuery = '';
      $('#meeting-search').value = '';
      renderMeetingsList();
    });
    return;
  }

  list.innerHTML = filtered.map((m) => `
    <button class="meeting-item ${m.id === state.selectedMeetingId ? 'selected' : ''}" data-id="${m.id}">
      <div class="meeting-item-title">${m.status === 'recording' ? '🔴 ' : ''}${m.title}</div>
      <div class="meeting-item-meta"><span>${m.platform}</span><span>${m.duration}</span></div>
    </button>
  `).join('');

  $$('.meeting-item').forEach((btn) => {
    btn.addEventListener('click', () => {
      state.selectedMeetingId = btn.dataset.id;
      renderMeetingsList();
      renderMeetingDetail();
    });
  });
}

function renderMeetingDetail() {
  const m = state.meetings.find((x) => x.id === state.selectedMeetingId) || state.meetings[0];
  const container = $('#meeting-detail');
  if (!m) return;

  const q = state.searchQuery.trim().toLowerCase();
  const isRec = m.status === 'recording';

  container.innerHTML = `
    <div class="detail-top">
      <div>
        <h1 class="detail-title">${m.title}</h1>
        <div class="mono" style="margin-top:4px;">${m.platform} · ${m.date} · ${m.duration} ${isRec ? '· ● RECORDING LIVE' : '· Local SQLite'}</div>
      </div>
      <div style="display:flex;gap:8px;flex-wrap:wrap;">
        ${isRec
          ? `<button id="btn-stop-live" class="btn-danger">Stop Recording</button>`
          : `<button id="btn-copy-md" class="btn">Copy Markdown</button>
             <button id="btn-export-md" class="btn-sec">Export .md</button>
             <button id="btn-delete-meeting" class="btn-sec" style="color:var(--accent-coral);">Delete</button>`}
      </div>
    </div>

    <div class="row-between">
      <div class="tabs" style="border:none;padding:0;">
        <button class="tab-btn ${state.detailTab === 'summary' ? 'active' : ''}" data-tab="summary">Summary</button>
        <button class="tab-btn ${state.detailTab === 'transcript' ? 'active' : ''}" data-tab="transcript">Transcript (${m.turns.length})</button>
      </div>
      <label style="font-size:12px;color:var(--text-secondary);display:flex;align-items:center;gap:6px;">
        <input type="checkbox" id="chk-room-diarize" ${m.roomDiarize ? 'checked' : ''} /> Multiple speakers in room (diarize Mic)
      </label>
    </div>

    ${state.detailTab === 'summary' ? `
      <div class="summary-box">
        ${isRec ? `<p style="font-size:13.5px;color:var(--text-secondary);">Live recording in progress. Summary and WeSpeaker speaker refinement will run locally when you click Stop.</p>` : `
          <div class="row-between">
            <h3>Key Topics</h3>
            <span class="mono">${state.byoProvider === 'local' ? 'Generated locally · Qwen3-4B' : 'Generated via BYO (' + state.byoProvider + ')'}</span>
          </div>
          <ul>${m.summary.topics.map((x) => `<li>${x}</li>`).join('')}</ul>
          <h3>Decisions</h3>
          <ul>${m.summary.decisions.map((x) => `<li>${x}</li>`).join('')}</ul>
          <h3>Action Items</h3>
          <ul>${m.summary.actions.map((x) => `<li>${x}</li>`).join('')}</ul>
        `}
      </div>
    ` : `
      <div style="display:flex;flex-direction:column;gap:8px;">
        ${m.turns.map((t) => {
          if (t.kind === 'pause') {
            return `<div class="turn-row pause-marker">${t.time} · ${t.text}</div>`;
          }
          const match = q && (t.text.toLowerCase().includes(q) || t.speaker.toLowerCase().includes(q));
          const pillClass = t.kind === 'you' ? 'you' : (t.kind === 'named' ? 'named' : 'unk');
          const suffix = t.kind === 'unk' ? ' ▾' : (t.matched ? ' ✓' : '');
          return `
            <div class="turn-row ${match ? 'highlight' : ''}">
              <div class="turn-head">
                <button class="sp-pill ${pillClass}" data-speaker="${t.speaker}" data-kind="${t.kind}" title="${t.kind === 'you' ? 'Deterministic Mic channel' : 'Click to identify or rename speaker'}">${t.speaker}${suffix}</button>
                <span class="mono">${t.time}</span>
              </div>
              <div class="turn-text">${t.text}</div>
            </div>
          `;
        }).join('')}
      </div>
    `}
  `;

  $$('.tab-btn').forEach((b) => b.addEventListener('click', () => { state.detailTab = b.dataset.tab; renderMeetingDetail(); }));
  $('#chk-room-diarize')?.addEventListener('change', (e) => { m.roomDiarize = e.target.checked; showToast(m.roomDiarize ? 'Room mic diarization enabled for this meeting' : 'Mic attributed deterministically to You'); });
  $('#btn-stop-live')?.addEventListener('click', stopMeetingRecording);
  $('#btn-copy-md')?.addEventListener('click', () => {
    const md = buildMarkdown(m);
    state.clipboard = md.slice(0, 28) + '…';
    $('#clipboard-indicator').textContent = `Clipboard: "${state.clipboard}"`;
    showToast('Copied clean Markdown to clipboard');
  });
  $('#btn-export-md')?.addEventListener('click', () => showToast(`Exported ${m.title.toLowerCase().replace(/\s+/g, '-')}.md atomically`));
  $('#btn-delete-meeting')?.addEventListener('click', () => {
    state.meetings = state.meetings.filter((x) => x.id !== m.id);
    state.selectedMeetingId = state.meetings[0]?.id || null;
    renderMeetingsList();
    renderMeetingDetail();
    showToast('Meeting and local audio permanently deleted');
  });

  $$('.sp-pill').forEach((pill) => {
    if (pill.dataset.kind === 'you') return;
    pill.addEventListener('click', () => openSpeakerModal(m, pill.dataset.speaker));
  });
}

function buildMarkdown(m) {
  return `# ${m.title}\n\n- Platform: ${m.platform}\n- Date: ${m.date}\n\n## Summary\n${m.summary.topics.map((x) => `- ${x}`).join('\n')}\n\n## Transcript\n${m.turns.map((t) => `[${t.time}] ${t.speaker}: ${t.text}`).join('\n')}`;
}

// Speaker Rename Modal (STORY-009)
let renameContext = null;
function openSpeakerModal(meeting, speakerName) {
  renameContext = { meeting, speakerName };
  $('#sp-current-name').textContent = speakerName;
  $('#sp-input').value = speakerName.startsWith('Speaker') ? '' : speakerName;
  $('#sp-remember').checked = false;
  $('#sp-suggestions').innerHTML = meeting.attendees.map((a) => `<button type="button" class="chip sp-sug">${a}</button>`).join('');
  $$('.sp-sug').forEach((b) => b.addEventListener('click', () => { $('#sp-input').value = b.textContent; }));
  $('#speaker-modal').classList.add('open');
  $('#sp-input').focus();
}

$('#sp-cancel').addEventListener('click', () => $('#speaker-modal').classList.remove('open'));
$('#sp-save').addEventListener('click', () => {
  const newName = $('#sp-input').value.trim();
  if (!newName || !renameContext) return;
  const { meeting, speakerName } = renameContext;
  meeting.turns.forEach((t) => {
    if (t.speaker === speakerName) {
      t.speaker = newName;
      t.kind = 'named';
      t.matched = $('#sp-remember').checked;
    }
  });
  if ($('#sp-remember').checked && !state.savedVoices.includes(newName)) {
    state.savedVoices.push(newName);
    updatePrivacyBadges();
  }
  $('#speaker-modal').classList.remove('open');
  renderMeetingDetail();
  showToast(`Renamed all "${speakerName}" turns to "${newName}" in this meeting`);
});
$('#sp-merge').addEventListener('click', () => {
  if (!renameContext) return;
  const { meeting, speakerName } = renameContext;
  meeting.turns.forEach((t) => { if (t.speaker === speakerName) { t.speaker = 'Alex Rivera'; t.kind = 'named'; t.matched = true; } });
  $('#speaker-modal').classList.remove('open');
  renderMeetingDetail();
  showToast(`Merged "${speakerName}" into Alex Rivera`);
});

// Auto-Detect & Live Meeting (STORY-006)
function triggerMeetingDetection(platform, title) {
  state.detectPlatform = { platform, title };
  if (state.autoStartMeetings) {
    startMeetingRecording(platform, title);
    showToast(`Auto-started ${platform} transcription`);
    return;
  }
  let sec = 10;
  $('#detect-title').textContent = `${platform} detected · ${title}`;
  $('#detect-countdown').textContent = `0:${sec}`;
  $('#detect-bar').style.width = '100%';
  $('#detect-banner').classList.add('open');
  clearInterval(state.detectTimer);
  state.detectTimer = setInterval(() => {
    sec -= 1;
    $('#detect-countdown').textContent = `0:0${Math.max(sec, 0)}`;
    $('#detect-bar').style.width = `${Math.max(sec, 0) * 10}%`;
    if (sec <= 0) {
      clearInterval(state.detectTimer);
      $('#detect-banner').classList.remove('open');
      startMeetingRecording(platform, title);
    }
  }, 1000);
}

function startMeetingRecording(platform, title) {
  clearInterval(state.detectTimer);
  $('#detect-banner').classList.remove('open');
  if (state.isRecordingMeeting) return;
  const id = 'm-' + Date.now();
  const newMeeting = {
    id, title, platform, date: 'Live Now', duration: '00:00', status: 'recording', roomDiarize: false,
    attendees: ['Priya Patel', 'Alex Rivera'],
    summary: { topics: ['Auto-generated local Qwen3-4B summary of live call.'], decisions: ['Confirmed next steps.'], actions: ['You: Share exported Markdown notes.'] },
    turns: [
      { id: 'lt1', time: '00:02', speaker: 'You', kind: 'you', text: 'Hey everyone, can you hear me okay?' },
      { id: 'lt2', time: '00:07', speaker: 'Speaker 1', kind: 'unk', text: 'Loud and clear—let us walk through the rollout timeline.' }
    ]
  };
  state.meetings.unshift(newMeeting);
  state.selectedMeetingId = id;
  state.activeMeetingId = id;
  state.detailTab = 'transcript';
  state.isRecordingMeeting = true;
  state.recordingSeconds = 0;
  setView('meetings');
  renderMeetingsList();
  renderMeetingDetail();

  $('#btn-menubar').classList.add('rec');
  $('#btn-menubar').textContent = '● REC 00:00 ▾';
  $('#pop-status-label').textContent = `● REC · ${platform}`;
  $('#pop-record-btn').textContent = 'Stop Meeting Recording';

  state.recordingTimer = setInterval(() => {
    state.recordingSeconds += 1;
    const mm = String(Math.floor(state.recordingSeconds / 60)).padStart(2, '0');
    const ss = String(state.recordingSeconds % 60).padStart(2, '0');
    const stamp = `${mm}:${ss}`;
    newMeeting.duration = stamp;
    $('#btn-menubar').textContent = `● REC ${stamp} ▾`;
    $('#pop-rec-timer').textContent = stamp;
  }, 1000);
}

function stopMeetingRecording() {
  if (!state.isRecordingMeeting) return;
  clearInterval(state.recordingTimer);
  const m = state.meetings.find((x) => x.id === state.activeMeetingId);
  if (m) {
    m.status = 'completed';
    m.date = 'Just now';
  }
  state.isRecordingMeeting = false;
  state.activeMeetingId = null;
  $('#btn-menubar').classList.remove('rec');
  $('#btn-menubar').textContent = '🎙 Open Wispr ▾';
  $('#pop-status-label').textContent = 'Ready · 100% Local';
  $('#pop-rec-timer').textContent = '';
  $('#pop-record-btn').textContent = 'Record Meeting Manually';
  renderMeetingsList();
  renderMeetingDetail();
  showToast('Meeting finalized · Post-meeting WeSpeaker diarization & local summary complete');
}

// Push-to-Talk Dictation (STORY-003 & STORY-008)
function applyDictionary(text) {
  let out = text;
  state.dictionary.forEach((d) => {
    if (d.from) {
      const re = new RegExp(d.from.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'gi');
      out = out.replace(re, d.to);
    }
  });
  return out;
}

function startDictation() {
  if (state.tccBroken) {
    showToast('Accessibility permission needed — click Re-verify Permissions');
    return;
  }
  state.isDictating = true;
  state.dictationStartMs = Date.now();
  const bar = $('#flow-bar');
  bar.classList.remove('idle');
  bar.classList.add('listening');
  const label = state.warming
    ? 'Warming model… (buffering audio)'
    : (state.isRecordingMeeting ? 'Listening · fn (Meeting mic paused)' : 'Listening · fn');
  $('#flow-label').textContent = label;
}

function finishDictation() {
  if (!state.isDictating) return;
  state.isDictating = false;
  const elapsed = Date.now() - state.dictationStartMs;
  const bar = $('#flow-bar');
  bar.classList.remove('listening');

  if (elapsed < 350) {
    bar.classList.add('idle');
    $('#flow-label').textContent = 'Hold fn while speaking';
    setTimeout(() => { $('#flow-label').textContent = 'Ready'; }, 2200);
    return;
  }

  $('#flow-label').textContent = state.rawAsrOnly ? 'Transcribing (Raw ASR)…' : 'Cleaning locally…';
  setTimeout(() => {
    const raw = 'um let us test whisper flow replacement with CoreAudio locally';
    const cleaned = state.rawAsrOnly
      ? applyDictionary(raw)
      : applyDictionary('Let us test whisper flow replacement with CoreAudio locally.');
    state.lastDictation = cleaned;

    // Insert into active target box if in onboarding or meetings view
    const target = state.view === 'onboarding' ? $('#ob-sandbox') : $('#target-textbox');
    if (target) {
      const sep = target.value && !target.value.endsWith(' ') ? ' ' : '';
      target.value += sep + cleaned;
    }

    // Mid-meeting private dictation (STORY-008)
    if (state.isRecordingMeeting && state.activeMeetingId) {
      const m = state.meetings.find((x) => x.id === state.activeMeetingId);
      if (m) {
        const secs = Math.max(1, Math.round(elapsed / 1000));
        m.turns.push({ id: 'p-' + Date.now(), time: m.duration, speaker: '', kind: 'pause', text: `[Dictation pause — ${secs}s · private words excluded]` });
        renderMeetingDetail();
      }
    }

    bar.classList.add('idle');
    $('#flow-label').textContent = 'Inserted · Clipboard untouched';
    setTimeout(() => { $('#flow-label').textContent = 'Ready'; }, 2200);
  }, state.rawAsrOnly ? 160 : 420);
}

// Dictionary (STORY-012)
function renderDictionary() {
  const q = $('#dict-filter').value.trim().toLowerCase();
  const items = state.dictionary.filter((d) => `${d.from} ${d.to}`.toLowerCase().includes(q));
  $('#dict-count').textContent = state.dictionary.length;
  $('#dict-list').innerHTML = items.map((d) => `
    <div class="card row-between" style="flex-direction:row;padding:12px 14px;">
      <div>${d.from ? `<span style="color:var(--text-secondary);">${d.from} → </span>` : ''}<strong>${d.to}</strong></div>
      <button class="btn-sec dict-del" data-id="${d.id}" style="padding:4px 9px;font-size:11.5px;">Remove</button>
    </div>
  `).join('') || `<div class="card"><p style="font-size:13px;color:var(--text-secondary);">No matching dictionary terms.</p></div>`;

  $$('.dict-del').forEach((b) => b.addEventListener('click', () => {
    state.dictionary = state.dictionary.filter((x) => x.id !== b.dataset.id);
    renderDictionary();
  }));
}

$('#dict-form').addEventListener('submit', (e) => {
  e.preventDefault();
  const from = $('#dict-from').value.trim();
  const to = $('#dict-to').value.trim();
  const err = $('#dict-err');
  err.textContent = '';
  if (!to) { err.textContent = 'Enter a target term.'; return; }
  if (to.length > 60 || from.length > 60 || /[\r\n]/.test(to + from)) {
    err.textContent = 'Terms must be single-line and ≤ 60 characters.';
    return;
  }
  const existing = state.dictionary.find((d) => d.to.toLowerCase() === to.toLowerCase() && d.from.toLowerCase() === from.toLowerCase());
  if (existing) { existing.to = to; } else { state.dictionary.unshift({ id: 'd-' + Date.now(), from, to }); }
  $('#dict-from').value = '';
  $('#dict-to').value = '';
  renderDictionary();
  showToast(`Saved "${to}" to Personal Dictionary`);
});
$('#dict-filter').addEventListener('input', renderDictionary);

// Wire Navigation & Controls
$$('.nav-btn').forEach((b) => b.addEventListener('click', () => setView(b.dataset.view)));
$('#meeting-search').addEventListener('input', (e) => { state.searchQuery = e.target.value; renderMeetingsList(); renderMeetingDetail(); });
$$('.chip[data-platform]').forEach((c) => c.addEventListener('click', () => {
  state.platformFilter = c.dataset.platform;
  $$('.chip[data-platform]').forEach((x) => x.classList.toggle('active', x === c));
  renderMeetingsList();
}));

$('#btn-sim-meet').addEventListener('click', () => triggerMeetingDetection('Google Meet', 'Weekly Product Sync'));
$('#btn-sim-slack').addEventListener('click', () => triggerMeetingDetection('Slack Huddle', '#eng-core Huddle'));
$('#btn-sim-zoom').addEventListener('click', () => triggerMeetingDetection('Zoom', 'Design Review'));
$('#btn-detect-start').addEventListener('click', () => state.detectPlatform && startMeetingRecording(state.detectPlatform.platform, state.detectPlatform.title));
$('#btn-detect-notice').addEventListener('click', () => showToast('Copied: "I am taking local private meeting notes with Open Wispr (no bot, stays on my Mac)."'));
$('#btn-detect-dismiss').addEventListener('click', () => { clearInterval(state.detectTimer); $('#detect-banner').classList.remove('open'); });
$('#btn-new-meeting').addEventListener('click', () => startMeetingRecording('Manual Meeting', 'Ad-Hoc Call'));

// Menu bar popover
$('#btn-menubar').addEventListener('click', () => {
  const open = $('#menubar-popover').classList.toggle('open');
  $('#btn-menubar').setAttribute('aria-expanded', String(open));
});
$('#pop-record-btn').addEventListener('click', () => {
  $('#menubar-popover').classList.remove('open');
  if (state.isRecordingMeeting) stopMeetingRecording();
  else startMeetingRecording('Manual Meeting', 'Quick Recording');
});
$('#pop-copy-last').addEventListener('click', () => {
  state.clipboard = state.lastDictation.slice(0, 26) + '…';
  $('#clipboard-indicator').textContent = `Clipboard: "${state.clipboard}"`;
  $('#menubar-popover').classList.remove('open');
  showToast('Copied last dictation to clipboard');
});

// Flow Bar Hold-to-Talk / Tap-to-Toggle
const pttBtn = $('#btn-fn-ptt');
pttBtn.addEventListener('pointerdown', () => {
  if (state.activationMode === 'toggle') {
    if (state.isDictating) finishDictation(); else startDictation();
  } else {
    startDictation();
  }
});
pttBtn.addEventListener('pointerup', () => { if (state.activationMode === 'hold') finishDictation(); });

// Onboarding buttons (VIEW-01)
let obGrants = 0;
function markObGrant(btn, label) {
  if (btn.disabled) return;
  btn.disabled = true;
  btn.textContent = label;
  obGrants += 1;
  $('#ob-perm-status').textContent = `${obGrants} / 3 steps checked`;
}
$('#ob-grant-core').addEventListener('click', (e) => markObGrant(e.target, 'Granted ✓'));
$('#ob-grant-audio').addEventListener('click', (e) => { markObGrant(e.target, 'Chime Verified ✓'); showToast('Played 100ms local chime — non-zero CoreAudio tap verified'); });
$('#ob-grant-cal').addEventListener('click', (e) => markObGrant(e.target, 'Calendar Connected ✓'));
function runDownload(label) {
  let pct = 0;
  const iv = setInterval(() => {
    pct += 25;
    $('#ob-dl-bar').style.width = `${pct}%`;
    if (pct >= 100) { clearInterval(iv); $('#ob-model-status').textContent = `${label} · SHA-256 Verified ✓`; showToast(`${label} ready offline`); }
  }, 180);
}
$('#ob-download').addEventListener('click', () => runDownload('Full Bundle (3.9 GB)'));
$('#ob-download-light').addEventListener('click', () => runDownload('Light ASR (1.3 GB)'));
$('#ob-finish').addEventListener('click', () => { setView('meetings'); showToast('Open Wispr is ready — hold fn anywhere to dictate'); });

// Settings (VIEW-06)
$('#set-activation').addEventListener('change', (e) => {
  state.activationMode = e.target.value;
  pttBtn.textContent = state.activationMode === 'toggle' ? 'Tap fn to Toggle' : 'Hold fn to Dictate';
});
$('#set-hotkey').addEventListener('change', (e) => {
  $('#set-iso-warn').style.display = e.target.value === 'Right Option' ? 'block' : 'none';
});
$('#set-delay').addEventListener('input', (e) => { $('#delay-val').textContent = e.target.value; });
$('#set-autostart').addEventListener('change', (e) => { state.autoStartMeetings = e.target.checked; });
$('#set-mic').addEventListener('change', (e) => { $('#pop-mic-name').textContent = e.target.value; });
$('#set-raw-asr').addEventListener('change', (e) => { state.rawAsrOnly = e.target.checked; });
$('#set-byo-provider').addEventListener('change', (e) => {
  state.byoProvider = e.target.value;
  $('#byo-fields').style.display = e.target.value === 'local' ? 'none' : 'flex';
  $('#set-byo-url').value = e.target.value === 'ollama' ? 'http://localhost:11434/v1' : 'https://api.anthropic.com/v1';
  updatePrivacyBadges();
  renderMeetingDetail();
});
$('#btn-test-byo').addEventListener('click', () => {
  const url = $('#set-byo-url').value.trim();
  const isLocalHost = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?/.test(url);
  if (!url.startsWith('https://') && !isLocalHost) {
    $('#byo-msg').textContent = 'Error: https:// required for non-local endpoints';
    $('#byo-msg').style.color = 'var(--accent-coral)';
    return;
  }
  $('#byo-msg').textContent = 'Validated & saved in macOS Keychain ✓';
  $('#byo-msg').style.color = 'var(--brand-teal)';
});
$('#btn-wipe-all').addEventListener('click', () => {
  state.meetings = [];
  state.savedVoices = [];
  updatePrivacyBadges();
  renderMeetingsList();
  showToast('Wiped local models, SQLite DB, audio, Keychain keys, and Login Item');
});

// Recovery Banners (STORY-015)
$('#btn-fix-tcc').addEventListener('click', () => {
  state.tccBroken = false;
  $('#banner-tcc').classList.remove('open');
  $('#pop-tcc-health').textContent = 'TCC OK';
  showToast('Permissions re-verified');
});
$('#btn-copy-tccutil').addEventListener('click', () => showToast('Copied: tccutil reset Accessibility com.openwispr.app'));
$('#btn-recover-crash').addEventListener('click', () => {
  state.crashPending = false;
  $('#banner-crash').classList.remove('open');
  state.meetings.unshift({
    id: 'm-rec-' + Date.now(), title: 'Recovered Zoom Call (WAL)', platform: 'Zoom', date: 'Recovered just now', duration: '42 min', status: 'completed', roomDiarize: false,
    attendees: ['Priya Patel'],
    summary: { topics: ['Recovered cleanly from incremental CAF chunks + SQLite WAL.'], decisions: ['Zero audio lost after crash.'], actions: ['Review speaker labels.'] },
    turns: [{ id: 'rt1', time: '00:05', speaker: 'You', kind: 'you', text: 'Recovered 42 minutes of local meeting audio with zero data loss.' }]
  });
  state.selectedMeetingId = state.meetings[0].id;
  renderMeetingsList();
  renderMeetingDetail();
  showToast('Interrupted meeting recovered and transcribed');
});
$('#btn-discard-crash').addEventListener('click', () => { state.crashPending = false; $('#banner-crash').classList.remove('open'); });

// State Harness Switcher (makes every required UX state reachable)
$('#sim-state').addEventListener('change', (e) => {
  const val = e.target.value;
  state.tccBroken = false; state.crashPending = false; state.warming = false;
  $('#banner-tcc').classList.remove('open');
  $('#banner-crash').classList.remove('open');
  $('#pop-tcc-health').textContent = 'TCC OK';

  if (val === 'onboarding') { setView('onboarding'); return; }
  setView('meetings');
  if (val === 'empty') {
    state.meetings = [];
    renderMeetingsList();
  } else if (val === 'loading') {
    state.warming = true;
    $('#flow-label').textContent = 'Warming model… (ready to buffer)';
    showToast('Simulating cold model warm-up — hold fn to see parallel audio buffering');
  } else if (val === 'tcc-denied') {
    state.tccBroken = true;
    $('#banner-tcc').classList.add('open');
    $('#pop-tcc-health').textContent = 'TCC Reset!';
  } else if (val === 'crash-recovery') {
    state.crashPending = true;
    $('#banner-crash').classList.add('open');
  } else if (val === 'long-content') {
    const m = state.meetings[0];
    if (m && m.turns.length < 25) {
      for (let i = 1; i <= 25; i++) {
        m.turns.push({ id: 'long-' + i, time: `${String(i).padStart(2, '0')}:10`, speaker: i % 2 ? 'You' : 'Speaker 2', kind: i % 2 ? 'you' : 'unk', text: `Long transcript turn #${i}: verifying scroll performance, speaker pill scanning, and FTS5 search across a 60-minute call.` });
      }
    }
    state.detailTab = 'transcript';
    renderMeetingDetail();
  } else {
    location.reload();
  }
});

// Keyboard shortcuts
window.addEventListener('keydown', (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); setView('meetings'); $('#meeting-search').focus(); }
  if ((e.metaKey || e.ctrlKey) && e.key === ',') { e.preventDefault(); setView('settings'); }
  if (e.key === 'Escape') { $('#speaker-modal').classList.remove('open'); $('#menubar-popover').classList.remove('open'); }
});

// Initial render
updatePrivacyBadges();
renderMeetingsList();
renderMeetingDetail();
renderDictionary();
