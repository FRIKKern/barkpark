// "Try again" on a picture that did not upload, in a real mounted canvas (image-upload.js).
// Run: node src/canvas/__upload_try_again_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "jsdom";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", { pretendToBeVisual: true, url: "http://localhost/" });
const { window } = dom;
for (const name of ["customElements", "CustomEvent", "document", "DOMParser", "Element", "Event", "EventTarget", "HTMLElement", "KeyboardEvent", "MouseEvent", "CompositionEvent", "MutationObserver", "Node", "NodeFilter", "Selection", "Text"]) globalThis[name] = window[name];
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
window.HTMLElement.prototype.scrollIntoView ||= function scrollIntoView() {};
window.BP_PAPER_EDITOR_NO_INJECT = true;
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });

const live = new Set();
let previews = 0;
URL.createObjectURL = () => { const url = `blob:test/${++previews}`; live.add(url); return url; };
URL.revokeObjectURL = (url) => { live.delete(url); };

await import("./index.js");

const NB = readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8");
const SEED = [{ id: "p-a", type: "paragraph", content: [{ type: "text", value: "Made-up words." }] }];
const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms));

function mount({ strings, uploader = true } = {}) {
  const root = document.createElement("div");
  root.className = "bp-paper-editor";
  if (strings) root.setAttribute("data-strings", strings);
  const canvas = document.createElement("bp-paper-canvas");
  canvas.blocks = structuredClone(SEED);
  canvas.acknowledgedSaves = true;
  const sent = [];
  const upload = (file) => new Promise((resolve, reject) => sent.push({ file, resolve, reject }));
  if (uploader) canvas.mediaUploader = upload;
  const ops = [];
  canvas.addEventListener("bp-canvas-ops", (event) => {
    ops.push(...event.detail.ops);
    canvas.acknowledgeOps(event.detail.seq, true);
  });
  root.append(canvas);
  document.body.append(root);
  const file = new window.File([new Uint8Array([137, 80, 78, 71])], "red-kite.png", { type: "image/png" });
  const images = () => { const out = []; canvas._editor.state.doc.descendants((node, pos) => { if (node.type.name === "bpImage") out.push({ node, pos }); }); return out; };
  return {
    root, canvas, sent, upload, ops, file, images,
    attrs: () => images()[0]?.node.attrs,
    text: () => canvas.querySelector(".bp-canvas-image-badge > span").textContent,
    button: () => { const button = canvas.querySelector(".bp-canvas-image-retry"); return button && !button.hidden ? button : null; },
    preview: () => canvas.querySelector(".bp-canvas-image-img").getAttribute("src"),
    paste() {
      canvas._editor.commands.setTextSelection(canvas._editor.state.doc.child(0).nodeSize - 1);
      canvas._pasteImageFiles(canvas._editor.view, { clipboardData: { files: [file] } });
    },
    type(name, value) {
      const input = canvas.querySelector(name);
      input.value = value;
      input.dispatchEvent(new Event("input", { bubbles: true }));
      input.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
    },
    // Read `commands` for each use, as the keys do: reading it starts the transaction it sends.
    undo: () => canvas._editor.commands.undo(),
    redo: () => canvas._editor.commands.redo(),
    async fail(reason = "the network is down") { sent.at(-1).reject(new Error(reason)); await tick(); },
    async land(answer = { src: "/media/kite.png" }) { sent.at(-1).resolve(answer); await tick(); },
    async save() { canvas.flushPendingChanges(); await tick(400); canvas.flushPendingChanges(); await tick(400); },
  };
}

let failures = 0;
async function test(name, options, run) {
  const f = mount(options);
  try {
    await tick();
    await run(f);
    console.log(`PASS  ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL  ${name}\n      ${error?.stack ?? error}`);
  } finally {
    f.root.remove();
    await tick();
  }
}

