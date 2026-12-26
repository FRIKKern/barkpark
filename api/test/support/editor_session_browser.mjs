// Drives Chrome for editor_session_browser_test.exs: an editor's session on
// the desk, step by step. After each step `check` waits until what is stored
// is what the editor wrote, and until the page shows the same. A wait is for a
// state; its limit only ends a run where that state never comes.
//
// The test on the other end answers one question per "@@" line (`ask`).
import { createInterface } from 'node:readline';
import { isDeepStrictEqual } from 'node:util';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const log = (text) => process.stdout.write(text.replace(/^@@/gm, '@ @') + '\n');
const ask = async (what, more = {}) => {
  process.stdout.write(`@@${JSON.stringify({ ask: what, ...more })}\n`);
  return next();
};

const { part, origin, desk } = await next();
const LIMIT = 8_000;

async function until(read, ok, limit = LIMIT) {
  const end = Date.now() + limit;
  for (;;) {
    const value = await read();
    if (ok(value)) return { ok: true, value };
    if (Date.now() > end) return { ok: false, value };
    await new Promise((done) => setTimeout(done, 60));
  }
}

// ── What is stored, and what the page shows, in the same words ─────────────

const block = (key, text) => ({
  _type: 'block', _key: key, style: 'normal', markDefs: [],
  children: [{ _type: 'span', _key: `${key}s`, text, marks: [] }],
});

// Runs of `[text, marks]` as one string: "a [strong:b] c".
function runs(parts) {
  const out = [];
  for (const [text, marks] of parts) {
    const mark = [...new Set(marks)].sort().join('+');
    if (!text) continue;
    const last = out[out.length - 1];
    if (last && last[1] === mark) last[0] += text;
    else out.push([text, mark]);
  }
  return out.map(([text, mark]) => (mark ? `[${mark}:${text}]` : text)).join('').replace(/\u00a0/g, ' ');
}

// A rich text as one line per block with words in it: "h2: The words".
function textOf(blocks) {
  if (!Array.isArray(blocks)) return blocks ? [`not blocks: ${JSON.stringify(blocks)}`] : [];
  return blocks.map((b) => {
    if (b._type !== 'block') return `custom: ${b._type}`;
    const defs = Object.fromEntries((b.markDefs || []).map((d) => [d._key, d.href || d.url || d._type]));
    const words = runs((b.children || []).map((s) => [s.text ?? `{${s._type}}`, (s.marks || []).map((m) => defs[m] || m)]));
    return `${b.listItem || b.style || 'normal'}: ${words}`;
  }).filter((line) => !/^\w+: \s*$/.test(line));
}

const seen = (doc) => doc && {
  title: doc.title ?? '',
  intro: doc.content.intro ?? '',
  kind: doc.content.kind ?? '',
  kicker: doc.content.main?.kicker ?? '',
  main: textOf(doc.content.main?.text),
  tags: doc.content.tags ?? [],
  rows: (doc.content.rows ?? []).map((r) => ({ heading: r.heading ?? '', text: textOf(r.text) })),
  nob: doc.content.ingress?.nob ?? '',
  eng: doc.content.ingress?.eng ?? '',
};

