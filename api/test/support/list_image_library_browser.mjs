// Drives Chrome for list_image_library_browser_test.exs, two pages for two
// editors. Each line on stdin is one thing an editor does on `page`; the answer
// is one line of JSON: what the page shows after it, or `failed`.
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const { origin, cookies } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({ viewport: { width: 1500, height: 1200 }, locale: 'en-GB' });
context.setDefaultTimeout(5_000);
await context.addCookies(
  Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
const pages = [await context.newPage(), await context.newPage()];
const noise = [];
for (const page of pages) page.on('pageerror', (e) => noise.push(e.message));

const quoted = (s) => JSON.stringify(s);
const row = (page, key) => page.locator(`#editor-form li[data-row-key=${quoted(key)}]`);
const LIBRARY = 'bp-asset-browser .bp-ab-dialog';

// Opens the folded row or the row's dialog a control sits in, as a person does.
async function reveal(page, control) {
  await control.waitFor({ state: 'attached' });
  for (let i = 0; i < 6 && !(await control.isVisible()); i++) {
    await control.evaluate((el) => {
      const chain = [];
      for (let up = el.parentElement; up; up = up.parentElement) chain.unshift(up);
      for (const up of chain) {
        if (up.tagName === 'DETAILS' && !up.open) return up.querySelector('summary').click();
        if (up.matches('dialog[data-desk-item-dialog]') && !up.open)
          return document.querySelector(`[data-desk-item-open="${CSS.escape(up.id)}"]`).click();
      }
      return undefined;
    });
    await page.waitForTimeout(100);
  }
}

// What an editor meets: the library, the row's dialog, and where the focus is.
const stands = (page) => page.evaluate((selector) => {
  const library = document.querySelector(selector);
  const box = library && library.getBoundingClientRect();
  const at = box && box.width > 0
    ? document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2) : null;
  const active = document.activeElement;
  const li = active.closest('li[data-row-key]');
  const dialog = document.querySelector('dialog[data-desk-item-dialog][open]');
  return {
    open: !!at,
    on_top: !!at && library.contains(at),
    in_view: !!at && box.left >= 0 && box.right <= innerWidth && box.top >= 0 && box.bottom <= innerHeight,
    background: library ? getComputedStyle(library).backgroundColor : null,
    row_dialog: !!dialog && dialog.matches(':modal'),
    focus: `${active.classList[0] || active.tagName}${li ? ` in ${li.dataset.rowKey}` : ''}`
  };
}, LIBRARY);

