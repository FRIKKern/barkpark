// Drives Chrome for top_level_rich_text_browser_test.exs: in each rich text
// named, types one word at the end of the first paragraph and one at the start
// of the last, and stays until the test has read what was saved.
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
try {
  const context = await browser.newContext({ viewport: { width: 1400, height: 1400 } });
  context.setDefaultTimeout(10_000);
  await context.addCookies(cookies);
  const page = await context.newPage();
  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();

  for (const name of names) {
    const input = page.locator(`input[name="${name}"]`);
    await input.waitFor({ state: 'attached' });
    const id = await input.getAttribute('id');
    const text = page.locator(`bp-rich-text-editor[data-bridge-target="${id}"] .bp-rte-body`);
    await text.waitFor();
    process.stdout.write(`${name} draws ${await text.evaluate((el) => el.innerHTML)}\n`);
    for (const [end, word] of [['first', 'typed'], ['last', 'Xx']]) {
      await text.focus();
      await text.evaluate((el, end) => {
        const node = end === 'first' ? el.querySelector('p').firstChild : el.lastElementChild.firstChild;
        const at = end === 'first' ? node.data.length : 0;
        window.getSelection().setBaseAndExtent(node, at, node, at);
      }, end);
      await page.keyboard.type(word);
    }
  }
  process.stdout.write('typed\n');
  assert.equal(await next(), 'read');
} finally {
  await browser.close();
}
process.exit(0);
