// Drives Chrome for paper_row_press_browser_test.exs. The first line on stdin is
// the paper to open, each line after it one thing the person does. The answer is
// one line: "done", or "failed: why" with what the page shows.
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const { origin, path, block, cookies } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({ viewport: { width: 1500, height: 1200 }, locale: 'en-GB' });
context.setDefaultTimeout(8_000);
await context.addCookies(
  Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
const page = await context.newPage();
const noise = [];
page.on('pageerror', (e) => noise.push(`page error: ${e.message}`));

const rows = page.locator(`.bp-paper-composite-block[data-block-id="${block}"]`);
const banner = page.locator('[data-bp-paper-conflict]:not([data-bp-paper-reference-draft])');
const keep = banner.locator('button[data-action="keep"]');

const act = {
  async open() {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await rows.locator('[name="[0].name"]').waitFor({ state: 'attached' });
    await page.waitForTimeout(500);
  },
  async press({ action, index }) {
    const at = index === null ? '' : `[phx-value-index="${index}"]`;
    await rows.locator(`button[phx-value-action="${action}"]${at}`).click();
  },
  // The refusal is on the page, and Keep mine can be pressed.
  async refused() {
    await keep.waitFor();
    const words = (await keep.innerText()).trim();
    if (words !== 'Keep mine') throw new Error(`the button says ${JSON.stringify(words)}`);
    if (!(await keep.isEnabled())) throw new Error('Keep mine cannot be pressed');
  },
  async type({ index, text }) {
    const box = rows.locator(`[name="[${index}].name"]`);
    // An object row is folded. It is opened from the keyboard: in a list this
    // narrow the row's own buttons lie over the middle of its summary.
    if (!(await box.isVisible())) {
      await rows.locator(`details[data-row-index="${index}"] > summary`).focus();
      await page.keyboard.press('Enter');
      await rows.locator(`details[data-row-index="${index}"][open]`).waitFor({ state: 'attached' });
    }
    await box.focus();
    await box.evaluate((el) => el.setSelectionRange(el.value.length, el.value.length));
    await page.keyboard.type(text);
    // The form takes the words up for saving 400 ms after the last key.
    await page.waitForTimeout(900);
  },
  async keep() {
    await keep.click();
    await banner.waitFor({ state: 'detached' });
  }
};

// The rows, the refusal and where the first row's parts stand, as the page has
// them, for a case that went wrong. `boxes` is [left, top, width, height].
const shown = () => page.evaluate(([id, conflict]) => {
  const all = (css) => [...document.querySelectorAll(`[data-block-id="${id}"] ${css}`)];
  const box = (el) => {
    const r = el.getBoundingClientRect();
    return [r.left, r.top, r.width, r.height].map(Math.round);
  };
  const parts = ['.bp-array-rows', '.bp-array-row', '.bp-array-row-body', 'summary', '.bp-array-row-actions'];
  return JSON.stringify({
    rows: all('input[name$=".name"]').map((i) => i.value),
    refusal: document.querySelector(conflict)?.innerText ?? null,
    boxes: Object.fromEntries(parts.map((css) => [css, all(css)[0] ? box(all(css)[0]) : null])),
    buttons: all('.bp-array-row button').slice(0, 6).map((b) => [b.getAttribute('phx-value-action'), b.disabled, ...box(b)])
  });
}, [block, '[data-bp-paper-conflict]']).catch((e) => e.message);

async function answer(step) {
  let said = 'done';
  noise.length = 0;
  try {
    await act[step.do](step);
  } catch (e) {
    said = `failed: ${step.do}: ${e.message.slice(0, 500)} ${await shown()} ${noise.join(' / ')}`;
  }
  process.stdout.write(`${said.replaceAll('\n', ' ')}\n`);
}

try {
  await answer({ do: 'open' });
  for (let step = await next(); step.do !== 'close'; step = await next()) await answer(step);
} finally {
  await browser.close();
}
process.exit(0);
