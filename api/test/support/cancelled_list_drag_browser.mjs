// Drives Chrome for cancelled_list_drag_browser_test.exs. The drag is a
// finger's: a touch is what the system can take away from a page in the middle.
import { drive, settled, visit } from './studio_page.mjs';

const ROW = '#editor-form li[data-row-key]';

// The rows from the top down, as drawn: a drag moves them without moving them
// in the document.
const drawn = (page) => page.$$eval(ROW, (rows) => rows
  .map((row) => ({ key: row.dataset.rowKey, top: row.getBoundingClientRect().top }))
  .sort((a, b) => a.top - b.top)
  .map((row) => row.key));

await drive({
  context: { hasTouch: true },
  acts: {
    async open({ page, origin, path }) {
      await visit(page, origin + path);
      await page.waitForFunction((row) => document.querySelectorAll(row).length === 3, ROW);
      await settled(page);
      return { rows: await drawn(page) };
    },

    // The first row is dragged under the last. `how` is how the drag ends:
    // touchEnd when the finger is lifted, touchCancel when the system takes it.
    async drag({ page, context, how }) {
      await settled(page);
      const [first] = await drawn(page);
      const handle = page.locator(`${ROW}[data-row-key="${first}"] > [data-desk-item-handle]`);
      await handle.scrollIntoViewIfNeeded();
      const from = await handle.boundingBox();
      const ends = await page.$$eval(ROW, (rows) => rows.map((row) => row.getBoundingClientRect().bottom));
      const x = from.x + from.width / 2;
      const y = from.y + from.height / 2;
      const under = Math.max(...ends) - 3;

      const finger = await context.newCDPSession(page);
      const touch = (type, touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints });
      await touch('touchStart', [{ x, y }]);
      await page.locator(`${ROW}[data-moving]`).waitFor();
      for (let step = 1; step <= 8; step += 1)
        await touch('touchMove', [{ x, y: y + ((under - y) * step) / 8 }]);
      // The row is held under the others before the drag ends.
      await page.waitForFunction(([row, key]) => {
        const rows = [...document.querySelectorAll(row)];
        const top = (el) => el.getBoundingClientRect().top;
        const held = rows.find((el) => el.dataset.rowKey === key);
        return rows.every((el) => el === held || top(el) < top(held));
      }, [ROW, first]);
      const during = await drawn(page);
      await touch(how, []);
      await page.locator(`${ROW}[data-moving]`).waitFor({ state: 'detached' });
      await finger.detach();
      await settled(page);
      return { during, rows: await drawn(page), pressed: await handle.getAttribute('aria-pressed') };
    },

    async write({ page, text }) {
      await page.locator('#editor-form [name="doc[other]"]').fill(text);
    },

    async look({ page }) {
      await settled(page);
      return { rows: await drawn(page) };
    }
  }
});
