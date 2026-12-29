import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin });
const { origin, cookies } = JSON.parse((await lines[Symbol.asyncIterator]().next()).value);
lines.close();
process.stdin.unref?.();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
try {
  const context = await browser.newContext({ viewport: { width: 1600, height: 1000 } });
  context.setDefaultTimeout(8_000);
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
  const issue = 'https://github.com/example/project/issues/42';
  await context.route(issue, route => route.fulfill({ body: 'Issue 42' }));

  const page = await context.newPage();
  const board = origin + '/admin/projects';
  const card = id => page.locator(`article[data-doc-id="${id}"]`);
  const opener = (id, name) => card(id).getByRole('button', { name, exact: true });
  const focused = async target => {
    assert.ok(await target.evaluate(el => el === document.activeElement), String(target));
  };
  const notFocused = async target => {
    assert.equal(await target.evaluate(el => el === document.activeElement), false, String(target));
  };
  const tab = async target => {
    await page.keyboard.press('Tab');
    await focused(target);
  };
  const ring = async target => {
    assert.ok(await target.evaluate(el => {
      const style = getComputedStyle(el);
      return el.matches(':focus-visible') && style.outlineStyle !== 'none' &&
        parseFloat(style.outlineWidth) >= 2 && style.outlineColor !== 'transparent';
    }), 'the focused task needs a visible outline');
  };

  await page.goto(board);
  await page.locator('[data-phx-main].phx-connected').waitFor();
  const first = opener('first', 'First task');
  const next = opener('next', 'Next task');
  const link = card('next').getByRole('link');
  const done = opener('done', 'Shipped task');
  const close = page.getByRole('button', { name: 'Close task details', exact: true });
  await page.locator('[data-role=filters-toggle]').focus();
  await tab(first);
  await ring(first);
  await tab(next);
  await tab(link);
  await tab(done);
  await ring(done);
  await page.keyboard.press('Space');
  await page.locator('.bp-ledger [data-role=peek-title]').filter({ hasText: 'Shipped task' }).waitFor();
  await notFocused(close);
  await close.click();
  await page.waitForURL(board);

  const popup = context.waitForEvent('page');
  await link.click();
  const issuePage = await popup;
  await issuePage.waitForURL(issue);
  await issuePage.close();
  await link.focus();
  await page.keyboard.press('Shift+Tab');
  await focused(next);

  // The ExUnit process changes this task's priority and title over PubSub.
  process.stdout.write('focused\n');
  const updated = opener('next', 'Updated task');
  await updated.waitFor();
  assert.equal(await page.locator('.bp-deck > article').first().getAttribute('data-doc-id'), 'next');
  assert.equal(page.url(), board, 'the issue link also opened its card');
  await updated.press('Enter');
  await card('next').locator('[data-role=gantt]').waitFor();
  await page.waitForURL(board + '?expand=next');
  await opener('next', 'Details for Updated task').press('Enter');
  await card('next').locator('[data-role=peek-title]').filter({ hasText: 'Updated task' }).waitFor();

  // Collapsing the timeline moves the open details into the side panel.
  // The title behind the panel must not take focus from the disappearing control.
  await card('next').locator('[data-role=expand-close]').press('Enter');
  await page.locator('aside[data-role=peek] [data-role=peek-title]')
    .filter({ hasText: 'Updated task' }).waitFor();
  await notFocused(updated);
  await page.keyboard.press('Escape');
  await page.waitForURL(board + '?expand=none');
  await card('first').locator('[data-role=deck-state]').click();
  await card('first').locator('[data-role=gantt]').waitFor();
  await page.waitForURL(board + '?expand=first');

  await page.goto(board + '?group=goal');
  await page.locator('[data-phx-main].phx-connected').waitFor();
  await page.locator('[data-role=filters-toggle]').focus();
  await tab(updated);
  await ring(updated);
  await page.keyboard.press('Space');
  await page.waitForURL(board + '?group=goal&task=next');
  await close.waitFor();
  await notFocused(close);
  await close.click();
  await page.waitForURL(board + '?group=goal');
  await card('done').locator('[data-role=glyph]').click();
  await page.waitForURL(board + '?group=goal&task=done');

  await page.goto(board + '?group=label');
  await page.locator('[data-phx-main].phx-connected').waitFor();
  const second = updated.nth(1);
  await second.waitFor();
  const ids = await card('next').evaluateAll(cards => cards.map(el => el.id));
  assert.equal(ids.length, 2);
  assert.notEqual(ids[0], ids[1]);
  await second.press('Enter');
  await page.waitForURL(board + '?group=label&task=next');
  await close.waitFor();
  await notFocused(close);
  await page.keyboard.press('Escape');
  await page.waitForURL(board + '?group=label');
} finally {
  await browser.close();
}