const shown = async (page) => {
  const raw = await page.evaluate(() => {
    const NAMES = { B: 'strong', STRONG: 'strong', I: 'em', EM: 'em', U: 'underline', S: 'strike-through', STRIKE: 'strike-through', DEL: 'strike-through', CODE: 'code' };
    const form = document.getElementById('editor-form');
    if (!form) return null;
    const value = (name) => form.elements.namedItem(name)?.value ?? '';
    const body = (wrap) => {
      const out = [];
      let line = null;
      const walk = (node, kind, marks) => {
        if (node.nodeType === 3) {
          if (!line) { line = [kind, []]; out.push(line); }
          line[1].push([node.data, marks]);
          return;
        }
        if (node.nodeType !== 1) return;
        const tag = node.tagName;
        if (tag === 'BR') { if (line) line[1].push(['\n', marks]); return; }
        const isBlock = /^(P|DIV|H[1-6]|LI|UL|OL|BLOCKQUOTE)$/.test(tag);
        if (isBlock) line = null;
        const own = tag === 'LI' ? (node.parentNode.tagName === 'OL' ? 'number' : 'bullet')
          : /^H[1-6]$/.test(tag) ? tag.toLowerCase() : tag === 'BLOCKQUOTE' ? 'blockquote' : kind;
        const more = NAMES[tag] ? [NAMES[tag]] : tag === 'A' ? [node.getAttribute('href')] : [];
        for (const child of node.childNodes) walk(child, own, [...marks, ...more]);
        if (isBlock) line = null;
      };
      for (const child of wrap.querySelector('.bp-rte-body').childNodes) walk(child, 'normal', []);
      return out;
    };
    const wraps = [...form.querySelectorAll('[data-pt-subfield]')];
    const names = [...form.elements].map((el) => el.name || '');
    const headings = names.filter((n) => /^doc\[rows\]\[\d+\]\.heading$/.test(n));
    return {
      title: value('doc[title]'), intro: value('doc[intro]'), kind: value('doc[kind]'),
      kicker: value('doc[main].kicker'),
      main: body(wraps.find((w) => w.dataset.ptSubfield === 'doc[main].text')),
      tags: [...form.elements].filter((el) => /^doc\[tags\]\[\d*\]$/.test(el.name || '') && el.type !== 'hidden').map((el) => el.value),
      rows: headings.map((n) => ({
        heading: value(n),
        text: body(wraps.find((w) => w.dataset.ptSubfield === n.replace('.heading', '.text'))),
      })),
      nob: value('doc[ingress].nob'), eng: value('doc[ingress].eng'),
    };
  });
  if (!raw) return null;
  const text = (blocks) => blocks.map(([kind, parts]) => `${kind}: ${runs(parts).replace(/\n$/, '')}`)
    .filter((line) => !/^\w+: \s*$/.test(line));
  return { ...raw, main: text(raw.main), rows: raw.rows.map((r) => ({ ...r, text: text(r.text) })) };
};

const differ = (want, got) => Object.keys(want)
  .filter((k) => !isDeepStrictEqual(want[k], got?.[k]))
  .map((k) => `    ${k}\n      wanted ${JSON.stringify(want[k])?.slice(0, 700)}\n      got    ${JSON.stringify(got?.[k])?.slice(0, 700)}`)
  .join('\n');

// What the page tells the person, for a step that lost something.
const told = (page) => page.evaluate(() => [...document.querySelectorAll(
  '[role=alert], [role=status], [data-desk-footer-status], [data-test-id="doc-conflict-banner"], .bp-violations')]
  .filter((el) => el.checkVisibility()).map((el) => el.textContent.replace(/\s+/g, ' ').trim()).filter(Boolean)
  .concat([`main: ${document.querySelector('[data-phx-main]')?.className}`, `connection: ${sessionStorage.getItem('test-line')}`])).catch((e) => [`no page: ${e.message}`]);

// ── The editor ─────────────────────────────────────────────────────────────

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();

