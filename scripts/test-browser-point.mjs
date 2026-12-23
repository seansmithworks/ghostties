#!/usr/bin/env node
// Runs browser-point.js in a real Chrome, through the same DevTools commands
// the app uses, with real mouse and key events, on a page that forbids inline
// scripts and trusted-type sinks. No packages.
//
//   node scripts/test-browser-point.mjs [--shots <dir>]
//
// CHROME names the browser; otherwise google-chrome or Chrome.app is used.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const script = readFileSync(join(here, '../macos/Sources/Features/Ghostties/BrowserPoint/browser-point.js'), 'utf8');
const shotsAt = process.argv.indexOf('--shots');
const shots = shotsAt > 0 ? process.argv[shotsAt + 1] : null;
if (shots) mkdirSync(shots, { recursive: true });

const PAGE = `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Ridge loop</title>
<style>body{margin:0;background:#fff;color:#16201c;font:14px/20px Georgia,serif}nav{display:flex;justify-content:space-between;padding:10px 16px;font:600 13px/18px system-ui}
.map{display:block;width:100%;height:60px;background:#cfe0d3}h1{margin:14px 16px 4px;font-size:24px;line-height:28px;font-weight:600}
.stats{margin:0 16px 14px;font:13px/18px system-ui;color:#5b6a64}.ask{margin:0 16px 16px;padding:14px;border-radius:12px;background:#eef3ef;font:14px/20px system-ui}
.ask b{display:block}button.save{display:block;width:100%;margin-top:10px;border:0;font:600 14px/20px system-ui;padding:9px 14px;border-radius:10px;background:none;box-shadow:inset 0 0 0 1.5px #1f5c4a;color:#1f5c4a}
.body{margin:0 16px 20px}.list{margin:0 16px;height:60px;overflow:auto;font:13px/20px system-ui}*{letter-spacing:0!important}</style>
<nav><a href="/">Fieldwork</a><span>Trails</span></nav><svg class="map" role="img" aria-label="Trail map"><path d="M0 40 L400 10" stroke="#16201c"/></svg>
<h1>Ridge loop</h1><p class="stats">6.2 miles, 1,140 ft climb</p>
<div class="ask"><b>Going out of range?</b>Save this trail to your phone.<button class="save" style="opacity: 0.99"><span>Save offline</span></button></div>
<p class="body">Start at the gate and keep the fence on your left. The first mile is the steep one, then it opens up to the water.</p>
<div class="list">${Array.from({ length: 20 }, (_, i) => `<div>Stop ${i + 1}</div>`).join('')}</div>
<script src="/page.js"></script>`;
const PAGE_JS = `window.seen=[];addEventListener('click',()=>seen.push('click'));addEventListener('pointerdown',()=>seen.push('pointerdown'));document.addEventListener('keydown',e=>seen.push(e.key));`;

