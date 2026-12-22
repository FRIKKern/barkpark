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

const DIALOG = 'dialog[data-desk-item-dialog]';
const name = '#editor-form [name="doc[rows][0].name"]';
const other = '#editor-form [name="doc[other]"]';

// The dialog as it stands (the one held open, else the first), and the first
// thing round it that is not drawn.
const stands = (page) => page.evaluate((selector) => {
  const all = [...document.querySelectorAll(selector)];
  const d = all.find((one) => one.open || one.matches(':modal')) || all[0];
  let hidden = null;
  for (let el = d; el && !hidden; el = el.parentElement)
    if (getComputedStyle(el).display === 'none') hidden = `${el.tagName}#${el.id}.${el.className}`;
  return { open: d.open, modal: d.matches(':modal'), seen: d.checkVisibility(), hidden,
    focus: document.activeElement.tagName, trace: window.__trace };
}, DIALOG);

async function row(page, nth = 0) {
  await page.locator('[data-desk-item-open]').nth(nth).click();
  await page.locator(`${DIALOG}[open]`).waitFor();
}

// Picks a document in a reference outside the rows, as in #37454.
async function pick(page, field) {
  const at = page.locator('#editor-form [phx-hook="BarkparkFieldBridge"]',
    { has: page.locator(`input[name="${field}"]`) }).last();
  await at.locator('.menu-wrap > button').click();
  await at.getByRole('menuitem', { name: 'Replace' }).click();
  await page.keyboard.type('Another');
  await at.locator('.bp-ref-dropdown-item').first().click();
  await page.waitForTimeout(1_500);
}

async function write(page, selector, text) {
  await page.locator(selector).click();
  await page.keyboard.press('ControlOrMeta+a');
  await page.keyboard.type(text);
}

async function look(page, nth = 0) {
  const at = page.locator(DIALOG).nth(nth);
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
  // The cases above open the row on a page where nothing was saved before.
  'opened after a save in another field, and left alone': async (page) => {
    await write(page, other, 'saved first');
    await page.waitForTimeout(1_500);
    await row(page);
    await page.waitForTimeout(3_000);
    return true;
  },
  'opened a second time, after a save from it, with a search': async (page) => {
    await row(page);
    await write(page, name, 'saved from the row');
    await page.locator('.dk-item-close').first().click();
    await page.waitForTimeout(1_500);
    await row(page);
    await look(page);
    await page.waitForTimeout(1_000);
    return true;
  },
  'the second row opened after two picks elsewhere, with a search': async (page) => {
    await pick(page, 'doc[ref]');
    await pick(page, 'doc[box].ref');
    await row(page, 1);
    await look(page, 1);
    await page.waitForTimeout(1_000);
    return true;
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
const traces = {};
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
    traces[what] = now.trace;
    if (now.seen) await page.locator('dialog[open] .dk-item-close').click();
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
process.stdout.write(`${JSON.stringify({ said, traces })}\n`);
process.exit(0);
