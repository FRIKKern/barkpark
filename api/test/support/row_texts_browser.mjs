// Drives Chrome for row_texts_browser_test.exs, two pages for two editors. Each
// line on stdin is one thing an editor does on `page`; the answer is one line:
// "done", or "failed: why".
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => JSON.parse((await lines.next()).value);
const { origin, cookies } = await next();

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
const context = await browser.newContext({ viewport: { width: 1500, height: 1400 } });
context.setDefaultTimeout(5_000);
await context.addCookies(
  Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
// When the focus was lost to the page, from what and by whom, and what can take it:
// a row's dialog whose `open` a redraw takes off, a dialog drawn while the desk
// waits for an answer (LiveView then does not note that `open` is the browser's).
await context.addInitScript(() => {
  let patch = '';
  window.testLost = [];
  window.addEventListener('bp:patch-start', () => { patch = ' in a redraw'; });
  window.addEventListener('bp:patch-end', () => { patch = ''; });
  window.addEventListener('focusout', (e) => {
    if (e.relatedTarget) return;
    const el = e.target;
    const by = new Error().stack.split('\n').slice(2, 6).map((l) => l.trim().replace(/https?:\/\/[^/]+/, ''));
    window.testLost.push(`${Math.round(performance.now())} ms${patch} ${el.tagName}#${el.id || el.name || el.className} by ${by.join(' < ') || 'the browser'}`);
  }, true);
  const say = (what) => window.testLost.push(`${Math.round(performance.now())} ms${patch} ${what}`);
  const noted = (d) => (d.phxPrivate?.['JS:ignore_attrs'] ? 'noted' : 'NOT noted');
  new MutationObserver((records) => {
    let drawn = [];
    for (const { type, target, addedNodes, oldValue } of records) {
      if (type === 'childList') {
        for (const n of addedNodes) if (n.querySelectorAll) drawn = drawn.concat(...n.querySelectorAll('dialog[data-desk-item-dialog]'));
      } else if (target.id === 'desk-panes') {
        say(`the desk ${target.hasAttribute('data-phx-ref-lock') ? 'waits' : 'has its answer'}`);
      } else if (oldValue !== null && target.matches('dialog[data-desk-item-dialog]:not([open])')) {
        say(`${target.id} shut, ${target.matches(':modal') ? 'the page still held' : 'the page free'}, ${noted(target)}`);
      }
    }
    if (drawn.length) {
      const wait = document.getElementById('desk-panes')?.hasAttribute('data-phx-ref-lock');
      setTimeout(() => say(`${drawn.length} dialogs drawn${wait ? ' while the desk waits' : ''}, ${drawn.filter((d) => noted(d) === 'noted').length} noted`));
    }
  }).observe(document, {
    subtree: true, childList: true, attributes: true, attributeOldValue: true,
    attributeFilter: ['open', 'data-phx-ref-lock']
  });
});
const pages = [await context.newPage(), await context.newPage()];
const noise = [];
for (const page of pages) {
  page.on('pageerror', (e) => noise.push(`page error: ${e.message}`));
  page.on('dialog', (d) => d.accept());
}

// Where the caret is, and the last times it was lost.
const caret = (page) => page.evaluate(() => {
  const el = document.activeElement;
  const at = el.name || el.closest('[data-pt-subfield]')?.id || el.className;
  return `caret in ${el.tagName} ${at}; now ${Math.round(performance.now())} ms; seen: ${window.testLost.slice(-14).join(' | ')}`;
});

// What `page` has sent the server with `text` in it, one line for each.
const sent = pages.map((page) => {
  const frames = [];
  page.on('websocket', (ws) => ws.on('framesent', ({ payload }) => frames.push(String(payload))));
  return frames;
});

const quoted = (s) => JSON.stringify(s);

// Opens what the control sits in, as a person does: a folded row, a row's dialog
// in the desk, a language's tab. A dialog open for another row is closed first.
async function reveal(page, control) {
  await control.waitFor({ state: 'attached' });
  const closed = await control.evaluate((el) => {
    const others = [...document.querySelectorAll('dialog[open][data-desk-item-dialog]')]
      .filter((d) => !d.contains(el));
    for (const d of others.reverse()) d.querySelector('.dk-item-close').click();
    return others.length;
  });
  if (closed) await page.waitForTimeout(300);
  for (let i = 0; i < 8 && !(await control.isVisible()); i++) {
    await control.evaluate((el) => {
      const chain = [];
      for (let up = el.parentElement; up; up = up.parentElement) chain.unshift(up);
      for (const up of chain) {
        if (up.tagName === 'DETAILS' && !up.open) return up.querySelector('summary').click();
        if (up.matches('dialog[data-desk-item-dialog]') && !up.open)
          return document.querySelector(`[data-desk-item-open="${CSS.escape(up.id)}"]`).click();
        if (up.getAttribute('role') === 'tabpanel' && up.hidden)
          return document.getElementById(up.getAttribute('aria-labelledby')).click();
      }
      return undefined;
    });
    await page.waitForTimeout(100);
  }
}

const act = {
  async open(page, { path }) {
    await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    await page.locator('[data-phx-main].phx-connected').waitFor();
    await page.locator('#editor-form').waitFor();
  },
  async type(page, { name, text }) {
    const box = page.locator(`#editor-form [name=${quoted(name)}]`);
    await reveal(page, box);
    await box.focus();
    await box.evaluate((el) => el.setSelectionRange(el.value.length, el.value.length));
    await page.keyboard.type(text);
    return caret(page);
  },
  // Types after `find` in the formatted text drawn beside the input `name`.
  async rich(page, { name, find, text }) {
    const input = await page.locator(`#editor-form input[name=${quoted(name)}]`).elementHandle();
    const body = await input.evaluateHandle((el) => el.parentElement.querySelector('.bp-rte-body'));
    const id = `at-${Math.random().toString(36).slice(2)}`;
    await body.evaluate((el, at) => el.setAttribute('data-test-at', at), id);
    const text_ = page.locator(`[data-test-at=${id}]`);
    await reveal(page, text_);
    await text_.focus();
    await text_.evaluate((el, words) => {
      const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) {
        const at = walk.currentNode.data.indexOf(words);
        if (at >= 0) return window.getSelection().collapse(walk.currentNode, at + words.length);
      }
      throw new Error(`no ${words} in ${el.innerHTML}`);
    }, find);
    await page.keyboard.type(text);
    return caret(page);
  },
  // Whether the page has shown `text` in an editor, and has posted it.
  async posted(page, { text }) {
    const shown = await page.evaluate((words) =>
      [...document.querySelectorAll('.bp-rte-body')].some((el) => el.innerText.includes(words)), text);
    const posts = sent[pages.indexOf(page)].filter((frame) => frame.includes(text));
    const events = posts.map((frame) => (frame.match(/"event":"([^"]+)"/g) || ['?']).join(' '));
    return `${shown ? 'shown' : 'not shown'} in an editor, ${posts.length ? 'posted' : 'not posted'} (${events.join(', ')}); ${await caret(page)}`;
  },
  // Goes on typing where the caret is.
  async keys(page, { text }) {
    await page.keyboard.type(text);
    return caret(page);
  },
  // Waits until the page shows `rows` rows of a list, and has settled the focus.
  async left(page, { field, rows }) {
    await page.waitForFunction(([field, rows]) => {
      const name = new RegExp(`^doc\\[${field}\\]\\[\\d+\\]\\.intro\\.nob$`);
      const inputs = [...document.querySelectorAll('#editor-form input[type=hidden]')];
      return inputs.filter((i) => name.test(i.name)).length === rows;
    }, [field, rows]);
    await page.waitForTimeout(500);
  },
  // A row's button, clicked where it is on the page. In the desk it sits in the
  // row's menu, closed, and there the script presses it.
  async press(page, { path, action, index, place }) {
    const more = place ? `[phx-value-place="${place}"]` : ':not([phx-value-place])';
    const at = index === null ? '' : `[phx-value-index="${index}"]`;
    const button = page.locator(
      `[phx-value-action="${action}"][phx-value-path=${quoted(path)}]${at}${more}`).first();
    if (await button.count()) {
      if (await button.isVisible()) return void (await button.click());
      await button.evaluate((el) => el.click());
      // The desk gives the focus to the row now there, a moment later.
      return void (await page.waitForTimeout(500));
    }
    // The desk moves a row with the keys on its handle.
    const handle = page.locator(
      `[data-desk-item-handle][data-move-path=${quoted(path)}][data-move-index="${index}"]`);
    await reveal(page, handle);
    await handle.focus();
    const arrow = action === 'move_up' ? 'ArrowUp' : 'ArrowDown';
    for (const key of ['Space', arrow, 'Space']) await handle.press(key);
    await page.waitForTimeout(500);
  },
  // The words on the page, the banner's too.
  async text(page) {
    return page.evaluate(() => document.body.innerText);
  },
  // Each formatted text as the editors show it, by its input's name.
  async shown(page) {
    return JSON.stringify(await page.evaluate(() =>
      Object.fromEntries([...document.querySelectorAll('#editor-form bp-rich-text-editor')]
        .map((e) => [
          e.parentElement.querySelector('input[type=hidden][name^="doc["]')?.name,
          e.querySelector('.bp-rte-body')?.innerText.trim()
        ]))));
  }
};

try {
  for (let step = await next(); step.do !== 'close'; step = await next()) {
    let said;
    noise.length = 0;
    try {
      said = `done ${(await act[step.do](pages[step.page || 0], step)) || ''}`;
    } catch (e) {
      said = `failed: ${e.message.slice(0, 700)}`;
    }
    process.stdout.write(`${[said, ...noise].join(' / ').replaceAll('\n', ' ')}\n`);
  }
} finally {
  await browser.close();
}
process.exit(0);