async function person() {
  const context = await browser.newContext({ viewport: { width: 1500, height: 1400 }, permissions: ['clipboard-read', 'clipboard-write'] });
  context.setDefaultTimeout(10_000);
  // For the log: each load of the page, and the code each socket closed with.
  await context.addInitScript(() => {
    const note = (what) => sessionStorage.setItem('test-line', `${sessionStorage.getItem('test-line') || ''} ${what}`);
    note('load');
    let was;
    const title = (when) => {
      const now = document.querySelector('#editor-form [name="doc[title]"]')?.value;
      if (now !== was) note(`${when}(${now})`);
      was = now;
    };
    for (const when of ['input', 'bp:patch-start', 'bp:patch-end']) window.addEventListener(when, () => title(when), true);
    window.addEventListener('close', (e) => e.target.tagName === 'DIALOG' && note('dialog-closed'), true);
    window.addEventListener('phx:page-loading-start', (e) => note(`loading-${e.detail?.kind}`));
    window.WebSocket = class extends window.WebSocket {
      send(data) {
        const post = typeof data === 'string' && data.includes('"autosave"');
        if (window.testDeadLine) return post && note('unheard');
        if (post) note('posts');
        return super.send(data);
      }

      constructor(...args) {
        super(...args);
        this.addEventListener('message', (e) => window.testDeadLine && e.stopImmediatePropagation());
        this.addEventListener('open', () => note('open'));
        this.addEventListener('close', (e) => note(`closed(${e.code}${e.reason && ` ${e.reason}`})`));
      }
    };
  });
  const cookies = await ask('login');
  await context.addCookies(Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
  return context;
}

const MAIN = '[data-pt-subfield="doc[main].text"]';
const named = (page, name) => page.locator(`#editor-form [name="${name}"]:not([type=hidden])`).first();
const joined = (page) => page.locator('[data-phx-main].phx-connected').first().waitFor();
const ready = async (page, id) => {
  await joined(page);
  await page.locator(`#editor-form[phx-value-_bp_doc*="${id}\\""]`).waitFor();
  await page.locator(`${MAIN} .bp-rte-body`).waitFor();
};
let newestPage;
const open = async (context, id) => {
  const page = await context.newPage();
  newestPage = page;
  await page.goto(`${origin}${desk};${id}`, { waitUntil: 'domcontentloaded' });
  await ready(page, id);
  return page;
};
// The caret at the end of a field's text.
const at = async (page, target) => {
  const field = typeof target === 'string' ? (target.startsWith('[') ? page.locator(`${target} .bp-rte-body`) : named(page, target)) : target;
  await field.focus();
  await page.keyboard.press('Control+End');
  return field;
};
const paste = async (page, plain, html) => {
  await page.evaluate(async ([text, rich]) => {
    const parts = { 'text/plain': new Blob([text], { type: 'text/plain' }) };
    if (rich) parts['text/html'] = new Blob([rich], { type: 'text/html' });
    await navigator.clipboard.write([new ClipboardItem(parts)]);
  }, [plain, html]);
  await page.keyboard.press('Control+V');
};
const BANNER = '[data-test-id="doc-conflict-banner"]';
const row = (page, i) => page.locator('[data-field-name="rows"] > ol > li').nth(i);
const down = async (page, how = 'cut') => {
  await ask('down', { how });
  await page.locator('[data-phx-main]:not(.phx-connected)').first().waitFor();
};
const back = async (page) => {
  await ask('up');
  await joined(page);
};
const menu = async (page, name) => {
  await page.locator('[aria-label="Show document actions"]').click();
  await page.locator(`.dk-doc-menu-list:popover-open [data-desk-doc-action="${name}"]`).click();
};
// An ordinary article: words that vary, so many to a paragraph.
const VOCAB = 'the a house river morning quiet people wrote about their town and never knew which road went north because winter came early that year when boats lay still under heavy skies while children ran past old walls toward school or market bread fish salt paper light window garden stone bridge letter summer night story voice'.split(' ');
const article = (paragraphs, words, seed = 7) => {
  let x = seed;
  const pick = (n) => { x = (x * 1103515245 + 12345) % 2147483648; return Math.floor(x / 65536) % n; };
  return Array.from({ length: paragraphs }, () => Array.from({ length: words }, () => VOCAB[pick(VOCAB.length)] + (pick(9) ? '' : pick(100))).join(' ') + '.');
};
const publish = async (page) => {
  await page.locator('[data-desk-publish]').click();
  await page.locator('#approve-publication').click();
};

const BASE = {
  title: 'The first title', intro: 'The intro.', kind: 'news', kicker: 'Kicker',
  main: ['normal: First paragraph.', 'normal: Second paragraph.'], tags: ['one', 'two'],
  rows: [{ heading: 'Row A', text: ['normal: Words in A.'] }, { heading: 'Row B', text: ['normal: Words in B.'] }],
  nob: 'Norsk ingress', eng: 'English ingress',
};
// Beside the fields: what no field shows must be left as it is.
const KEPT = { note: { by: ['x', null], n: 1.5 }, list: [] };
const content = () => ({
  intro: BASE.intro, kind: BASE.kind, tags: BASE.tags,
  main: { kicker: BASE.kicker, text: [block('m1', 'First paragraph.'), block('m2', 'Second paragraph.')] },
  rows: [
    { _type: 'row', _key: 'ra', heading: 'Row A', text: [block('a1', 'Words in A.')] },
    { _type: 'row', _key: 'rb', heading: 'Row B', text: [block('b1', 'Words in B.')] },
  ],
  ingress: { nob: BASE.nob, eng: BASE.eng }, kept: KEPT,
});
let made = 0;
const doc = async () => {
  const id = `s${++made}-${Date.now().toString(36)}`;
  await ask('new', { id, title: BASE.title, content: content() });
  return id;
};

const newest = async (id) => { const s = await ask('stored', { id }); return s.draft || s.published; };

// Waits for `want` in the store and then on the page. `from` picks the row.
async function check(step, page, id, want, from = newest) {
  const store = await until(async () => from(id), (d) => isDeepStrictEqual(seen(d), want));
  const problems = [];
  if (!store.ok) problems.push(`  not stored:\n${differ(want, seen(store.value))}`);
  else if (!isDeepStrictEqual(store.value.content.kept, KEPT)) problems.push(`  changed beside it: ${JSON.stringify(store.value.content.kept)}`);
  if (page) {
    const view = await until(() => shown(page), (v) => isDeepStrictEqual(v, want), store.ok ? LIMIT : 500);
    if (!view.ok) problems.push(`  not shown:\n${differ(want, view.value)}`);
  }
  if (!problems.length) return;
  if (page) newestPage = page;
  throw new Error(`${step}\n${problems.join('\n')}`);
}
const published = async (id) => (await ask('stored', { id })).published;

// ── The session ────────────────────────────────────────────────────────────

const steps = [];
let current = 'writing';
const step = (name, run) => steps.push({ name, run, part: current });

step('write in a hurry, publish on the last letter', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, 'doc[title]');
  await page.keyboard.type(', longer');
  await at(page, 'doc[intro]');
  await page.keyboard.type(' More of it.\nA second line, half a wo');
  await at(page, 'doc[main].kicker');
  await page.keyboard.type('!');
  await at(page, 'doc[intro]');
  await page.keyboard.type('rd');
  await at(page, MAIN);
  await page.keyboard.press('Enter');
  await page.keyboard.type('Plain ');
  await page.keyboard.press('Control+B');
  await page.keyboard.type('bold');
  await page.keyboard.press('Control+B');
  await page.keyboard.type(' and more.');
  await page.keyboard.press('Enter');
  await page.locator(`${MAIN} [data-cmd="insertUnorderedList"]`).click();
  await page.keyboard.type('Point one');
  await page.keyboard.press('Enter');
  await page.keyboard.type('Point two');
  const want = {
    ...BASE, title: 'The first title, longer', intro: 'The intro. More of it.\nA second line, half a word', kicker: 'Kicker!',
    main: [...BASE.main, 'normal: Plain [strong:bold] and more.', 'bullet: Point one', 'bullet: Point two'],
  };
  await check('written', page, id, want);
  await page.keyboard.type(' at last');
  await publish(page);
  want.main[4] += ' at last';
  await check('published', page, id, want, published);
});

