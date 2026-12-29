// desk_tasks_sidebar_test.exs changes a task between drawing Done and pressing Enter.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const input = createInterface({ input: process.stdin });
const lines = input[Symbol.asyncIterator]();
const { url, cookies, action, done, a, b } = JSON.parse((await lines.next()).value);
const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({ viewport: { width: 1500, height: 900 }, locale: 'en-GB' });
context.setDefaultTimeout(8_000);
await context.addCookies(Object.entries(cookies).map(([name, value]) =>
  ({ name, value, url: new URL(url).origin })));
const page = await context.newPage();
const panel = page.locator('#dk-tasks');
const more = panel.locator('[phx-click="more-done"]');
const completed = panel.locator('.tasks-done .task-title');

async function step(name) {
  process.stdout.write(name + '\n');
  assert.equal((await lines.next()).value, 'go');
}

async function checkRows(expected, all) {
  const ids = async (rows) => rows.evaluateAll((buttons) =>
    buttons.map((button) => button.getAttribute('phx-value-id')));
  assert.deepEqual(await ids(completed), expected);
  assert.deepEqual((await ids(panel.locator('.task-title'))).sort(), all.toSorted());
}

async function checkFocus(id) {
  const actual = await page.evaluate(() => {
    const el = document.activeElement;
    const rect = el.getBoundingClientRect();
    const hit = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2);
    return { id: el.id, visible: el.checkVisibility() && el.contains(hit) };
  });
  assert.deepEqual(actual, { id, visible: true });
}

async function refresh(title) {
  await step(title);
  await panel.locator('#dk-task-' + b).filter({ hasText: title }).waitFor();
}

try {
  await page.goto(url, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  await page.locator('#dk-tasks-btn').click();
  await panel.locator('.tasks-done > summary').click();
  await more.focus();
  await checkRows(done.slice(0, 50), [a, b, ...done.slice(0, 50)]);
  await step('change');
  await page.keyboard.press('Enter');
  await more.waitFor({ state: 'detached' });

  const expected = action === 'complete' ? [a, ...done] : done.slice(0, 50);
  const target = action === 'complete' ? 'dk-task-' + a : 'dk-tasks-end';
  await checkRows(expected, [a, b, ...done]);
  await checkFocus(target);
  await refresh('First refresh');
  await checkFocus(target);
  await checkRows(expected, [a, b, ...done]);

  await panel.locator('#dk-tasks-tab-all').focus();
  await refresh('Second refresh');
  await checkFocus('dk-tasks-tab-all');
  await step('close');
} finally {
  await browser.close();
  input.close();
}
process.exit(0);
