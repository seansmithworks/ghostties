// Point at things on a page, turn their dials, leave a note, record what
// happens, send it all to the agent. `BrowserPointSession` runs this in a world of its own on the
// page: it shares the page's elements but none of its scripts, so a page can
// neither read what is written here nor send anything in the user's name.
//
// Everything drawn lives in one closed shadow root on top of the page, and
// what is typed in goes in a frame inside it: a page hears every key in its
// own window and can type into its own document, but neither in a frame it
// can't reach. The page itself is only touched by a dial, and gets every
// value back when pointing ends. No innerHTML and no <style>: pages may
// forbid both.
(() => {
  if (globalThis.ghosttiesPoint) return;

  // MARK: Dials

  // What can be turned on each kind of element: name, CSS property, lowest,
  // highest, step. The range stretches to hold the page's own value.
  const DIALS = {
    control: [['Text', 'font-size', 12, 24], ['Padding', 'padding-block', 4, 20], ['Corners', 'border-radius', 0, 26]],
    heading: [['Size', 'font-size', 16, 34], ['Weight', 'font-weight', 300, 900, 100]],
    text: [['Size', 'font-size', 11, 20]],
    media: [['Height', 'height', 36, 96], ['Corners', 'border-radius', 0, 28]],
    box: [['Padding', 'padding', 6, 26], ['Corners', 'border-radius', 0, 28]],
  };
  // What each of those really sets, so a page's own value for one part of it
  // can be put back on its own.
  const PARTS = {
    'padding-block': ['padding-top', 'padding-bottom'],
    padding: ['padding-top', 'padding-right', 'padding-bottom', 'padding-left'],
    'border-radius': ['border-top-left-radius', 'border-top-right-radius', 'border-bottom-right-radius', 'border-bottom-left-radius'],
  };
  const CONTROLS = 'button,select,textarea,summary,input:not([type=hidden]),[role=button],[role=tab],[role=switch]';

  const isControl = (el) => {
    if (el.matches(CONTROLS)) return true;
    // A link dressed as a button is one; a link in a sentence is text.
    return el.matches('a[href]') && getComputedStyle(el).display !== 'inline';
  };
  const hasOwnText = (el) => [...el.childNodes].some((n) => n.nodeType === Node.TEXT_NODE && n.data.trim());
  const kindOf = (el) => {
    if (el.matches('img,video,canvas,svg,picture,iframe')) return 'media';
    if (isControl(el)) return 'control';
    if (el.matches('h1,h2,h3,h4,h5,h6,[role=heading]')) return 'heading';
    return hasOwnText(el) ? 'text' : 'box';
  };

  // The value the page gives `property` now, as a number, or null when it
  // isn't one number a dial can turn (a percentage, `auto`).
  const pageValue = (el, property) => {
    const style = getComputedStyle(el);
    const raw = style.getPropertyValue(PARTS[property]?.[0] ?? property).split(' ')[0];
    if (!/^[\d.]+(px)?$/.test(raw)) return null;
    let value = Math.round(parseFloat(raw));
    if (property === 'border-radius') {
      // A pill says 9999px; past half the height nothing changes.
      const box = el.getBoundingClientRect();
      value = Math.min(value, Math.round(Math.min(box.width, box.height) / 2));
    }
    return value;
  };

  const dialsFor = (el) => DIALS[kindOf(el)].flatMap(([name, property, low, high, step = 1]) => {
    if (property === 'padding') {
      // Four equal sides turn together; uneven ones keep their sides.
      const s = getComputedStyle(el);
      if (new Set([s.paddingTop, s.paddingRight, s.paddingBottom, s.paddingLeft]).size > 1) property = 'padding-block';
    }
    const from = pageValue(el, property);
    if (from === null) return [];
    return [{ name, property, step, from, to: from, low: Math.min(low, from), high: Math.max(high, from < high ? high : from * 2) }];
  });

  // MARK: Naming an element

  const clip = (text, max) => {
    // By code point, so an emoji is never cut in half.
    const flat = [...(text ?? '').toWellFormed().replace(/\s+/g, ' ').trim()];
    return flat.length > max ? `${flat.slice(0, max - 1).join('').trimEnd()}…` : flat.join('');
  };
  const textOf = (el) => clip(
    el.getAttribute('aria-label') || el.getAttribute('alt') || (el.matches('input,textarea') ? el.placeholder || el.name : '')
      // Never what the user is typing.
      || (el.isContentEditable || el.matches('input,textarea') ? '' : el.innerText) || '',
    40,
  );

  // The shortest path that finds this element and nothing else, for the
  // agent to search the code by. Generated ids and class names (css modules,
  // styled-components) are left out: they aren't in the source.
  const generated = (name) => /^(css|sc|emotion|jsx|svelte)-\w*\d|^:|\d{4}|__(?=\w*\d)\w{5,}$/.test(name)
    || /^[a-z]*\d+[a-z]+\d\w*$/i.test(name);
  const segment = (el) => {
    const tag = el.localName;
    // Not `el.id`: in a form, that can be a field named "id".
    const id = el.getAttribute('id');
    if (id && !generated(id)) return `#${CSS.escape(id)}`;
    const names = [...el.classList].filter((c) => !generated(c)).slice(0, 2).map((c) => `.${CSS.escape(c)}`).join('');
    return tag + names;
  };
  const selectorFor = (el) => {
    const root = el.getRootNode();
    const unique = (s) => { try { return root.querySelectorAll(s).length === 1; } catch { return false; } };
    let path = '';
    for (let node = el; node instanceof Element && node !== document.documentElement; node = node.parentElement) {
      let part = segment(node);
      let full = path ? `${part} > ${path}` : part;
      if (unique(full)) return full;
      const twins = [...(node.parentElement?.children ?? [])].filter((c) => c.localName === node.localName);
      if (twins.length > 1) {
        part += `:nth-of-type(${twins.indexOf(node) + 1})`;
        full = path ? `${part} > ${path}` : part;
        if (unique(full)) return full;
      }
      path = full;
    }
    return path;
  };

  // MARK: Drawing

  const el = (tag, attributes = {}, ...children) => {
    const node = document.createElement(tag);
    for (const [name, value] of Object.entries(attributes)) node.setAttribute(name, value);
    node.append(...children);
    return node;
  };

  const CSS_TEXT = `
    :host, :root { color-scheme: light; --lift: #fff; --hair: rgba(0,0,0,.10); --wash: rgba(0,0,0,.06); --fill: rgba(0,0,0,.10);
      --ink: #1a1a1a; --mute: #5e5e5e; --solid: #000; --solid-ink: #fff; --pick: #5b8def; --pick-ink: #071a3d; --alert: #b3261e; }
    :host([data-dark]), :root[data-dark] { color-scheme: dark; --lift: #292929; --hair: rgba(255,255,255,.12); --wash: rgba(255,255,255,.08);
      --fill: rgba(255,255,255,.12); --ink: #f0efed; --mute: #a6a6a6; --solid: #fff; --solid-ink: #000; --alert: #ff9a8f; }
    * { box-sizing: border-box; }
    [hidden] { display: none !important; }
    .shield { position: fixed; inset: 0; pointer-events: auto; cursor: crosshair; }
    .hover, .ring { position: fixed; pointer-events: none; border-radius: 3px; }
    .hover { background: color-mix(in srgb, var(--pick) 14%, transparent); outline: 1px solid var(--pick); }
    .ring { outline: 2px solid var(--pick); outline-offset: 3px; }
    .pin { position: fixed; width: 22px; height: 22px; margin: 0; padding: 0; border: 0; border-radius: 11px; background: #000; color: #fff;
      box-shadow: 0 0 0 2px #fff; font: 600 12px/22px -apple-system, system-ui, sans-serif; text-align: center; pointer-events: auto; cursor: pointer; }
    .pin[aria-current=true] { background: var(--pick); color: var(--pick-ink); }
    .bar, .card { position: fixed; pointer-events: auto; background: var(--lift);
      box-shadow: 0 0 0 1px var(--hair), 0 2px 5px rgba(0,0,0,.08), 0 14px 30px rgba(0,0,0,.18); }
    .bar, .inside { color: var(--ink); font: 14px/20px -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased; }
    .bar { left: 50%; bottom: 16px; transform: translateX(-50%); display: flex; flex-wrap: wrap; align-items: center; gap: 8px;
      width: max-content; max-width: calc(100vw - 16px); padding: 6px 6px 6px 14px; border-radius: 12px; }
    .bar.live { padding: 6px; }
    .card { width: min(360px, calc(100vw - 16px)); max-height: calc(100vh - 16px); border: 0; border-radius: 12px; }
    body:has(> .inside) { margin: 0; background: var(--lift); }
    .inside { display: grid; gap: 8px; padding: 12px; }
    .head { display: flex; align-items: center; gap: 8px; min-height: 24px; font-weight: 600; }
    .number { flex: none; width: 22px; height: 22px; border-radius: 11px; background: var(--pick); color: var(--pick-ink); font: 600 12px/22px -apple-system, system-ui, sans-serif; text-align: center; }
    .name { flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .dials { display: grid; gap: 1px; border-radius: 8px; overflow: hidden; background: var(--wash); }
    .dial { position: relative; display: flex; justify-content: space-between; align-items: center; height: 36px; padding: 0 12px; font-size: 13px;
      background: linear-gradient(var(--fill), var(--fill)) 0 / var(--at, 50%) 100% no-repeat; }
    .dial output { font: 12px/16px ui-monospace, "SF Mono", Menlo, monospace; }
    .dial input { position: absolute; inset: 0; width: 100%; height: 100%; margin: 0; opacity: 0; cursor: ew-resize; }
    .dial:focus-within, .note:focus { outline: 2px solid var(--pick); outline-offset: -2px; }
    .dial:not(:has(:focus-visible)) { outline: none; }
    .note { width: 100%; height: 36px; margin: 0; border: 0; border-radius: 8px; padding: 0 12px; background: var(--wash); color: var(--ink); font: 14px/20px -apple-system, system-ui, sans-serif; }
    .note::placeholder { color: var(--mute); opacity: 1; }
    .foot { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
    .said, .about { font-size: 12px; line-height: 16px; }
    .said { color: var(--alert); }
    .said:empty { display: none; }
    .about { color: var(--mute); }
    .record { display: inline-flex; align-items: center; gap: 6px; font-variant-numeric: tabular-nums; }
    .record::before { content: ""; width: 8px; height: 8px; border-radius: 4px; background: #e5484d; }
    .live .record { background: #c62a2f; color: #fff; }
    .live .record::before { background: #fff; border-radius: 2px; }
    .chip { flex: none; height: 24px; margin: 0; padding: 0 8px; border: 0; border-radius: 6px; background: var(--wash); color: var(--ink);
      font: 500 12px/24px -apple-system, system-ui, sans-serif; white-space: nowrap; cursor: pointer; }
    .chip.main { background: var(--solid); color: var(--solid-ink); }
    .chip:focus-visible, .pin:focus-visible { outline: 2px solid var(--pick); outline-offset: 2px; }
    .chip:disabled { opacity: .5; cursor: default; }
  `;

  const LONGEST = 59;
  const clock = (seconds) => `0:${String(Math.floor(seconds)).padStart(2, '0')}`;
  // Keys worth telling the agent about. What is typed stays the user's.
  const KEYS = new Set(['Enter', 'Escape', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight']);

  // MARK: One go at a page

  class Pointing {
    items = [];
    selected = null;
    waiting = null;
    messages = [];
    sending = false;

    // `kept`, `clip`: what was picked and recorded before the page reloaded.
    // `elapsed`: how long a recording has been running, if one is.
    constructor({ dark = false, copies = false, kept = [], clip = null, elapsed = null } = {}) {
      this.copies = copies;
      this.dark = dark;
      this.kept = kept;
      this.clip = clip && { ...clip, dials: [] };
      // A plain div: a page can define an element of any other name, and
      // would be handed the closed root of one it made.
      this.host = document.createElement('div');
      this.host.dataset.ghostties = 'point';
      const place = { all: 'initial', position: 'fixed', inset: '0', 'z-index': '2147483647', 'pointer-events': 'none', overflow: 'visible', background: 'transparent' };
      for (const [name, value] of Object.entries(place)) this.host.style.setProperty(name, value, 'important');
      this.host.toggleAttribute('data-dark', dark);
      this.root = this.host.attachShadow({ mode: 'closed' });
      this.shield = el('div', { class: 'shield' });
      this.hover = el('div', { class: 'hover', hidden: '' });
      this.ring = el('div', { class: 'ring', hidden: '' });
      this.pins = el('div');
      this.hint = el('span', { role: 'status' });
      this.forget = el('button', { class: 'chip', type: 'button' }, 'Remove');
      this.recordHere = el('button', { class: 'chip record', type: 'button' });
      this.sendHere = el('button', { class: 'chip main', type: 'button' });
      this.bar = el('div', { class: 'bar' }, this.hint, this.forget, this.recordHere, this.sendHere);
      this.number = el('span', { class: 'number' });
      this.name = el('span', { class: 'name' });
      this.remove = el('button', { class: 'chip', type: 'button' }, 'Remove');
      this.dials = el('div', { class: 'dials' });
      this.note = el('input', { class: 'note', maxlength: '280', autocomplete: 'off', placeholder: 'Add a note', 'aria-label': 'Note for the agent' });
      this.said = el('span', { class: 'said', role: 'status' });
      this.about = el('span', { class: 'about' }, 'Its pictures show whatever was on the page.');
      this.record = el('button', { class: 'chip record', type: 'button' });
      this.send = el('button', { class: 'chip main', type: 'button' });
      this.inside = el('div', { class: 'inside' },
        el('div', { class: 'head' }, this.number, this.name, this.remove),
        this.dials, this.note, this.about, this.said, el('div', { class: 'foot' }, this.record, this.send));
      this.card = el('iframe', { class: 'card', title: 'What to change', hidden: '' });
      this.root.append(this.shield, this.hover, this.ring, this.pins, this.bar, this.card);

      this.dress(this.root, window);
      this.attach();
      this.listen();
      this.settle();
      this.label();
      this.follow();
      if (elapsed !== null) this.film(elapsed);
    }

    // On top of everything. An open modal dialog makes all outside it dead
    // to clicks, so then it goes inside.
    home() { return [...document.querySelectorAll('dialog:modal')].at(-1) ?? document.documentElement; }

    attach() {
      this.home().append(this.host);
      this.host.popover = 'manual';
      this.host.showPopover();
      // A frame starts over whenever it is moved. What was in it is ours to
      // put back.
      const { contentWindow: frame, contentDocument: page } = this.card;
      this.dress(page, frame);
      page.documentElement.toggleAttribute('data-dark', this.dark);
      page.body.append(this.inside);
      this.hear(frame);
    }

    // The card's own events, heard on its frame: what is in it can lose its
    // listeners along with the frame it was in.
    hear(frame) {
      this.on(frame, 'click', ({ target }) => {
        if (target === this.remove) this.drop(this.selected);
        if (target === this.send) this.submit();
        if (target === this.record) {
          if (this.clip && this.selected !== this.clip) this.select(this.clip); else this.startClip();
        }
      });
      this.on(frame, 'input', ({ target }) => {
        if (target !== this.note) return this.turn(+target.dataset.index, +target.value);
        this.selected.note = this.note.value;
        if (this.selected === this.clip) this.post({ type: 'say', note: this.clip.note.toWellFormed() }); else this.save();
      });
      this.on(frame, 'dblclick', ({ target }) => {
        const index = target.dataset?.index;
        if (index !== undefined) this.turn(+index, this.selected.dials[+index].from);
      });
      this.on(frame, 'keydown', (e) => {
        if (e.key !== 'Enter' || e.target !== this.note || e.isComposing || e.repeat) return this.escape(e);
        e.preventDefault();
        this.submit();
      });
    }

    // A stylesheet belongs to the document it was made in.
    dress(root, { CSSStyleSheet: Sheet }) {
      const sheet = new Sheet();
      sheet.replaceSync(CSS_TEXT);
      root.adoptedStyleSheets = [sheet];
    }

    // Only what the user really did counts: a page can make up events, on
    // the window and on anything it finds.
    on(node, type, act, options) {
      node.addEventListener(type, (e) => { if (e.isTrusted) act(e); }, options);
    }

    listen() {
      this.on(this.shield, 'pointermove', (e) => { this.under = this.elementAt(e.clientX, e.clientY); });
      this.on(this.shield, 'pointerleave', () => { this.under = null; });
      this.on(this.shield, 'click', (e) => {
        const target = this.elementAt(e.clientX, e.clientY);
        if (target) this.pick(target);
      });
      // The shield takes the wheel from whatever scrolls under it; the page
      // itself still scrolls on its own.
      this.on(this.shield, 'wheel', (e) => {
        for (let node = this.elementAt(e.clientX, e.clientY, false); node && node !== document.body && node !== document.documentElement; node = node.parentElement) {
          const style = getComputedStyle(node);
          const turns = (overflow, delta, at, room) => delta && /auto|scroll/.test(overflow) && (delta < 0 ? at > 0 : at < room - 1);
          if (turns(style.overflowY, e.deltaY, node.scrollTop, node.scrollHeight - node.clientHeight)
            || turns(style.overflowX, e.deltaX, node.scrollLeft, node.scrollWidth - node.clientWidth)) {
            e.preventDefault();
            node.scrollBy(e.deltaX, e.deltaY);
            return;
          }
        }
      }, { passive: false });

      this.on(this.sendHere, 'click', () => this.submit());
      this.on(this.forget, 'click', () => {
        this.kept = [];
        this.save();
        this.select(null);
      });
      this.on(this.recordHere, 'click', () => (this.filming ? this.cut() : this.startClip()));

      // A click on a pin is not the page's business.
      for (const type of ['keydown', 'keyup', 'click', 'pointerdown', 'pointerup', 'mousedown', 'mouseup']) {
        this.host.addEventListener(type, (e) => e.stopPropagation());
      }
      this.onKey = (e) => { if (e.isTrusted) this.escape(e); };
      addEventListener('keydown', this.onKey, true);
    }

    // First puts the card away (its pins stay), then stops pointing.
    escape(e) {
      // The page has its keys back while it is being recorded.
      if (e.key !== 'Escape' || e.isComposing || e.repeat || this.filming) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      if (this.selected) this.select(null); else this.post({ type: 'close' });
    }

    // The element a click at a point means: the one drawn there, through any
    // open shadow root, or the button around it when it is part of one.
    elementAt(x, y, whole = true) {
      let found = document.elementsFromPoint(x, y).find((node) => node !== this.host);
      while (found?.shadowRoot) {
        const inner = found.shadowRoot.elementsFromPoint(x, y)[0];
        if (!inner || inner === found || inner === this.host) break;
        found = inner;
      }
      if (!found || !whole) return found ?? null;
      return this.whole(found);
    }

    whole(found) {
      found = found.closest('svg') ?? found;
      for (let node = found; node; node = node.parentElement) if (isControl(node)) return node;
      return found === document.documentElement ? document.body : found;
    }

    // MARK: Items

    pick(target) {
      let item = this.items.find((i) => i.el === target);
      if (!item) {
        item = { el: target, tag: target.localName, text: textOf(target), selector: selectorFor(target), dials: dialsFor(target), note: '', at: location.href, was: new Map() };
        this.items.push(item);
        this.save();
      }
      this.select(item);
    }

    select(item) {
      this.selected = item;
      this.say('');
      this.card.hidden = !item;
      this.pins.replaceChildren(...this.items.map((each, index) => {
        const number = this.kept.length + index + 1;
        const pin = el('button', { class: 'pin', type: 'button', 'aria-label': `${number}, ${this.title(each)}`, 'aria-current': String(each === item) }, String(number));
        this.on(pin, 'click', () => this.select(each));
        each.pin = pin;
        return pin;
      }));
      this.label();
      if (item) {
        this.number.textContent = item === this.clip ? '▶' : this.kept.length + this.items.indexOf(item) + 1;
        this.name.textContent = this.title(item);
        this.dials.replaceChildren(...item.dials.map((dial, index) => {
          const input = el('input', { type: 'range', min: dial.low, max: dial.high, step: dial.step, 'data-index': index, 'aria-label': dial.name });
          input.value = dial.to;
          return el('label', { class: 'dial' }, el('span', {}, dial.name), el('output'), input);
        }));
        this.dials.hidden = !item.dials.length;
        this.about.hidden = item !== this.clip;
        item.dials.forEach((_, index) => this.show(index));
        this.note.value = item.note;
      }
      this.draw();
      if (item) {
        this.fit();
        this.dock(item);
        // Say it straight after pointing at it.
        this.note.focus({ preventScroll: true });
      }
    }

    title(item) {
      if (item === this.clip) return `Clip ${clock(item.seconds)}`;
      return item.text ? `${item.tag} “${item.text}”` : item.selector;
    }

    label() {
      const count = this.kept.length + this.items.length;
      const what = [count || '', this.clip && 'clip'].filter(Boolean).join(' + ');
      this.send.textContent = this.sendHere.textContent = this.copies ? `Copy ${what}` : `Send ${what} ⏎`;
      this.record.textContent = !this.clip ? 'Record' : this.selected === this.clip ? 'Record again' : `Clip ${clock(this.clip.seconds)}`;
      this.recordHere.textContent = this.filming ? `Stop ${clock(this.seconds())}` : this.clip ? 'Record again' : 'Record';
      this.hint.textContent = this.items.length ? 'Click another'
        : this.kept.length ? `${this.kept.length} from another page` : 'Click anything on the page';
      this.bar.hidden = Boolean(this.selected);
      this.bar.classList.toggle('live', Boolean(this.filming));
      this.hint.hidden = Boolean(this.filming);
      this.forget.hidden = Boolean(this.filming) || Boolean(this.items.length) || !this.kept.length;
      this.sendHere.hidden = Boolean(this.filming) || !what;
    }

    drop(item) {
      if (item === this.clip) {
        this.clip = null;
        this.post({ type: 'drop' });
        this.select(this.items.at(-1) ?? null);
        return;
      }
      this.restore(item);
      this.items = this.items.filter((each) => each !== item);
      this.save();
      this.select(this.items.at(-1) ?? null);
    }

    turn(index, value) {
      const item = this.selected;
      item.dials[index].to = value;
      this.apply(item);
      this.show(index);
      this.draw();
      this.save();
    }

    show(index) {
      const dial = this.selected.dials[index];
      const row = this.dials.children[index];
      row.style.setProperty('--at', `${((dial.to - dial.low) / (dial.high - dial.low || 1)) * 100}%`);
      row.querySelector('output').textContent = dial.to;
      row.querySelector('input').value = dial.to;
    }

    // Puts an item's dials on its element, over the page's own values.
    apply(item) {
      this.restore(item);
      const { style } = item.el;
      for (const { property, from, to } of item.dials) {
        if (from === to) continue;
        for (const part of PARTS[property] ?? [property]) {
          item.was.set(part, [style.getPropertyValue(part), style.getPropertyPriority(part)]);
          style.setProperty(part, property === 'font-weight' ? String(to) : `${to}px`, 'important');
        }
      }
    }

    // Gives back only what was turned: the page may have changed the rest of
    // the element's style meanwhile.
    restore({ el: target, was }) {
      for (const [part, [value, priority]] of was) {
        if (value) target.style.setProperty(part, value, priority); else target.style.removeProperty(part);
      }
      if (was.size && target.getAttribute('style') === '') target.removeAttribute('style');
      was.clear();
    }

    // MARK: Following the page

    // Pages move under the pins: they scroll, load, animate, and a dev
    // server swaps elements out.
    follow() {
      const frame = () => {
        if (this.ended) return;
        if (this.host.parentNode !== this.home()) this.attach();
        // Twice a second: looking is not free on a big page.
        if (performance.now() - this.looked > 500) this.settle();
        this.draw();
        requestAnimationFrame(frame);
      };
      requestAnimationFrame(frame);
    }

    // Finds again what the page has replaced, and what was picked before it
    // reloaded.
    settle() {
      this.looked = performance.now();
      for (const item of this.items) {
        if (item.el.isConnected) continue;
        const again = this.successor(item);
        if (!again) continue;
        item.el = again;
        item.was = new Map();
        this.apply(item);
      }
      const found = this.kept.filter((old) => {
        const target = this.successor({ ...old, at: old.page });
        if (!target || this.items.some((item) => item.el === target)) return false;
        const dials = dialsFor(target);
        for (const { property, to } of old.edits) {
          const dial = dials.find((each) => each.property === property);
          if (dial) dial.to = to;
        }
        const item = { el: target, tag: old.tag, text: old.text, selector: old.selector, dials, note: old.note, at: old.page, was: new Map() };
        this.items.push(item);
        this.apply(item);
        return true;
      });
      if (!found.length) return;
      this.kept = this.kept.filter((old) => !found.includes(old));
      this.select(this.selected);
    }

    // The element that took a removed one's place: the only one the selector
    // finds, on the same page, saying the same thing.
    successor({ selector, tag, text, at }) {
      if (at !== location.href) return null;
      let found = [];
      try { found = document.querySelectorAll(selector); } catch { /* it was in a shadow root */ }
      return found.length === 1 && found[0].localName === tag && textOf(found[0]) === text ? found[0] : null;
    }

    draw() {
      const put = (node, box) => {
        const at = `${box.left}px,${box.top}px,${box.width}px,${box.height}px`;
        if (node.at === at) return;
        node.at = at;
        Object.assign(node.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
      };
      const hovered = !this.filming && this.under?.isConnected && this.under !== this.selected?.el ? this.under : null;
      this.hover.hidden = !hovered;
      if (hovered) put(this.hover, hovered.getBoundingClientRect());

      const ringed = this.selected?.el?.isConnected ? this.selected.el : null;
      this.ring.hidden = !ringed;
      if (ringed) put(this.ring, ringed.getBoundingClientRect());

      for (const { el: target, pin } of this.items) {
        pin.hidden = !target.isConnected || Boolean(this.filming);
        if (pin.hidden) continue;
        const box = target.getBoundingClientRect();
        // On the corner, and never off the side of the page.
        const left = Math.min(Math.max(box.right - 13, 2), innerWidth - 24);
        put(pin, { left, top: Math.max(box.top - 11, box.top < 0 ? box.top - 11 : 2), width: 22, height: 22 });
      }
    }

    // The frame is as tall as what is in it.
    fit() { this.card.style.height = `${this.inside.offsetHeight}px`; }

    // The card sits at the bottom, or wherever it doesn't cover what was
    // picked. Placed once per pick: it never moves under a turning dial.
    dock({ el: target }) {
      const box = target?.getBoundingClientRect() ?? new DOMRect();
      const { offsetWidth: width, offsetHeight: height } = this.card;
      const edge = 8;
      const far = [Math.max(innerWidth - width - edge, 0), Math.max(innerHeight - height - edge, 0)];
      const spots = [[far[0], far[1]], [edge, far[1]], [far[0], edge], [edge, edge]];
      const covers = ([left, top]) => Math.max(0, Math.min(left + width, box.right + 5) - Math.max(left, box.left - 5))
        * Math.max(0, Math.min(top + height, box.bottom + 5) - Math.max(top, box.top - 5));
      const [left, top] = spots.reduce((best, spot) => (covers(spot) < covers(best) ? spot : best));
      // Held by its bottom when it is down there, so a longer message grows
      // it upward and not off the page.
      const down = top === far[1];
      Object.assign(this.card.style, { left: `${left}px`, top: down ? 'auto' : `${top}px`, bottom: down ? `${edge}px` : 'auto' });
    }

    // MARK: Recording

    seconds() { return Math.min(LONGEST, this.filming.before + (performance.now() - this.filming.since) / 1000); }

    startClip() {
      if (this.sending) return;
      this.clip = null;
      this.post({ type: 'record' });
      this.film(0);
    }

    // Steps back so the page works as it always does, and writes down what
    // the user does to it. Ghostties takes the pictures.
    film(before) {
      this.filming = { since: performance.now(), before, last: '', href: location.href, seen: location.href };
      this.under = null;
      this.select(null);
      this.shield.style.pointerEvents = 'none';
      this.recordHere.focus({ preventScroll: true });
      const quit = this.filming.quit = new AbortController();
      const hear = (type, act) => addEventListener(type, (e) => {
        if (e.isTrusted && !e.composedPath().includes(this.host)) act(e);
      }, { capture: true, passive: true, signal: quit.signal });
      const named = (e) => {
        const target = e.composedPath()[0];
        const whole = target instanceof Element ? this.whole(target) : document.body;
        return { tag: whole.localName, text: textOf(whole), selector: selectorFor(whole) };
      };
      hear('pointerdown', (e) => this.moment('tap', named(e)));
      hear('input', (e) => this.moment('type', named(e)));
      // Not `scroll`: pages scroll themselves.
      hear('wheel', () => this.moment('scroll'));
      hear('keydown', (e) => { if (KEYS.has(e.key) && !e.repeat) this.moment('press', { key: e.key }); });
      const film = this.filming;
      film.tick = setInterval(() => {
        // Once it has stayed there for two looks: some pages rewrite their
        // address as they go.
        if (location.href !== film.href && location.href === film.seen) {
          film.href = location.href;
          this.moment('go', { path: location.pathname });
        }
        film.seen = location.href;
        if (this.seconds() >= LONGEST) this.cut(); else this.label();
      }, 250);
      if (before) this.moment('go', { path: location.pathname });
      this.label();
    }

    // The same thing done over and over is one moment.
    moment(did, about = {}) {
      const key = JSON.stringify([did, about]);
      if (this.filming.last === key) return;
      this.filming.last = key;
      this.post({ type: 'moment', at: this.seconds(), did, ...about });
    }

    cut() {
      const seconds = Math.max(1, Math.floor(this.seconds()));
      this.filming.quit.abort();
      clearInterval(this.filming.tick);
      this.filming = null;
      this.shield.style.pointerEvents = '';
      this.clip = { seconds, note: '', dials: [] };
      this.post({ type: 'cut', seconds });
      this.select(this.clip);
    }

    // MARK: Talking to Ghostties

    reported() {
      return [...this.kept, ...this.items.map(({ tag, text, selector, dials, note, at }) => ({
        tag, text, selector, page: at, note: note.toWellFormed().trim(),
        edits: dials.filter((d) => d.from !== d.to).map((d) => ({ name: d.name.toLowerCase(), property: d.property, from: d.from, to: d.to })),
      }))];
    }

    // Ghostties holds on to it, in case the page reloads.
    save() { this.post({ type: 'items', items: this.reported() }); }

    submit() {
      if (this.sending || this.filming || !(this.kept.length || this.items.length || this.clip)) return;
      this.sending = true;
      this.send.disabled = this.sendHere.disabled = true;
      this.say('');
      this.post({
        type: 'send',
        url: location.href,
        width: innerWidth,
        items: this.reported(),
        ...(this.clip && { clip: { seconds: this.clip.seconds, note: this.clip.note.toWellFormed().trim() } }),
      });
    }

    // `problem` is why nothing was sent; without one, it was, and the page
    // goes back to how it really is.
    sent(problem) {
      if (problem) {
        this.sending = false;
        this.send.disabled = this.sendHere.disabled = false;
        this.say(problem);
        return;
      }
      this.send.textContent = this.sendHere.textContent = this.copies ? 'Copied' : 'Sent';
      setTimeout(() => this.post({ type: 'close' }), 700);
    }

    say(text) {
      this.said.textContent = text;
      // Sent from the bar, there is no card up to say it on.
      if (text && !this.selected) this.hint.textContent = text;
      this.fit();
    }

    post(message) {
      if (this.waiting) {
        this.waiting(message);
        this.waiting = null;
        return;
      }
      // Only the latest of these matters.
      if (/items|say/.test(message.type) && this.messages.at(-1)?.type === message.type) this.messages.pop();
      this.messages.push(message);
    }

    next() {
      return new Promise((resolve) => {
        if (this.messages.length) resolve(this.messages.shift()); else this.waiting = resolve;
      });
    }

    end() {
      if (this.ended) return;
      this.ended = true;
      removeEventListener('keydown', this.onKey, true);
      this.filming?.quit.abort();
      clearInterval(this.filming?.tick);
      for (const item of this.items) this.restore(item);
      this.host.remove();
      this.waiting?.({ type: 'close' });
    }
  }

  let current = null;
  globalThis.ghosttiesPoint = {
    start(options) { current?.end(); current = new Pointing(options); },
    // Settles with the next thing to know: `items` (all there is so far),
    // `send`, `close`, or for a recording: `record`, `moment`, `cut`, `say`
    // (its note) or `drop`.
    next: () => current?.next() ?? Promise.resolve({ type: 'close' }),
    sent: (problem) => current?.sent(problem),
    end() { current?.end(); current = null; },
  };
})();
