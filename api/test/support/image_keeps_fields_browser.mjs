// Drives Chrome for image_keeps_fields_browser_test.exs. Each line on stdin is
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
  await reveal(at.locator('bp-media-picker'));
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
    return JSON.stringify({
      connected: !!document.querySelector('[data-phx-main].phx-connected'),
      dialogs: [...document.querySelectorAll('dialog[open], [aria-modal=true]')]
        .filter((d) => d.checkVisibility()).map(said),
      focus: said(document.activeElement),
      value: input && input.value.slice(0, 120),
      widget: at && at.innerText.slice(0, 200),
      browser: (document.querySelector('bp-asset-browser') || {}).hidden
    });
  }, name);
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

// One of the image's own texts: its own box in the desk, else the picker's.
async function partBox(name, part) {
  const field = name.match(/^doc\[(\w+)\]$/);
  const own = field && page.locator(
    `#editor-form [data-desk-image-part=${quoted(part)}][data-desk-image-for=${quoted(field[1])}]`);
  return own && (await own.count()) ? own : (await shown(name)).locator('.bp-mp-alt');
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
  async text({ name, part, text }) {
    await (await partBox(name, part)).fill(text);
  },
  // What the box holds once the save is drawn and the editor is elsewhere.
  async shows({ name, part, text }) {
    await page.evaluate(() => document.activeElement && document.activeElement.blur());
    await page.waitForTimeout(1_500);
    await holds(await partBox(name, part), text);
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
    // The save before this one is drawn.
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
