// Drives Chrome for kept_with_a_pick_browser_test.exs. Each line on stdin is
// one thing an editor does; the answer is one line: "done", or "failed: why".
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const { origin, cookies } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1500, height: 1400 }, timezoneId: 'Europe/Oslo', locale: 'en-GB' });
context.setDefaultTimeout(5_000);
await context.addCookies(
  Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
// Who takes `open` off a dialog, or closes it: said with the call it came from.
await context.addInitScript(() => {
  window.__trace = [];
  const note = (what, el) => {
    if (!(el instanceof HTMLDialogElement)) return;
    const from = new Error().stack.split('\n').slice(3, 24)
      .map((l) => l.trim().replace(/https?:\/\/[^/]+\/assets\//, '').replace(/^at /, '').replace(/v\/[^/]+\//, '').slice(0, 60)).join(' < ');
    const kept = el.phxPrivate ? Object.keys(el.phxPrivate).join(',') : 'nothing';
    window.__trace.push(`${Math.round(performance.now())}ms ${what} ${el.id} ${
      el.isConnected ? 'IN THE PAGE' : 'in a copy'}, LiveView keeps ${kept}: ${from}`);
  };
  const { removeAttribute, removeAttributeNS } = Element.prototype;
  Element.prototype.removeAttribute = function (name) {
    if (name === 'open' && this.hasAttribute('open')) note('removeAttribute', this);
    return removeAttribute.call(this, name);
  };
  Element.prototype.removeAttributeNS = function (ns, name) {
    if (name === 'open' && this.hasAttribute('open')) note('removeAttributeNS', this);
    return removeAttributeNS.call(this, ns, name);
  };
  const { close } = HTMLDialogElement.prototype;
  HTMLDialogElement.prototype.close = function (...args) {
    note('close()', this);
    return close.apply(this, args);
  };
  // A dialog drawn anew, or taken out with the row it is in.
  const dialogs = (nodes) => [...nodes].flatMap((n) => (n.querySelectorAll
    ? [...(n.matches('dialog') ? [n] : []), ...n.querySelectorAll('dialog')] : []));
  new MutationObserver((changes) => {
    for (const c of changes) {
      const at = `${Math.round(performance.now())}ms`;
      if (c.type === 'attributes' && c.target.matches('dialog'))
        window.__trace.push(`${at} open is ${c.target.hasAttribute('open')} ${c.target.id}`);
      for (const d of dialogs(c.removedNodes))
        window.__trace.push(`${at} out of the page ${d.id} open ${d.hasAttribute('open')}`);
      for (const d of dialogs(c.addedNodes)) window.__trace.push(`${at} into the page ${d.id}`);
    }
  }).observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ['open'] });
});

const page = await context.newPage();
let noise = [];
page.on('pageerror', (e) => noise.push(`page error: ${e.message}`));
page.on('response', (r) => { if (r.status() >= 400) noise.push(`${r.status()} ${new URL(r.url()).pathname}`); });
page.on('dialog', (d) => { noise.push(`dialog: ${d.message()}`); d.accept(); });

const quoted = (s) => JSON.stringify(s);
const FORMS = '#editor-form, #bp-object-dialog';

// The widget whose hidden input posts `name`: the picker with its buttons.
const widget = (name) =>
  page.locator(`:is(${FORMS}) [phx-hook="BarkparkFieldBridge"]`,
    { has: page.locator(`input[type=hidden][name=${quoted(name)}]`) }).last();

// Opens the folded row or the row's dialog a widget sits in, as a person does.
async function reveal(control) {
  await control.waitFor({ state: 'attached' });
  const closed = await control.evaluate((el) => {
    const others = [...document.querySelectorAll('dialog[open][data-desk-item-dialog]')]
      .filter((d) => !d.contains(el));
    for (const d of others) d.querySelector('.dk-item-close').click();
    return others.length;
  });
  if (closed) await page.waitForTimeout(300);
  for (let i = 0; i < 6 && !(await control.isVisible()); i++) {
    await control.evaluate((el) => {
      const chain = [];
      for (let up = el.parentElement; up; up = up.parentElement) chain.unshift(up);
      for (const up of chain) {
        if (up.tagName === 'DETAILS' && !up.open) return up.querySelector('summary').click();
        if (up.matches('dialog[data-desk-item-dialog]') && !up.open)
          return document.querySelector(`[data-desk-item-open="${up.id}"]`).click();
      }
      return undefined;
    });
    await page.waitForTimeout(100);
  }
}

async function shown(name) {
  const at = widget(name);
  await reveal(at.locator('bp-media-picker, bp-reference-picker'));
  return at;
}

// The desk's image keeps its actions in a "…" menu, the others in a row.
async function imageAction(at, label, button) {
  const menu = at.locator('.bp-mp-options');
  if (await menu.count()) {
    await menu.click();
    return void (await page.getByRole('menuitem', { name: label, exact: true }).click());
  }
  await at.locator(button).first().click();
}

// Where the page stands, for a line that failed: what is open, what has the
// focus, and what the widget shows.
async function state(name) {
  return page.evaluate((field) => {
    const said = (el) => el && `${el.tagName.toLowerCase()}${el.id ? '#' + el.id : ''}.${
      String(el.className || '').split(' ').join('.')}[${el.getAttribute('name') || ''}]`;
    const input = [...document.querySelectorAll('input[type=hidden]')].filter((i) => i.name === field).pop();
    const at = input && input.closest('[phx-hook]');
    const search = at && at.querySelector('.bp-ref-search-input');
    const list = at && at.querySelector('.bp-ref-dropdown');
    return JSON.stringify({
      trace: window.__trace.filter((l) => !/ dk-/.test(l)).slice(-14),
      connected: !!document.querySelector('[data-phx-main].phx-connected'),
      dialogs: [...document.querySelectorAll('dialog[open], [aria-modal=true]')]
        .filter((d) => d.checkVisibility()).map(said),
      focus: said(document.activeElement),
      value: input && input.value.slice(0, 120),
      search: search && search.value,
      list: list && `${list.hidden ? 'hidden' : 'open'}: ${list.innerText.slice(0, 200)}`,
      widget: at && at.innerText.slice(0, 200),
      browser: (document.querySelector('bp-asset-browser') || {}).hidden
    });
  }, name);
}

// Opens the search of a reference that has a document.
async function search(at) {
  const change = at.getByRole('button', { name: 'Change', exact: true });
  if (await change.count()) await change.click();
  else if (await at.locator('.menu-wrap > button').count()) {
    await at.locator('.menu-wrap > button').click();
    await at.getByRole('menuitem', { name: 'Replace' }).click();
  }
  return at.locator('.bp-ref-search-input');
}

async function write(box, text) {
  await box.click();
  await box.press('ControlOrMeta+a');
  await page.keyboard.type(text);
}

async function holds(box, text) {
  const held = await box.inputValue();
  if (held !== text) throw new Error(`the box holds ${quoted(held)}, not ${quoted(text)}`);
}

const act = {
  async open({ path }) {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator('#editor-form').waitFor();
  },
  async type({ name, text }) {
    const box = page.locator(`#editor-form [name=${quoted(name)}]`);
    await reveal(box);
    await write(box, text);
    await holds(box, text);
  },
  // As a person who types fast: something in a row (a word, or a search for a
  // document that is left again), then straight on in another field. In the
  // desk the row's dialog is closed in between. No waiting anywhere.
  async atOnce({ row, word, look, name, text }) {
    const field = (input) => page.locator(`#editor-form [name=${quoted(input)}]`);
    if (look) {
      const box = await search(await shown(row));
      await box.click();
      await page.keyboard.type(look);
    } else {
      await reveal(field(row));
      await write(field(row), word);
    }
    const dialog = page.locator('dialog[open][data-desk-item-dialog]');
    if (await dialog.count()) await dialog.locator('.dk-item-close').click();
    await write(field(name), text);
    await holds(field(name), text);
  },
  // One of the image's own texts: its own box in the desk, else the picker's.
  async text({ name, part, text }) {
    const field = name.match(/^doc\[(\w+)\]$/);
    const own = field && page.locator(
      `#editor-form [data-desk-image-part=${quoted(part)}][data-desk-image-for=${quoted(field[1])}]`);
    const box = own && (await own.count()) ? own : (await shown(name)).locator('.bp-mp-alt');
    await box.fill(text);
  },
  // "Edit hotspot and crop": one step left with the hotspot, one right with
  // the crop.
  async crop({ name }) {
    await (await shown(name)).locator('.bp-mp-crop').click();
    const dialog = page.locator('.dk-crop-dialog');
    await dialog.locator('[data-handle=hotspot]').focus();
    await page.keyboard.press('ArrowLeft');
    await dialog.locator('[data-handle=crop]').focus();
    await page.keyboard.press('ArrowRight');
    await page.keyboard.press('Escape');
    await dialog.waitFor({ state: 'detached' });
  },
  // A click on the image sets its focal point.
  async focal({ name, x, y }) {
    const img = (await shown(name)).locator('.bp-mp-preview-img');
    await img.evaluate((el) => el.decode());
    await img.scrollIntoViewIfNeeded();
    const box = await img.boundingBox();
    await img.click({ position: { x: box.width * x, y: box.height * y } });
  },
  async choose({ name, id }) {
    const at = await shown(name);
    if (await at.locator('.bp-mp-bar-select').count()) await at.locator('.bp-mp-bar-select').click();
    else await imageAction(at, 'Select', '.bp-mp-browse');
    await page.locator(`bp-asset-browser .bp-ab-card[data-id*=${quoted(id)}]`).click();
  },
  // A file of the editor's own, by the picker's Upload.
  async upload({ name, file, bytes }) {
    await (await shown(name)).locator('input[type=file]').first()
      .setInputFiles({ name: file, mimeType: 'image/png', buffer: Buffer.from(bytes, 'base64') });
  },
  async remove({ name }) {
    await imageAction(await shown(name), 'Remove', '.bp-mp-clear');
  },
  async reference({ name, text }) {
    const at = await shown(name);
    const box = await search(at);
    await box.click();
    await page.keyboard.type(text);
    await holds(box, text);
    await at.locator('.bp-ref-dropdown [role=option]', { hasText: text }).first().click();
  },
  async clear({ name }) {
    const at = await shown(name);
    const remove = at.getByRole('button', { name: 'Remove', exact: true });
    if (await remove.count()) return void (await remove.click());
    await at.locator('.menu-wrap > button').click();
    await at.getByRole('menuitem', { name: 'Clear' }).click();
  },
  async press({ name, action, index }) {
    const button = page.locator(
      `[phx-value-action="${action}"][phx-value-path=${quoted(name)}][phx-value-index="${index}"]`)
      .first();
    if (await button.isVisible()) return void (await button.click());
    await button.evaluate((el) => el.click());
  },
  // A block in a text opens in a dialog of its own, which is saved.
  async openBlock({ key }) {
    await page.locator(`#editor-form .bp-pt-block[data-pt-block=${quoted(key)}]`).click();
    await page.locator('#bp-object-dialog').waitFor();
  },
  async saveBlock() {
    // The picker's change has reached the server before the dialog is saved.
    await page.waitForTimeout(900);
    await page.locator('[data-object-dialog-save]').click();
    await page.locator('#bp-object-dialog').waitFor({ state: 'detached' });
  },
  // What the page says about its last save, and where it stands.
  async words({ name }) {
    return (await page.evaluate(() =>
      [...document.querySelectorAll(
        '.save-state-text, [role=alert], .editor-field.has-error, #flash-group')]
        .map((el) => el.innerText.trim()).filter(Boolean).join(' | '))).slice(0, 600)
      + ` STATE ${await state(name || '')}`;
  }
};

try {
  for (let step = await next(); step.do !== 'close'; step = await next()) {
    let said;
    noise = [];
    // The save before this one is drawn. `atOnce` never waits inside itself.
    await page.waitForTimeout(400);
    try {
      said = `done ${(await act[step.do](step)) || ''}`;
    } catch (e) {
      said = `failed: ${e.message.slice(0, 700)} STATE ${
        await state(step.name || '').catch((why) => why.message)}`;
    }
    process.stdout.write(`${[said, ...noise].join(' / ').replaceAll('\n', ' ')}\n`);
  }
} finally {
  await browser.close();
}
process.exit(0);