const server = createServer((request, response) => {
  if (request.url === '/page.js') return response.writeHead(200, { 'content-type': 'text/javascript' }).end(PAGE_JS);
  response.writeHead(200, {
    'content-type': 'text/html',
    'content-security-policy': "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; require-trusted-types-for 'script'",
  }).end(PAGE);
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const origin = `http://127.0.0.1:${server.address().port}`;

// MARK: Chrome

const chrome = process.env.CHROME
  ?? ['/usr/bin/google-chrome', '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'].find(existsSync);
if (!chrome) throw new Error('No Chrome found; set CHROME.');
const profile = mkdtempSync(join(tmpdir(), 'browser-point-'));
const browser = spawn(chrome, ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const address = await new Promise((done, fail) => {
  let text = '';
  browser.stderr.on('data', (data) => {
    text += data;
    const match = text.match(/DevTools listening on (ws:\S+)/);
    if (match) done(match[1]);
  });
  browser.on('exit', () => fail(new Error(`Chrome ended early:\n${text}`)));
});
const targets = await (await fetch(`http://${new URL(address).host}/json/list`)).json();
const socket = new WebSocket(targets.find((t) => t.type === 'page').webSocketDebuggerUrl);
await new Promise((done) => { socket.onopen = done; });
const calls = new Map();
let lastId = 0;
socket.onmessage = ({ data }) => {
  const { id, result, error } = JSON.parse(data);
  if (!calls.has(id)) return;
  const { done, fail } = calls.get(id);
  calls.delete(id);
  if (error) fail(new Error(error.message)); else done(result);
};
const cdp = (method, params = {}) => new Promise((done, fail) => {
  calls.set(++lastId, { done, fail });
  socket.send(JSON.stringify({ id: lastId, method, params }));
});
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

// MARK: Running things there

let world;
const evaluate = async (params) => {
  const { result, exceptionDetails } = await cdp('Runtime.evaluate', { awaitPromise: true, returnByValue: true, ...params });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
};
const run = (expression) => evaluate({ expression, contextId: world });
const inPage = (expression) => evaluate({ expression });
const loaded = async () => {
  for (let i = 0; i < 100 && !(await inPage('document.readyState === "complete" && Boolean(window.seen)').catch(() => false)); i++) await wait(50);
};
const open = async ([width, height] = [342, 560]) => {
  app = null;
  await cdp('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 2, mobile: false });
  await cdp('Page.navigate', { url: `${origin}/trails/ridge-loop` });
  await loaded();
  await point();
};

// MARK: The app's half
//
// What `PointSession` does with what the page says, in brief: it keeps the
// picks, and has the page draw them after every change.

let app = null;
const point = async (picks = []) => {
  const { frameTree } = await cdp('Page.getFrameTree');
  world = (await cdp('Page.createIsolatedWorld', { frameId: frameTree.frame.id, worldName: 'Ghostties' })).executionContextId;
  await run(`${script}\n;ghosttiesPoint.start()`);
  const mine = app = { picks, selected: null, heard: [] };
  if (picks.length) await show();
  (async () => {
    while (app === mine) {
      const message = JSON.parse(await run('ghosttiesPoint.next()'));
      mine.heard.push(message);
      if (message.type === 'picked' && mine.refuses) continue;
      if (message.type === 'picked') mine.picks.push(message.pick);
      if (message.type === 'picked') mine.selected = message.pick.id;
      if (message.type === 'pressed') mine.selected = message.id;
      if (message.type === 'escape') mine.selected = null;
      await show();
    }
  })().catch(() => { mine.left = true; });
  await wait(60);
};
const show = () => run(`ghosttiesPoint.show(${JSON.stringify({ picks: app.picks, selected: app.selected ?? undefined, recording: Boolean(app.recording) })})`);
const chosen = () => app.picks.find((pick) => pick.id === app.selected);
const turn = async (name, to) => {
  const dial = chosen().dials.find((each) => each.name === name);
  assert.ok(dial, `a ${name} dial`);
  dial.to = to;
  await show();
};
const said = (type) => app.heard.filter((message) => message.type === type);

// MARK: What the user does

const mouse = (type, x, y, more = {}) => cdp('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1, ...more });
const click = async (x, y, clickCount = 1) => {
  await mouse('mouseMoved', x, y, { button: 'none' });
  for (let n = 1; n <= clickCount; n++) { await mouse('mousePressed', x, y, { clickCount: n }); await mouse('mouseReleased', x, y, { clickCount: n }); }
  await wait(60);
};
const center = (selector) => inPage(`(() => { const b = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return [b.left + b.width / 2, b.top + b.height / 2]; })()`);
const clickOn = async (selector) => click(...await center(selector));
const key = async (name, code) => {
  const text = name === 'Enter' ? '\r' : undefined;
  for (const type of ['keyDown', 'keyUp']) await cdp('Input.dispatchKeyEvent', { type, key: name, code: name, windowsVirtualKeyCode: code, ...(type === 'keyDown' && text ? { text } : {}) });
  await wait(60);
};
const type = async (text) => { for (const c of text) await cdp('Input.dispatchKeyEvent', { type: 'char', text: c }); };
// What is drawn is in a closed shadow root: only DevTools sees in.
const drawn = async (test) => {
  const { root } = await cdp('DOM.getDocument', { depth: -1, pierce: true });
  const found = [];
  const attributes = (node) => Object.fromEntries((node.attributes ?? []).reduce((pairs, v, i, all) => (i % 2 ? pairs : [...pairs, [v, all[i + 1]]]), []));
  const words = (node) => (node.nodeType === 3 ? node.nodeValue : (node.children ?? []).map(words).join(''));
  const walk = (node, inside) => {
    if (inside && test({ ...attributes(node), tag: node.localName, words: words(node) })) found.push(node);
    for (const child of [...(node.children ?? []), ...(node.shadowRoots ?? []), ...(node.contentDocument ? [node.contentDocument] : [])]) walk(child, inside || attributes(node)['data-ghostties'] === 'point');
  };
  walk(root, false);
  return Promise.all(found.map(async (node) => {
    const quad = await cdp('DOM.getBoxModel', { nodeId: node.nodeId }).then((r) => r.model.border, () => null);
    return { words: words(node), ...attributes(node), box: quad && { left: quad[0], top: quad[1], right: quad[4], bottom: quad[5] } };
  }));
};
const classed = async (name) => (await drawn((n) => n.class?.split(' ').includes(name))).filter((n) => n.box);
const styleOf = (selector, property) => inPage(`getComputedStyle(document.querySelector(${JSON.stringify(selector)})).getPropertyValue(${JSON.stringify(property)})`);
const shoot = async (name) => {
  if (!shots) return;
  const { data } = await cdp('Page.captureScreenshot', { format: 'png' });
  writeFileSync(join(shots, `${name}.png`), Buffer.from(data, 'base64'));
};

// MARK: Tests

const tests = {
  async 'click, turn, and give it all back'() {
    await open();
    await shoot('1-start');
    assert.deepEqual(app.heard, [{ type: 'place', url: `${origin}/trails/ridge-loop`, width: 342 }]);
    await clickOn('h1');
    await turn('Size', 30);
    assert.equal(await styleOf('h1', 'font-size'), '30px');
    await click(...await center('h1'));
    assert.deepEqual(app.heard.at(-1), { type: 'pressed', id: app.picks[0].id, low: false }, 'the same one again');
    await clickOn('.save span');
    await turn('Corners', 22);
    await shoot('2-two-picked');
    assert.equal(await styleOf('.save', 'border-radius'), '22px');
    assert.deepEqual(app.picks.map((i) => [i.tag, i.text, i.selector, i.page]), [
      ['h1', 'Ridge loop', 'h1', `${origin}/trails/ridge-loop`],
      ['button', 'Save offline', 'button.save', `${origin}/trails/ridge-loop`],
    ]);
    assert.deepEqual(app.picks[1].dials[2], { name: 'Corners', property: 'border-radius', step: 1, from: 10, to: 22, low: 0, high: 26 });
    assert.equal((await classed('pin')).length, 2);
    await run('ghosttiesPoint.end()');
    assert.equal(await styleOf('.save', 'border-radius'), '10px');
    assert.match(await inPage('document.querySelector(".save").getAttribute("style")'), /^opacity: 0.99;?$/, 'exactly as the page had it');
    assert.equal(await inPage('document.querySelector("h1").hasAttribute("style")'), false);
    assert.equal(await inPage('document.querySelector("[data-ghostties]")'), null);
  },

  async 'the page neither sees nor hears it'() {
    await open();
    assert.equal(await inPage('typeof ghosttiesPoint'), 'undefined');
    assert.equal(await inPage('document.querySelector("[data-ghostties]").shadowRoot'), null);
    await clickOn('nav a');
    assert.equal(await inPage('location.pathname'), '/trails/ridge-loop', 'a link that is picked is not followed');
    await clickOn('h1');
    const [pin] = await classed('pin');
    await click(pin.box.left + 11, pin.box.top + 11);
    assert.equal(app.heard.at(-1).type, 'pressed');
    assert.deepEqual(await inPage('seen'), []);
    await run('ghosttiesPoint.end()');
    await clickOn('h1');
    assert.deepEqual(await inPage('seen'), ['pointerdown', 'click'], 'and has its clicks back after');
  },

  async 'a page cannot pick'() {
    await open();
    await inPage(`(() => {
      const host = document.querySelector('[data-ghostties]');
      for (const target of [host, window, document]) {
        target.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
        target.dispatchEvent(new MouseEvent('click', { clientX: 60, clientY: 240, bubbles: true }));
      }
    })()`);
    await wait(100);
    assert.deepEqual(app.heard.map((m) => m.type), ['place']);
  },

  async 'where the page is, is said when it changes'() {
    await open();
    await inPage('history.pushState({}, "", "/trails/other")');
    await wait(700);
    assert.deepEqual(said('place').map((m) => m.url), [`${origin}/trails/ridge-loop`, `${origin}/trails/other`]);
  },

  async 'what the user typed is never an element’s words'() {
    await open();
    await inPage('(() => { const box = document.createElement("div"); box.className = "composer"; box.style.padding = "20px"; const e = document.createElement("div"); e.contentEditable = "true"; e.textContent = "my secret"; box.append(e); document.querySelector(".body").replaceWith(box); })()');
    const [left, top] = await inPage('(() => { const b = document.querySelector(".composer").getBoundingClientRect(); return [b.left, b.top]; })()');
    await click(left + 60, top + 8);
    await click(left + 60, top + 28);
    assert.deepEqual(app.picks.map((pick) => pick.text), ['', '']);
    assert.equal(app.picks[0].selector, 'div.composer');
  },

  async 'after a reload, everything picked is back'() {
    await open();
    await clickOn('h1');
    await clickOn('.save');
    await turn('Corners', 22);
    const { picks } = app;
    picks[0].page = `${origin}/`;
    await cdp('Page.reload');
    await loaded();
    await point(picks);
    assert.equal(await styleOf('.save', 'border-radius'), '22px');
    const pins = await classed('pin');
    assert.deepEqual(pins.map((pin) => pin.words), ['2'], 'the first is on another page');
    await click(pins[0].box.left + 11, pins[0].box.top + 11);
    assert.equal(app.selected, picks[1].id);
  },

  async 'the page keeps its own changes to a turned element'() {
    await open();
    await clickOn('.save');
    await turn('Corners', 24);
    await inPage('document.querySelector(".save").style.transform = "translateX(3px)"');
    await turn('Corners', 13);
    await run('ghosttiesPoint.end()');
    assert.match(await inPage('document.querySelector(".save").getAttribute("style")'), /^opacity: 0.99; transform: translateX\(3px\);?$/);
  },

  async 'a style that uses a variable comes back whole'() {
    await open();
    await inPage('(() => { document.documentElement.style.setProperty("--r", "10px"); document.querySelector(".save").style.cssText = "border-radius: var(--r); padding: var(--r)"; })()');
    await clickOn('.save');
    await turn('Corners', 24);
    await turn('Padding', 16);
    assert.equal(await styleOf('.save', 'padding-top'), '16px');
    await run('ghosttiesPoint.end()');
    assert.match(await inPage('document.querySelector(".save").getAttribute("style")'), /^border-radius: var\(--r\); padding: var\(--r\);?$/);
  },

  async 'a form whose fields are named like its properties is no trouble'() {
    await open();
    await inPage('(() => { const f = document.createElement("form"); f.style.padding = "12px"; for (const name of ["style", "id", "children"]) { const i = document.createElement("input"); i.name = name; i.type = "hidden"; f.append(i); } document.querySelector(".body").replaceWith(f); f.append("Search"); })()');
    await clickOn('form');
    assert.equal(app.picks[0]?.tag, 'form');
    await turn(app.picks[0].dials[0].name, 18);
    await run('ghosttiesPoint.end()');
    assert.match(await inPage('document.querySelector("form").getAttribute("style")'), /^padding: 12px;?$/);
    assert.equal(await inPage('document.querySelector("[data-ghostties]")'), null);
  },

  async 'a pin does not jump to another page’s element'() {
    await open();
    await clickOn('h1');
    await turn('Size', 32);
    await inPage('(() => { history.pushState({}, "", "/trails/other"); const h = document.createElement("h1"); h.textContent = "Other trail"; document.querySelector("h1").replaceWith(h); })()');
    await wait(700);
    assert.equal(await styleOf('h1', 'font-size'), '24px');
    assert.equal((await classed('pin')).length, 0);
  },

  async 'things in a modal dialog can be picked'() {
    await open();
    await clickOn('h1');
    await inPage('(() => { const d = document.createElement("dialog"); const b = document.createElement("button"); b.className = "sure"; b.textContent = "Sure 👩‍🚀"; b.onclick = () => seen.push("pressed"); d.append(b); document.body.append(d); d.showModal(); })()');
    await wait(100);
    await clickOn('.sure');
    assert.deepEqual(await inPage('seen'), []);
    assert.equal(app.picks[1].text, 'Sure 👩‍🚀');
    assert.equal((await classed('pin')).length, 2);
  },

  async 'names written by people stay in the path, generated ones don’t'() {
    for (const [name, kept] of Object.entries({
      card__title: true, col12: true, cardV2: true, heroTitle2: true, 'text-gray-500': true, 'btn-primary': true,
      'css-1x2y3z': false, 'sc-a1b2': false, x1n2onr6: false, Button_save__x7Kd2: false,
    })) {
      await open();
      await inPage(`document.querySelector('.save').className = ${JSON.stringify(name)}`);
      await clickOn('.ask button');
      assert.equal(app.picks[0].selector.includes(name), kept, name);
    }
  },

  async 'a pick the app would not take can be picked again later'() {
    await open();
    app.refuses = true;
    await clickOn('h1');
    app.refuses = false;
    await clickOn('h1');
    assert.deepEqual(app.heard.map((m) => m.type), ['place', 'picked', 'picked']);
    assert.equal((await classed('pin')).length, 1);
  },

  async 'escape is the app’s to act on'() {
    await open();
    await clickOn('h1');
    await key('Escape', 27);
    assert.equal(app.heard.at(-1).type, 'escape');
    assert.equal((await classed('pin')).length, 1, 'the pin stays');
    assert.equal((await classed('ring')).length, 0);
  },

  async 'taking one off puts back its element'() {
    await open();
    await clickOn('.ask b');
    await clickOn('.save');
    await turn('Corners', 24);
    await turn('Text', 20);
    app.picks.pop();
    app.selected = app.picks[0].id;
    await show();
    assert.equal(await styleOf('.save', 'font-size'), '14px');
    assert.equal(await styleOf('.save', 'border-radius'), '10px');
    assert.equal((await classed('pin')).length, 1);
  },

  async 'an element a dev server swaps out keeps its pin and its changes'() {
    await open();
    await clickOn('.save');
    await turn('Corners', 24);
    await inPage('(() => { const old = window.old = document.querySelector(".save"); const copy = old.cloneNode(true); copy.setAttribute("style", "opacity: 0.5"); old.replaceWith(copy); })()');
    await wait(700);
    assert.equal(await styleOf('.save', 'border-radius'), '24px');
    assert.match(await inPage('window.old.getAttribute("style")'), /^opacity: 0.99;?$/, 'the page may put the old one back');
    await run('ghosttiesPoint.end()');
    assert.match(await inPage('document.querySelector(".save").getAttribute("style")'), /^opacity: 0.5;?$/);
  },

  async 'the wheel still scrolls what is under the pointer'() {
    await open([342, 900]);
    const [x, y] = await center('.list');
    await mouse('mouseMoved', x, y, { button: 'none' });
    await mouse('mouseWheel', x, y, { button: 'none', deltaX: 0, deltaY: 80 });
    await wait(150);
    assert.ok(await inPage('document.querySelector(".list").scrollTop') > 0);
  },

  async 'which half it is in is said, so the card can go in the other'() {
    await open();
    await clickOn('nav a');
    await clickOn('.body');
    assert.deepEqual(said('picked').map((m) => m.low), [false, true]);
  },

  async 'recording: the page works, and what is done is said'() {
    await open();
    await clickOn('.save');
    app.recording = true;
    app.selected = null;
    await show();
    await wait(60);
    assert.equal((await classed('pin')).length, 0);
    await inPage('(() => { const i = document.createElement("input"); i.type = "password"; i.className = "secret"; i.setAttribute("aria-label", "Password"); document.querySelector(".body").replaceWith(i); const w = document.createElement("div"); w.className = "composer"; w.style.padding = "12px"; const e = document.createElement("div"); e.contentEditable = "true"; e.className = "edit"; e.textContent = "private words"; w.append(e); i.after(w); })()');
    await clickOn('.save');
    await clickOn('.save');
    assert.deepEqual(await inPage('seen'), ['pointerdown', 'click', 'pointerdown', 'click'], 'the page gets its clicks');
    await clickOn('.secret');
    await type('hunter2');
    await key('Enter', 13);
    await clickOn('.edit');
    await type('more');
    const [left, top] = await inPage('(() => { const b = document.querySelector(".composer").getBoundingClientRect(); return [b.left, b.top]; })()');
    await click(left + 40, top + 4);
    await key('Escape', 27);
    await cdp('Input.dispatchMouseEvent', { type: 'mouseWheel', x: 100, y: 200, deltaX: 0, deltaY: 10 });
    await wait(60);
    await inPage('scrollTo(0, 0)');
    await wait(60);
    assert.deepEqual(said('moment').map(({ did, tag, text, selector, key: pressed }) => [did, ...(tag ? [tag, text || selector] : []), pressed].filter(Boolean).join(' ')), [
      'tap button Save offline', 'tap button Save offline', 'tap input Password', 'type input Password', 'press Enter', 'tap div div.edit', 'type div div.edit', 'tap div div.composer', 'press Escape', 'scroll',
    ]);
    assert.ok(!JSON.stringify(app.heard).match(/hunter|private words/), 'nothing typed is passed on');
    const { length } = await inPage('seen');
    app.recording = false;
    await show();
    await wait(60);
    assert.equal((await classed('pin')).length, 1);
    await clickOn('h1');
    assert.equal(app.picks.length, 2, 'back to pointing');
    assert.equal((await inPage('seen')).length, length, 'and the page gets no more of them');
  },

  async 'a page that leaves drops the call'() {
    await open();
    const left = app;
    await cdp('Page.reload');
    await loaded();
    await wait(200);
    assert.equal(left.left, true);
  },
};

let failed = 0;
for (const [name, test] of Object.entries(tests)) {
  // Waiting for something that never comes is a failure too.
  const late = wait(20_000).then(() => { throw new Error('took more than 20 seconds'); });
  try { await Promise.race([test(), late]); console.log(`ok    ${name}`); } catch (error) { failed++; console.log(`FAIL  ${name}\n${error.stack}`); await shoot(`failed-${failed}`).catch(() => {}); }
}
browser.removeAllListeners('exit');
await cdp('Browser.close').catch(() => {});
await new Promise((done) => { if (browser.exitCode !== null) done(); else browser.on('exit', done); });
server.close();
rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
process.exit(failed ? 1 : 0);
