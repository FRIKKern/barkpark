// Drives Chrome for rejoin_words_browser_test.exs: a person writes in a row of
// a document while the line is down.
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const ask = async (what) => {
  process.stdout.write(`@@${JSON.stringify(what)}\n`);
  return next();
};
const { origin, cookies, desk, classic } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();

const DIALOG = 'dialog[data-desk-item-dialog][open]';
// In the first row, wherever it is by now, and whether its dialog is open.
const ROW = '#editor-form [data-row-key="a"]';
const NAME = `${ROW} input[name$="].name"]`;
const TEXT = `${ROW} .bp-rte-body`;
const BANNER = '[data-test-id="doc-conflict-banner"]';

const wrong = [];
let current;
const check = (what, seen, want) => {
  if (JSON.stringify(seen) === JSON.stringify(want)) return;
  const line = `${current}: ${what}: ${JSON.stringify(seen)}, not ${JSON.stringify(want)}`;
  console.log(`WRONG  ${line}`);
  wrong.push(line);
};

const words = (blocks) => blocks.map((b) => b.children.map((c) => c.text).join('')).join('\n');
const read = async (id) => {
  const { rows, blurb } = await ask({ ask: 'stored', id });
  return { rows: rows.map((r) => [r._key, r.name, words(r.text)]), blurb: blurb.en };
};
// What is stored once it is `want`, or after a while when it never is.
const comes = async (id, want) => {
  let last;
  for (let i = 0; i < 50; i += 1) {
    last = await read(id);
    if (JSON.stringify(last) === JSON.stringify(want)) break;
    await new Promise((done) => setTimeout(done, 100));
  }
  return last;
};

async function visit(path) {
  const context = await browser.newContext({ viewport: { width: 1500, height: 1000 }, locale: 'en-GB' });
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
  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  return page;
}

async function cut(page) {
  await ask({ ask: 'quiet' });
  await page.evaluate(() => { window.__same = window.__opened; window.__line(false); });
  await page.locator('[data-phx-main].phx-client-error').waitFor();
}

async function back(page) {
  await page.evaluate(() => window.__line(true));
  await page.locator('[data-phx-main].phx-connected').waitFor();
  // Else the test has seen a page loaded anew, or one that never lost its line.
  const line = await page.evaluate(() => [window.__same > 0, window.__opened > window.__same]);
  check('the same page, on a new line', line, [true, true]);
}

// The first row open, the line cut, a word typed in its short text and in its
// rich text, and what `other` saves meanwhile.
async function writes(page, id, other) {
  await page.locator('[data-desk-item-open]').first().click();
  await page.locator(DIALOG).waitFor();
  await cut(page);
  await page.locator(NAME).click();
  await page.keyboard.press('End');
  await page.keyboard.type(' offline');
  await page.locator(TEXT).click();
  await page.keyboard.press('ControlOrMeta+End');
  await page.keyboard.type(' offline');
  await ask({ ask: 'other', id, ...other });
  await back(page);
}

const shown = async (page) => ({
  name: await page.locator(NAME).inputValue(),
  text: (await page.locator(TEXT).evaluate((el) => el.textContent)).trim().replace(/\u00a0/g, ' '),
});
const MINE = { name: 'First offline', text: 'Some words offline' };

const leave = async (page) => {
  await ask({ ask: 'quiet' });
  await page.context().close();
};

async function alone() {
  // The line has already gone and come back on a page with no form.
  const page = await visit(desk);
  const row = page.locator('a[data-desk-row][href*="alone"]').first();
  await row.waitFor();
  await cut(page);
  await back(page);
  await row.click();
  await writes(page, 'alone', { rows: { b: { name: 'Their second', text: 'Their other words' } } });

  const want = {
    rows: [['a', MINE.name, MINE.text], ['b', 'Their second', 'Their other words']],
    blurb: '<p>Their blurb</p>',
  };
  check('both are stored, and theirs in the fields left alone', await comes('alone', want), want);
  check('the page shows them', await shown(page), MINE);
  check('no conflict', await page.locator(BANNER).count(), 0);
  await leave(page);
}

async function same() {
  const page = await visit(`${desk};same`);
  await writes(page, 'same', { rows: { a: { name: 'Their first', text: 'Their words' } } });
  await page.locator(BANNER).waitFor({ state: 'attached' }).catch(() => {});
  await page.waitForTimeout(2_500);
  const want = {
    rows: [['a', 'Their first', 'Their words'], ['b', 'Second', 'Other words']],
    blurb: '<p>Their blurb</p>',
  };
  check('theirs stays stored', await read('same'), want);
  check('mine are still on the page', await shown(page), MINE);
  check('the page says so', await page.locator(BANNER).count(), 1);
  await leave(page);
}

