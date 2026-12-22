// Drives Chrome for desk_row_dialog_browser_test.exs: one line in, the page
// to open; one line out, what happened in each case.
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const { origin, path, cookies } = JSON.parse((await lines.next()).value);

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({ viewport: { width: 1500, height: 1200 }, locale: 'en-GB' });
context.setDefaultTimeout(4_000);
await context.addCookies(
  Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));

// Who takes `open` off a dialog, or closes it: said with the call it came from.
await context.addInitScript(() => {
  window.__trace = [];
  const note = (what, el) => {
    if (!(el instanceof HTMLDialogElement)) return;
    const from = new Error().stack.split('\n').slice(3, 9)
      .map((l) => l.trim().replace(/https?:\/\/[^/]+\/assets\//, '').slice(0, 90)).join(' < ');
    window.__trace.push(`${Math.round(performance.now())}ms ${what} ${from}`);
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
});

const DIALOG = 'dialog[data-desk-item-dialog]';
const name = '#editor-form [name="doc[rows][0].name"]';
const other = '#editor-form [name="doc[other]"]';

// The dialog as it stands, and the first thing round it that is not drawn.
const stands = (page) => page.evaluate((selector) => {
  const d = document.querySelector(selector);
  let hidden = null;
  for (let el = d; el && !hidden; el = el.parentElement)
    if (getComputedStyle(el).display === 'none') hidden = `${el.tagName}#${el.id}.${el.className}`;
  return { open: d.open, modal: d.matches(':modal'), seen: d.checkVisibility(), hidden,
    focus: document.activeElement.tagName, trace: window.__trace };
}, DIALOG);

async function row(page) {
  await page.locator('[data-desk-item-open]').first().click();
  await page.locator(`${DIALOG}[open]`).waitFor();
}

async function write(page, selector, text) {
  await page.locator(selector).click();
  await page.keyboard.press('ControlOrMeta+a');
  await page.keyboard.type(text);
}

async function look(page) {
  const at = page.locator(DIALOG).first();
  await at.locator('.menu-wrap > button').click();
  await at.getByRole('menuitem', { name: 'Replace' }).click();
  await page.keyboard.type('Row');
  await at.locator('.bp-ref-dropdown-item').first().waitFor();
}

// After each: is the dialog as it should be, and can another field be written in?
const cases = {
  'opened and left alone for three seconds': async (page) => {
    await row(page);
    await page.waitForTimeout(3_000);
    return true;
  },
  'a word typed in it, and its save drawn': async (page) => {
    await row(page);
    await write(page, name, 'typed in the row');
    await page.waitForTimeout(2_000);
    return true;
  },
  'closed with the cross': async (page) => {
    await row(page);
    await page.locator('.dk-item-close').first().click();
    return false;
  },
  'closed with Escape': async (page) => {
    await row(page);
    await page.keyboard.press('Escape');
    return false;
  },
  'a search open in it, closed with the cross': async (page) => {
    await row(page);
    await look(page);
    await page.locator('.dk-item-close').first().click();
    return false;
  },
  'a search open in it, closed with Escape': async (page) => {
    await row(page);
    await look(page);
    // The first takes the list away.
    for (let i = 0; i < 3 && (await page.locator(`${DIALOG}[open]`).count()); i++) {
      await page.keyboard.press('Escape');
      await page.waitForTimeout(150);
    }
    return false;
  },
  // Last: the test reads both words in the store.
  'a word, a pause while it is saved, another word, closed with the cross': async (page) => {
    await row(page);
    await write(page, name, 'one word');
    await page.waitForTimeout(3_000);
    await page.keyboard.type(' and another');
    await page.locator('.dk-item-close').first().click();
    return false;
  }
};

const said = {};
for (const [what, run] of Object.entries(cases)) {
  const page = await context.newPage();
  const wrong = [];
  try {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator(name).waitFor({ state: 'attached' });
    await page.waitForTimeout(500);
    const open = await run(page);
    const now = await stands(page);
    if (now.seen !== open || now.modal !== open) wrong.push(`the dialog: ${JSON.stringify(now)}`);
    if (now.seen) await page.locator('.dk-item-close').first().click();
    const after = `after: ${what}`;
    await write(page, other, after);
    const held = await page.locator(other).inputValue();
    // Time for its save, before the page is closed.
    await page.waitForTimeout(1_500);
    if (held !== after) wrong.push(`the other field holds ${JSON.stringify(held)}`);
  } catch (e) {
    wrong.push(`${e.message.slice(0, 500)} ${JSON.stringify(await stands(page).catch((x) => x.message))}`);
  }
  said[what] = wrong;
  await page.close();
}
await browser.close();
process.stdout.write(`${JSON.stringify(said)}\n`);
process.exit(0);
