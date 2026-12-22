// Drives Chrome for old_page_browser_test.exs. A page is open, the line goes,
// the server is updated, the line comes back: what does the person see, what
// can they do, and what is stored?
import { isDeepStrictEqual } from 'node:util';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const ask = async (what) => {
  process.stdout.write(`@@${JSON.stringify(what)}\n`);
  return next();
};
const { origin, cookies, form, others } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();

const MESSAGE = '[data-old-page]';
const BAR = `.studio-shell > ${MESSAGE}`;
const DIALOG = 'dialog[data-desk-item-dialog][open]';
const NAME = '#editor-form [name="doc[rows][0].name"]';

const wrong = [];
let current;
// `true`, or what was seen instead.
const check = (what, seen) => {
  if (seen === true) return;
  const line = `${current}: ${what}${seen === false ? '' : ` (${JSON.stringify(seen)})`}`;
  console.log(`WRONG  ${line}`);
  wrong.push(line);
};
// Can be pressed where it is: seen, not covered, not held by a dialog.
const reached = (locator) =>
  locator.click({ trial: true, timeout: 4_000 }).then(() => true, (e) => e.message.slice(0, 700));
const stored = ({ type, id }) => ask({ ask: 'stored', type, id });
// Until `test` holds of what is stored; the last seen when it never does.
const comes = async (doc, test) => {
  let last;
  for (let i = 0; i < 40; i += 1) {
    last = await stored(doc);
    if (test(last)) return true;
    await new Promise((done) => setTimeout(done, 100));
  }
  return last;
};

