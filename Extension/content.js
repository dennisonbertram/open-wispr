// Reads who is speaking from Meet's own participant tiles and reports it every two seconds.
(() => {
  // Meet's generated class names. If Google renames them, nobody counts as speaking and the
  // popup says that names can't be read.
  const SPEAKING = /(?:^|\s)(?:HX2H7|Oaajhc|wEsLMd|OgVli)(?:\s|$)/;
  const SILENT = /(?:^|\s)gjg47c(?:\s|$)/;
  const TILE = '[data-participant-id]';

  const tracker = new SpeechTracker();
  const self = new Set();
  let port = null;
  let timer = 0;
  let last = Date.now();
  let unreadableSince = 0;

  const idOf = (tile) => tile.dataset.participantId;

  function nameOf(tile) {
    if (tile.getAttribute('role') === 'listitem') return tile.getAttribute('aria-label')?.trim() || '';
    for (const label of tile.querySelectorAll('span.notranslate')) {
      if (label.getAttribute('aria-hidden') === 'true' || /google-(?:symbols|material-icons)/.test(label.className)) continue;
      const text = label.textContent.trim();
      if (text) return text;
    }
    return '';
  }

  const observer = new MutationObserver((changes) => {
    const now = Date.now();
    for (const { target } of changes) {
      const classes = target.getAttribute('class') || '';
      const speaking = SPEAKING.test(classes);
      if (!speaking && !SILENT.test(classes)) continue;
      const tile = target.closest(TILE);
      if (!tile || self.has(idOf(tile))) continue;
      if (speaking) tracker.speaking(idOf(tile), tracker.hasName(idOf(tile)) ? '' : nameOf(tile), now);
      else tracker.silent(idOf(tile), now);
    }
  });
  observer.observe(document.documentElement, { subtree: true, attributes: true, attributeFilter: ['class'] });

  function connect() {
    port = chrome.runtime.connect({ name: 'meet' });
    port.onDisconnect.addListener(() => { port = null; });
  }

  function report() {
    // The extension was reloaded or removed; this copy of the script can do nothing more.
    if (!chrome.runtime?.id) {
      observer.disconnect();
      clearInterval(timer);
      return;
    }
    const now = Date.now();
    const tiles = [...document.querySelectorAll(TILE)];
    for (const tile of tiles) {
      if (tile.querySelector('[data-self-name]') || /\(You\)/.test(tile.textContent)) self.add(idOf(tile));
    }
    const readable = tiles.some((tile) =>
      [...tile.querySelectorAll('[class]')].some((e) => SILENT.test(e.getAttribute('class')) || SPEAKING.test(e.getAttribute('class'))));
    const inCall = tiles.length > 0;
    unreadableSince = inCall && !readable ? unreadableSince || now : 0;

    const speech = tracker.take(now).filter((turn) => !self.has(turn.id));
    // An entry without a name says "the page was being watched", so that OpenWispr can tell
    // "nobody Meet shows was talking" from "we could not see".
    if (inCall && readable && !document.hidden) speech.push({ id: '', name: '', start: last, end: now });
    last = now;

    if (!port) connect();
    port.postMessage({
      call: location.pathname.slice(1),
      inCall,
      unreadable: unreadableSince > 0 && now - unreadableSince > 10_000,
      speech,
    });
  }

  timer = setInterval(report, 2000);
  // At once, so that the extension does not reload under this page before its first report.
  connect();
})();
