// What a host can turn off on <bp-paper-canvas> (EMBED-CONTRACT.md, Inbound): each switch on, off, set
// and cleared after mount, and alone; `helpers="off"` for them all; and a canvas with no switch set, or
// with a value nobody knows, which does what it always did.
// Run: node src/canvas/__host_switches_mounted.test.mjs
import assert from "node:assert/strict";
// First: the editor's libraries read which computer this is as they load, and Node's own answer on a Mac makes Mod the Cmd key.
import { mount, paragraph, paste, press, run, select, tick, type, window } from "./__mounted_canvas.mjs";
import Typography from "@tiptap/extension-typography";
import { Plugin } from "@tiptap/pm/state";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const PAIR = [paragraph("p-1", "One"), paragraph("p-2", "Two")];
const texts = (canvas) => canvas._editor.getJSON().content.map((node) => (node.content ?? []).map((leaf) => leaf.text).join(""));

// ── what each one does while it is on ────────────────────────────────────────
const typedText = (canvas) => {
  select(canvas, 1);
  type(canvas, '"hi" -- (c) 1/2 ');
  return texts(canvas)[0];
};
const SMART = "“hi” — © ½ ", PLAIN = '"hi" -- (c) 1/2 ';

// The text a link holds after `x` is typed straight after a new link on "lamp", and then more words.
function linkAfterTyping(canvas) {
  select(canvas, 3, 7);
  assert.equal(canvas.toggleMark("link", { href: "https://example.com/lamp" }), true);
  select(canvas, 7);
  type(canvas, "x");
  return linked(canvas);
}
function linked(canvas) {
  let text = "";
  canvas._editor.state.doc.descendants((node) => { if (node.marks.some((mark) => mark.type.name === "link")) text += node.text; });
  return text;
}
const LAMP = [paragraph("p-1", "A lamp")];
const typedAddress = (canvas) => {
  select(canvas, 1);
  type(canvas, "example.com ");
  return linked(canvas);
};
const gutter = () => document.querySelectorAll(".bp-block-handle, .bp-block-drop, .bp-block-menu").length;

const SHORTCUTS = {
  "palette-key": { keys: [["p"], ["P"]], ran: (canvas) => canvas._palette?.isOpen() === true, undo: (canvas) => canvas._dismissPalette() },
  "markdown-key": { keys: [["m", { shiftKey: true }], ["M", { shiftKey: true }]], ran: (canvas) => canvas.sourceMode, undo: (canvas) => canvas.toggleSourceMode() },
  "duplicate-key": { keys: [["d"], ["D"]], ran: (canvas) => texts(canvas).join() === "One,One,Two", undo: (canvas) => canvas.undo() },
  "move-key": { keys: [["ArrowDown", { shiftKey: true }]], ran: (canvas) => texts(canvas).join() === "Two,One", undo: (canvas) => canvas.undo() },
};
const NAMES = Object.keys(SHORTCUTS);

// Presses every shortcut on both Mod keys; `off` names the ones the host took back.
function pressAll(canvas, off) {
  let asked = 0;
  canvas._editor.registerPlugin(new Plugin({ props: { handleKeyDown: () => { asked += 1; return false; } } }), (own, all) => [own, ...all]);
  for (const name of NAMES) for (const [key, held = {}] of SHORTCUTS[name].keys) for (const mod of ["ctrlKey", "metaKey"]) {
    select(canvas, 2);
    const before = canvas._editor.state;
    const { ran, undo } = SHORTCUTS[name];
    asked = 0;
    const { prevented, reached } = press(canvas, key, { [mod]: true, ...held });
    const what = `${name}: ${mod} ${key}`;
    assert.equal(reached, true, `${what} bubbles to the page`);
    if (off.includes(name)) {
      assert.equal(prevented, false, `${what} is not default-prevented`);
      assert.equal(asked, 0, `${what} is offered to no editor plugin`);
      assert.equal(ran(canvas), false, `${what} runs nothing`);
      assert.equal(canvas._editor.state, before, `${what} leaves the editor as it was`);
    } else {
      assert.equal(prevented, true, `${what} is the canvas's`);
      assert.equal(ran(canvas), true, `${what} works`);
      undo(canvas);
      assert.deepEqual(texts(canvas), ["One", "Two"]);
    }
  }
}

