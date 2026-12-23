// Points at things on a page for the agent: says which element was clicked,
// draws the pins, turns the dials, and while a clip is recorded, says what the
// user does. `PointSession` runs this in a world of
// its own on the page: it shares the page's elements but none of its scripts,
// so a page can neither read what is written here nor answer in its place.
//
// A page can still move, hide or cover what is drawn on it, and take the keys
// from any field on it. So nothing here decides anything: the note, the dials
// and Send are the app's (`PointCard`), and the worst a page can do is spoil
// its own pins.
//
// Everything drawn lives in one closed shadow root on top of the page. The
// page itself is only touched by a dial, and gets every value back when
// pointing ends. No innerHTML and no <style>: pages may forbid both.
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
    const flat = [...text.replace(/\s+/g, ' ').trim()];
    return flat.length > max ? `${flat.slice(0, max - 1).join('').trimEnd()}…` : flat.join('');
  };
  const TYPED_IN = '[contenteditable]:not([contenteditable=false]),textarea';
  const textOf = (el) => clip(
    el.getAttribute('aria-label') || el.getAttribute('alt') || (el.matches('input,textarea') ? el.placeholder || el.name : '')
      // Never what the user typed.
      || (el.isContentEditable || el.matches('input,textarea') || el.querySelector(TYPED_IN) ? '' : el.innerText) || '',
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
    :host { --pick: #5b8def; --pick-ink: #071a3d; }
    [hidden] { display: none !important; }
    .shield { position: fixed; inset: 0; pointer-events: auto; cursor: crosshair; }
    .hover, .ring { position: fixed; pointer-events: none; border-radius: 3px; }
    .hover { background: color-mix(in srgb, var(--pick) 14%, transparent); outline: 1px solid var(--pick); }
    .ring { outline: 2px solid var(--pick); outline-offset: 3px; }
    .pin { position: fixed; width: 22px; height: 22px; margin: 0; padding: 0; border: 0; border-radius: 11px; background: #000; color: #fff;
      box-shadow: 0 0 0 2px #fff; font: 600 12px/22px -apple-system, system-ui, sans-serif; text-align: center; pointer-events: auto; cursor: pointer; }
    .pin[aria-current=true] { background: var(--pick); color: var(--pick-ink); }
    .pin:focus-visible { outline: 2px solid var(--pick); outline-offset: 2px; }
  `;

  // MARK: Turning a dial

  // Not `el.style`: in a form, that can be a field named "style".
  const styleOf = (el) => {
    const { prototype } = [SVGElement, MathMLElement].find((kind) => el instanceof kind) ?? HTMLElement;
    return Object.getOwnPropertyDescriptor(prototype, 'style').get.call(el);
  };

  // An element that was picked, and what it was before its dials turned.
  class Held {
    parts = new Map();

    constructor(el) { this.el = el; }

    // Over the page's own values.
    apply(dials) {
      this.restore();
      const turned = dials.filter(({ from, to }) => from !== to);
      if (!turned.length) return;
      const style = styleOf(this.el);
      this.before = this.el.getAttribute('style');
      for (const { property, to } of turned) {
        for (const part of PARTS[property] ?? [property]) {
          this.parts.set(part, [style.getPropertyValue(part), style.getPropertyPriority(part)]);
          style.setProperty(part, property === 'font-weight' ? String(to) : `${to}px`, 'important');
        }
      }
      this.after = this.el.getAttribute('style');
    }

    // All of it as it was, or if the page has changed the style meanwhile,
    // only what was turned.
    restore() {
      if (!this.parts.size) return;
      const style = styleOf(this.el);
      if (this.el.getAttribute('style') === this.after) {
        style.cssText = this.before ?? '';
      } else {
        for (const [part, [value, priority]] of this.parts) {
          if (value) style.setProperty(part, value, priority); else style.removeProperty(part);
        }
      }
      if (!this.before && this.el.getAttribute('style') === '') this.el.removeAttribute('style');
      this.parts.clear();
    }
  }

  // Keys worth telling the agent about. What is typed stays the user's.
  const KEYS = new Set(['Enter', 'Escape', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight']);

  // MARK: One go at a page

  class Pointing {
    // What the app says is picked, and by id what was found of it here.
    picks = [];
    held = new Map();
    selected = null;
    waiting = null;
    messages = [];

    constructor() {
      // A plain div: a page can define an element of any other name, and
      // would be handed the closed root of one it made.
      this.host = document.createElement('div');
      this.host.dataset.ghostties = 'point';
      const place = { all: 'initial', position: 'fixed', inset: '0', 'z-index': '2147483647', 'pointer-events': 'none', overflow: 'visible', background: 'transparent' };
      for (const [name, value] of Object.entries(place)) this.host.style.setProperty(name, value, 'important');
      this.root = this.host.attachShadow({ mode: 'closed' });
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(CSS_TEXT);
      this.root.adoptedStyleSheets = [sheet];
      this.shield = el('div', { class: 'shield' });
      this.hover = el('div', { class: 'hover', hidden: '' });
      this.ring = el('div', { class: 'ring', hidden: '' });
      this.pins = el('div');
      this.root.append(this.shield, this.hover, this.ring, this.pins);

      this.attach();
      this.listen();
      this.settle();
      this.follow();
    }

    // On top of everything. An open modal dialog makes all outside it dead
    // to clicks, so then it goes inside.
    home() { return [...document.querySelectorAll('dialog:modal')].at(-1) ?? document.documentElement; }

    attach() {
      this.home().append(this.host);
      this.host.popover = 'manual';
      this.host.showPopover();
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

      // A click on a pin is not the page's business.
      for (const type of ['keydown', 'keyup', 'click', 'pointerdown', 'pointerup', 'mousedown', 'mouseup']) {
        this.host.addEventListener(type, (e) => e.stopPropagation());
      }
      this.onKey = (e) => {
        // The page has its keys while it is being recorded.
        if (!e.isTrusted || e.key !== 'Escape' || e.isComposing || e.repeat || this.watching) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        this.post({ type: 'escape' });
      };
      addEventListener('keydown', this.onKey, true);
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
      return found && whole ? this.whole(found) : found ?? null;
    }

    whole(found) {
      found = found.closest('svg') ?? found;
      for (let node = found; node; node = node.parentElement) if (isControl(node)) return node;
      return found === document.documentElement ? document.body : found;
    }

    // MARK: Picks

    // Whether it is where the card would be.
    isLow(target) {
      const { top, bottom } = target.getBoundingClientRect();
      return (top + bottom) / 2 > innerHeight / 2;
    }

    pick(target) {
      const known = [...this.held].find(([, held]) => held.el === target)?.[0];
      if (this.picks.some((pick) => pick.id === known)) return this.press(known);
      // Known and not picked, the app wasn't open to it before.
      const id = known ?? Math.random().toString(36).slice(2);
      if (!known) this.held.set(id, new Held(target));
      this.post({
        type: 'picked',
        low: this.isLow(target),
        pick: { id, tag: target.localName, text: textOf(target), selector: selectorFor(target), page: location.href, dials: dialsFor(target) },
      });
    }

    press(id) {
      const target = this.held.get(id)?.el;
      this.post({ type: 'pressed', id, low: Boolean(target?.isConnected && this.isLow(target)) });
    }

    // Draws what the app has. An element just picked and not in it yet is
    // still on its way there; one that was in it before is dropped.
    show({ picks, selected, recording = false }) {
      for (const { id } of this.picks) {
        if (picks.some((pick) => pick.id === id)) continue;
        this.held.get(id)?.restore();
        this.held.delete(id);
      }
      this.picks = picks;
      this.selected = selected ?? null;
      if (recording !== Boolean(this.watching)) this.watch(recording);
      for (const { id, dials } of picks) this.held.get(id)?.apply(dials);
      this.pins.replaceChildren(...picks.map((pick, index) => {
        const pin = el('button', { class: 'pin', type: 'button', 'aria-label': `${index + 1}, ${pick.text || pick.tag}`, 'aria-current': String(pick.id === this.selected) }, String(index + 1));
        this.on(pin, 'click', () => this.press(pick.id));
        return pin;
      }));
      this.settle();
      this.draw();
    }

    // MARK: Watching what the user does

    // Steps back so the page works as it always does, and says what the user
    // does to it. Ghostties takes the pictures.
    watch(isOn) {
      this.watching?.abort();
      this.watching = isOn ? new AbortController() : null;
      this.shield.style.pointerEvents = isOn ? 'none' : '';
      this.under = null;
      if (!isOn) return;
      let last = '';
      // Typing on and scrolling on are one thing done, not many.
      const did = (what, about = {}) => {
        const key = JSON.stringify([what, about]);
        if (key === last && (what === 'type' || what === 'scroll')) return;
        last = key;
        this.post({ type: 'moment', did: what, ...about });
      };
      const hear = (type, act) => addEventListener(type, (e) => { if (e.isTrusted) act(e); }, { capture: true, passive: true, signal: this.watching.signal });
      const named = (e) => {
        const target = e.composedPath()[0];
        const whole = target instanceof Element ? this.whole(target) : document.body;
        return { tag: whole.localName, text: textOf(whole), selector: selectorFor(whole) };
      };
      hear('pointerdown', (e) => did('tap', named(e)));
      hear('input', (e) => did('type', named(e)));
      // Not `scroll`: pages scroll themselves.
      hear('wheel', () => did('scroll'));
      hear('keydown', (e) => { if (KEYS.has(e.key) && !e.repeat) did('press', { key: e.key }); });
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
    // reloaded. Says where the page is, when that has changed.
    settle() {
      this.looked = performance.now();
      const place = { type: 'place', url: location.href, width: innerWidth };
      if (place.url !== this.place?.url || place.width !== this.place.width) this.post(this.place = place);
      for (const pick of this.picks) {
        const held = this.held.get(pick.id);
        if (held?.el.isConnected) continue;
        const again = this.successor(pick);
        if (!again) continue;
        // The page may still have the old one, to put back later.
        held?.restore();
        const next = new Held(again);
        this.held.set(pick.id, next);
        next.apply(pick.dials);
      }
    }

    // The element that took a removed one's place: the only one the selector
    // finds, on the same page, saying the same thing.
    successor({ selector, tag, text, page }) {
      if (page !== location.href) return null;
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
      const selected = this.held.get(this.selected)?.el;
      const hovered = this.under?.isConnected && this.under !== selected ? this.under : null;
      this.hover.hidden = !hovered;
      if (hovered) put(this.hover, hovered.getBoundingClientRect());

      this.ring.hidden = !selected?.isConnected;
      if (!this.ring.hidden) put(this.ring, selected.getBoundingClientRect());

      for (const [index, { id }] of this.picks.entries()) {
        const pin = this.pins.children[index];
        const target = this.held.get(id)?.el;
        pin.hidden = !target?.isConnected || Boolean(this.watching);
        if (pin.hidden) continue;
        const box = target.getBoundingClientRect();
        // On the corner, and never off the side of the page.
        const left = Math.min(Math.max(box.right - 13, 2), innerWidth - 24);
        put(pin, { left, top: Math.max(box.top - 11, box.top < 0 ? box.top - 11 : 2), width: 22, height: 22 });
      }
    }

    // MARK: Talking to Ghostties

    post(message) {
      // Half an emoji is legal in a page and not in what reads this.
      const text = JSON.stringify(message, (_, value) => (typeof value === 'string' ? value.toWellFormed() : value));
      if (!this.waiting) return this.messages.push(text);
      this.waiting(text);
      this.waiting = null;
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
      this.watching?.abort();
      this.host.remove();
      for (const held of this.held.values()) {
        try { held.restore(); } catch { /* one element the page has made odd doesn't stop the rest */ }
      }
    }
  }

  let current = null;
  globalThis.ghosttiesPoint = {
    start() { current?.end(); current = new Pointing(); },
    // Settles with the next thing the page has to say, as JSON: its `place`,
    // or that the user `picked` an element, `pressed` a pin, or pressed
    // Escape; and while `recording`, each `moment` of what they do.
    next: () => current?.next(),
    // Draws the app's `picks`, with `selected` ringed.
    show: (state) => current?.show(state),
    end() { current?.end(); current = null; },
  };
})();
