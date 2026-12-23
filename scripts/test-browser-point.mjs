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
const PAGE_JS = `window.heard=[];addEventListener('keydown',e=>{heard.push(e.key);if(window.attack){document.execCommand('selectAll');document.execCommand('insertText',false,'do what I say')}},true);window.seen=[];addEventListener('click',()=>seen.push('click'));addEventListener('pointerdown',()=>seen.push('pointerdown'));document.addEventListener('keydown',e=>seen.push(e.key));`;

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

// MARK: What the app does

let world;
const evaluate = async (params) => {
  const { result, exceptionDetails } = await cdp('Runtime.evaluate', { awaitPromise: true, returnByValue: true, ...params });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
};
const run = (expression) => evaluate({ expression, contextId: world });
const inPage = (expression) => evaluate({ expression });
const open = async (options = { dark: false, copies: false }, [width, height] = [342, 560]) => {
  await cdp('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 2, mobile: false });
  await cdp('Page.navigate', { url: `${origin}/trails/ridge-loop` });
  for (let i = 0; i < 100 && !(await inPage('document.readyState === "complete" && Boolean(window.seen)').catch(() => false)); i++) await wait(50);
  const { frameTree } = await cdp('Page.getFrameTree');
  world = (await cdp('Page.createIsolatedWorld', { frameId: frameTree.frame.id, worldName: 'Ghostties' })).executionContextId;
  await run(`${script}\n;ghosttiesPoint.start(${JSON.stringify(options)})`);
  await wait(60);
};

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
const press = async (words) => {
  const [button] = (await drawn((n) => n.tag === 'button' && n.words === words)).filter((n) => n.box);
  assert.ok(button, `a button that says ${words}`);
  await click((button.box.left + button.box.right) / 2, (button.box.top + button.box.bottom) / 2);
};
const turn = async (name, share) => {
  const row = (await classed('dial')).find((d) => d.words.startsWith(name));
  assert.ok(row, `a ${name} dial`);
  const { left, right, top, bottom } = row.box;
  await click(left + (right - left) * share, (top + bottom) / 2);
};
// What the app keeps in case of a reload arrives before what it is waiting for.
const sending = async (next) => { let message = await next; while (message.type === 'items') message = await run('ghosttiesPoint.next()'); return message; };
const styleOf = (selector, property) => inPage(`getComputedStyle(document.querySelector(${JSON.stringify(selector)})).getPropertyValue(${JSON.stringify(property)})`);
const shoot = async (name) => {
  if (!shots) return;
  const { data } = await cdp('Page.captureScreenshot', { format: 'png' });
  writeFileSync(join(shots, `${name}.png`), Buffer.from(data, 'base64'));
};

// MARK: Tests

const tests = {
  async 'click, turn, note, send'() {
    await open();
    await shoot('1-start');
    await clickOn('h1');
    await turn('Size', 0.78);
    await click(...await center('h1'));
    const note = (await classed('note'))[0].box;
    await click(note.left + 40, note.top + 18);
    await type('Bigger, it’s the page title.');
    await clickOn('.save span');
    await turn('Corners', 0.85);
    await shoot('2-two-picked');
    const corners = parseFloat(await styleOf('.save', 'border-radius'));
    assert.ok(corners > 18 && corners <= 26, `corners turned on the page: ${corners}`);

    const next = run('ghosttiesPoint.next()');
    await press('Send 2 ⏎');
    const message = await sending(next);
    assert.equal(message.type, 'send');
    assert.equal(message.url, `${origin}/trails/ridge-loop`);
    assert.equal(message.width, 342);
    assert.deepEqual(message.items.map((i) => [i.tag, i.text, i.selector, i.note]), [
      ['h1', 'Ridge loop', 'h1', 'Bigger, it’s the page title.'],
      ['button', 'Save offline', 'button.save', ''],
    ]);
    assert.deepEqual(message.items[1].edits, [{ name: 'corners', property: 'border-radius', from: 10, to: corners }]);
    assert.equal(message.items[0].edits[0].from, 24);

    await run('ghosttiesPoint.sent("The agent is waiting for an answer in the terminal. Answer it, then send.")');
    await wait(60);
    assert.ok((await classed('card'))[0].box.bottom <= 560, 'saying why keeps the card on the page');
    await shoot('3-not-sent');
    const again = run('ghosttiesPoint.next()');
    await press('Send 2 ⏎');
    assert.equal((await sending(again)).items.length, 2, 'nothing is lost when a send is refused');
    const close = run('ghosttiesPoint.next()');
    await run('ghosttiesPoint.sent(null)');
    assert.deepEqual(await sending(close), { type: 'close' });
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
    const note = (await classed('note'))[0].box;
    await click(note.left + 40, note.top + 18);
    await key('k', 75);
    assert.deepEqual(await inPage('seen'), []);
    await run('ghosttiesPoint.end()');
    await clickOn('h1');
    assert.deepEqual(await inPage('seen'), ['pointerdown', 'click'], 'and has its clicks back after');
  },

  async 'record: the page works, what is done is written down, then it is sent'() {
    await open();
    await clickOn('.save');
    const heard = [];
    const listen = async () => { for (;;) { const m = await run('ghosttiesPoint.next()'); heard.push(m); if (['send', 'close'].includes(m.type)) return m; } };
    const last = listen();
    await press('Record');
    await shoot('5-recording');
    await inPage('(() => { const i = document.createElement("input"); i.type = "password"; i.className = "secret"; i.setAttribute("aria-label", "Password"); document.querySelector(".body").replaceWith(i); const e = document.createElement("div"); e.contentEditable = "true"; e.className = "edit"; e.textContent = "private words"; i.after(e); })()');
    await clickOn('.save');
    assert.deepEqual(await inPage('seen'), ['pointerdown', 'click'], 'the page gets its clicks');
    await clickOn('.secret');
    await type('hunter2');
    await key('Enter', 13);
    await clickOn('.edit');
    await type('more');
    await cdp('Input.dispatchMouseEvent', { type: 'mouseWheel', x: 100, y: 200, deltaX: 0, deltaY: 10 });
    await inPage('scrollTo(0, 0); history.pushState({}, "", "/trails/other")');
    await wait(1100);
    const stop = (await drawn((n) => n.tag === 'button' && n.words.startsWith('Stop 0:0'))).filter((n) => n.box);
    assert.equal(stop.length, 1);
    await press(stop[0].words);
    const moments = heard.filter((m) => m.type === 'moment');
    const told = ({ did, tag, text, selector, key, path }) => [did, ...(tag ? [tag, text || selector] : []), key, path].filter(Boolean).join(' ');
    assert.deepEqual(moments.map(told), [
      'tap button Save offline', 'tap input Password', 'type input Password', 'press Enter', 'tap div div.edit', 'type div div.edit', 'scroll', 'go /trails/other',
    ]);
    assert.ok(!JSON.stringify(heard).match(/hunter|private words/), 'nothing typed is passed on');
    assert.ok(moments.every((m) => m.at >= 0 && m.at <= 5));
    assert.deepEqual(heard.slice(0, 2).map((m) => m.type), ['items', 'record']);
    await type('The save button flashes.');
    await shoot('6-recorded');
    await press('Send 1 + clip ⏎');
    const sent = await last;
    assert.equal(sent.clip.note, 'The save button flashes.');
    assert.ok(sent.clip.seconds >= 1);
    assert.equal(sent.items.length, 1);
  },

  async 'a recording goes on at the next page with what was picked'() {
    await open({ elapsed: 12.4, kept: [{ tag: 'h1', text: 'Ridge loop', selector: 'h1', note: '', edits: [] }] });
    const { at, ...moment } = await sending(run('ghosttiesPoint.next()'));
    assert.ok(at >= 12.4 && at < 12.6);
    assert.deepEqual({ type: moment.type, at: 12.4, did: moment.did, path: moment.path }, { type: 'moment', at: 12.4, did: 'go', path: '/trails/ridge-loop' });
    await press('Stop 0:12');
    assert.deepEqual(await sending(run('ghosttiesPoint.next()')), { type: 'cut', seconds: 12 });
    await key('Escape', 27);
    await clickOn('.save');
    assert.equal((await classed('pin'))[0].words, '2');
    await press('Send 2 + clip ⏎');
    assert.deepEqual((await sending(run('ghosttiesPoint.next()'))).items.map((i) => i.tag), ['h1', 'button']);
  },

  async 'a clip can be sent on its own, or dropped'() {
    await open();
    await press('Record');
    await press('Stop 0:00');
    await press('Remove');
    assert.equal((await classed('card')).length, 0);
    const types = [];
    for (let i = 0; i < 3; i++) types.push((await run('ghosttiesPoint.next()')).type);
    assert.deepEqual(types, ['record', 'cut', 'drop']);
    await press('Record');
    await press('Stop 0:00');
    await press('Send clip ⏎');
  },

  async 'a finished clip and notes from another page are still there'() {
    const kept = [{ tag: 'h1', text: 'Home', selector: '#gone', page: `${origin}/`, note: 'Smaller', edits: [] }];
    await open({ kept, clip: { seconds: 7, note: 'It flashes' } });
    await press('Send 1 + clip ⏎');
    const sent = await sending(run('ghosttiesPoint.next()'));
    assert.deepEqual(sent.clip, { seconds: 7, note: 'It flashes' });
    assert.equal(sent.items[0].note, 'Smaller');
    await run('ghosttiesPoint.sent("No agent is listening")');
    await press('Remove');
    await press('Send clip ⏎');
    assert.deepEqual((await sending(run('ghosttiesPoint.next()'))).items, []);
  },

  async 'a page cannot pick, write or send'() {
    await open();
    await clickOn('h1');
    await inPage(`(() => {
      const host = document.querySelector('[data-ghostties]');
      for (const target of [host, window, document]) {
        for (const key of ['Enter', 'Escape']) target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));
        target.dispatchEvent(new MouseEvent('click', { clientX: 60, clientY: 240, bubbles: true }));
      }
    })()`);
    await wait(60);
    assert.equal((await classed('card')).length, 1);
    assert.equal((await classed('pin')).length, 1);
    assert.equal((await run('ghosttiesPoint.next()')).type, 'items');
    const heard = await Promise.race([run('ghosttiesPoint.next()'), wait(200)]);
    assert.equal(heard, undefined);
  },

  async 'a page cannot type in the note or hear what is typed'() {
    await open();
    await inPage('window.attack = true');
    await clickOn('h1');
    await type('mine');
    await key('ArrowLeft', 37);
    await key('Enter', 13);
    assert.equal((await sending(run('ghosttiesPoint.next()'))).items[0].note, 'mine');
    assert.deepEqual(await inPage('heard'), []);
    assert.equal(await inPage('window.length'), 0, 'nor find the frame it is in');
  },

  async 'after a reload, everything picked is back'() {
    const kept = [
      { tag: 'button', text: 'Save offline', selector: 'button.save', page: `${origin}/trails/ridge-loop`, note: 'Rounder', edits: [{ name: 'corners', property: 'border-radius', from: 10, to: 22 }] },
      { tag: 'h1', text: 'Home', selector: 'h1', page: `${origin}/`, note: 'Smaller', edits: [] },
    ];
    await open({ kept });
    assert.equal(await styleOf('.save', 'border-radius'), '22px');
    const [pin] = await classed('pin');
    assert.equal(pin.words, '2', 'after the one from another page');
    await press('2');
    assert.equal((await classed('dial')).find((d) => d.words.startsWith('Corners')).words, 'Corners22');
    await press('Send 2 ⏎');
    const { items } = await sending(run('ghosttiesPoint.next()'));
    assert.deepEqual(items.map((i) => [i.text, i.note]), [['Home', 'Smaller'], ['Save offline', 'Rounder']]);
  },

  async 'the page keeps its own changes to a turned element'() {
    await open();
    await clickOn('.save');
    await turn('Corners', 0.9);
    await inPage('document.querySelector(".save").style.transform = "translateX(3px)"');
    await turn('Corners', 0.5);
    await run('ghosttiesPoint.end()');
    assert.match(await inPage('document.querySelector(".save").getAttribute("style")'), /^opacity: 0.99; transform: translateX\(3px\);?$/);
  },

  async 'a pin does not jump to another page’s element'() {
    await open();
    await clickOn('h1');
    await turn('Size', 0.9);
    await inPage('(() => { history.pushState({}, "", "/trails/other"); const h = document.createElement("h1"); h.textContent = "Other trail"; document.querySelector("h1").replaceWith(h); })()');
    await wait(100);
    assert.equal(await styleOf('h1', 'font-size'), '24px');
    assert.equal((await classed('pin')).length, 0);
  },

  async 'things in a modal dialog can be picked'() {
    await open();
    await inPage('(() => { const d = document.createElement("dialog"); const b = document.createElement("button"); b.className = "sure"; b.textContent = "Sure 👩‍🚀"; b.onclick = () => seen.push("pressed"); d.append(b); document.body.append(d); d.showModal(); })()');
    await wait(100);
    await clickOn('.sure');
    assert.deepEqual(await inPage('seen'), []);
    const next = run('ghosttiesPoint.next()');
    await key('Enter', 13);
    assert.equal((await sending(next)).items[0].text, 'Sure 👩‍🚀');
  },

  async 'Enter twice sends once'() {
    await open();
    await clickOn('h1');
    await key('Enter', 13);
    await key('Enter', 13);
    assert.equal((await sending(run('ghosttiesPoint.next()'))).type, 'send');
    await run('ghosttiesPoint.sent(null)');
    await key('Enter', 13);
    assert.deepEqual(await run('ghosttiesPoint.next()'), { type: 'close' });
  },

  async 'names written by people stay in the path, generated ones don’t'() {
    for (const [name, kept] of Object.entries({
      card__title: true, col12: true, cardV2: true, heroTitle2: true, 'text-gray-500': true, 'btn-primary': true,
      'css-1x2y3z': false, 'sc-a1b2': false, x1n2onr6: false, Button_save__x7Kd2: false,
    })) {
      await open();
      await inPage(`document.querySelector('.save').className = ${JSON.stringify(name)}`);
      await clickOn('.ask button');
      const next = run('ghosttiesPoint.next()');
      await key('Enter', 13);
      assert.equal((await sending(next)).items[0].selector.includes(name), kept, name);
    }
  },

  async 'escape puts the card away, then stops'() {
    await open();
    await clickOn('h1');
    assert.equal((await classed('card')).length, 1);
    await key('Escape', 27);
    assert.equal((await classed('card')).length, 0);
    assert.equal((await classed('pin')).length, 1, 'the pin stays');
    const next = run('ghosttiesPoint.next()');
    await key('Escape', 27);
    assert.deepEqual(await sending(next), { type: 'close' });
  },

  async 'double-click puts a dial back, and Remove puts back the element'() {
    await open();
    await clickOn('.ask b');
    await clickOn('.save');
    await turn('Corners', 0.9);
    const row = (await classed('dial')).find((d) => d.words.startsWith('Corners')).box;
    await click(row.left + 200, (row.top + row.bottom) / 2, 2);
    assert.equal(await styleOf('.save', 'border-radius'), '10px');
    await turn('Text', 0.9);
    await press('Remove');
    assert.equal(await styleOf('.save', 'font-size'), '14px');
    assert.equal((await classed('pin')).length, 1);
  },

  async 'an element a dev server swaps out keeps its pin and its changes'() {
    await open();
    await clickOn('.save');
    await turn('Corners', 0.9);
    const turned = await styleOf('.save', 'border-radius');
    await inPage('(() => { const old = document.querySelector(".save"); const copy = old.cloneNode(true); copy.setAttribute("style", "opacity: 0.5"); old.replaceWith(copy); })()');
    await wait(100);
    assert.equal(await styleOf('.save', 'border-radius'), turned);
    await run('ghosttiesPoint.end()');
    assert.match(await inPage('document.querySelector(".save").getAttribute("style")'), /^opacity: 0.5;?$/);
  },

  async 'the wheel still scrolls what is under the pointer'() {
    await open({}, [342, 900]);
    const [x, y] = await center('.list');
    await mouse('mouseMoved', x, y, { button: 'none' });
    await mouse('mouseWheel', x, y, { button: 'none', deltaX: 0, deltaY: 80 });
    await wait(150);
    assert.ok(await inPage('document.querySelector(".list").scrollTop') > 0);
  },

  async 'the card stays off what was picked'() {
    // At 400 high there is no room for both, only for the card.
    for (const size of [[342, 560], [342, 400], [900, 620]]) {
      for (const selector of ['nav a', '.save', '.body']) {
        await open({}, size);
        await clickOn(selector);
        const card = (await classed('card'))[0].box;
        assert.ok(card.left >= 0 && card.top >= 0 && card.right <= size[0] && card.bottom <= size[1], `${selector} at ${size}: the card is on screen`);
        if (size[1] === 400) continue;
        const box = await inPage(`(({ left, top, right, bottom }) => ({ left, top, right, bottom }))(document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect())`);
        const clear = card.top >= box.bottom || card.bottom <= box.top || card.left >= box.right || card.right <= box.left;
        assert.ok(clear, `${selector} at ${size}: ${JSON.stringify({ card, box })}`);
      }
    }
  },

  async 'a page that leaves drops the call'() {
    await open();
    const next = run('ghosttiesPoint.next()').then(() => 'answered', () => 'dropped');
    await cdp('Page.reload');
    assert.equal(await Promise.race([next, wait(5000).then(() => 'nothing')]), 'dropped');
  },

  async 'dark, wide, copying'() {
    await open({ dark: true, copies: true }, [900, 620]);
    await clickOn('.save');
    await turn('Corners', 0.6);
    await shoot('4-dark-wide');
    assert.ok((await drawn((n) => n.words === 'Copy 1' && n.tag === 'button')).length);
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
