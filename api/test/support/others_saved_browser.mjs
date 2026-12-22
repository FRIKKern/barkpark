// Drives Chrome for others_saved_browser_test.exs. A person writes in a field
// and another saves the document: when does the page say so, does it leave the
// writing alone, can the text be copied, and does Reload open the page anew?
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
const DRAWN = `${LINE}.is-on`;
const SAID = `${DRAWN}[data-shown="on"]`;
const COPY = '[data-others-saved-copy]';
const RELOAD = '[data-others-saved-reload]';
const CLOSE = '[data-others-saved-close]';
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

  // No box in use, nothing unsaved: the line waits.
  await others('while nobody writes');
  await page.locator(DRAWN).waitFor({ state: 'attached' });
  check('it waits while no box is in use', (await page.locator(SAID).count()) === 0);

  await note.click();
  await page.locator(SAID).waitFor();
  check('it is there when a box is taken in use, and leaves the focus', (await writing())[0]);
  await page.keyboard.press('Home');
  await page.keyboard.type('My ');
  const before = await writing();
  await others('from the other');
  check('the focus, the caret and the form stay', same(await writing(), before));
  const words = 'Someone else has saved this document. Copy your text, then reload before you write on.';
  check('it says what has happened and what to do',
    same(await page.locator('[data-others-saved-words]').innerText(), words));
  check('it is read aloud', same(await page.locator('[data-others-saved-said][role=status]').textContent(), words));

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

  const away = async (what) => check(what, (await page.locator(SAID).count()) === 0);
  // Later, by the page's own clock.
  const later = (minutes) => page.evaluate((m) => {
    const now = Date.now.bind(Date);
    Date.now = () => now() + m * 60_000;
  }, minutes);

  // The cross, with the mouse: the writing is left alone.
  const kept = await writing();
  await page.locator(CLOSE).click();
  await away('the cross takes it away');
  check('and leaves the writing alone', same(await writing(), kept));
  await others('at once');
  await page.waitForTimeout(300);
  await away('it stays away when the other saves again');
  await later(6);
  await others('six minutes later');
  await page.locator(SAID).waitFor().catch(() => check('it is back after five minutes', false));

  await page.locator(CLOSE).click();
  await page.locator(LAST).click();
  await away('another box in use does not bring it back');
  await page.keyboard.type('!');
  await page.locator(SAID).waitFor().catch(() => check('writing in another box does', false));
  await page.waitForTimeout(600);

  // By keyboard: on from the last field, the cross, and back where one came from.
  let presses = 0;
  let where;
  for (; presses < 25; presses += 1) {
    where = await page.evaluateHandle(() => document.activeElement);
    await page.keyboard.press('Tab');
    if (await page.evaluate((copy) => document.activeElement?.matches(copy), COPY)) break;
  }
  check('it can be reached by keyboard', presses < 25);
  await page.keyboard.press('Tab');
  check('and so can Reload', await page.evaluate((sel) => document.activeElement.matches(sel), RELOAD));
  await page.keyboard.press('Tab');
  check('and the cross', await page.evaluate((sel) => document.activeElement.matches(sel), CLOSE));
  await page.keyboard.press('Enter');
  await away('Enter on the cross takes it away');
  check('the focus is back where it came from', await where.evaluate((el) => document.activeElement === el));
  await note.click();
  await page.keyboard.press('End');
  await page.keyboard.type(' again');
  await page.waitForTimeout(600);
  await away('a second cross holds, also in another box');

  // Reload, pressed with words that are not sent yet: they are saved first.
  await later(6);
  await others('much later');
  await page.locator(SAID).waitFor();
  await note.click();
  await page.keyboard.press('End');
  const [was] = await ask({ ask: 'pages', id });
  await page.keyboard.type(' and last words');
  await page.locator(RELOAD).click();
  let pages = [];
  for (let i = 0; i < 60 && !(pages.length === 1 && pages[0].page !== was.page); i += 1) {
    await page.waitForTimeout(100);
    pages = await ask({ ask: 'pages', id });
  }
  check('Reload opens the page anew, not as one that lost its line',
    (pages.length === 1 && pages[0].page !== was.page && pages[0].rejoined === false) || pages);
  await page.locator(NOTE).waitFor();
  const last = await page.locator(NOTE).inputValue();
  check('the words written just before are there', last.endsWith(' again and last words') || last);
  check('and nothing is said', (await page.locator(DRAWN).count()) === 0);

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
