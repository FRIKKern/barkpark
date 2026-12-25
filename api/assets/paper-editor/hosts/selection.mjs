// Everything selected stays selected when a new paragraph gets its id, so what comes next replaces it.
// Real keys in Chromium, WebKit and Firefox.
// Run: PLAYWRIGHT_DIR="$(npm root -g)/playwright" node --test hosts/selection.mjs
import assert from "node:assert/strict";
import { focusEditor, inEachBrowser, openPage, words } from "./real-keys.mjs";

const OLD = "The old words.", NEW = "New words here.", PASTED = "Pasted words.";

async function open(browser, text = OLD) {
  const page = await openPage(browser);
  await page.evaluate(({ text, copied }) => {
    const from = document.createElement("textarea");
    from.value = copied;
    const host = document.createElement("bp-paper-canvas");
    host.acknowledgedSaves = true;
    window.host = host;
    document.body.append(from, host); // empty first and its blocks after, as the Studio does
    host.blocks = [{ id: "p-1", type: "paragraph", content: [{ type: "text", value: text }] }];
    from.focus();
    from.select();
  }, { text, copied: PASTED });
  await page.keyboard.press("Control+c");
  await focusEditor(page);
  return page;
}

const id = (page) => page.evaluate(() => window.host._editor.state.doc.firstChild.attrs.bpId);
const idSet = (page) => page.waitForFunction(() => window.host._editor.state.doc.firstChild.attrs.bpId != null);

// Writes over all of it: the paragraph is a new one, with no id until the editor's pause has passed.
async function writeOver(page) {
  await page.keyboard.press("Control+a");
  await page.keyboard.type(NEW);
  assert.equal(await words(page), NEW);
  assert.equal(await id(page), null, "the new paragraph has no id yet");
}

const NEXT = {
  "paste": [(page) => page.keyboard.press("Control+v"), PASTED],
  "typing": [(page) => page.keyboard.type("Typed."), "Typed."],
};

inEachBrowser(async (t, browser) => {
  for (const [name, [next, want]] of Object.entries(NEXT)) {
    await t.test(`select all, then the id, then ${name}`, async () => {
      const page = await open(browser);
      await writeOver(page);
      await page.keyboard.press("Control+a");
      assert.equal(await id(page), null, "all is selected before the id is set");
      await idSet(page);
      await next(page);
      assert.equal(await words(page), want);
      await page.close();
    });

    await t.test(`the id, then select all, then ${name}`, async () => {
      const page = await open(browser);
      await writeOver(page);
      await idSet(page);
      await page.keyboard.press("Control+a");
      await next(page);
      assert.equal(await words(page), want);
      await page.close();
    });
  }

  await t.test("select all, then the id comes with the server's answer, then paste", async () => {
    const page = await open(browser);
    await writeOver(page);
    await page.keyboard.press("Control+a");
    await page.evaluate((text) => window.host.applyServerBlocks(
      [{ id: "p-server", type: "paragraph", content: [{ type: "text", value: text }] }]), NEW);
    assert.equal(await id(page), "p-server", "the server's id is on the paragraph");
    await page.keyboard.press("Control+v");
    assert.equal(await words(page), PASTED);
    await page.close();
  });

  await t.test("a caret in the middle stays there when the id is set", async () => {
    const page = await open(browser);
    await writeOver(page);
    for (let i = 0; i < 6; i += 1) await page.keyboard.press("ArrowLeft");
    assert.equal(await id(page), null, "the caret is placed before the id is set");
    await idSet(page);
    await page.keyboard.type("+");
    assert.equal(await words(page), "New words+ here.");
    await page.close();
  });

  await t.test("a page that has just loaded rests at the start", async () => {
    const page = await open(browser);
    await page.keyboard.type("+");
    assert.equal(await words(page), `+${OLD}`);
    await page.close();
  });
});