try {
  await test("Try again sends the same file, and the picture is saved once", {}, async (f) => {
    f.paste();
    await f.fail();
    await f.save();
    assert.equal(f.text(), "Upload failed: the network is down");
    assert.deepEqual(f.ops, [], "a failed picture is not saved");
    f.button().click();
    assert.equal(f.text(), "Uploading…");
    assert.equal(f.button(), null);
    assert.equal(f.sent[1].file, f.file);
    assert.equal(f.canvas.hasPendingChanges(), true, "a retry that runs is not saved work");
    await f.save();
    assert.deepEqual(f.ops, [], "nor is a picture that is being sent again");
    await f.land();
    await f.save();
    const saved = f.ops.filter((op) => op.block?.type === "image");
    assert.equal(saved.length, 1, JSON.stringify(f.ops));
    assert.equal(saved[0].block.src, "/media/kite.png");
    assert.equal(JSON.stringify(f.ops).includes("upload"), false, "no upload state is saved");
    assert.equal(f.canvas.hasPendingChanges(), false);
  });

  await test("alt text, width and place are kept", {}, async (f) => {
    f.paste();
    await f.fail();
    const at = f.images()[0].pos;
    f.type(".bp-canvas-image-alt", "A red kite");
    f.type(".bp-canvas-image-width", "320");
    f.button().click();
    f.type(".bp-canvas-image-width", "300");
    await f.land({ src: "/media/kite.png", alt: "From the host" });
    assert.equal(f.attrs().alt, "A red kite");
    assert.equal(f.attrs().width, 300);
    assert.equal(f.images()[0].pos, at);
  });

  await test("a double click is one upload, also when the first try fails at once", {}, async (f) => {
    f.paste();
    await f.fail();
    const button = f.button();
    const click = (detail) => button.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, detail }));
    click(1);
    click(1);
    assert.equal(f.sent.length, 2);
    await f.fail("the disk is full");
    click(2);
    assert.equal(f.sent.length, 2);
    assert.equal(f.text(), "Upload failed: the disk is full");
    assert.ok(f.button());
    assert.ok(live.has(f.preview()), "the preview is still there");
  });

  await test("undo and redo around a retry", {}, async (f) => {
    f.paste();
    await f.fail();
    f.type(".bp-canvas-image-alt", "A red kite");
    f.button().click();
    assert.equal(f.undo(), true);
    assert.equal(f.images().length, 1);
    assert.equal(f.attrs().alt, "red-kite", "the alt text is what the undo takes back, also after the retry");
    assert.equal(f.text(), "Uploading…", "the old failure is not put back");
    assert.equal(f.redo(), true);
    assert.equal(f.attrs().alt, "A red kite");
    assert.equal(f.text(), "Uploading…");
    await f.land();
    while (f.images().length) {
      assert.equal(f.attrs().src, "/media/kite.png");
      assert.equal(f.attrs().uploadError, null);
      assert.equal(f.undo(), true);
    }
    while (f.redo()) assert.equal(f.attrs().src, "/media/kite.png");
    assert.equal(f.attrs().alt, "A red kite");
    assert.equal(f.sent.length, 2, "history never sends a file");
  });

  await test("a failed picture that was removed comes back with its button", {}, async (f) => {
    f.paste();
    await f.fail();
    f.undo();
    assert.equal(f.images().length, 0);
    f.redo();
    assert.ok(live.has(f.preview()));
    f.button().click();
    await f.land();
    assert.equal(f.attrs().src, "/media/kite.png");
  });

  await test("undo and redo after a retry that failed again", {}, async (f) => {
    f.paste();
    await f.fail();
    f.type(".bp-canvas-image-alt", "A red kite");
    f.button().click();
    await f.fail("the disk is full");
    for (const [step, alt] of [[f.undo, "red-kite"], [f.redo, "A red kite"]]) {
      assert.equal(step(), true);
      assert.equal(f.attrs().alt, alt);
      assert.equal(f.text(), "Upload failed: the disk is full");
      assert.ok(f.button());
    }
  });

  await test("a picture removed during a retry comes back with the latest answer", {}, async (f) => {
    f.paste();
    await f.fail();
    f.type(".bp-canvas-image-alt", "A red kite");
    f.button().click();
    const { node, pos } = f.images()[0];
    f.canvas._editor.view.dispatch(f.canvas._editor.state.tr.delete(pos, pos + node.nodeSize));
    assert.equal(f.images().length, 0);
    await f.fail("the disk is full");
    assert.equal(f.undo(), true);
    assert.equal(f.text(), "Upload failed: the disk is full");
    assert.equal(f.attrs().alt, "A red kite");
    assert.ok(f.button());
    assert.equal(f.undo(), true);
    assert.equal(f.attrs().alt, "red-kite");
    assert.equal(f.redo(), true);
    assert.equal(f.redo(), true);
    assert.equal(f.images().length, 0);
  });

  await test("another paper lets go of the file, and an old answer does not land in it", {}, async (f) => {
    f.paste();
    const preview = f.preview();
    await f.fail();
    f.button().click();
    f.canvas.blocks = [{ id: "p-b", type: "paragraph", content: [{ type: "text", value: "Another paper." }] }];
    assert.equal(f.canvas._uploadResults.size, 0);
    assert.equal(live.has(preview), false);
    await f.land();
    assert.equal(f.images().length, 0);
    assert.equal(f.canvas._uploadResults.size, 0);
  });

  await test("no button in a read-only paper or beside a URL of one's own", {}, async (f) => {
    f.paste();
    await f.fail();
    f.canvas.setAttribute("editable", "false");
    assert.equal(f.button(), null);
    f.canvas.setAttribute("editable", "true");
    assert.ok(f.button());
    f.type(".bp-canvas-image-src", "/media/own.png");
    assert.equal(f.button(), null);
    assert.equal(f.attrs().src, "/media/own.png");
  });

  await test("without an uploader the message stays; once there is one the button works", { uploader: false }, async (f) => {
    f.paste();
    await tick();
    f.button().click();
    assert.equal(f.text(), "Upload failed: no media uploader is connected");
    f.canvas.mediaUploader = f.upload;
    f.button().click();
    await f.land();
    assert.equal(f.attrs().src, "/media/kite.png");
  });

  await test("the picture takes the focus the button had", {}, async (f) => {
    f.paste();
    await f.fail();
    f.button().focus();
    assert.equal(document.activeElement, f.button());
    f.button().click();
    await tick();
    assert.equal(document.activeElement, f.canvas.querySelector(".bp-canvas-image"));
  });

  await test("the message and the button are in the reader's language", { strings: NB }, async (f) => {
    f.paste();
    await f.fail("the network is down");
    assert.equal(f.text(), "Opplastingen mislyktes: the network is down");
    assert.equal(f.button().textContent, "Prøv igjen");
    f.button().click();
    await f.land({});
    assert.equal(f.text(), "Opplastingen mislyktes: opplastingstjenesten ga ingen adresse");
  });
} finally {
  console.log(failures ? `\n${failures} failing check(s)` : "\ntry again: all checks passed");
  process.exit(failures ? 1 : 0);
}
