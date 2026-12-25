// Drives Chrome for empty_text_opens_browser_test.exs: deletes all of a rich
// text, writes in it again, and does both once more over a reload. It stops for
// the test after each step.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => (await lines.next()).value;
const { origin, cookies, path, names } = JSON.parse(await next());

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
try {
  const context = await browser.newContext({ viewport: { width: 1400, height: 1400 } });
  context.setDefaultTimeout(10_000);
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
  const page = await context.newPage();

  const open = async () => {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
  };
  const text = async (name) => {
    const input = page.locator(`input[name="${name}"]`);
    await input.waitFor({ state: 'attached' });
    const id = await input.getAttribute('id');
    const body = page.locator(`bp-rich-text-editor[data-bridge-target="${id}"] .bp-rte-body`);
    await body.waitFor({ state: 'visible' });
    return body;
  };
  const look = async (what) => {
    process.stdout.write(`${what}\nlook\n`);
    assert.equal(await next(), 'go');
  };
  const empty = async (name) => {
    await (await text(name)).focus();
    await page.keyboard.press('ControlOrMeta+A');
    await page.keyboard.press('Backspace');
    await look(`${name} emptied`);
  };

  for (const name of names) {
    await open();
    await empty(name);
    // The caret is where it was: nothing is clicked before the words.
    await page.keyboard.type('Again');
    await look(`${name} written in again`);
    await empty(name);
    await open();
    await (await text(name)).click();
    await page.keyboard.type('Anew');
    await look(`${name} written in after a reload`);
  }
  process.stdout.write('closed\n');
} finally {
  await browser.close();
}
process.exit(0);
