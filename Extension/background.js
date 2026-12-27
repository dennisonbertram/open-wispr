// Passes speaking times from the Meet page to the OpenWispr app on this Mac.
const HOST = 'com.openwispr.meet';
const RETRY_MS = 10_000;

let app = null; // port to OpenWispr
let failedAt = 0;
let recording = false;
const pages = new Map(); // Meet page port -> its last report

function connectApp() {
  if (app || Date.now() - failedAt < RETRY_MS) return;
  app = chrome.runtime.connectNative(HOST);
  app.onMessage.addListener((reply) => {
    failedAt = 0;
    recording = reply.recording === true;
    // OpenWispr updated the files in this extension's folder. Load them when no call is open.
    if (reply.extensionVersion && reply.extensionVersion !== chrome.runtime.getManifest().version && pages.size === 0) {
      chrome.runtime.reload();
    }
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

chrome.runtime.onConnect.addListener((page) => {
  pages.set(page, { inCall: false });
  page.onMessage.addListener((report) => {
    pages.set(page, report);
    connectApp();
    app?.postMessage({ call: report.call, speech: report.inCall ? report.speech : [] });
    showBadge();
  });
  page.onDisconnect.addListener(() => {
    pages.delete(page);
    if (pages.size === 0) app?.disconnect(), (app = null), (recording = false);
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
  const inCall = [...pages.values()].some((page) => page.inCall);
  const problem = now === 'unreadable' || (now === 'disconnected' && inCall);
  chrome.action.setBadgeBackgroundColor({ color: '#C84B28' });
  chrome.action.setBadgeText({ text: problem ? '!' : '' });
}

chrome.runtime.onMessage.addListener((_message, _sender, reply) => {
  failedAt = app ? failedAt : 0; // the user is looking, so try again now
  connectApp();
  setTimeout(async () => {
    const tabs = await chrome.tabs.query({ url: 'https://meet.google.com/???-????-???*' });
    const result = status();
    reply(tabs.length > 0 && pages.size === 0 && result !== 'disconnected' ? 'reload' : result);
    if (pages.size === 0) app?.disconnect(), (app = null);
  }, 400);
  return true;
});