step('a link and a heading', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, MAIN);
  await page.keyboard.press('Control+Shift+ArrowLeft');
  await page.keyboard.press('Control+Shift+ArrowLeft');
  await page.locator(`${MAIN} .bp-rte-link`).click();
  await page.keyboard.type('example.org/a?b=1&c=2');
  await page.keyboard.press('Enter');
  await at(page, MAIN);
  await page.keyboard.press('Enter');
  await page.keyboard.type('A heading');
  await page.locator(`${MAIN} [data-arg="h2"]`).click();
  const view = await until(() => shown(page), (v) => v.main.length === 3);
  await check('linked', page, id, { ...BASE, main: view.value.main });
  if (!/https:\/\/example\.org/.test(view.value.main[1])) throw new Error(`no link: ${JSON.stringify(view.value.main)}`);
});

const PASTED = 'Pasted one  with two spaces\n\nPasted two\ttabbed\u00a0nbsp\nPasted three';
step('paste into a text, undo and redo', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, MAIN);
  await page.keyboard.press('Enter');
  await paste(page, PASTED, `<p>Pasted one</p><table><tr><td>x</td></tr></table>`);
  const after = {
    ...BASE,
    main: [...BASE.main, 'normal: Pasted one  with two spaces', 'normal: Pasted two\ttabbed nbsp', 'normal: Pasted three'],
  };
  await check('pasted', page, id, after);
  await page.keyboard.press('Control+Z');
  await page.keyboard.press('Control+Z');
  await check('undone', page, id, BASE);
  await page.keyboard.press('Control+Shift+Z');
  await page.keyboard.press('Control+Shift+Z');
  await check('redone', page, id, after);
});

// Each pause saves, and each save sends the whole form again.
step('write on in a long article, saved again and again', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  const text = article(22, 150);
  await at(page, MAIN);
  await page.keyboard.press('Enter');
  await paste(page, text.join('\n'));
  const want = { ...BASE, main: [...BASE.main, ...text.map((l) => `normal: ${l}`)] };
  await check(`pasted ${text.join('').length} characters`, page, id, want);
  for (const word of ['one', 'two', 'three', 'four', 'five', 'six']) {
    await page.keyboard.type(` ${word}`);
    want.main[want.main.length - 1] += ` ${word}`;
    await check(`wrote ${word}`, page, id, want);
  }
});