async function moved() {
  const page = await visit(`${desk};moved`);
  await writes(page, 'moved', { front: true, rows: {} });
  const want = ['a', MINE.text];
  let last;
  for (let i = 0; i < 50; i += 1) {
    last = await read('moved');
    if (last.rows[1][2] === MINE.text) break;
    await page.waitForTimeout(100);
  }
  check('the rich text is stored in its own row', [last.rows[1][0], last.rows[1][2]], want);
  check('their new row is as they made it', last.rows[0], ['z', 'Their row', 'Their row\'s words']);
  check('the row after it too', last.rows[2], ['b', 'Second', 'Other words']);
  check('the page shows what I wrote', await shown(page), MINE);
  await leave(page);
}

// A word at the end of each field; the last one keeps the caret.
async function typed(page, names) {
  for (const name of names) {
    await page.locator(`#editor-form [name="${name}"]`).click();
    await page.keyboard.press('ControlOrMeta+End');
    await page.keyboard.type(' offline');
  }
}

// What each field shows, and what is stored once it is what they show.
async function kept(page, id, names, want) {
  const now = ({ title, short, long, lang }) => {
    const all = { 'doc[title]': title, 'doc[short]': short, 'doc[long]': long, 'doc[lang].en': lang.en };
    return names.map((name) => all[name]);
  };
  let last;
  for (let i = 0; i < 50; i += 1) {
    last = now(await ask({ ask: 'stored', id }));
    if (JSON.stringify(last) === JSON.stringify(want)) break;
    await page.waitForTimeout(100);
  }
  check('all are stored', last, want);
  const seen = [];
  for (const name of names) seen.push(await page.locator(`#editor-form [name="${name}"]`).inputValue());
  check('the page shows them', seen, want);
}

const left = (path, id) => async () => {
  const page = await visit(path);
  const names = ['doc[short]', 'doc[long]', 'doc[title]'];
  await page.locator(`#editor-form [name="${names[0]}"]`).waitFor();
  check('the view asked for', new URL(page.url()).pathname, path);
  await cut(page);
  await typed(page, names);
  await back(page);
  await kept(page, id, names, ['Short offline', 'Long offline', `Document ${id} offline`]);
  check('no conflict', await page.locator(BANNER).count(), 0);
  await leave(page);
};

// The server cannot tell who changed a language's text: it goes with the whole
// form, and the short text beside it is stored all the same.
async function language() {
  const page = await visit(`${desk};language`);
  const names = ['doc[short]', 'doc[lang].en'];
  await page.locator(`#editor-form [name="${names[0]}"]`).waitFor();
  await cut(page);
  await typed(page, names);
  await page.locator('#editor-form [name="doc[title]"]').click();
  await back(page);
  await kept(page, 'language', names, ['Short offline', 'English offline']);
  await leave(page);
}

// A field the server cannot tell about, with the title, both left. The answer to
// the title draws the form again. `theirs`: another editor changes the title.
const beside = (path, id, name, value, theirs = '') => async () => {
  const page = await visit(path);
  const box = page.locator(`#editor-form [name="doc[${name}]"]`);
  await box.waitFor();
  await cut(page);
  await typed(page, ['doc[title]']);
  await box.fill(value);
  await page.locator('#editor-form [name="doc[short]"]').click();
  if (theirs) await ask({ ask: 'other', id, rows: {}, title: `${theirs}Document ${id}` });
  await back(page);
  const want = [`${theirs}Document ${id} offline`, value];
  let last;
  for (let i = 0; i < 50; i += 1) {
    const doc = await ask({ ask: 'stored', id });
    last = [doc.title, String(doc[name])];
    if (JSON.stringify(last) === JSON.stringify(want)) break;
    await page.waitForTimeout(100);
  }
  check('both are stored', last, want);
  // A save still on its way could put the old value back.
  await page.waitForTimeout(1_500);
  const doc = await ask({ ask: 'stored', id });
  check('they stay stored', [doc.title, String(doc[name])], want);
  check('the page shows them',
    [await page.locator('#editor-form [name="doc[title]"]').inputValue(), await box.inputValue()], want);
  await leave(page);
};