// ── no switch, and values nobody knows ───────────────────────────────────────
const ALL = ["typing-rules", "block-handle", ...NAMES, "helpers"];
for (const [name, attributes] of [
  ["no switch", {}],
  ['every switch ""', Object.fromEntries(ALL.map((each) => [each, ""]))],
  ['every switch "on"', Object.fromEntries(ALL.map((each) => [each, "on"]))],
  ['every switch "OFF"', Object.fromEntries(ALL.map((each) => [each, "OFF"]))],
]) {
  test(`${name}: every helper and shortcut works as before`, async () => {
    const typing = await mount(attributes);
    assert.equal(typedText(typing), SMART);
    typing.remove();
    const address = await mount(attributes);
    assert.equal(typedAddress(address), "example.com", "a typed address becomes a link");
    address.remove();
    const link = await mount(attributes, LAMP);
    assert.equal(linkAfterTyping(link), "lampx", "a link takes in the letter typed after it");
    link.remove();
    const canvas = await mount(attributes, PAIR);
    assert.equal(canvas.querySelectorAll(".bp-block-handle button").length, 2, "the plus button and the grip");
    assert.equal(canvas.querySelectorAll(".bp-block-drop").length, 1);
    pressAll(canvas, []);
    assert.ok(canvas._bubble, "the format bubble");
    canvas._openSlash("");
    assert.equal(canvas._slash.isOpen(), true, "the slash menu");
  });
}

// ── each switch ──────────────────────────────────────────────────────────────
test('typing-rules="off": the characters stay as typed, and it can change after mount', async () => {
  const canvas = await mount({ "typing-rules": "off" });
  assert.equal(typedText(canvas), PLAIN);
  canvas.removeAttribute("typing-rules");
  canvas._editor.commands.clearContent();
  assert.equal(typedText(canvas), SMART);
  canvas.setAttribute("typing-rules", "off");
  canvas._editor.commands.clearContent();
  assert.equal(typedText(canvas), PLAIN);
});

test('typing-rules="off": a typed address stays text, and it can change after mount', async () => {
  const canvas = await mount({ "typing-rules": "off" });
  assert.equal(typedAddress(canvas), "");
  canvas.removeAttribute("typing-rules");
  canvas._editor.commands.clearContent();
  assert.equal(typedAddress(canvas), "example.com");
});

test('typing-rules="off": a letter typed after a link is not in it, and it can change after mount', async () => {
  const canvas = await mount({ "typing-rules": "off" }, LAMP);
  assert.equal(linkAfterTyping(canvas), "lamp");
  type(canvas, " and on");
  assert.deepEqual([linked(canvas), texts(canvas)[0]], ["lamp", "A lampx and on"]);
  canvas.remove();
  const later = await mount({}, LAMP);
  later.setAttribute("typing-rules", "off");
  assert.equal(linkAfterTyping(later), "lamp");
  later.removeAttribute("typing-rules");
  select(later, 7);
  type(later, "y");
  assert.equal(linked(later), "lampy");
});

test('typing-rules="off": pasted formatting, the marks the author sets and the block commands still work', async () => {
  const canvas = await mount({ "typing-rules": "off" });
  select(canvas, 1);
  paste(canvas, '<p><em>Quiet</em> <a href="https://example.com/plan">plan</a></p>', "Quiet plan");
  const { content } = canvas.recoverySnapshot().blocks[0];
  assert.deepEqual(content.map((each) => each.type), ["em", "text", "link"]);
  select(canvas, 1, 6);
  assert.equal(press(canvas, "b", { ctrlKey: true }).prevented, true);
  assert.ok(canvas.state().marks.includes("strong"), "Mod+B makes it bold");
  assert.ok(canvas._bubble);
});