step('paste a very long text', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  const long = article(120, 100, 11);
  await at(page, MAIN);
  await page.keyboard.press('Enter');
  await paste(page, long.join('\n'));
  await check(`long text, ${long.join('').length} characters`, page, id, { ...BASE, main: [...BASE.main, ...long.map((l) => `normal: ${l}`)] });
});

step('undo and redo across fields and after a reload', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, 'doc[title]');
  await page.keyboard.type(' ONE');
  await check('title', page, id, { ...BASE, title: 'The first title ONE' });
  await at(page, 'doc[intro]');
  await page.keyboard.type(' TWO');
  const both = { ...BASE, title: 'The first title ONE', intro: 'The intro. TWO' };
  await check('intro', page, id, both);
  await page.keyboard.press('Control+Z');
  await check('undo intro', page, id, { ...both, intro: BASE.intro });
  await page.keyboard.press('Control+Z');
  await check('undo title', page, id, BASE);
  await page.keyboard.press('Control+Shift+Z');
  await check('redo title', page, id, { ...BASE, title: both.title });
  await page.keyboard.press('Control+Shift+Z');
  await check('redo intro', page, id, both);
  await page.reload();
  await ready(page, id);
  await at(page, 'doc[title]');
  await page.keyboard.press('Control+Z');
  await page.keyboard.type(' THREE');
  await check('after a reload', page, id, { ...both, title: 'The first title ONE THREE' });
});

step('move, copy and delete rows while writing in them', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  const text = (i) => page.locator(`[data-pt-subfield="doc[rows][${i}].text"] .bp-rte-body`);
  await row(page, 0).locator('[data-desk-item-open]').click();
  await at(page, 'doc[rows][0].heading');
  await page.keyboard.type(' new');
  await at(page, text(0));
  await page.keyboard.type(' More.');
  await row(page, 0).locator('dialog .dk-item-close').click();
  const a = { heading: 'Row A new', text: ['normal: Words in A. More.'] };
  const b = BASE.rows[1];
  await row(page, 0).locator('[data-desk-item-handle]').focus();
  await page.keyboard.press('Space');
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('Space');
  await check('moved', page, id, { ...BASE, rows: [b, a] });
  await row(page, 1).locator('[data-desk-item-open]').click();
  await at(page, text(1));
  await page.keyboard.type(' Again.');
  await row(page, 1).locator('dialog .dk-item-close').click();
  await row(page, 1).locator('.dk-item-menu-button').click();
  await page.locator('[data-desk-item-menu]:popover-open [data-desk-item-action="duplicate"]').click();
  const a2 = { heading: 'Row A new', text: ['normal: Words in A. More. Again.'] };
  await check('copied', page, id, { ...BASE, rows: [b, a2, a2] });
  await page.keyboard.press('Escape');
  await row(page, 0).locator('.dk-item-menu-button').click();
  await page.locator('[data-desk-item-menu]:popover-open [data-desk-item-action="remove"]').click();
  await check('removed', page, id, { ...BASE, rows: [a2, a2] });
});

step('delete a row and undo it', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await row(page, 0).locator('.dk-item-menu-button').click();
  await page.locator('[data-desk-item-menu]:popover-open [data-desk-item-action="remove"]').click();
  await check('removed', page, id, { ...BASE, rows: [BASE.rows[1]] });
  await named(page, 'doc[title]').focus();
  await page.keyboard.press('Control+Z');
  await check('undone', page, id, BASE);
});

step('drag a row on the last letter', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, 'doc[title]');
  await page.keyboard.type(' last');
  await row(page, 1).scrollIntoViewIfNeeded();
  const from = await row(page, 0).locator('[data-desk-item-handle]').boundingBox();
  const to = await row(page, 1).boundingBox();
  const x = from.x + from.width / 2;
  await page.mouse.move(x, from.y + from.height / 2);
  await page.mouse.down();
  await page.mouse.move(x, to.y + to.height / 2, { steps: 8 });
  await page.mouse.move(x, to.y + to.height - 2, { steps: 4 });
  await page.mouse.up();
  await check('dragged', page, id, { ...BASE, title: 'The first title last', rows: [BASE.rows[1], BASE.rows[0]] });
});

