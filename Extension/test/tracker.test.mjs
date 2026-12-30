// Run: node --test Extension/test/tracker.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import '../tracker.js';

const speak = (tracker, id, name, from, to) => {
  for (let t = from; t <= to; t += 200) tracker.speaking(id, name, t);
};

test('a phrase is corrected for how late Meet shows it', () => {
  const tracker = new SpeechTracker();
  speak(tracker, 'a', 'Ana', 1390, 3190);
  tracker.silent('a', 3290);
  assert.deepEqual(tracker.take(3300), [{ id: 'a', name: 'Ana', start: 1000, end: 3000 }]);
  assert.deepEqual(tracker.take(5300), []);
});

test('long speech is reported in parts without gaps or repeats', () => {
  const tracker = new SpeechTracker();
  speak(tracker, 'a', 'Ana', 1390, 2990);
  const [first] = tracker.take(3000);
  speak(tracker, 'a', 'Ana', 3190, 4990);
  tracker.silent('a', 5090);
  const [second] = tracker.take(5100);
  assert.equal(first.start, 1000);
  assert.equal(second.start, first.end);
  assert.equal(second.end, 4800);
});

test('a frozen page does not keep someone talking', () => {
  const tracker = new SpeechTracker();
  speak(tracker, 'a', 'Ana', 1390, 2390);
  const [turn] = tracker.take(60_000);
  assert.equal(turn.end, 2390);
});

test('speech without a readable name is dropped', () => {
  const tracker = new SpeechTracker();
  speak(tracker, 'a', '', 1390, 2390);
  tracker.silent('a', 2490);
  assert.deepEqual(tracker.take(2500), []);
});

test('a name that appears late still counts for the whole turn', () => {
  const tracker = new SpeechTracker();
  tracker.speaking('a', '', 1390);
  assert.equal(tracker.hasName('a'), false, 'the page must look for the name again');
  speak(tracker, 'a', 'Ana', 1590, 3190);
  assert.equal(tracker.hasName('a'), true);
  tracker.silent('a', 3290);
  assert.deepEqual(tracker.take(3300), [{ id: 'a', name: 'Ana', start: 1000, end: 3000 }]);
});

test('a Meet page makes itself known as soon as it loads', async () => {
  let connected = 0;
  const interval = globalThis.setInterval;
  globalThis.setInterval = () => 0;
  globalThis.MutationObserver = class { observe() {} };
  globalThis.document = { documentElement: {} };
  globalThis.chrome = {
    runtime: { connect: () => { connected += 1; return { onDisconnect: { addListener() {} } }; } },
  };
  await import('../content.js');
  globalThis.setInterval = interval;
  assert.equal(connected, 1);
});