test('block-handle="off": no gutter, and it can change after mount', async () => {
  const canvas = await mount({ "block-handle": "off" }, PAIR);
  const children = canvas.children.length;
  // The area that reads a paste's notice aloud stands there empty, or it would not be heard.
  assert.ok([...canvas.children].every((child) => child.childNodes.length > 0 || child.matches("[data-bp-paste-status]")), "no empty element");
  canvas.dispatchEvent(new window.MouseEvent("mousemove", { bubbles: true, clientX: 5, clientY: 5 }));
  assert.equal(gutter(), 0);
  canvas.removeAttribute("block-handle");
  assert.equal(canvas.querySelectorAll(".bp-block-handle button").length, 2);
  canvas._handle._index = 0;
  canvas._handle._openMenu();
  assert.equal(gutter(), 3, "the gutter, its drop line and its menu");
  canvas.setAttribute("block-handle", "off");
  assert.equal(gutter(), 0, "all of it is gone, an open menu too");
  assert.equal(canvas.children.length, children);
});

test('block-handle="off": no gutter follows the caret on a touch screen', async () => {
  const before = window.matchMedia;
  window.matchMedia = () => ({ matches: true });
  try {
    const on = await mount({}, PAIR);
    on._editor.view.dom.focus();
    select(on, 2);
    assert.equal(on.querySelector(".bp-block-handle").style.display, "flex", "without the switch it does");
    on.remove();
    const canvas = await mount({}, PAIR);
    canvas.setAttribute("block-handle", "off");
    canvas._editor.view.dom.focus();
    select(canvas, 2);
    assert.equal(gutter(), 0);
  } finally {
    window.matchMedia = before;
  }
});

for (const name of NAMES) {
  test(`${name}="off": the key is the host's, the other three stay, and it can change after mount`, async () => {
    pressAll(await mount({ [name]: "off" }, PAIR), [name]);
    const canvas = await mount({}, PAIR);
    canvas.setAttribute(name, "off");
    pressAll(canvas, [name]);
    canvas.removeAttribute(name);
    pressAll(canvas, []);
  });
}

test('markdown-key="off": the host still opens the Markdown view, and the key is its own there too', async () => {
  const canvas = await mount({ "markdown-key": "off" }, PAIR);
  canvas.toggleSourceMode();
  assert.equal(canvas.sourceMode, true);
  const source = canvas.querySelector(".bp-canvas-source");
  const event = new window.KeyboardEvent("keydown", { key: "m", ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true });
  source.dispatchEvent(event);
  assert.deepEqual([event.defaultPrevented, canvas.sourceMode], [false, true]);
  canvas.removeAttribute("markdown-key");
  source.dispatchEvent(event);
  assert.equal(canvas.sourceMode, false, "without the switch the key closes it");
});

// ── the one switch for them all ──────────────────────────────────────────────
test('helpers="off" is every switch at once, the format bubble and the slash menu too', async () => {
  const typing = await mount({ helpers: "off" });
  assert.equal(typedText(typing), PLAIN);
  assert.equal(typedAddress(await mount({ helpers: "off" })), "");
  assert.equal(linkAfterTyping(await mount({ helpers: "off" }, LAMP)), "lamp");
  const canvas = await mount({ helpers: "off" }, PAIR);
  assert.equal(gutter(), 0);
  pressAll(canvas, NAMES);
  assert.equal(canvas._bubble, null);
  select(canvas, 4);
  canvas._editor.commands.splitBlock();
  type(canvas, "/");
  assert.equal(canvas._slash?.isOpen() ?? false, false);
  assert.deepEqual(texts(canvas), ["One", "/", "Two"]);
});

