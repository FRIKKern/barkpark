// Redo with nothing left to redo, pressed with real keys in Chromium, WebKit and Firefox.
// Run: PLAYWRIGHT_DIR="$(npm root -g)/playwright" node --test hosts/redo.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import test from "node:test";
import { buildLocal } from "../scripts/build-local.mjs";
import { assertBrowserAllowed } from "./no-browser.mjs";

assertBrowserAllowed();
const playwright = createRequire(import.meta.url)(process.env.PLAYWRIGHT_DIR || "playwright");
const { outDir } = await buildLocal({ logLevel: "warning" });
const BUNDLE = readFileSync(join(outDir, "bp-paper-editor.bundle.js"), "utf8");

const PLAIN = "A lamp should light the page.";
const OIL = "A lamp oil should light the page.";
const CANVAS = "bp-paper-canvas", EDITOR = "bp-paper-editor";

async function open(browser, platform, tag, attributes = {}) {
  const page = await browser.newPage();
  await page.addInitScript((name) => {
    Object.defineProperty(Navigator.prototype, "platform", { configurable: true, get: () => name });
    window.BP_PAPER_EDITOR_NO_INJECT = true;
  }, platform);
  await page.route("**/*", (route) => (new URL(route.request().url()).pathname === "/"
    ? route.fulfill({ contentType: "text/html", body: "<!doctype html><meta charset=utf-8><title>Redo</title><body></body>" })
    : route.fulfill({ status: 404, body: "" })));
  await page.goto("http://editor.test/");
  await page.addScriptTag({ content: BUNDLE });
  await page.evaluate(({ tag, attributes, text }) => {
    const block = { id: "p-1", type: "paragraph", content: [{ type: "text", value: text }] };
    const host = document.createElement(tag);
    for (const [name, value] of Object.entries(attributes)) host.setAttribute(name, value);
    if (tag === "bp-paper-canvas") host.blocks = [block];
    else host.block = block;
    window.host = host;
    window.keys = [];
    document.addEventListener("keydown", (event) => {
      if (/^[zyя]$/i.test(event.key)) window.keys.push([event.key, event.defaultPrevented]);
    });
    document.body.append(host);
  }, { tag, attributes, text: PLAIN });
  await page.waitForFunction(() => window.host._editor?.view.dom.isConnected);
  await page.evaluate(() => window.host._editor.view.focus());
  await page.waitForFunction(() => document.activeElement === window.host._editor.view.dom);
  await page.evaluate(() => window.host._editor.commands.setTextSelection(7));
  return page;
}

const words = (page) => page.evaluate(() => window.host._editor.getText());

async function press(page, chord, times = 1) {
  const seen = [];
  for (let i = 0; i < times; i += 1) {
    await page.keyboard.press(chord);
    await page.waitForTimeout(60); // the browser's own redo, if it ran, has reached the editor
    seen.push(await words(page));
  }
  return seen;
}

for (const name of ["chromium", "webkit", "firefox"]) {
  test(name, async (t) => {
    const browser = await playwright[name].launch();
    t.after(() => browser.close());

    for (const [platform, mod] of [["Linux x86_64", "Control"], ["MacIntel", "Meta"]]) for (const tag of [CANVAS, EDITOR]) {
      for (const [chord, key] of [[`${mod}+Shift+z`, "z"], [`${mod}+Shift+Z`, "Z"], ["Control+y", "y"]]) {
        // Ctrl+Y is no redo on a Mac, so there the first press brings nothing back either.
        const redoes = platform !== "MacIntel" || key !== "y";
        await t.test(`${tag}, ${platform}: ${chord}`, async () => {
          const page = await open(browser, platform, tag);
          await page.keyboard.type(" oil");
          assert.equal(await words(page), OIL);
          assert.deepEqual(await press(page, chord), [OIL], "nothing was undone yet");
          assert.deepEqual(await press(page, `${mod}+z`), [PLAIN], "undo");
          await page.evaluate(() => { window.keys = []; });
          if (redoes) {
            assert.deepEqual(await press(page, chord, 3), [OIL, OIL, OIL], "undo, then three redos");
            // ProseMirror always keeps the browser's own Ctrl+Y out; Shift+Mod+Z with nothing to redo goes to the host.
            const kept = key === "y";
            assert.deepEqual(await page.evaluate(() => window.keys), [[key, true], [key, kept], [key, kept]],
              "the key as the browser named it, and whether the editor prevented it");
            assert.deepEqual(await press(page, `${mod}+z`), [PLAIN], "undo still works after them");
          } else {
            await press(page, `${mod}+Shift+Z`);
            assert.deepEqual(await press(page, chord, 2), [OIL, OIL]);
          }
          await page.close();
        });
      }
    }

    for (const tag of [CANVAS, EDITOR]) await t.test(`${tag}: the Russian letter`, async () => {
      const page = await open(browser, "Linux x86_64", tag);
      await page.keyboard.type(" oil");
      await page.evaluate(() => window.host._editor.view.dom.dispatchEvent(new KeyboardEvent("keydown",
        { key: "я", code: "KeyZ", keyCode: 90, ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true })));
      assert.equal(await words(page), OIL);
      await page.close();
    });

    await t.test("a read-only canvas keeps its words", async () => {
      const page = await open(browser, "Linux x86_64", CANVAS);
      await page.keyboard.type(" oil");
      await page.evaluate(() => window.host.setAttribute("editable", "false"));
      await page.evaluate(() => { window.host._editor.view.dom.tabIndex = 0; window.host._editor.view.dom.focus(); });
      for (const chord of ["Control+Shift+z", "Control+Shift+Z", "Control+y", "Control+z"]) {
        assert.deepEqual(await press(page, chord), [OIL], chord);
      }
      assert.deepEqual(await page.evaluate(() => window.keys.map(([, prevented]) => prevented)), [false, false, false, false]);
      await page.close();
    });

    await t.test("a host that turned the shortcuts off keeps undo and redo", async () => {
      const page = await open(browser, "Linux x86_64", CANVAS, { helpers: "off" });
      await page.keyboard.type(" oil");
      assert.deepEqual(await press(page, "Control+z"), [PLAIN]);
      assert.deepEqual(await press(page, "Control+Shift+z", 3), [OIL, OIL, OIL]);
      await page.close();
    });
  });
}
