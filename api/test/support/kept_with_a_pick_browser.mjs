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
const page = await context.newPage();
let noise = [];
page.on('pageerror', (e) => noise.push(`page error: ${e.message}`));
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

const act = {
  async open({ path }) {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator('#editor-form').waitFor();
  },
  async type({ name, text }) {
    const box = page.locator(`#editor-form [name=${quoted(name)}]`);
    await reveal(box);
    await box.fill(text);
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
  async remove({ name }) {
    await imageAction(await shown(name), 'Remove', '.bp-mp-clear');
  },
  async reference({ name, text }) {
    const at = await shown(name);
    const change = at.getByRole('button', { name: 'Change', exact: true });
    if (await change.count()) await change.click();
    else if (await at.locator('.menu-wrap > button').count()) {
      await at.locator('.menu-wrap > button').click();
      await at.getByRole('menuitem', { name: 'Replace' }).click();
    }
    await at.locator('.bp-ref-search-input').fill(text);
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
  // What the page says about its last save.
  async words() {
    return (await page.evaluate(() =>
      [...document.querySelectorAll(
        '.save-state-text, [role=alert], .editor-field.has-error, #flash-group')]
        .map((el) => el.innerText.trim()).filter(Boolean).join(' | '))).slice(0, 600);
  }
};

try {
  for (let step = await next(); step.do !== 'close'; step = await next()) {
    let said;
    noise = [];
    try {
      said = `done ${(await act[step.do](step)) || ''}`;
    } catch (e) {
      said = `failed: ${e.message.slice(0, 700)}`;
    }
    process.stdout.write(`${[said, ...noise].join(' / ').replaceAll('\n', ' ')}\n`);
  }
} finally {
  await browser.close();
}
process.exit(0);
