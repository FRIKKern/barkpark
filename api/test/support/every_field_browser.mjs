// Drives Chrome for every_field_browser_test.exs. Each line on stdin is one
// thing an editor does; the answer is one line: "done", or "failed: why".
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
const named = (name) => page.locator(`#editor-form [name=${quoted(name)}]`);
// The same, looked for inside another element.
const within = (name) => page.locator(`[name=${quoted(name)}]`);

// Opens what the control sits in, as a person does: a folded row, a row's
// dialog in the desk, a language's tab.
async function reveal(control) {
  await control.waitFor({ state: 'attached' });
  // Another row's dialog is closed first; it gives the focus back a moment later.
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
        if (up.getAttribute('role') === 'tabpanel' && up.hidden)
          return document.getElementById(up.getAttribute('aria-labelledby')).click();
      }
      return undefined;
    });
    await page.waitForTimeout(100);
  }
}

// The control the editor uses for a field whose own input is hidden.
const beside = (name, selector) =>
  page.locator('#editor-form [phx-hook]', { has: within(name) }).last().locator(selector);

const act = {
  async open({ path }) {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator('#editor-form').waitFor();
  },
  async type({ name, text }) {
    const box = named(name);
    await reveal(box);
    await box.focus();
    await box.evaluate((el) => el.setSelectionRange(el.value.length, el.value.length));
    await page.keyboard.type(text);
  },
  async fill({ name, text }) {
    const box = named(name);
    await reveal(box);
    await box.fill(text);
  },
  async check({ name, on }) {
    const inside = page.locator(`input[type=checkbox][name=${quoted(name)}]`);
    const box = page.locator('#editor-form').locator(inside);
    // The switch is drawn over the checkbox: its label is what is pressed.
    const label = page.locator('#editor-form label', { has: inside });
    await reveal(label);
    if ((await box.isChecked()) === on) throw new Error('the switch already stood so');
    await label.click();
  },
  async select({ name, text }) {
    await reveal(named(name));
    await named(name).selectOption(text);
  },
  async radio({ name, text }) {
    await page.locator(`#editor-form input[type=radio][name=${quoted(name)}][value=${quoted(text)}]`)
      .check();
  },
  async tick({ name, text }) {
    await page.locator(
      `#editor-form input[type=checkbox][name=${quoted(name + '[]')}][value=${quoted(text)}]`).check();
  },
  async color({ name, text }) {
    await beside(name, 'input[type=color]').fill(text);
  },
  async moment({ name, text }) {
    const box = beside(name, '.bp-datetime-picker input');
    if ((await box.getAttribute('type')) === 'datetime-local') return void (await box.fill(text));
    await box.fill(text.replace('T', ' '));
    await box.press('Enter');
  },
  async alt({ name, text }) {
    const field = name.match(/^doc\[(\w+)\]$/);
    const desk = field && page.locator(
      `#editor-form [data-desk-image-part=alt][data-desk-image-for=${quoted(field[1])}]`);
    const box = desk && (await desk.count()) ? desk : beside(name, '.bp-mp-alt');
    await reveal(box);
    await box.fill(text);
  },
  async reference({ name, text }) {
    const field = page.locator('#editor-form [phx-hook]', { has: within(name) }).last();
    await reveal(field.locator('bp-reference-picker'));
    const change = field.getByRole('button', { name: 'Change', exact: true });
    if (await change.count()) await change.click();
    else {
      await field.locator('.menu-wrap > button').click();
      await field.getByRole('menuitem', { name: /Replace|Change/ }).click();
    }
    await field.locator('.bp-ref-search-input').fill(text);
    await field.locator('.bp-ref-dropdown [role=option]', { hasText: text }).first().click();
  },
  async rich({ name, find, text }) {
    const id = await named(name).getAttribute('id');
    const body = page.locator(`bp-rich-text-editor[data-bridge-target=${quoted(id)}] .bp-rte-body`);
    await reveal(body);
    await body.focus();
    await body.evaluate((el, words) => {
      const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) {
        const at = walk.currentNode.data.indexOf(words);
        if (at < 0) continue;
        window.getSelection().collapse(walk.currentNode, at + words.length);
        return;
      }
      throw new Error(`no ${words} in ${el.innerHTML}`);
    }, find);
    await page.keyboard.type(text);
  },
  async tag({ name, text }) {
    const field = name.match(/\[(\w+)\]/)[1];
    const box = page.locator(`#editor-form [data-field-name=${quoted(field)}] input[type=text]`);
    await box.fill(text);
    await box.press('Enter');
  },
  // A real click where the button is on the page: it takes the focus with it.
  // The desk keeps some of these in a row's menu, and there the script presses.
  async press({ name, action, index }) {
    const at = index === null ? '' : `[phx-value-index="${index}"]`;
    const button = page.locator(
      `[phx-value-action="${action}"][phx-value-path=${quoted(name)}]${at}`).first();
    if (await button.count()) {
      if (await button.isVisible()) return void (await button.click());
      return void (await button.evaluate((el) => el.click()));
    }
    // The desk moves a row with the keys on its handle.
    const handle = page.locator(
      `[data-desk-item-handle][data-move-path=${quoted(name)}][data-move-index="${index}"]`);
    await handle.focus();
    for (const key of ['Space', 'ArrowDown', 'Space']) await handle.press(key);
  },
  async undo() {
    await page.waitForTimeout(700);
    await page.keyboard.press('Control+z');
  },
  // Leaves the page as it is, in the middle of the delay before an autosave.
  async reload() {
    await page.reload({ waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator('#editor-form').waitFor();
  },
  async publish() {
    await page.locator('[data-desk-publish], #doc-action-publish').first().click();
  },
  // What the page says about its last save.
  async words() {
    return (await page.evaluate(() =>
      [...document.querySelectorAll(
        '.save-state-text, [role=alert], .editor-field.has-error, #flash-group, [data-test-id*=conflict]')]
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
