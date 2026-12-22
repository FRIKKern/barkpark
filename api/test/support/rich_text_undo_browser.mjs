// Drives Chrome for rich_text_undo_browser_test.exs: deletes the custom block
// `p1` of one rich text with a key press, waits until the test has seen the
// removal stored, and presses the browser's undo.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [origin, path, name] = process.argv.slice(2);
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
  await context.addCookies(cookies);
  const page = await context.newPage();
  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();

  const input = page.locator(`input[name="${name}"]`);
  await input.waitFor({ state: 'attached' });
  const id = await input.getAttribute('id');
  const text = page.locator(`bp-rich-text-editor[data-bridge-target="${id}"] .bp-rte-body`);
  const box = text.locator('[data-pt-block="p1"]');
  await box.waitFor();

  const shown = () =>
    text.evaluate((el) =>
      [...el.children].map((n) => n.getAttribute('data-pt-block') || n.textContent.trim()).join('|'));
  const drawn = await box.evaluate((el) => el.outerHTML);
  assert.equal(await shown(), 'one|p1|two');

  // The caret goes where a person puts it, then one key. Which place deletes
  // only the block is the browser's choice; each try that does more is undone.
  // [key, block and offset of the selection's start, and of its end]; a block
  // of -1 is the editor itself.
  const places = {
    'the block selected, Backspace': ['Backspace', [-1, 1], [-1, 2]],
    'at the start of the text after it, Backspace': ['Backspace', [2, 0], [2, 0]],
    'at the end of the text before it, Delete': ['Delete', [0, 3], [0, 3]],
  };
  const tried = [];
  for (const [how, [key, from, to]] of Object.entries(places)) {
    await text.locator('p').first().click();
    await text.evaluate((el, [from, to]) => {
      const node = (i) => (i < 0 ? el : el.children[i].firstChild);
      window.getSelection().setBaseAndExtent(node(from[0]), from[1], node(to[0]), to[1]);
    }, [from, to]);
    await page.keyboard.press(key);
    const now = await shown();
    tried.push(`${how}: ${now}`);
    if (now === 'one|two') break;
    for (let i = 0; i < 3 && (await shown()) !== 'one|p1|two'; i += 1) {
      await page.keyboard.press('ControlOrMeta+z');
    }
  }
  assert.equal(await shown(), 'one|two', tried.join('\n'));
  process.stdout.write('deleted\n');

  assert.equal(await next(), 'undo');
  await page.keyboard.press('ControlOrMeta+z');
  await box.waitFor();
  assert.equal(await shown(), 'one|p1|two');
  assert.equal(await box.evaluate((el) => el.outerHTML), drawn);
  process.stdout.write('undone\n');

  assert.equal(await next(), 'done');
} finally {
  await browser.close();
}
process.stdout.write('closed\n');
process.exit(0);
