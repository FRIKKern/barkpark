// Drives Chrome for top_level_rich_text_browser_test.exs: does what an editor
// does in one rich text at a time, and waits for the test between the steps.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
const next = async () => (await lines.next()).value;
// `edits`: [{path, name, steps}]. A step is one of
//   {type, after}     types the word after these words
//   {erase, after}    presses Backspace `erase` times after these words
//   {remove}          deletes the paragraph with these words
//   {tabs: true}      goes to the form's other tab and back
//   {box}             waits until the text shows this custom block
//   {test}            lets the test look, or act as another editor
const { origin, cookies, edits } = JSON.parse(await next());

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
try {
  const context = await browser.newContext({ viewport: { width: 1400, height: 1400 } });
  context.setDefaultTimeout(10_000);
  await context.addCookies(
    Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));

  // Who shuts a dialog, for `shown`: a call of close(), its `open` taken off,
  // or the dialog taken out of the page.
  await context.addInitScript(() => {
    const why = (window.__shut = []);
    const at = (how) => why.push(`${how} ${new Error().stack.split('\n').slice(2, 9).join(' <')}`);
    const item = (el) => el.matches?.('dialog[data-desk-item-dialog]');
    const { close } = HTMLDialogElement.prototype;
    HTMLDialogElement.prototype.close = function (...args) {
      if (item(this)) at('close()');
      return close.apply(this, args);
    };
    const { removeAttribute } = Element.prototype;
    Element.prototype.removeAttribute = function (name) {
      if (name === 'open' && this.isConnected && item(this)) at('open taken off');
      return removeAttribute.call(this, name);
    };
    new MutationObserver((changes) => {
      for (const { removedNodes } of changes) {
        for (const node of removedNodes) {
          const gone = node.nodeType === 1 && !node.isConnected &&
            (item(node) ? node : node.querySelector('dialog[data-desk-item-dialog][open]'));
          if (gone) why.push(`taken out of the page: ${node.tagName} ${node.id} (${gone.id})`);
        }
      }
    }).observe(document, { childList: true, subtree: true });
  });

  const page = await context.newPage();
  const say = (words) => process.stdout.write(`${words}\n`);
  // What the browser says of the page it is on, told if that never connects.
  let heard = [];
  page.on('console', (message) => heard.push(`${message.type()}: ${message.text()}`));
  page.on('pageerror', (error) => heard.push(`page error: ${error.message}`));
  page.on('requestfailed', (request) =>
    heard.push(`no answer: ${request.url()} ${request.failure()?.errorText}`));
  for (const { path, name, steps } of edits) {
    heard = [];
    const answer = await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
    // Told and thrown again: a page that never connects still ends the run red.
    await page.locator('[data-phx-main].phx-connected').waitFor().catch(async (error) => {
      const shown = await page.locator('body').innerText().catch(() => '');
      say(`${path} never connected. The server answered ${answer?.status()}. The browser said:`);
      say([...heard, `The page shows: ${shown.slice(0, 500)}`].join('\n'));
      throw error;
    });
    const input = page.locator(`input[name="${name}"]`);
    await input.waitFor({ state: 'attached' });
    // A row's id holds quotes (`rows[_key=="r1"]`).
    const id = (await input.getAttribute('id')).replace(/["\\]/g, '\\$&');
    const text = page.locator(`bp-rich-text-editor[data-bridge-target="${id}"] .bp-rte-body`);
    const drawn = async () => say(`${name} draws ${await text.evaluate((el) => el.innerHTML)}`);
    // An item of a list has its fields in a dialog, which its preview opens.
    const dialog = page.locator('dialog[data-desk-item-dialog]').filter({ has: input });
    const inItem = (await dialog.count()) > 0;
    const open = async () => {
      if (inItem) await page.locator(`[data-desk-item-open="${await dialog.getAttribute('id')}"]`).click();
      await text.waitFor();
      await page.evaluate(() => { window.__shut.length = 0; });
      await drawn();
    };
    // Only the test shuts it: nothing Studio does may take the text away. It
    // says who did.
    const shown = async (step) => {
      if (await text.isVisible()) return;
      const why = await page.evaluate(() => window.__shut);
      const state = await dialog.evaluateAll((all) => all.map((d) => `${d.id} open=${d.open}`));
      say(`${name} was hidden, not by the test, before ${JSON.stringify(step)}: ` +
        JSON.stringify({ state, why }));
      assert.fail(`${name} was hidden before ${JSON.stringify(step)}`);
    };
    await open();

    // The caret after `words`; with `whole`, the paragraph they end is
    // selected with the line break before it, as Shift and the arrows do.
    const select = async (words, whole = false) => {
      await text.focus();
      await text.evaluate((el, { words, whole }) => {
        const texts = [];
        const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        while (walk.nextNode()) texts.push(walk.currentNode);
        const node = texts.find((t) => t.data.includes(words));
        const end = node.data.indexOf(words) + words.length;
        const from = whole ? texts[texts.indexOf(node) - 1] : node;
        window.getSelection().setBaseAndExtent(from, whole ? from.data.length : end, node, end);
      }, { words, whole });
    };

    for (const step of steps) {
      await shown(step);
      if (step.type) {
        await select(step.after);
        await page.keyboard.type(step.type);
      } else if (step.erase) {
        await select(step.after);
        for (let i = 0; i < step.erase; i += 1) await page.keyboard.press('Backspace');
      } else if (step.remove) {
        await select(step.remove, true);
        await page.keyboard.press('Backspace');
      } else if (step.tabs) {
        if (inItem) await dialog.locator('.dk-item-close').click();
        await page.locator('#bp-group-tab-other').click();
        await input.waitFor({ state: 'detached' });
        await page.locator('#bp-group-tab-main').click();
        await input.waitFor({ state: 'attached' });
        await open();
      } else if (step.box) {
        // Not shown in time is for the test to see in what is stored.
        await text.locator(`[data-pt-block="${step.box}"]`).waitFor({ timeout: 5_000 }).catch(() => {});
        await drawn();
      } else {
        say(`${name} posts ${await input.inputValue()}`);
        say('look');
        assert.equal(await next(), 'go');
      }
    }
    await shown('the page is left');
  }
  process.stdout.write('closed\n');
} finally {
  await browser.close();
}
process.exit(0);
