// End-to-end check: Chrome for Testing + this extension + the real OpenWispr program, against a page
// built like Google Meet's. Needs playwright-core and a built app.
//   swift build && node Extension/test/e2e.mjs <Chrome for Testing binary> .build/debug/OpenWispr [screenshot folder]
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createRequire } from 'node:module';

const { chromium } = createRequire(join(process.cwd(), 'x.js'))('playwright-core');
const [chrome, app, shots] = process.argv.slice(2);
const root = mkdtempSync(join(tmpdir(), 'openwispr-meet-'));
const data = join(root, 'data'), audio = join(data, 'audio/m1'), profile = join(root, 'profile');
const lines = join(audio, 'speakers.jsonl');
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

mkdirSync(audio, { recursive: true });
mkdirSync(join(profile, 'NativeMessagingHosts'), { recursive: true });
cpSync('Extension', join(data, 'MeetExtension'), { recursive: true });
const sql = (text) => execFileSync('sqlite3', [join(data, 'openwispr.sqlite'), text]);
sql(`CREATE TABLE meetings (audio_dir TEXT, status TEXT, started_at INTEGER, platform TEXT);
     INSERT INTO meetings VALUES ('${audio}', 'completed', 1, 'Google Meet');`);
const chunk = join(audio, 'remote-00001.caf');
writeFileSync(chunk, '');
const keepAudioFresh = setInterval(() => utimesSync(chunk, new Date(), new Date()), 1000);

const host = join(root, 'host.sh');
writeFileSync(host, `#!/bin/sh\nOPEN_WISPR_DATA_DIR='${data}' exec '${resolve(app)}' "$@"\n`, { mode: 0o755 });
const register = () => writeFileSync(join(profile, 'NativeMessagingHosts/com.openwispr.meet.json'), JSON.stringify({
  name: 'com.openwispr.meet', description: 'test', path: host, type: 'stdio',
  allowed_origins: ['chrome-extension://bdolbgbipnkgglhmagimeolieiebgnpe/'],
}));

const tile = (n, name, extra = '') => `<div data-participant-id="spaces/x/devices/${n}">
  <span class="google-symbols notranslate" aria-hidden="true">devices</span><span class="notranslate">${name}</span>${extra}
  <div id="i${n}" jscontroller="YQvg8b" class="DYfzY cYKTje gjg47c"></div></div>`;
const page = `<!doctype html><title>Meet</title>${tile(1, 'Me', '<i data-self-name="Me"></i>')}${tile(2, 'Ana Diaz')}${tile(3, 'Ben')}
<script>
  const levels = ['HX2H7', 'Oaajhc', 'OgVli', 'wEsLMd'];
  window.talk = (n, ms) => new Promise((done) => {
    const e = document.getElementById('i' + n); let i = 0;
    const t = setInterval(() => { e.className = 'DYfzY cYKTje sxlEM ' + levels[i++ % 4]; }, 150);
    setTimeout(() => { clearInterval(t); e.className = 'DYfzY cYKTje gjg47c'; done(); }, ms);
  });
</script>`;

const helpers = () => execFileSync('sh', ['-c', `ps -axo command | grep -F '${resolve(app)} chrome-extension' | grep -v grep | wc -l`]).toString().trim();

const context = await chromium.launchPersistentContext(profile, {
  executablePath: chrome, headless: false, viewport: null, ignoreDefaultArgs: ['--disable-extensions'],
  args: [`--disable-extensions-except=${join(data, 'MeetExtension')}`, `--load-extension=${join(data, 'MeetExtension')}`],
});
try {
  await context.route('https://meet.google.com/**', (route) => route.fulfill({ contentType: 'text/html', body: page }));
  const worker = context.serviceWorkers()[0] ?? await context.waitForEvent('serviceworker');
  const id = new URL(worker.url()).host;
  const popup = async (name) => {
    const view = await context.newPage();
    await view.setViewportSize({ width: 296, height: 120 });
    await view.goto(`chrome-extension://${id}/popup.html`);
    await view.waitForFunction(() => document.getElementById('title').textContent);
    if (shots) await view.screenshot({ path: join(shots, `${name}.png`) });
    const text = await view.textContent('#title');
    await view.close();
    return text;
  };
  const badge = () => worker.evaluate(() => chrome.action.getBadgeText({}));

  assert.equal(id, 'bdolbgbipnkgglhmagimeolieiebgnpe');
  assert.match(await popup('disconnected'), /isn’t connected/);

  const meet = await context.newPage();
  await meet.goto('https://meet.google.com/abc-defg-hij');
  await wait(3000);
  assert.equal(await badge(), '!', 'a call without OpenWispr shows a warning');

  register();
  await wait(12_000);
  assert.equal(await badge(), '');
  assert.equal(await popup('ready'), 'Ready');
  await meet.bringToFront();
  await meet.evaluate(() => talk(2, 1500));
  await wait(2500);
  assert.equal(existsSync(lines), false, 'nothing is written without a recording');

  sql(`UPDATE meetings SET status = 'recording'`);
  await wait(2500);
  const t0 = Date.now();
  await meet.evaluate(async () => { await talk(2, 5000); await talk(1, 1000); await talk(3, 4000); });
  await wait(2500);
  assert.equal(await popup('sending'), 'Sending names to OpenWispr');
  const speech = readFileSync(lines, 'utf8').trim().split('\n').map((line) => JSON.parse(line)).filter((s) => s.end > t0);
  const total = (name) => speech.filter((s) => s.name === name).reduce((sum, s) => sum + s.end - s.start, 0);
  console.log({ 'Ana Diaz (5000 ms)': total('Ana Diaz'), 'Ben (4000 ms)': total('Ben'), me: total('Me'), watched: total('') });
  assert.ok(Math.abs(total('Ana Diaz') - 5000) < 500 && Math.abs(total('Ben') - 4000) < 500);
  assert.equal(total('Me'), 0, 'the user is never named');
  assert.ok(speech.every((s) => s.call === 'abc-defg-hij'));

  await meet.evaluate(() => document.querySelectorAll('[jscontroller]').forEach((e) => { e.className = 'renamed'; }));
  await wait(14_000);
  assert.equal(await badge(), '!', 'a changed Meet page shows a warning');
  assert.match(await popup('unreadable'), /Can’t read names/);

  // The call ends but the tab stays open: the helper must end too.
  await meet.evaluate(() => document.querySelectorAll('[data-participant-id]').forEach((e) => e.remove()));
  await wait(3500);
  assert.equal(helpers(), '0', 'the helper process ends with the call');
  assert.equal(await popup('idle'), 'Connected to OpenWispr');
  console.log('PASS');
} finally {
  clearInterval(keepAudioFresh);
  await context.close();
  rmSync(root, { recursive: true, force: true });
}
