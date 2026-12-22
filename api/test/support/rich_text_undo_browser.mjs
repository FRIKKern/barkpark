// Drives Chrome for rich_text_undo_browser_test.exs. For each rich text named:
// deletes its custom block `p1` with a key press, waits until the test has seen
// the removal stored, and presses the browser's undo.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [origin, path, ...names] = process.argv.slice(2);
const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => (await lines.next()).value;

const cookies = Object.entries(JSON.parse(await next())).map(([key, value]) => ({
  name: key,
  value,
  url: origin,
}));

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
let page;
try {
  const context = await browser.newContext({ viewport: { width: 1400, height: 1400 } });
  context.setDefaultTimeout(10_000);
  await context.addCookies(cookies);
  page = await context.newPage();
  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();

  for (const name of names) {
    const input = page.locator(`input[name="${name}"]`);
    await input.waitFor({ state: 'attached' });
    const id = await input.getAttribute('id');
    const text = page.locator(`bp-rich-text-editor[data-bridge-target="${id}"] .bp-rte-body`);
    const box = text.locator('[data-pt-block="p1"]');
    await box.waitFor();
    const shown = () =>
      text.evaluate((el) =>
        [...el.children].map((n) => n.getAttribute('data-pt-block') || n.textContent.trim()).join('|'));
    const drawn = [await shown(), await box.evaluate((el) => el.outerHTML)];

    // The block selected, as a drag over it leaves it. Chrome joins the two
    // paragraphs around it as it deletes the block, so the text changes too.
    await text.focus();
    await box.evaluate((el) => {
      const at = [...el.parentNode.children].indexOf(el);
      window.getSelection().setBaseAndExtent(el.parentNode, at, el.parentNode, at + 1);
    });
    await page.keyboard.press('Backspace');
    await box.waitFor({ state: 'detached' });
    process.stdout.write(`deleted ${name}, left ${await shown()}\n`);

    assert.equal(await next(), 'undo');
    await page.keyboard.press('ControlOrMeta+z');
    await box.waitFor();
    assert.deepEqual([await shown(), await box.evaluate((el) => el.outerHTML)], drawn);
    process.stdout.write(`undone ${name}\n`);
    assert.equal(await next(), 'next');
  }
} catch (error) {
  const editors = page && (await page.evaluate(() =>
    [...document.querySelectorAll('bp-rich-text-editor')].map((e) => {
      const body = e.querySelector('.bp-rte-body');
      return `${e.dataset.bridgeTarget}: ${body ? body.innerHTML : 'no text'}`;
    }).join('\n')));
  process.stdout.write(`The editors on the page:\n${editors}\n`);
  throw error;
} finally {
  await browser.close();
}
process.stdout.write('closed\n');
process.exit(0);
