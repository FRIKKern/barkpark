// Drives Chrome for editor_day_losses_browser_test.exs. Each line on stdin is
// one thing an editor does on page number `page`; the answer is one line:
// "done", or "failed: why".
//
// The pages reach the server through a proxy in this process. `cut` breaks
// every connection and refuses new ones, as a lost network does; `back` lets
// them through again.
//
// Taken from image_keeps_fields_browser.mjs (#37454) and row_texts_browser.mjs
// (#37444): `reveal`, `rich`, `press`, `text`.
import { createServer, connect } from 'node:net';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const { port, cookies } = await next();

let down = false;
const open = new Set();
const proxy = createServer((here) => {
  if (down) return void here.destroy();
  const there = connect(port, '127.0.0.1');
  for (const [a, b] of [[here, there], [there, here]]) {
    open.add(a);
    a.on('error', () => {});
    a.on('close', () => { open.delete(a); b.destroy(); });
    a.pipe(b);
  }
});
await new Promise((resolve) => proxy.listen(0, '127.0.0.1', resolve));
const origin = `http://localhost:${proxy.address().port}`;

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1500, height: 1400 }, timezoneId: 'Europe/Oslo', locale: 'en-GB' });
context.setDefaultTimeout(6_000);
await context.addCookies(
  Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
const pages = [];
let noise = [];
const pageOf = async (n) => {
  while (pages.length <= n) {
    const page = await context.newPage();
    page.on('pageerror', (e) => noise.push(`page error: ${e.message}`));
    page.on('dialog', (d) => { noise.push(`dialog: ${d.message()}`); d.accept(); });
    pages.push(page);
  }
  return pages[n];
};

const quoted = (s) => JSON.stringify(s);
const shownInput = (page, name) =>
  page.locator(`#editor-form :is(input:not([type=hidden]),textarea,select)[name=${quoted(name)}]`).last();

// Opens what the control sits in, as a person does: a folded row, a row's dialog
// in the desk, a language's tab. A dialog open for another row is closed first.
async function reveal(page, control) {
  await control.waitFor({ state: 'attached' });
  const closed = await control.evaluate((el) => {
    const others = [...document.querySelectorAll('dialog[open][data-desk-item-dialog]')]
      .filter((d) => !d.contains(el));
    for (const d of others.reverse()) d.querySelector('.dk-item-close').click();
    return others.length;
  });
  if (closed) await page.waitForTimeout(300);
  for (let i = 0; i < 8 && !(await control.isVisible()); i++) {
    await control.evaluate((el) => {
      const chain = [];
      for (let up = el.parentElement; up; up = up.parentElement) chain.unshift(up);
      for (const up of chain) {
        if (up.tagName === 'DETAILS' && !up.open) return up.querySelector('summary').click();
        if (up.matches('dialog[data-desk-item-dialog]') && !up.open)
          return document.querySelector(`[data-desk-item-open="${CSS.escape(up.id)}"]`).click();
        if (up.getAttribute('role') === 'tabpanel' && up.hidden)
          return document.getElementById(up.getAttribute('aria-labelledby')).click();
      }
      return undefined;
    });
    await page.waitForTimeout(100);
  }
  if (!(await control.isVisible())) throw new Error('it cannot be brought to view');
}

// The formatted text drawn beside the hidden input `name`.
async function richBody(page, name) {
  const input = await page.locator(`#editor-form input[name=${quoted(name)}]`).last().elementHandle();
  const body = await input.evaluateHandle((el) => el.parentElement.querySelector('.bp-rte-body'));
  const id = `at-${Math.random().toString(36).slice(2)}`;
  await body.evaluate((el, at) => el.setAttribute('data-test-at', at), id);
  return page.locator(`[data-test-at=${id}]`);
}

const widget = (page, name) =>
  page.locator('#editor-form [phx-hook="BarkparkFieldBridge"]',
    { has: page.locator(`input[type=hidden][name=${quoted(name)}]`) }).last();

const act = {
  async open(page, { path }) {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor({ timeout: 20_000 });
    await page.locator('#editor-form').waitFor();
  },
  async reveal(page, { name, rich }) {
    await reveal(page, rich ? await richBody(page, name) : shownInput(page, name));
  },
  // At the end of what a box holds; with `leave`, on to the next control.
  async type(page, { name, text, leave }) {
    const box = shownInput(page, name);
    await reveal(page, box);
    await box.focus();
    await box.evaluate((el) => el.setSelectionRange(el.value.length, el.value.length));
    await page.keyboard.type(text);
    if (leave) await page.keyboard.press('Tab');
  },
  async rich(page, { name, find, text, leave }) {
    const body = await richBody(page, name);
    await reveal(page, body);
    await body.focus();
    await body.evaluate((el, words) => {
      const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) {
        const at = walk.currentNode.data.indexOf(words);
        if (at >= 0) return window.getSelection().collapse(walk.currentNode, at + words.length);
      }
      throw new Error(`no ${words} in ${el.innerHTML}`);
    }, find);
    await page.keyboard.type(text);
    if (leave) await body.evaluate((el) => el.blur());
  },
  // Goes on typing where the caret is.
  async keys(page, { text }) {
    await page.keyboard.type(text);
  },
  // A choice in a list, or a tick.
  // The control has the focus, as after a person's click; with `leave`, no more.
  async choose(page, { name, value, leave }) {
    const select = page.locator(`#editor-form select[name=${quoted(name)}]`);
    if (await select.count()) {
      await reveal(page, select);
      await select.focus();
      await select.selectOption(value);
      if (leave) await page.keyboard.press('Tab');
      return;
    }
    const radio = page.locator(`#editor-form input[type=radio][name=${quoted(name)}][value=${quoted(value)}]`);
    await radio.evaluate((el) => el.click());
  },
  async tick(page, { name, leave }) {
    const box = page.locator(`#editor-form input[type=checkbox][name=${quoted(name)}]`);
    await box.evaluate((el) => { el.focus(); el.click(); });
    if (leave) await page.keyboard.press('Tab');
  },
  // One of an image's own texts: its own box in the desk, else the picker's.
  async text(page, { name, part, text }) {
    const field = name.match(/^doc\[(\w+)\]$/);
    const own = field && page.locator(
      `#editor-form [data-desk-image-part=${quoted(part)}][data-desk-image-for=${quoted(field[1])}]`);
    let box = own && (await own.count()) ? own : null;
    if (!box) {
      const at = widget(page, name);
      await reveal(page, at.locator('bp-media-picker'));
      box = at.locator('.bp-mp-alt');
    }
    await box.fill(text);
  },
  // The picture in an empty image field, from the library.
  async pick(page, { name, id }) {
    const at = widget(page, name);
    await reveal(page, at.locator('bp-media-picker'));
    const bar = at.locator('.bp-mp-bar-select');
    await ((await bar.count()) ? bar : at.locator('.bp-mp-browse').first()).click();
    await page.locator(`bp-asset-browser .bp-ab-card[data-id*=${quoted(id)}]`).click();
  },
  // Another document in a reference: Change, a search, the first hit.
  async refer(page, { name, words }) {
    const at = widget(page, name);
    await reveal(page, at.locator('bp-reference-picker'));
    const menu = at.locator('.icon-btn');
    if (await menu.count()) {
      await menu.click();
      await at.locator('.dk-menu-item').filter({ hasText: /replace|change/i }).first().click();
    } else if (await at.locator('.bp-ref-search-input').isVisible()) {
      // Nothing chosen yet: the search is there at once.
    } else await at.locator('.ref-selected .btn:not(.btn-destructive), .bp-ref-selected-wrap .btn:not(.btn-destructive)').first().click();
    await at.locator('.bp-ref-search-input').fill(words);
    await at.locator('.bp-ref-dropdown-item, .bp-ref-suggest-item').filter({ hasText: words }).first().click();
  },
  // A row's button, clicked where it is on the page. In the desk it sits in the
  // row's menu, closed, and there the script presses it.
  async press(page, { path, action, index }) {
    const button = page.locator(
      `[phx-value-action="${action}"][phx-value-path=${quoted(path)}]` +
      `[phx-value-index="${index}"]:not([phx-value-place])`).first();
    if (await button.count()) {
      if (await button.isVisible()) return void (await button.click());
      await button.evaluate((el) => el.click());
      return void (await page.waitForTimeout(500));
    }
    // The desk moves a row with the keys on its handle.
    const handle = page.locator(
      `[data-desk-item-handle][data-move-path=${quoted(path)}][data-move-index="${index}"]`);
    await reveal(page, handle);
    await handle.focus();
    const arrow = action === 'move_up' ? 'ArrowUp' : 'ArrowDown';
    for (const key of ['Space', arrow, 'Space']) await handle.press(key);
    await page.waitForTimeout(500);
  },
  async cut() {
    down = true;
    for (const socket of open) socket.destroy();
  },
  async back() { down = false; },
  // Whether the page itself says the connection is gone.
  async lost(page) {
    await page.locator('[data-phx-main]:not(.phx-connected)').waitFor();
  },
  async connected(page) {
    await page.locator('[data-phx-main].phx-connected').waitFor({ timeout: 25_000 });
  },
  // What the page shows for `name`, and what it says in words.
  async see(page, { name, rich }) {
    const shown = rich
      ? await (await richBody(page, name)).evaluate((el) => el.innerText.trim())
      : await page.evaluate((n) => {
        const all = [...document.querySelectorAll('#editor-form [name]')].filter((el) => el.name === n);
        const el = all.filter((e) => e.type !== 'hidden').pop() || all.pop();
        if (!el) return 'NOT ON THE PAGE';
        return el.type === 'checkbox' ? String(el.checked) : el.type === 'radio'
          ? (all.find((r) => r.checked) || {}).value : el.value;
      }, name);
    const said = await page.evaluate(() =>
      [...document.querySelectorAll('.save-state-text, [role=alert], [role=status], .editor-field.has-error, #flash-group')]
        .filter((el) => el.checkVisibility()).map((el) => el.innerText.trim()).filter(Boolean).join(' | '));
    return `shows ${quoted(shown)} says ${quoted(said.slice(0, 300))}`;
  },
  async names(page) {
    return page.evaluate(() => [...document.querySelectorAll('#editor-form [name]')]
      .map((el) => `${el.tagName.toLowerCase()}:${el.type}:${el.name}`).join(' '));
  }
};

try {
  for (let step = await next(); step.do !== 'close'; step = await next()) {
    let said;
    noise = [];
    try {
      said = `done ${(await act[step.do](await pageOf(step.page || 0), step)) || ''}`;
    } catch (e) {
      said = `failed: ${e.message.slice(0, 500)}`;
    }
    process.stdout.write(`${[said, ...noise].join(' / ').replaceAll('\n', ' ')}\n`);
  }
} finally {
  await browser.close();
}
process.exit(0);
