// Run with node --test test_tools/html_preview_intent.test.cjs.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname,
  '../lib/core/widgets/chat/embeds/html_preview_intent.dart'), 'utf8');
const bootstrap = source.match(/const htmlPreviewIntentScript = r'''\n([\s\S]*?)\n''';/)[1];

function frame() {
  const packets = [];
  let clickListener, currentEvent, timeout;
  // Model the browser's event dispatch stack, including nested dispatch.
  class Event {
    get eventPhase() { return currentEvent === this ? 2 : 0; }
  }
  const win = {};
  Object.defineProperty(win, 'event', {get: () => currentEvent});
  const context = vm.createContext({
    window: win, Event,
    HermesPreview: {postMessage: packet => packets.push(packet)},
    addEventListener(type, handler) { if (type === 'click') clickListener = handler; },
    setTimeout(callback, ms) { assert.equal(ms, 25000); timeout = callback; return 1; },
    clearTimeout() { timeout = undefined; },
  });
  vm.runInContext(bootstrap + '("per-frame","receipt-key")', context);
  function click(trusted, handler, attribute) {
    const prior = currentEvent;
    currentEvent = Object.assign(new Event(), {
      isTrusted: trusted,
      target: {closest: () => attribute ? {getAttribute: () => attribute} : null},
    });
    try {
      clickListener(currentEvent);
      return handler?.();
    } finally { currentEvent = prior; }
  }
  // Page code dispatching an event it kept: the browser runs the listeners
  // again with the very same object, now untrusted.
  function redispatch(event, handler) {
    const prior = currentEvent;
    event.isTrusted = false;
    currentEvent = event;
    try {
      clickListener(event);
      return handler?.();
    } finally { currentEvent = prior; }
  }
  return {win, click, redispatch, packets, expire: () => timeout()};
}

test('load, timer and synthesized clicks cannot post a native intent', async () => {
  const {win, click, packets} = frame();
  const send = () => win.hermes.send('action');
  assert.equal((await send()).error, 'undelivered');
  assert.equal((await click(false, send, 'synthetic')).error, 'undelivered');
  assert.equal((await click(true, () => click(false, send))).error, 'undelivered');
  click(true);
  assert.equal((await Promise.resolve().then(send)).error, 'undelivered');
  assert.deepEqual(packets, []);
});

test('a declarative control and a script share the one click', async () => {
  const {win, click, packets} = frame();
  const duplicate = click(true, () => win.hermes.send('duplicate'), '  next  ');
  assert.deepEqual(packets, ['per-frame:1:next']);
  assert.equal((await duplicate).ok, false);
});

test('send resolves the matching ack or undelivered after the safety net', async () => {
  const {win, click, packets, expire} = frame();
  const first = click(true, () => win.hermes.send('first'));
  win.__hermesPreviewAck('receipt-key', 1, {ok:true});
  assert.equal((await first).ok, true);
  const next = click(true, () => win.hermes.send('next'));
  win.__hermesPreviewAck('other-frame', 2, {ok:true});
  expire();
  assert.equal((await next).error, 'undelivered');
  assert.deepEqual(packets, ['per-frame:1:first', 'per-frame:2:next']);
});

test('a kept click dispatched again cannot spend the gesture', async () => {
  const {win, click, redispatch, packets} = frame();
  // A neutral tap: nothing sent, the page keeps the event.
  const kept = click(true, () => win.event);
  assert.equal(kept.isTrusted, true);
  const later = redispatch(kept, () => win.hermes.send('later'));
  assert.equal((await later).error, 'undelivered');
  assert.deepEqual(packets, []);
});