current = 'the line';
for (const how of ['cut', 'restart']) {
  step(`${how} while writing a title and an intro`, async (context) => {
    const id = await doc();
    const page = await open(context, id);
    await at(page, 'doc[title]');
    await page.keyboard.type(' before');
    await down(page, how);
    await page.keyboard.type(' during');
    await at(page, 'doc[intro]');
    await page.keyboard.type(' Offline.');
    await named(page, 'doc[main].kicker').focus();
    await back(page);
    await check('back', page, id, { ...BASE, title: 'The first title before during', intro: 'The intro. Offline.' });
  });

  step(`${how} while writing in a text`, async (context) => {
    const id = await doc();
    const page = await open(context, id);
    await at(page, MAIN);
    await page.keyboard.type(' Online.');
    await down(page, how);
    await page.keyboard.type(' Offline words.');
    await named(page, 'doc[title]').focus();
    await back(page);
    await check('back', page, id, { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. Online. Offline words.'] });
  });
}

// The page saved this text before the cut. The server may hold the words
// written after it; then they stay on the page and it says so.
step('cut while writing in a text saved before', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, MAIN);
  await page.keyboard.type(' Online.');
  await check('online', page, id, { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. Online.'] });
  await down(page);
  await page.keyboard.type(' Offline words.');
  await named(page, 'doc[title]').focus();
  await back(page);
  const want = 'normal: Second paragraph. Online. Offline words.';
  const out = await until(async () => ({
    stored: textOf((await newest(id)).content.main.text)[1],
    told: await page.locator(BANNER).count(),
  }), (v) => v.told || v.stored === want);
  log(`        ${out.value.told ? 'held, and told' : 'stored'}`);
  const on = await shown(page);
  if (!out.ok || on.main[1] !== want) throw new Error(`back\n  stored ${JSON.stringify(out.value)}\n  shown ${JSON.stringify(on.main)}`);
});

// A line that dies with no word: what is sent goes nowhere, and the page
// finds out later (longer ago than the page calls "just now", 1.5 s).
step('a dead line nobody noticed yet', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await page.evaluate(() => { window.testDeadLine = true; });
  await at(page, 'doc[title]');
  await page.keyboard.type(' unheard');
  await at(page, MAIN);
  await page.keyboard.type(' Unheard.');
  await named(page, 'doc[main].kicker').focus();
  await page.waitForFunction(() => (sessionStorage.getItem('test-line').match(/unheard(?!\))/g) || []).length > 1);
  await page.waitForTimeout(1_600);
  await down(page);
  await page.evaluate(() => { window.testDeadLine = false; });
  await back(page);
  await check('back', page, id, { ...BASE, title: 'The first title unheard', main: [BASE.main[0], 'normal: Second paragraph. Unheard.'] });
});

step('two people, one on a cut line', async (context) => {
  const id = await doc();
  const other = await person();
  const [a, b] = [await open(context, id), await open(other, id)];
  await a.evaluate(() => { window.testDeadLine = true; });
  await at(a, MAIN);
  await a.keyboard.type(' From A.');
  await named(a, 'doc[title]').focus();
  await at(b, 'doc[intro]');
  await b.keyboard.type(' From B.');
  await check('B', b, id, { ...BASE, intro: 'The intro. From B.' });
  await down(a);
  await a.evaluate(() => { window.testDeadLine = false; });
  await back(a);
  const want = { ...BASE, intro: 'The intro. From B.', main: [BASE.main[0], 'normal: Second paragraph. From A.'] };
  await check('back, A', a, id, want);
  await joined(b);
  await check('back, B', b, id, want);
  await other.close();
});

step('cut on the last letter in a text', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, MAIN);
  await page.keyboard.type(' last');
  await down(page);
  await back(page);
  await check('back', page, id, { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. last'] });
});

step('cut while writing in a text, and write on', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, MAIN);
  await down(page);
  await page.keyboard.type(' Offline.');
  await back(page);
  await page.keyboard.type(' On.');
  await check('back', page, id, { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. Offline. On.'] });
});

step('cut while choosing in a list', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await down(page);
  await named(page, 'doc[kind]').selectOption('review');
  await back(page);
  await check('back', page, id, { ...BASE, kind: 'review' });
});

// Nothing can be saved for one who is signed out: they must be told.
step('signed out while writing', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, 'doc[title]');
  await page.keyboard.type(' before');
  await check('before', page, id, { ...BASE, title: 'The first title before' });
  await ask('expire');
  await page.waitForURL(/\/login/);
  await page.getByText(/sign in again/i).first().waitFor();
});

