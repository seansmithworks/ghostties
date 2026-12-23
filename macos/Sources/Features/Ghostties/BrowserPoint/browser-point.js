// Point at things on a page, turn their dials, leave a note, send it all to
// the agent. `BrowserPointSession` runs this in a world of its own on the
// page: it shares the page's elements but none of its scripts, so a page can
// neither read what is written here nor send anything in the user's name.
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
    const read = {
      'padding-block': 'padding-top',
      padding: 'padding-top',
      'border-radius': 'border-top-left-radius',
    }[property] ?? property;
    const raw = style.getPropertyValue(read).split(' ')[0];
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
    const flat = (text ?? '').replace(/\s+/g, ' ').trim();
    return flat.length > max ? `${flat.slice(0, max - 1).trimEnd()}…` : flat;
  };
  const textOf = (el) => clip(
    el.getAttribute('aria-label') || el.getAttribute('alt') || (el.matches('input,textarea') ? el.placeholder : '') || el.innerText || '',
    40,
  );

  // The shortest path that finds this element and nothing else, for the
  // agent to search the code by. Generated ids and class names (css modules,
  // styled-components) are left out: they aren't in the source.
  const generated = (name) => /\d{3,}|^css-|^sc-|^:r|__\w{5,}$|^[a-z]*[A-Z0-9]\w*[0-9]\w*$/.test(name);
  const segment = (el) => {
    const tag = el.localName;
    if (el.id && !generated(el.id)) return `#${CSS.escape(el.id)}`;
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
    :host { color-scheme: light; --lift: #fff; --hair: rgba(0,0,0,.10); --wash: rgba(0,0,0,.06); --fill: rgba(0,0,0,.10);
      --ink: #1a1a1a; --mute: #5e5e5e; --solid: #000; --solid-ink: #fff; --pick: #5b8def; --pick-ink: #071a3d; --alert: #b3261e; }
    :host([data-dark]) { color-scheme: dark; --lift: #292929; --hair: rgba(255,255,255,.12); --wash: rgba(255,255,255,.08);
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
    .hint, .card { position: fixed; pointer-events: auto; background: var(--lift); color: var(--ink);
      box-shadow: 0 0 0 1px var(--hair), 0 2px 5px rgba(0,0,0,.08), 0 14px 30px rgba(0,0,0,.18);
      font: 14px/20px -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased; }
    .hint { left: 50%; bottom: 16px; transform: translateX(-50%); padding: 8px 14px; border-radius: 18px; white-space: nowrap; pointer-events: none; }
    .card { width: min(360px, calc(100vw - 16px)); max-height: calc(100vh - 16px); overflow: auto; border-radius: 12px; padding: 12px; display: grid; gap: 8px; }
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
    .foot { display: flex; justify-content: flex-end; align-items: center; gap: 8px; }
    .said { flex: 1; font-size: 12px; line-height: 16px; color: var(--alert); }
    .chip { flex: none; height: 24px; margin: 0; padding: 0 8px; border: 0; border-radius: 6px; background: var(--wash); color: var(--ink);
      font: 500 12px/24px -apple-system, system-ui, sans-serif; white-space: nowrap; cursor: pointer; }
    .chip.main { background: var(--solid); color: var(--solid-ink); }
    .chip:focus-visible, .pin:focus-visible { outline: 2px solid var(--pick); outline-offset: 2px; }
    .chip:disabled { opacity: .5; cursor: default; }
  `;

  // MARK: One go at a page

  class Pointing {
    items = [];
    selected = null;
    waiting = null;
    messages = [];
    sending = false;

    constructor({ dark = false, copies = false } = {}) {
      this.copies = copies;
      this.host = document.createElement('ghostties-point');
      const place = { all: 'initial', position: 'fixed', inset: '0', 'z-index': '2147483647', 'pointer-events': 'none', overflow: 'visible', background: 'transparent' };
      for (const [name, value] of Object.entries(place)) this.host.style.setProperty(name, value, 'important');
      this.host.toggleAttribute('data-dark', dark);
      this.root = this.host.attachShadow({ mode: 'closed' });
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(CSS_TEXT);
      this.root.adoptedStyleSheets = [sheet];

      this.shield = el('div', { class: 'shield' });
      this.hover = el('div', { class: 'hover', hidden: '' });
      this.ring = el('div', { class: 'ring', hidden: '' });
      this.pins = el('div');
      this.hint = el('div', { class: 'hint', role: 'status' }, 'Click anything on the page');
      this.number = el('span', { class: 'number' });
      this.name = el('span', { class: 'name' });
      this.remove = el('button', { class: 'chip', type: 'button' }, 'Remove');
      this.dials = el('div', { class: 'dials' });
      this.note = el('input', { class: 'note', maxlength: '280', autocomplete: 'off', placeholder: 'Add a note', 'aria-label': 'Note for the agent' });
      this.said = el('span', { class: 'said', role: 'status' });
      this.send = el('button', { class: 'chip main', type: 'button' });
      this.card = el('div', { class: 'card', role: 'dialog', 'aria-label': 'What to change', hidden: '' },
        el('div', { class: 'head' }, this.number, this.name, this.remove),
        this.dials, this.note, el('div', { class: 'foot' }, this.said, this.send));
      this.root.append(this.shield, this.hover, this.ring, this.pins, this.hint, this.card);

      this.listen();
      this.attach();
      this.follow();
    }

    // On top of everything, a page's own dialogs included.
    attach() {
      document.documentElement.append(this.host);
      this.host.popover = 'manual';
      this.host.showPopover();
    }

    listen() {
      this.shield.addEventListener('pointermove', (e) => { this.under = this.elementAt(e.clientX, e.clientY); });
      this.shield.addEventListener('pointerleave', () => { this.under = null; });
      this.shield.addEventListener('click', (e) => {
        const target = this.elementAt(e.clientX, e.clientY);
        if (target) this.pick(target);
      });
      // The shield takes the wheel from whatever scrolls under it; the page
      // itself still scrolls on its own.
      this.shield.addEventListener('wheel', (e) => {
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

      this.remove.addEventListener('click', () => this.drop(this.selected));
      this.note.addEventListener('input', () => { this.selected.note = this.note.value; });
      this.dials.addEventListener('input', (e) => this.turn(+e.target.dataset.index, +e.target.value));
      this.dials.addEventListener('dblclick', (e) => {
        const index = e.target.dataset.index;
        if (index !== undefined) this.turn(+index, this.selected.dials[+index].from);
      });
      this.send.addEventListener('click', () => this.submit());

      // Typing here is not the page's business: no shortcut of its own runs.
      for (const type of ['keydown', 'keyup', 'keypress', 'input', 'click', 'pointerdown', 'pointerup', 'mousedown', 'mouseup', 'paste', 'copy', 'cut']) {
        this.host.addEventListener(type, (e) => e.stopPropagation());
      }
      this.onKey = (e) => {
        if (e.isComposing) return;
        if (e.key === 'Escape') {
          e.preventDefault();
          e.stopImmediatePropagation();
          // First puts the card away (its pins stay), then stops pointing.
          if (this.selected) this.select(null); else this.post({ type: 'close' });
        } else if (e.key === 'Enter' && this.root.activeElement === this.note) {
          e.preventDefault();
          e.stopImmediatePropagation();
          this.submit();
        }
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
      if (!found || !whole) return found ?? null;
      found = found.closest('svg') ?? found;
      for (let node = found; node; node = node.parentElement) if (isControl(node)) return node;
      return found === document.documentElement ? document.body : found;
    }

    // MARK: Items

    pick(target) {
      let item = this.items.find((i) => i.el === target);
      if (!item) {
        item = { el: target, tag: target.localName, text: textOf(target), selector: selectorFor(target), dials: dialsFor(target), note: '', style: undefined };
        this.items.push(item);
      }
      this.select(item);
    }

    select(item) {
      this.selected = item;
      this.say('');
      this.card.hidden = !item;
      this.pins.replaceChildren(...this.items.map((each, index) => {
        const pin = el('button', { class: 'pin', type: 'button', 'aria-label': `${index + 1}, ${this.title(each)}`, 'aria-current': String(each === item) }, String(index + 1));
        pin.addEventListener('click', () => this.select(each));
        each.pin = pin;
        return pin;
      }));
      this.label();
      if (item) {
        this.number.textContent = this.items.indexOf(item) + 1;
        this.name.textContent = this.title(item);
        this.dials.replaceChildren(...item.dials.map((dial, index) => {
          const input = el('input', { type: 'range', min: dial.low, max: dial.high, step: dial.step, 'data-index': index, 'aria-label': dial.name });
          input.value = dial.to;
          return el('label', { class: 'dial' }, el('span', {}, dial.name), el('output'), input);
        }));
        this.dials.hidden = !item.dials.length;
        item.dials.forEach((_, index) => this.show(index));
        this.note.value = item.note;
      }
      this.draw();
      if (item) this.dock(item);
    }

    title(item) { return item.text ? `${item.tag} “${item.text}”` : item.selector; }

    label() {
      const count = this.items.length;
      this.send.textContent = this.copies ? `Copy ${count}` : `Send ${count} ⏎`;
      this.hint.hidden = Boolean(this.selected);
      this.hint.textContent = count ? 'Click another, or a number to change it' : 'Click anything on the page';
    }

    drop(item) {
      this.restore(item);
      this.items = this.items.filter((each) => each !== item);
      this.select(this.items.at(-1) ?? null);
    }

    turn(index, value) {
      const item = this.selected;
      item.dials[index].to = value;
      this.apply(item);
      this.show(index);
      this.draw();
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
      const turned = item.dials.filter((dial) => dial.to !== dial.from);
      if (!turned.length) return;
      item.style = item.el.getAttribute('style');
      for (const { property, to } of turned) {
        item.el.style.setProperty(property, property === 'font-weight' ? String(to) : `${to}px`, 'important');
      }
    }

    // Gives the element back exactly as the page had it.
    restore(item) {
      if (item.style === undefined) return;
      if (item.style === null) item.el.removeAttribute('style');
      else item.el.setAttribute('style', item.style);
      item.style = undefined;
    }

    // MARK: Following the page

    // Pages move under the pins: they scroll, load, animate, and a dev
    // server swaps elements out.
    follow() {
      const frame = () => {
        if (this.ended) return;
        if (!this.host.isConnected) this.attach();
        for (const item of this.items) {
          if (item.el.isConnected) continue;
          let again = null;
          try { again = document.querySelector(item.selector); } catch { /* not a selector here */ }
          if (!again) continue;
          item.el = again;
          item.style = undefined;
          this.apply(item);
        }
        this.draw();
        requestAnimationFrame(frame);
      };
      requestAnimationFrame(frame);
    }

    draw() {
      const put = (node, box) => {
        const at = `${box.left}px,${box.top}px,${box.width}px,${box.height}px`;
        if (node.at === at) return;
        node.at = at;
        Object.assign(node.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
      };
      const hovered = this.under?.isConnected && this.under !== this.selected?.el ? this.under : null;
      this.hover.hidden = !hovered;
      if (hovered) put(this.hover, hovered.getBoundingClientRect());

      const ringed = this.selected?.el.isConnected ? this.selected.el : null;
      this.ring.hidden = !ringed;
      if (ringed) put(this.ring, ringed.getBoundingClientRect());

      for (const { el: target, pin } of this.items) {
        pin.hidden = !target.isConnected;
        if (pin.hidden) continue;
        const box = target.getBoundingClientRect();
        // On the corner, and never off the side of the page.
        const left = Math.min(Math.max(box.right - 13, 2), innerWidth - 24);
        put(pin, { left, top: Math.max(box.top - 11, box.top < 0 ? box.top - 11 : 2), width: 22, height: 22 });
      }
    }

    // The card sits at the bottom, or wherever it doesn't cover what was
    // picked. Placed once per pick: it never moves under a turning dial.
    dock({ el: target }) {
      const box = target.getBoundingClientRect();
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

    // MARK: Talking to Ghostties

    submit() {
      if (this.sending || !this.items.length) return;
      this.sending = true;
      this.send.disabled = true;
      this.say('');
      this.post({
        type: 'send',
        url: location.href,
        width: innerWidth,
        items: this.items.map(({ tag, text, selector, dials, note }) => ({
          tag, text, selector, note: note.trim(),
          edits: dials.filter((d) => d.from !== d.to).map((d) => ({ name: d.name.toLowerCase(), property: d.property, from: d.from, to: d.to })),
        })),
      });
    }

    // `problem` is why nothing was sent; without one, it was, and the page
    // goes back to how it really is.
    sent(problem) {
      this.sending = false;
      if (problem) {
        this.send.disabled = false;
        this.say(problem);
        return;
      }
      this.send.textContent = this.copies ? 'Copied' : 'Sent';
      setTimeout(() => this.post({ type: 'close' }), 700);
    }

    say(text) { this.said.textContent = text; }

    post(message) {
      if (this.waiting) { this.waiting(message); this.waiting = null; } else this.messages.push(message);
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
      for (const item of this.items) this.restore(item);
      this.host.remove();
      this.waiting?.({ type: 'close' });
    }
  }

  let current = null;
  globalThis.ghosttiesPoint = {
    start(options) { current?.end(); current = new Pointing(options); },
    // Settles with the next thing the user did: `send` or `close`.
    next: () => current?.next() ?? Promise.resolve({ type: 'close' }),
    sent: (problem) => current?.sent(problem),
    end() { current?.end(); current = null; },
  };
})();
