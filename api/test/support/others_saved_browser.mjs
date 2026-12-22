// Drives Chrome for others_saved_browser_test.exs. A person writes in a field
// and another saves the document: what does the page say, does it leave the
// writing alone, and can the text be copied?
import { isDeepStrictEqual } from 'node:util';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const ask = async (what) => {
  process.stdout.write(`@@${JSON.stringify(what)}\n`);
  return next();
};
const { origin, cookies, pages } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();

const LINE = '[data-others-saved]';
const SAID = `${LINE}.is-on:not([hidden])`;
const COPY = '[data-others-saved-copy]';
const OK = '[data-others-saved-ok]';
const NOTE = '#editor-form [name="doc[note]"]';
const LAST = '#editor-form [name="doc[last]"]';
const SIZES = { wide: { width: 1400, height: 900 }, phone: { width: 390, height: 844 } };

const wrong = [];
let current;
// `true`, or what was seen instead.
const check = (what, seen) => {
  if (seen === true) return;
  const line = `${current}: ${what}${seen === false ? '' : ` (${JSON.stringify(seen)})`}`;
  console.log(`WRONG  ${line}`);
  wrong.push(line);
};
const same = (seen, want) => isDeepStrictEqual(seen, want) || seen;

async function round({ view, size, id, path }) {
  current = `${view}, ${size}`;
  const context = await browser.newContext({ viewport: SIZES[size], locale: 'en-GB' });
  context.setDefaultTimeout(10_000);
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin });
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
  const page = await context.newPage();
  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  const note = page.locator(NOTE);
  await note.waitFor();
  check('nothing is said at first', (await page.locator(SAID).count()) === 0);

  // Where the person writes: the field, the caret in it, and where it is.
  const writing = () => note.evaluate((el) =>
    [document.activeElement === el, el.selectionStart, Math.round(el.getBoundingClientRect().top)]);
  // The other's save, seen in the field it changed.
  const others = async (last) => {
    await ask({ ask: 'save', id, last });
    await page.waitForFunction(([field, value]) => document.querySelector(field).value === value, [LAST, last]);
  };

  await note.click();
  await page.keyboard.press('Home');
  await page.keyboard.type('My ');
  const before = await writing();
  await others('from the other');
  await page.locator(SAID).waitFor();
  check('the focus, the caret and the form stay', same(await writing(), before));
  check('it says who saved', (await page.locator(`${LINE} [role=status]`).first().innerText()) ===
    'Someone else has saved this document since you opened it.');

  // In view, all of it, and nothing over it: both themes.
  for (const theme of ['light', 'dark']) {
    await page.evaluate((t) => { document.documentElement.dataset.theme = t; }, theme);
    const seen = await page.locator(LINE).evaluate((line) => {
      const box = line.getBoundingClientRect();
      const inside = [...line.querySelectorAll('p:not(:empty), button')].every((el) => {
        const b = el.getBoundingClientRect();
        const top = document.elementFromPoint(b.left + b.width / 2, b.top + b.height / 2);
        return b.left >= 0 && b.right <= innerWidth && b.bottom <= innerHeight && el.contains(top);
      });
      return [inside, line.scrollWidth <= line.clientWidth, box.height > 0];
    });
    check(`all of it is in view, ${theme}`, same(seen, [true, true, true]));
  }

  // Words the page has not sent yet: written and copied at once.
  await page.keyboard.type('own ');
  const written = await writing();
  await page.locator(COPY).click();
  const copied = page.locator('[data-others-saved-copied]');
  await page.waitForFunction((el) => document.querySelector(el).textContent, '[data-others-saved-copied]');
  check('it says that it copied', same(await copied.innerText(), 'Copied what is shown here.'));
  const clip = await page.evaluate(() => navigator.clipboard.readText());
  check('the text of each field, by its name', same(clip.replace(/\r/g, '').split('\n\n'), [
    'Title\nT0', 'Note\nMy own A note', 'Body\nWords in the text', 'Rows / Name\nIn a row', 'Last\nfrom the other',
  ]));
  check('a press on it leaves the writing alone', same(await writing(), written));

  // A browser that refuses.
  await page.evaluate(() => {
    Object.defineProperty(navigator.clipboard, 'writeText', { value: () => Promise.reject(new Error('no')) });
  });
  await page.locator(COPY).click();
  await page.waitForFunction((el) => /did not let/.test(document.querySelector(el).textContent), '[data-others-saved-copied]')
    .catch(() => check('it says that the browser refused', false));

  // By keyboard: on from the last field, OK, and back where one came from.
  await page.locator(LAST).focus();
  let presses = 0;
  let where;
  for (; presses < 25; presses += 1) {
    where = await page.evaluateHandle(() => document.activeElement);
    await page.keyboard.press('Tab');
    if (await page.evaluate((copy) => document.activeElement?.matches(copy), COPY)) break;
  }
  check('it can be reached by keyboard', presses < 25);
  await page.keyboard.press('Tab');
  check('and so can OK', await page.evaluate((ok) => document.activeElement.matches(ok), OK));
  await page.keyboard.press('Enter');
  check('OK takes it away', (await page.locator(SAID).count()) === 0);
  check('the focus is back where it came from', await where.evaluate((el) => document.activeElement === el));

  await others('from the other again');
  await page.waitForTimeout(300);
  check('it stays away when the other saves again', (await page.locator(SAID).count()) === 0);

  await ask({ ask: 'quiet' });
  await context.close();
}

for (const one of pages) {
  try {
    await round(one);
    console.log(`done   ${current}`);
  } catch (e) {
    // The page is still open: it is left as any other.
    await ask({ ask: 'quiet' });
    for (const context of browser.contexts()) await context.close();
    check('ended', e.message.slice(0, 1_500));
  }
}
await browser.close();
process.stdout.write(`@@${JSON.stringify({ ask: 'done', wrong })}\n`);
process.exit(0);