current = 'leaving';
for (const [what, target, field] of [['title', 'doc[title]', 'title'], ['text', MAIN, 'main']]) {
  const want = field === 'title' ? { ...BASE, title: 'The first title last' } : { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. last'] };
  const other = async (context) => {
    const [first, id] = [await doc(), await doc()];
    const page = await open(context, first);
    const link = page.locator(`a[data-desk-row][href*="${id}"]`).first();
    await link.click();
    await ready(page, id);
    await at(page, target);
    await page.keyboard.type(' last');
    return { page, first, id };
  };
  step(`Back on the last letter of a ${what}`, async (context) => {
    const { page, first, id } = await other(context);
    await page.goBack();
    await ready(page, first);
    await check('the one left', null, id, want);
    await check('the one opened', page, first, BASE);
  });
  step(`another document on the last letter of a ${what}`, async (context) => {
    const { page, first, id } = await other(context);
    await page.locator(`a[data-desk-row][href*="${first}"]`).first().click();
    await ready(page, first);
    await check('the one left', null, id, want);
    await check('the one opened', page, first, BASE);
  });
  step(`the tab closed on the last letter of a ${what}`, async (context) => {
    const { page, id } = await other(context);
    await page.close({ runBeforeUnload: true });
    await check('closed', null, id, want);
  });
  step(`a reload on the last letter of a ${what}`, async (context) => {
    const { page, id } = await other(context);
    await page.reload();
    await ready(page, id);
    await check('reloaded', page, id, want);
  });
}

current = 'together and published';
step('two people in one document', async (context) => {
  const id = await doc();
  const other = await person();
  const [a, b] = [await open(context, id), await open(other, id)];
  await at(a, MAIN);
  await a.keyboard.type(' From A.');
  await at(b, 'doc[title]');
  await b.keyboard.type(' by B');
  const want = { ...BASE, title: 'The first title by B', main: [BASE.main[0], 'normal: Second paragraph. From A.'] };
  await check('different fields, A', a, id, want);
  await check('different fields, B', b, id, want);
  await at(a, 'doc[intro]');
  await b.locator(`${MAIN} .bp-rte-body`).focus();
  await b.keyboard.press('Control+Home');
  await b.keyboard.type('B: ');
  await at(a, MAIN);
  await a.keyboard.type(' A again.');
  want.main = ['normal: B: First paragraph.', 'normal: Second paragraph. From A. A again.'];
  await check('one text, A', a, id, want);
  await check('one text, B', b, id, want);
  await at(a, 'doc[title]');
  await a.keyboard.type(' and A');
  want.title += ' and A';
  await check('before B publishes', b, id, want);
  await publish(b);
  await a.keyboard.type(' still');
  want.title += ' still';
  await check('written while B published, A', a, id, want);
  await check('written while B published, B', b, id, want);
  await other.close();
});

// Both in one paragraph at once: both are stored, or the one held is told.
step('two people in one paragraph', async (context) => {
  const id = await doc();
  const other = await person();
  const [a, b] = [await open(context, id), await open(other, id)];
  await at(a, MAIN);
  await at(b, MAIN);
  await Promise.all([a.keyboard.type(' Alpha words.'), b.keyboard.type(' Beta words.')]);
  const out = await until(async () => ({
    text: textOf((await newest(id)).content.main.text).join('\n'),
    told: await a.locator(BANNER).count() + await b.locator(BANNER).count(),
  }), (v) => v.told || (/Alpha words\./.test(v.text) && /Beta words\./.test(v.text)));
  log(`        ${out.value.told ? 'held, and told' : 'both stored'}`);
  if (!out.ok) throw new Error(`neither stored nor told: ${JSON.stringify(out.value)}\n  A: ${JSON.stringify(await told(a))}\n  B: ${JSON.stringify(await told(b))}`);
  await other.close();
});

step('write on right after publish', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, MAIN);
  await page.keyboard.type(' Before.');
  await publish(page);
  await page.locator('#publish-review').waitFor({ state: 'detached' });
  await at(page, MAIN);
  await page.keyboard.type(' After.');
  const want = { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. Before.'] };
  await check('published', null, id, want, published);
  await check('after', page, id, { ...want, main: [BASE.main[0], 'normal: Second paragraph. Before. After.'] });
});