async function open(doc) {
  await ask({ ask: 'server', version: 'today' });
  const context = await browser.newContext({ viewport: { width: 1400, height: 900 }, locale: 'en-GB' });
  context.setDefaultTimeout(10_000);
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
  await context.addInitScript(() => {
    // The line. While it is cut, no socket opens. The page hears of the cut as
    // of a line that is gone (1006), not of a goodbye (1000): after that one
    // LiveView loads the page again.
    const sockets = new Set();
    let cut = false;
    window.__opened = 0;
    window.WebSocket = class extends window.WebSocket {
      constructor(url, protocols) {
        super(cut ? String(url).replace('/live/', '/cut/') : url, protocols);
        sockets.add(this);
        if (!cut) this.addEventListener('open', () => { window.__opened += 1; });
      }

      set onclose(hear) {
        super.onclose = () => hear.call(this, new CloseEvent('close', { code: 1006 }));
      }
    };
    window.__line = (on) => {
      cut = !on;
      if (cut) for (const socket of sockets) socket.close(4000, 'cut');
      sockets.clear();
    };
  });
  const page = await context.newPage();
  page.on('dialog', (dialog) => dialog.accept());
  await page.goto(origin + doc.path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  return page;
}

// The line goes, `meanwhile` is done, and the line comes back to a server of
// another version.
async function updated(page, meanwhile) {
  await page.evaluate(() => { window.__same = window.__opened; });
  await ask({ ask: 'quiet' });
  await page.evaluate(() => window.__line(false));
  await page.locator('[data-phx-main].phx-client-error').waitFor();
  await ask({ ask: 'server', version: 'next' });
  await meanwhile();
  await page.evaluate(() => window.__line(true));
  await page.waitForFunction(() => window.__opened > (window.__same || 0));
  // Else the test has seen a page loaded anew, or one that never lost its line.
  check('the same page, on a new line', await same(page));
  await page.locator(MESSAGE).first().waitFor({ state: 'attached' });
}

// The dialog the person had open. Shut by the reconnect, it is opened again, so
// the rest is seen too.
async function stillOpen(page) {
  const open = await page.locator(DIALOG).count();
  check('the item\'s dialog is still open', open === 1);
  if (open === 0) await page.locator('[data-desk-item-open]').first().click();
}

const same = (page) => page.evaluate(() => window.__same > 0);
const close = async (page) => {
  await ask({ ask: 'quiet' });
  await page.context().close();
};

// What the message is drawn beside is not drawn again with it.
async function writing() {
  current = 'a field being written in, its words not stored';
  const page = await open(form);
  await page.locator('[data-desk-item-open]').first().click();
  await page.locator(NAME).click();
  // Without an event: no script of the page knows of these words.
  await page.locator(NAME).evaluate((el) => { el.value = 'First, not stored'; window.__field = el; });
  await updated(page, async () => {});
  const kept = await page.evaluate(() => [window.__field.value, document.activeElement === window.__field]);
  await stillOpen(page);
  check('the words and the focus stay', isDeepStrictEqual(kept, ['First, not stored', true]) || kept);
  await close(page);
}

async function withDialog() {
  current = 'a form, an item open in its dialog';
  const page = await open(form);
  await page.locator('[data-desk-item-open]').first().click();
  await page.locator(DIALOG).waitFor();
  await page.locator(NAME).click();
  await page.keyboard.press('End');
  await page.keyboard.type(' online');
  const online = (doc) => doc.content.rows[0].name === 'First online';
  check('what was written before the update is stored', await comes(form, online));
  const before = await stored(form);

  await updated(page, () => page.keyboard.type(' offline'));
  await stillOpen(page);
  check('the message and Reload are in the dialog', await reached(page.locator(`${DIALOG} ${MESSAGE} a`)));
  await page.locator(NAME).click();
  await page.keyboard.press('ControlOrMeta+a');
  const marked = await page.evaluate(() => getSelection().toString());
  check('what was written can be marked and copied', marked === 'First online offline' || marked);

  await page.keyboard.press('End');
  await page.keyboard.type(' and more');
  await page.waitForTimeout(2_500);
  check('nothing written on the old page is stored', isDeepStrictEqual(await stored(form), before));
  check('the page is not loaded again by itself', await same(page));

  await page.locator(`${DIALOG} .dk-item-close`).click();
  check('the bar and Reload can be reached', await reached(page.locator(`${BAR} a`)));
  const room = await page.evaluate((selector) => {
    const box = (s) => document.querySelector(s).getBoundingClientRect();
    return [box(selector).bottom <= box('#desk-panes').top, box('#desk-panes').bottom <= innerHeight];
  }, BAR);
  check('the bar covers nothing, and pushes nothing off the page', isDeepStrictEqual(room, [true, true]) || room);
  for (const field of ['title', 'last']) {
    check(`the field ${field} can be reached`, await reached(page.locator(`#editor-form [name="doc[${field}]"]`)));
  }

  await ask({ ask: 'quiet' });
  await page.locator(`${BAR} a`).click();
  await page.waitForFunction(() => window.__same === undefined);
  await page.locator('[data-phx-main].phx-connected').waitFor();
  await page.locator(NAME).waitFor({ state: 'attached' });
  check('Reload: today\'s page, no message', (await page.locator(MESSAGE).count()) === 0);
  const name = await page.locator(NAME).inputValue();
  check('it shows what is stored', name === 'First online' || name);
  await page.locator('#editor-form [name="doc[title]"]').click();
  await page.keyboard.press('End');
  await page.keyboard.type(' again');
  check('and what is written in it is stored', await comes(form, (doc) => doc.title === 'T0 again'));
  await close(page);
}

async function stays(doc) {
  current = `${doc.type}, ${doc.id}`;
  const page = await open(doc);
  const canvas = page.locator('#desk-panes bp-paper-canvas');
  const write = async (words) => {
    await page.keyboard.press('End');
    await page.keyboard.type(words);
  };
  if (doc.words) await canvas.getByText(doc.words).first().click();
  else await page.locator('.sheet-grid-wrap').first().waitFor();
  await page.waitForTimeout(1_000);
  const before = await stored(doc);

  await updated(page, async () => { if (doc.words) await write(' offline'); });
  await page.waitForTimeout(2_500);
  check('the page is not loaded again by itself', await same(page));
  check('the bar and Reload can be reached', await reached(page.locator(`${BAR} a`)));
  if (doc.words) {
    const text = await canvas.first().evaluate((el) => (el.shadowRoot || el).textContent);
    check('what was written is still there to copy', text.includes(`${doc.words} offline`) || text);
    await canvas.getByText(doc.words).first().click();
    await write(' more');
    await page.waitForTimeout(2_000);
  } else {
    check('the sheet is still there', await page.locator('.sheet-grid-wrap').first().isVisible());
  }
  const after = await stored(doc);
  check('nothing written on the old page is stored', isDeepStrictEqual(after, before) || after);
  await close(page);
}

for (const step of [writing, withDialog, ...others.map((doc) => () => stays(doc))]) {
  try {
    await step();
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