test('helpers="off": a switch the host sets itself wins', async () => {
  const canvas = await mount({ helpers: "off", "typing-rules": "on", "block-handle": "", "move-key": "on", "format-bubble": "on", "slash-menu": "host" }, PAIR);
  assert.equal(canvas.querySelectorAll(".bp-block-handle").length, 1);
  assert.ok(canvas._bubble);
  pressAll(canvas, NAMES.filter((name) => name !== "move-key"));
  let offered = 0;
  canvas.addEventListener("bp-canvas-slash-menu", (event) => { offered += 1; event.preventDefault(); });
  canvas._openSlash("");
  assert.equal(offered, 1, "the host draws the slash menu");
  const typing = await mount({ helpers: "off", "typing-rules": "on" });
  assert.equal(typedText(typing), SMART);
});

test("helpers can change after mount", async () => {
  const canvas = await mount({}, PAIR);
  canvas._openSlash("");
  canvas.setAttribute("helpers", "off");
  assert.equal(canvas._slash.isOpen(), false, "an open slash menu closes");
  assert.deepEqual([gutter(), canvas._bubble], [0, null]);
  pressAll(canvas, NAMES);
  canvas._editor.commands.clearContent();
  assert.equal(typedText(canvas), PLAIN);
  canvas.removeAttribute("helpers");
  canvas._editor.commands.clearContent();
  assert.equal(typedText(canvas), SMART);
  assert.ok(canvas._bubble);
  assert.equal(canvas.querySelectorAll(".bp-block-handle").length, 1);
  canvas.remove();
  const keys = await mount({ helpers: "off" }, PAIR);
  keys.removeAttribute("helpers");
  pressAll(keys, []);
});

// ── more than one canvas, and one that moves ─────────────────────────────────
test("two canvases on one page keep their own switches", async () => {
  const quiet = await mount({ "typing-rules": "off", "block-handle": "off", "move-key": "off" }, PAIR);
  const loud = await mount({ "palette-key": "off" }, PAIR);
  assert.deepEqual([quiet, loud].map((canvas) => canvas.querySelectorAll(".bp-block-handle").length), [0, 1]);
  for (let round = 0; round < 2; round += 1) {
    pressAll(quiet, ["move-key"]);
    pressAll(loud, ["palette-key"]);
  }
  for (const canvas of [quiet, loud]) canvas._editor.commands.clearContent();
  assert.deepEqual([typedText(quiet), typedText(loud)], [PLAIN, SMART]);
  for (const canvas of [quiet, loud]) canvas._editor.commands.clearContent();
  assert.deepEqual([typedAddress(quiet), typedAddress(loud)], ["", "example.com"]);
  quiet.setAttribute("typing-rules", "on");
  loud.setAttribute("typing-rules", "off");
  for (const canvas of [quiet, loud]) canvas._editor.commands.clearContent();
  assert.deepEqual([typedText(quiet), typedText(loud)], [SMART, PLAIN]);
  loud.remove();
  await tick(20);
  quiet._editor.commands.clearContent();
  assert.equal(typedText(quiet), SMART, "one leaving the page does not touch the other");
});

test("a canvas taken out of the page and put back keeps its switches", async () => {
  const canvas = await mount({ "typing-rules": "off", "block-handle": "off", "duplicate-key": "off" }, PAIR);
  const box = document.createElement("div");
  document.body.append(box);
  const { _editor: editor } = canvas;
  box.append(canvas);
  await tick(20);
  assert.equal(canvas._editor, editor, "moved in one go, it is the same editor");
  pressAll(canvas, ["duplicate-key"]);
  canvas.remove();
  await tick(20);
  assert.equal(canvas._editor, null, "taken out, the editor is gone");
  assert.equal(gutter(), 0);
  canvas.removeAttribute("block-handle");
  canvas.setAttribute("palette-key", "off");
  assert.equal(gutter(), 0, "a switch cleared meanwhile waits for the page");
  box.append(canvas);
  await tick(30);
  assert.equal(gutter(), 2, "one gutter and one drop line");
  pressAll(canvas, ["duplicate-key", "palette-key"]);
  canvas._editor.commands.clearContent();
  assert.equal(typedText(canvas), PLAIN);
  canvas.remove();
  box.remove();
});

test("a canvas leaves nothing of itself on the shared Tiptap extension", async () => {
  await mount();
  assert.equal(Typography.child, null);
});

await run(cases);
