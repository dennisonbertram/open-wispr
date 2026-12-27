// Passes speaking times from the Meet page to the OpenWispr app on this Mac.
const HOST = 'com.openwispr.meet';
const RETRY_MS = 10_000;

let app = null; // port to OpenWispr
let failedAt = 0;
let recording = false;
let updateWaiting = false; // OpenWispr put a new version in this extension's folder
let checking = 0; // popups waiting for a status
const pages = new Map(); // Meet page port -> its last report

function connectApp() {
  if (app || Date.now() - failedAt < RETRY_MS) return;
  app = chrome.runtime.connectNative(HOST);
  app.onMessage.addListener((reply) => {
    failedAt = 0;
    recording = reply.recording === true;
    updateWaiting = Boolean(reply.extensionVersion) && reply.extensionVersion !== chrome.runtime.getManifest().version;
    update();
    showBadge();
  });
  app.onDisconnect.addListener(() => {
    void chrome.runtime.lastError; // reading it stops Chrome from logging an error
    app = null;
    recording = false;
    failedAt = Date.now();
    showBadge();
  });
  app.postMessage({});
}

const inCall = () => [...pages.values()].some((page) => page.inCall);

/** Reloading cuts off open Meet pages, so it waits until there are none. */
function update() {
  if (updateWaiting && pages.size === 0) chrome.runtime.reload();
}

/** Lets the OpenWispr helper end when there is no call. */
function disconnectIfIdle() {
  if (inCall() || checking > 0) return;
  app?.disconnect();
  app = null;
  recording = false;
}

chrome.runtime.onConnect.addListener((page) => {
  pages.set(page, { inCall: false });
  page.onMessage.addListener((report) => {
    pages.set(page, report);
    if (report.inCall) connectApp();
    app?.postMessage({ call: report.call, speech: report.speech });
    disconnectIfIdle();
    showBadge();
  });
  page.onDisconnect.addListener(() => {
    pages.delete(page);
    disconnectIfIdle();
    update();
    showBadge();
  });
});

function status() {
  const call = [...pages.values()].find((page) => page.inCall);
  if (!app || failedAt) return 'disconnected';
  if (call?.unreadable) return 'unreadable';
  if (!call) return 'idle';
  return recording ? 'sending' : 'ready';
}

function showBadge() {
  const now = status();
  const problem = now === 'unreadable' || (now === 'disconnected' && inCall());
  chrome.action.setBadgeBackgroundColor({ color: '#C84B28' });
  chrome.action.setBadgeText({ text: problem ? '!' : '' });
}

chrome.runtime.onMessage.addListener((_message, _sender, reply) => {
  failedAt = app ? failedAt : 0; // the user is looking, so try again now
  checking += 1;
  connectApp();
  setTimeout(async () => {
    const result = status();
    const tabs = (await chrome.tabs.query({ url: 'https://meet.google.com/*' }))
      .filter((tab) => /^\/[a-z]{3}-[a-z]{4}-[a-z]{3}/.test(new URL(tab.url).pathname));
    reply(tabs.length > 0 && pages.size === 0 && result !== 'disconnected' ? 'reload' : result);
    checking -= 1;
    disconnectIfIdle();
  }, 400);
  return true;
});
