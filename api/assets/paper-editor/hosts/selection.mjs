// Everything selected stays selected through bold, italic, alignment, a heading, a new paragraph's id and an upload that
// ends, so what comes next is for all of it. A page that loads rests on a caret.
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

  for (const end of ["finishes", "fails"]) await t.test(`select all, then an upload ${end}, then paste`, async () => {
    const page = await open(browser);
    await page.evaluate(() => {
      const { host } = window;
      host.mediaUploader = () => new Promise((finishes, fails) => { window.upload = { finishes: () => finishes({ src: "/x.png" }), fails: () => fails(new Error("No answer")) }; });
      host._insertImageFiles(host._editor.view, [new File([new Uint8Array([1])], "x.png", { type: "image/png" })]);
    });
    await focusEditor(page);
    await page.keyboard.press("Control+a");
    await page.evaluate((name) => window.upload[name](), end);
    await page.waitForFunction(() => {
      let ended = false;
      window.host._editor.state.doc.descendants((node) => { if (node.type.name === "bpImage") ended = !node.attrs.uploading; });
      return ended;
    });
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

  await t.test("select all, then bold, then italic gives both", async () => {
    const page = await open(browser);
    await page.keyboard.press("Control+a");
    await page.keyboard.press("Control+b");
    await page.keyboard.press("Control+i");
    const marks = await page.evaluate(() => window.host._editor.getJSON().content[0].content.map((part) => [part.text, part.marks?.map((mark) => mark.type).sort()]));
    assert.deepEqual(marks, [[OLD, ["bold", "italic"]]]);
    await page.close();
  });

  for (const [name, chord, done] of [
    ["bold", "Control+b", (node) => node.content[0].marks[0].type === "bold"],
    ["italic", "Control+i", (node) => node.content[0].marks[0].type === "italic"],
    ["centred", "Control+Shift+e", (node) => node.attrs.textAlign === "center"],
    ["a heading", "Control+Alt+Digit2", (node) => node.type === "heading"],
  ]) await t.test(`select all, then ${name}, then typing replaces all of it`, async () => {
    const page = await open(browser);
    await page.keyboard.press("Control+a");
    await page.keyboard.press(chord);
    assert.ok(done(await page.evaluate(() => window.host._editor.getJSON().content[0])), `${chord} did its work`);
    await page.keyboard.type("Typed.");
    assert.equal(await words(page), "Typed.");
    await page.close();
  });

  for (const [name, first] of [["nothing else", null], ["bold", "Control+b"]]) await t.test(`select all, ${name}, then another person's paragraphs come: the next key deletes nothing`, async () => {
    const page = await open(browser);
    await page.keyboard.press("Control+a");
    if (first) await page.keyboard.press(first);
    await page.evaluate((text) => {
      const says = (id, value) => ({ id, type: "paragraph", content: [{ type: "text", value }] });
      window.host.liveRemote = true;
      window.host.applyServerBlocks([says("p-0", "Before."), says("p-1", text), says("p-2", "After.")]);
    }, OLD);
    await page.waitForTimeout(60); // the browser's own selectionchange has reached the editor
    await page.keyboard.type("+");
    const now = await words(page);
    assert.equal(now.split("+").length, 2, now);
    assert.deepEqual(now.replace("+", "").split(/\n+/), ["Before.", OLD, "After."]);
    await page.close();
  });

  for (const key of ["+", "Backspace"]) await t.test(`select all, bold, and another person's word on hold until that is saved: ${key} deletes nothing`, async () => {
    const page = await open(browser);
    await page.keyboard.press("Control+a");
    await page.keyboard.press("Control+b");
    await page.evaluate(() => {
      window.host.liveRemote = true;
      window.host.flushPendingChanges();
      window.host.applyServerBlocks([{ id: "p-1", type: "paragraph", content: [{ type: "text", value: "The new old words." }] }]);
    });
    assert.equal(await words(page), OLD, "the edit does not show yet");
    await page.waitForTimeout(60);
    await page.keyboard.press(key);
    assert.equal((await words(page)).replace("+", ""), OLD);
    await page.close();
  });

  await t.test("a page that has just loaded rests at the start", async () => {
    const page = await open(browser);
    await page.keyboard.type("+");
    assert.equal(await words(page), `+${OLD}`);
    await page.close();
  });

  // The page comes after the author has already been in the empty canvas.
  for (const [name, chords] of [["a click", []], ["select all", ["Control+a"]], ["a letter", ["x"]], ["a letter and select all", ["x", "Control+a"]]]) {
    await t.test(`slow loading: ${name}, then the page comes: the next key takes nothing away`, async () => {
      const page = await openPage(browser);
      await page.evaluate(() => {
        window.host = document.createElement("bp-paper-canvas");
        window.host.acknowledgedSaves = true;
        document.body.append(window.host);
      });
      await focusEditor(page);
      for (const chord of chords) await page.keyboard.press(chord);
      await page.evaluate((text) => { window.host.blocks = [{ id: "p-1", type: "paragraph", content: [{ type: "text", value: text }] }]; }, OLD);
      await page.waitForTimeout(60); // the browser's own selectionchange has reached the editor
      await page.keyboard.type("+");
      assert.equal((await words(page)).replace("+", ""), OLD);
      await page.close();
    });
  }

  await t.test("the server's answer after the first key leaves the caret after it", async () => {
    const page = await open(browser);
    await page.keyboard.type("A");
    await page.evaluate((text) => window.host.applyServerBlocks([{ id: "p-1", type: "paragraph", content: [{ type: "text", value: text }] }]), `A${OLD}`);
    await page.keyboard.type("B");
    assert.equal(await words(page), `AB${OLD}`);
    await page.close();
  });
});
