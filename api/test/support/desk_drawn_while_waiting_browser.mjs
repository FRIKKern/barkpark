// Drives Chrome for desk_drawn_while_waiting_browser_test.exs: the page to
// open in, what was seen out. A person opens a document from the list, on a slow line, with
// the mouse passing over the other rows while it is drawn. Then they open a
// row in it and write.
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const { origin, list, id, cookies } = JSON.parse((await lines.next()).value);

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();

const DIALOG = 'dialog[data-desk-item-dialog]';
const name = '#editor-form [name="doc[rows][0].name"]';
const other = '#editor-form [name="doc[other]"]';

// A page is left when the test says that nothing in it reads any more.
async function leaves() {
  process.stdout.write('leaves\n');
  await lines.next();
}

async function visit(without) {
  const context = await browser.newContext({ viewport: { width: 1500, height: 1200 }, locale: 'en-GB' });
  context.setDefaultTimeout(8_000);
  await context.addCookies(
    Object.entries(cookies).map(([key, value]) => ({ name: key, value, url: origin })));
  if (without) await context.route(`**/${without}*`, (route) => route.abort());
  await context.addInitScript(() => {
    // The line: what the server sends arrives this much later, in its order.
    window.__late = 0;
    window.WebSocket = class extends window.WebSocket {
      set onmessage(hear) {
        super.onmessage = (e) => setTimeout(() => hear.call(this, e), window.__late);
      }
    };
    // Whether a row's dialog came into the page when the desk got its answer.
    window.__waited = false;
    new MutationObserver((changes) => {
      const drawn = changes.some((c) => [...c.addedNodes].some((n) =>
        n.querySelector && n.querySelector('dialog[data-desk-item-dialog]')));
      const answered = changes.some((c) => c.attributeName === 'data-phx-ref-lock');
      if (drawn && answered) window.__waited = true;
    }).observe(document, { subtree: true, childList: true, attributes: true,
      attributeFilter: ['data-phx-ref-lock'] });
  });
  const page = await context.newPage();
  await page.goto(origin + list, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  const row = page.locator(`a[data-desk-row][href*="${id}"]`).first();
  await row.waitFor();
  await page.waitForTimeout(500);

  await page.evaluate(() => { window.__late = 700; });
  const rows = await page.locator('a[data-desk-row]').all();
  const places = [];
  for (const r of rows) places.push(await r.boundingBox());
  await row.click();
  for (const box of places) {
    if (!box) continue;
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.waitForTimeout(130);
  }
  await page.locator('[data-desk-item-open]').first().waitFor();
  await page.waitForTimeout(1_500);
  await page.evaluate(() => { window.__late = 0; });
  await page.waitForTimeout(500);

  const said = { waited: await page.evaluate(() => window.__waited) };
  await page.locator('[data-desk-item-open]').first().click();
  await page.locator(name).click();
  await page.keyboard.press('ControlOrMeta+a');
  await page.keyboard.type('one word');
  await page.waitForTimeout(3_000);
  Object.assign(said, await page.evaluate((selector) => {
    const d = document.querySelector(selector);
    return { seen: d.checkVisibility(), held: d.matches(':modal') };
  }, DIALOG));
  if (said.seen) {
    await page.keyboard.type(' and another');
    await page.locator('.dk-item-close').first().click();
    await page.locator(other).click();
    await page.keyboard.type(' and after');
    await page.waitForTimeout(1_500);
  }
  await leaves();
  await context.close();
  return said;
}

const said = {};
for (const [what, without] of [['without', 'bp-kept-attributes.js'], ['with', null]]) {
  try {
    said[what] = await visit(without);
  } catch (e) {
    said[what] = { failed: e.message.slice(0, 900) };
  }
}
await browser.close();
process.stdout.write(`${JSON.stringify(said)}\n`);
process.exit(0);
