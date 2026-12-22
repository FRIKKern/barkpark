// Drives Chrome for top_level_rich_text_browser_test.exs: makes one edit in
// each rich text named, as an editor does with the keyboard, and stays until
// the test has read what was saved.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => (await lines.next()).value;
// `edits`: [{path, name, find, type}] types after the words `find`;
// [{path, name, remove}] deletes the paragraph `remove` with a key.
const { origin, cookies, edits } = JSON.parse(await next());

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
try {
  const context = await browser.newContext({ viewport: { width: 1400, height: 1400 } });
  context.setDefaultTimeout(10_000);
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));

  const page = await context.newPage();
  for (const { path, name, find, type, remove } of edits) {
    if (!page.url().endsWith(encodeURI(path))) {
      await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
      await page.locator('[data-phx-main].phx-connected').waitFor();
    }
    const input = page.locator(`input[name="${name}"]`);
    await input.waitFor({ state: 'attached' });
    const id = await input.getAttribute('id');
    const text = page.locator(`bp-rich-text-editor[data-bridge-target="${id}"] .bp-rte-body`);
    await text.waitFor();
    process.stdout.write(`${name} draws ${await text.evaluate((el) => el.innerHTML)}\n`);
    await text.focus();
    await text.evaluate((el, words) => {
      const texts = [];
      const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) texts.push(walk.currentNode);
      const node = texts.find((t) => t.data.includes(words.at));
      const end = node.data.indexOf(words.at) + words.at.length;
      // A paragraph goes with the line break before it: from the end of the
      // text above to its own end, as Shift and the arrows select it.
      const from = words.remove ? texts[texts.indexOf(node) - 1] : node;
      const start = words.remove ? from.data.length : end;
      window.getSelection().setBaseAndExtent(from, start, node, end);
    }, { at: find || remove, remove: Boolean(remove) });
    if (remove) await page.keyboard.press('Backspace');
    else await page.keyboard.type(type);
    const posted = await page.locator(`input[name="${name}"]`).inputValue();
    process.stdout.write(`${name} posts ${posted}\n`);
    // The autosave waits half a second after the last change.
    assert.equal((process.stdout.write('edited\n'), await next()), 'saved');
  }
  process.stdout.write('closed\n');
} finally {
  await browser.close();
}
process.exit(0);