// On a slow line the answer to a press takes most of a second, and the
// editor writes on before it comes.
step('write on while a press waits for its answer', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await page.evaluate(() => liveSocket.enableLatencySim(700));
  await page.locator('[data-field-name="tags"] .dk-item-menu-button').first().click();
  await page.locator('[data-desk-item-menu]:popover-open [data-desk-item-action="duplicate"]').click();
  await at(page, MAIN);
  await page.keyboard.type(' While it waits.');
  await at(page, 'doc[title]');
  await page.keyboard.type(' too');
  await check('answered', page, id, {
    ...BASE, title: 'The first title too', tags: ['one', 'one', 'two'], main: [BASE.main[0], 'normal: Second paragraph. While it waits.'],
  });
});

step('publish, change, discard, duplicate, change language', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, 'doc[ingress].nob');
  await page.keyboard.type(' nå');
  await page.locator('[role=tab][data-lang="eng"]').click();
  await at(page, 'doc[ingress].eng');
  await page.keyboard.type(' now');
  await publish(page);
  const live = { ...BASE, nob: 'Norsk ingress nå', eng: 'English ingress now' };
  await check('published', page, id, live, published);
  await at(page, 'doc[title]');
  await page.keyboard.type(' draft');
  await check('changed', page, id, { ...live, title: 'The first title draft' });
  await check('the published one', null, id, live, published);
  await menu(page, 'discard-draft');
  await page.locator('[data-test-id="confirm-discard"]').click();
  await check('discarded', page, id, live);
  await at(page, 'doc[title]');
  await page.keyboard.type(' again');
  await menu(page, 'duplicate-doc');
  await check('duplicated on the last letter', null, id, { ...live, title: 'The first title again' });
});

// The words make a draft, and a document with a draft offers no Unpublish:
// the press does nothing, the words stay.
step('unpublish on the last letter, then for real', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await publish(page);
  await check('published', null, id, BASE, published);
  await page.locator('#publish-review').waitFor({ state: 'detached' });
  await at(page, MAIN);
  await page.keyboard.type(' last');
  await menu(page, 'unpublish');
  const want = { ...BASE, main: [BASE.main[0], 'normal: Second paragraph. last'] };
  await check('kept', page, id, want);
  await check('still published', null, id, BASE, published);
  log(`        the press: ${await page.locator('#publish-review').count() ? 'asks to publish' : 'does nothing'}`);
  const again = await open(context, id);
  await publish(again);
  await check('published again', null, id, want, published);
  await again.locator('#publish-review').waitFor({ state: 'detached' });
  await menu(again, 'unpublish');
  await again.locator('[data-desk-confirm="unpublish"]').click();
  const gone = await until(() => published(id), (d) => !d);
  if (!gone.ok) throw new Error('still published');
  await check('unpublished', again, id, want);
});

step('restore the first version on the last letter', async (context) => {
  const id = await doc();
  const page = await open(context, id);
  await at(page, 'doc[title]');
  await page.keyboard.type(' second');
  await check('second', page, id, { ...BASE, title: 'The first title second' });
  await at(page, MAIN);
  await page.keyboard.type(' last');
  await menu(page, 'show-history');
  await page.locator('[data-desk-revision]').first().waitFor();
  await check('kept on the way', null, id, { ...BASE, title: 'The first title second', main: [BASE.main[0], 'normal: Second paragraph. last'] });
  await page.locator('[data-desk-revision]:visible').last().click();
  await page.locator('[data-desk-revision-footer] [id$="-revert"]').click();
  await page.locator('[data-desk-revert-confirm]').click();
  await check('restored', null, id, BASE);
  await check('restored, opened again', await open(context, id), id, BASE);
});

// ── Run them ───────────────────────────────────────────────────────────────

const failed = [];
const only = process.env.SESSION_ONLY;
for (const { name, run, part: of } of steps) {
  if (of !== part || (only && !name.includes(only))) continue;
  const began = Date.now();
  const context = await person();
  newestPage = null;
  try {
    await run(context);
    log(`kept    ${((Date.now() - began) / 1000).toFixed(1)}s  ${name}`);
  } catch (error) {
    failed.push(name);
    log(`FAILED  ${((Date.now() - began) / 1000).toFixed(1)}s  ${name}\n${error.message.slice(0, 3000)}`);
    if (newestPage) log(`  the page says: ${JSON.stringify(await told(newestPage))}`);
    await ask('up');
  }
  await context.close();
}
await browser.close();
process.stdout.write(`@@${JSON.stringify({ ask: 'done', failed })}\n`);