// In the page. LiveView sends the forms that are not the editor's once more as it
// joins again, and draws the page when they are answered. From that question on, what
// the server says waits for `__say`.
const holdBack = () => {
  const own = window.WebSocket.prototype;
  const native = Object.getPrototypeOf(own);
  const hearing = Object.getOwnPropertyDescriptor(native, 'onmessage');
  const copy = () => document.getElementById('desk-panes')?.phxPrivate?.['data-phx-ref-lock'];
  const moment = { asked: false, pushed: false, drawn: null };
  window.__moment = moment;
  let waiting = null;
  let old;
  own.send = function send(frame) {
    const [, , , kind, payload] = typeof frame === 'string' ? JSON.parse(frame) : [];
    if (kind === 'event' && payload.type === 'form' && !moment.asked) {
      moment.asked = true;
      waiting = [];
    }
    if (kind === 'event' && payload.event === 'desk-presence-field' && moment.asked && !moment.pushed) {
      moment.pushed = true;
      old = copy();
    }
    native.send.call(this, frame);
  };
  Object.defineProperty(own, 'onmessage', {
    configurable: true,
    get: hearing.get,
    set(hear) {
      hearing.set.call(this, (e) => (waiting ? waiting.push(() => hear(e)) : hear(e)));
    },
  });
  // Each in a turn of its own, as they come from a line.
  window.__say = async () => {
    while (waiting.length) {
      waiting.shift()();
      await new Promise((next) => { setTimeout(next); });
    }
    waiting = null;
  };
  // Right after the rejoin's patch, before anything else is heard.
  window.addEventListener('phx:page-loading-stop', ({ detail }) => {
    if (detail?.kind !== 'initial' || moment.drawn) return;
    moment.drawn = {
      locked: !!document.getElementById('desk-panes')?.hasAttribute('data-phx-ref-lock'),
      onCopy: !!copy()?.querySelector('#editor-form') && copy() !== old,
    };
  });
};
const MISSED = 'the moment was missed, so this says nothing of the words';
const reached = (page, what) => page.waitForFunction((one) => window.__moment[one], what)
  .catch((e) => { throw new Error(`${MISSED}: not ${what}: ${e.message}`); });

// The desk says which field the person is in, and the answer is on its way as the page
// is drawn again: the panes are locked, and LiveView draws on a copy of them.
async function locked() {
  const want = {
    'doc[short]': 'Short offline',
    'doc[long]': 'Long offline',
    'doc[lang].en': 'English offline',
    'doc[title]': 'Document locked offline',
  };
  const page = await visit(`${desk};locked`);
  const field = (name) => page.locator(`#editor-form [name="${name}"]`);
  await field('doc[short]').waitFor();
  await cut(page);
  await page.evaluate(holdBack);
  await typed(page, Object.keys(want));
  // Left while the line is down, so nothing waits to be posted when it is back.
  await field('doc[count]').click();
  const returned = back(page);
  returned.catch(() => {});
  await reached(page, 'asked');
  await field('doc[day]').click();
  await reached(page, 'pushed');
  await page.evaluate(() => window.__say());
  await returned;
  const drawn = await page.evaluate(() => window.__moment.drawn);
  if (!drawn?.locked || !drawn.onCopy) throw new Error(`${MISSED}: drawn ${JSON.stringify(drawn)}`);
  console.log('       the page was drawn on a copy of the locked panes');

  const look = async () => {
    const doc = await ask({ ask: 'stored', id: 'locked' });
    const is = { 'doc[short]': doc.short, 'doc[long]': doc.long, 'doc[lang].en': doc.lang.en, 'doc[title]': doc.title };
    const told = (await page.locator('[data-test-id="told-banner"]').allTextContents()).join(' ');
    const all = [];
    for (const [name, words] of Object.entries(want)) {
      const shows = await field(name).inputValue();
      const how = is[name] === words && shows === words ? 'stored' : told.includes(words) ? 'told' : 'gone';
      all.push({ name, how, stored: is[name], shows });
    }
    return all;
  };
  const gone = (all) => all.filter(({ how }) => how === 'gone');
  for (let i = 0; i < 50 && gone(await look()).length; i += 1) await page.waitForTimeout(100);
  // A save still on its way could put the old value back.
  await page.waitForTimeout(1_500);
  const last = await look();
  console.log(`       ${last.map(({ name, how }) => `${name} ${how}`).join(', ')}`);
  check('neither stored and shown nor told', gone(last), []);
  await leave(page);
}

for (const [what, step] of [
  ['another editor saved other fields', alone],
  ['another editor saved the same fields', same],
  ['another editor put a row in front', moved],
  ['texts at the top, in the desk', left(`${desk};left`, 'left')],
  ['texts at the top, in the classic view', left(`${classic}/classic`, 'classic')],
  ['a language\'s text too', language],
  ['a title and a number, in the classic view', beside(`${classic}/count`, 'count', 'count', '57')],
  ['a title and a date, in the classic view', beside(`${classic}/day`, 'day', 'day', '2026-02-03')],
  ['the same, and theirs in the title', beside(`${classic}/both`, 'both', 'count', '57', 'Theirs: ')],
  ['the page drawn while its panes are locked', locked],
]) {
  current = what;
  try {
    await step();
    console.log(`done   ${current}`);
  } catch (e) {
    // The page is still open: it is left as any other.
    await ask({ ask: 'quiet' });
    for (const context of browser.contexts()) await context.close();
    check('ended', e.message.slice(0, 1_500), 'as it should');
  }
}
await browser.close();
process.stdout.write(`@@${JSON.stringify({ ask: 'done', wrong })}\n`);
process.exit(0);
