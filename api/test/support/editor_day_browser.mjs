// An editor's hand in Chrome for editor_day_browser_test.exs: opens a
// document, does the steps in order, and waits until the page has saved.
//
//   node editor_day_browser.mjs <origin> <path>   (one JSON line on stdin:
//   {cookies, steps}; a step is [verb, ...args])
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [origin, path] = process.argv.slice(2);
const input = createInterface({ input: process.stdin });
const line = await new Promise((resolve) => input.once('line', resolve));
input.close();
const { cookies, steps } = JSON.parse(line);

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
try {
  const context = await browser.newContext();
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })),
  );
  const page = await context.newPage();
  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  await page.locator('#editor-form').waitFor();

  const verbs = {
    focus: (selector) => page.locator(selector).first().click(),
    // The caret at the end of a rich text, as after a click behind the last word.
    end: async (selector) => {
      await page.locator(selector).first().click();
      await page.evaluate((s) => {
        const range = document.createRange();
        range.selectNodeContents(document.querySelector(s));
        range.collapse(false);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
      }, selector);
    },
    type: (text) => page.keyboard.type(text, { delay: 30 }),
    press: (key) => page.keyboard.press(key),
    click: (selector) => page.locator(selector).first().click(),
    pause: (ms) => page.waitForTimeout(ms),
    // A paste as the clipboard of Word, Google Docs or a web page holds it:
    // both the text and the HTML.
    paste: (selector, text, html) =>
      page.locator(selector).first().evaluate(
        (el, { text, html }) => {
          const data = new DataTransfer();
          data.setData('text/plain', text);
          if (html) data.setData('text/html', html);
          el.dispatchEvent(
            new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }),
          );
        },
        { text, html },
      ),
  };
  for (const [verb, ...args] of steps) await verbs[verb](...args);
  await page.waitForTimeout(1500);
  process.stdout.write('done\n');
} finally {
  await browser.close();
}