const act = {
  async open(page, { path, width, scheme }) {
    if (width) await page.setViewportSize({ width, height: 844 });
    if (scheme) await page.emulateMedia({ colorScheme: scheme });
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator('#editor-form').waitFor();
  },
  // The button that opens the library in the row `key`.
  async library(page, { key, by }) {
    const button = row(page, key).locator('.bp-mp-browse');
    await reveal(page, button);
    if (by === 'keys') {
      await button.focus();
      await page.keyboard.press('Enter');
    } else await button.click();
    await page.locator('bp-asset-browser .bp-ab-card').first().waitFor();
  },
  // The button that opens the library for the image posted as `name`.
  async libraryFor(page, { name }) {
    const button = page.locator('[phx-hook="BarkparkFieldBridge"]',
      { has: page.locator(`input[type=hidden][name=${quoted(name)}]`) }).last().locator('.bp-mp-browse');
    await reveal(page, button);
    await button.click();
    await page.locator('bp-asset-browser .bp-ab-card').first().waitFor();
  },
  // Marks `word` in the text posted as `name`, and links it to a file of the library.
  async linkFile(page, { name, word, id, by }) {
    const editor = page.locator('[phx-hook="BarkparkFieldBridge"]',
      { has: page.locator(`input[type=hidden][name=${quoted(name)}]`) }).last().locator('bp-rich-text-editor');
    const text = editor.locator('.bp-rte-body');
    await text.focus();
    await text.evaluate((el, wanted) => {
      const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) {
        const at = walk.currentNode.data.indexOf(wanted);
        if (at >= 0) return getSelection().setBaseAndExtent(walk.currentNode, at, walk.currentNode, at + wanted.length);
      }
      throw new Error(`no ${wanted} in the text`);
    }, word);
    await editor.locator('.bp-rte-link').click();
    await editor.locator('.bp-rte-kind[data-kind="file"]').click();
    await editor.locator('.bp-rte-file-pick').click();
    const card = page.locator(`bp-asset-browser .bp-ab-card[data-id*=${quoted(id)}]`);
    await card.waitFor();
    const modal = await page.evaluate((selector) => document.querySelector(selector).matches(':modal'), LIBRARY);
    const url = await card.getAttribute('data-url');
    await act.choose(page, { id, by });
    const link = await text.evaluate((el, wanted) => {
      const a = [...el.querySelectorAll('a')].find((one) => one.textContent === wanted);
      return a ? a.getAttribute('href') : null;
    }, word);
    return { modal, url, link, marked: await page.evaluate(() => getSelection().toString()) };
  },
  async choose(page, { id, by }) {
    const card = page.locator(`bp-asset-browser .bp-ab-card[data-id*=${quoted(id)}]`);
    if (by !== 'keys') return void (await card.click());
    await card.waitFor();
    for (let i = 0; i < 60; i++) {
      if (await card.evaluate((el) => el === document.activeElement)) return void (await page.keyboard.press('Enter'));
      await page.keyboard.press('Tab');
    }
    throw new Error('Tab does not reach the image');
  },
  async key(page, { key }) {
    await page.keyboard.press(key);
  },
  async wait(page, { ms }) {
    await page.waitForTimeout(ms);
  },
  async closeRow(page) {
    await page.locator('dialog[data-desk-item-dialog][open] .dk-item-close').first().click();
  },
  // Another editor moves the first row of `path` down, and `page` 0 draws it.
  async moveDown(page, { path, first }) {
    const button = page.locator(
      `[phx-value-action="move_down"][phx-value-path=${quoted(path)}][phx-value-index="0"]`).first();
    if (await button.count()) await button.evaluate((el) => el.click());
    else {
      const handle = page.locator(
        `[data-desk-item-handle][data-move-path=${quoted(path)}][data-move-index="0"]`);
      await handle.focus();
      for (const key of ['Space', 'ArrowDown', 'Space']) await handle.press(key);
    }
    await pages[0].locator(
      `fieldset[data-field-type=arrayOf] > ol > li[data-row-index="0"][data-row-key=${quoted(first)}]`)
      .waitFor({ state: 'attached' });
  },
  // Types an alt text for the image posted as `name`, with a pause in the middle
  // long enough for a save, and says what the box then holds.
  async alt(page, { name, text }) {
    const box = page.locator('[phx-hook="BarkparkFieldBridge"]',
      { has: page.locator(`input[type=hidden][name=${quoted(name)}]`) }).last().locator('.bp-mp-alt');
    await reveal(page, box);
    await box.click();
    await page.keyboard.type(text[0]);
    await page.waitForTimeout(2_000);
    await page.keyboard.type(text[1]);
    return { box: await box.inputValue() };
  }
};

try {
  for (let step = await next(); step.do !== 'close'; step = await next()) {
    const page = pages[step.page || 0];
    noise.length = 0;
    let said;
    try {
      said = { ...(await act[step.do](page, step)), ...(await stands(page)) };
    } catch (e) {
      said = { failed: e.message.slice(0, 700), ...(await stands(page).catch(() => ({}))) };
    }
    if (noise.length) said.failed = `${said.failed || ''} page error: ${noise.join(' / ')}`;
    process.stdout.write(`${JSON.stringify(said)}\n`);
  }
} finally {
  await browser.close();
}
process.exit(0);
