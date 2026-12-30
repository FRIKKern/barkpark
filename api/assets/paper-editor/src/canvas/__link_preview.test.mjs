// __link_preview.test.mjs — the hover card on a link and a wikilink (Barkdown plan #23), mounted.
// A canvas with one paragraph holding a plain link and a wikilink; the card shows the address for
// the link and the host-resolved title + first line for the wikilink; Open hands a cancelable
// bp-canvas-open-link to the host; Edit selects the whole mark and opens the bubble's link row
// seeded with the href; leaving hides; destroy removes the card.
// Run: node src/canvas/__link_preview.test.mjs   (or: npm test)
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", { pretendToBeVisual: true, url: "http://localhost/" });
const { window } = dom;
for (const name of ["customElements", "CustomEvent", "document", "DOMParser", "Element", "Event", "EventTarget", "HTMLElement", "KeyboardEvent", "MouseEvent", "MutationObserver", "Node", "NodeFilter", "Selection", "Text"]) globalThis[name] = window[name];
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (v) => String(v) };
window.BP_PAPER_EDITOR_NO_INJECT = true;
// jsdom has no layout: give every element a small box so positioning code runs.
window.Element.prototype.getBoundingClientRect = function () { return { left: 10, top: 20, right: 110, bottom: 40, width: 100, height: 20 }; };
// Nor has a Range any rects; ProseMirror measures one when an edit scrolls into view.
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 });
// jsdom's window.open logs a "not implemented" error; count calls instead.
let opened = [];
window.open = (href) => { opened.push(href); return null; };

const { BpPaperCanvas } = await import("./index.js");
const { LinkPreview } = await import("./link-preview.js");
assert.equal(customElements.get("bp-paper-canvas"), BpPaperCanvas);

let failures = 0;
function check(name, fn) { return Promise.resolve().then(fn).then(() => console.log(`PASS  ${name}`), (e) => { failures++; console.log(`FAIL  ${name}`); console.log(`      ${e && e.stack ? e.stack.split("\n").slice(0, 3).join("\n      ") : e}`); }); }
const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms));

const blocks = [{ id: "p1", type: "paragraph", content: [
  { type: "text", value: "See " },
  { type: "link", href: "https://example.org/docs/page", children: [{ type: "text", value: "the docs" }] },
  { type: "text", value: " and " },
  { type: "wikilink", target: "Target paper", docId: "target-paper", children: [{ type: "text", value: "Target paper" }] },
  { type: "text", value: "." },
] }];

async function mount(editable = true) {
  const canvas = document.createElement("bp-paper-canvas");
  if (!editable) canvas.setAttribute("editable", "false");
  canvas.blocks = blocks;
  canvas.linkPreviewSource = async (info) => (info.kind === "wikilink" ? { title: "Target paper — the real title", excerpt: "The first line of the target paper.", href: "bp:target-paper" } : null);
  document.body.appendChild(canvas);
  await tick(0);
  assert.ok(canvas._editor, "editor mounted");
  const a = canvas.querySelector("a[href]");
  const w = canvas.querySelector("span[data-wikilink]");
  assert.ok(a && w, "link and wikilink in the DOM");
  return { canvas, a, w };
}

await check("describe(): a link's href, a wikilink's target and docId", async () => {
  const { canvas, a, w } = await mount();
  assert.deepEqual({ ...LinkPreview.describe(a), el: null }, { kind: "link", href: "https://example.org/docs/page", el: null });
  const d = LinkPreview.describe(w);
  assert.equal(d.kind, "wikilink"); assert.equal(d.target, "Target paper"); assert.equal(d.docId, "target-paper");
  canvas.remove();
});

await check("hovering the link shows its host and address; Edit shows in edit mode", async () => {
  const { canvas, a } = await mount();
  const lp = canvas._linkPreview;
  assert.ok(lp, "canvas has a LinkPreview");
  assert.equal(lp.showFor(a), true);
  const card = document.body.querySelector(".bp-link-preview");
  assert.ok(card && card.style.display !== "none", "card visible");
  assert.equal(card.dataset.kind, "link");
  assert.equal(card.querySelector(".bp-link-preview__title").textContent, "example.org");
  assert.equal(card.querySelector(".bp-link-preview__addr").textContent, "https://example.org/docs/page");
  assert.equal(card.querySelector(".bp-link-preview__excerpt").style.display, "none");
  assert.notEqual(card.querySelector(".bp-link-preview__edit").style.display, "none");
  canvas.remove();
});

await check("1.9.0: a wikilink's subtitle replaces the [[target]] line and its type shows as a badge", async () => {
  const { canvas, w } = await mount();
  canvas.linkPreviewSource = async () => ({ title: "Grace Hopper", subtitle: "Rear admiral", badge: "Author" });
  const lp = canvas._linkPreview;
  lp.showFor(w);
  await tick(0);
  const card = document.body.querySelector(".bp-link-preview");
  assert.equal(card.querySelector(".bp-link-preview__title").textContent, "Grace Hopper");
  assert.equal(card.querySelector(".bp-link-preview__addr").textContent, "Rear admiral");
  assert.ok(!card.textContent.includes("[["), "no wiki markup");
  assert.equal(card.querySelector(".bp-link-preview__badge").textContent, "Author");
  // An empty subtitle hides the line; the next card starts clean.
  canvas.linkPreviewSource = async () => ({ title: "Grace Hopper", subtitle: "" });
  lp.hide(); lp.showFor(w);
  await tick(0);
  assert.equal(card.querySelector(".bp-link-preview__addr").style.display, "none");
  assert.equal(card.querySelector(".bp-link-preview__badge").style.display, "none");
  canvas.remove();
});

await check("1.9.0: Remove drops the whole link, and the whole document link, keeping the words; read-only has no Remove", async () => {
  const { canvas, a, w } = await mount();
  const lp = canvas._linkPreview;
  const card = () => document.body.querySelector(".bp-link-preview");
  lp.showFor(a);
  assert.notEqual(card().querySelector(".bp-link-preview__remove").style.display, "none");
  card().querySelector(".bp-link-preview__remove").click();
  assert.equal(canvas.querySelector("a[href]"), null, "the link is gone");
  assert.ok(canvas.textContent.includes("the docs"), "its words stay");
  lp.showFor(canvas.querySelector("span[data-wikilink]") || w);
  card().querySelector(".bp-link-preview__remove").click();
  assert.equal(canvas.querySelector("span[data-wikilink]"), null, "the document link is gone");
  assert.ok(canvas.textContent.includes("Target paper"));
  canvas.remove();
  const ro = await mount(false);
  ro.canvas._linkPreview.showFor(ro.a);
  assert.equal(card().querySelector(".bp-link-preview__remove").style.display, "none");
  ro.canvas.remove();
});

await check("the body portal follows the hovered paper theme on each opening", async () => {
  const { canvas, a } = await mount();
  a.style.setProperty("--paper-ink", "#123456");
  a.style.setProperty("--paper-chrome-bg", "#f0f1f2");
  canvas._linkPreview.showFor(a);
  assert.equal(canvas._linkPreview.el.style.getPropertyValue("--paper-ink"), "#123456");
  assert.equal(canvas._linkPreview.el.style.getPropertyValue("--paper-chrome-bg"), "#f0f1f2");
  a.style.setProperty("--paper-ink", "#fedcba");
  canvas._linkPreview.showFor(a);
  assert.equal(canvas._linkPreview.el.style.getPropertyValue("--paper-ink"), "#fedcba");
  canvas.remove();
});

await check("hovering the wikilink shows [[target]] at once, then the resolved title and first line", async () => {
  const { canvas, w } = await mount();
  const lp = canvas._linkPreview;
  lp.showFor(w);
  const card = lp.el;
  assert.equal(card.dataset.kind, "wikilink");
  assert.equal(card.querySelector(".bp-link-preview__addr").textContent, "[[Target paper]]");
  await tick(0);
  assert.equal(card.querySelector(".bp-link-preview__title").textContent, "Target paper — the real title");
  assert.equal(card.querySelector(".bp-link-preview__excerpt").textContent, "The first line of the target paper.");
  assert.notEqual(card.querySelector(".bp-link-preview__excerpt").style.display, "none");
  canvas.remove();
});

await check("Open on a wikilink dispatches bp-canvas-open-link with target, docId and the resolved href; a handled event opens no window", async () => {
  const { canvas, w } = await mount();
  const seen = [];
  canvas.addEventListener("bp-canvas-open-link", (e) => { seen.push(e.detail); e.preventDefault(); });
  canvas._linkPreview.showFor(w);
  await tick(0);
  opened = [];
  canvas._linkPreview.el.querySelector(".bp-link-preview__open").click();
  assert.equal(seen.length, 1);
  assert.deepEqual(seen[0], { kind: "wikilink", href: "bp:target-paper", target: "Target paper", docId: "target-paper", alias: null });
  assert.deepEqual(opened, []);
  assert.equal(canvas._linkPreview.isOpen(), false, "card hidden after Open");
  canvas.remove();
});

await check("Open on a plain link that nobody handles falls back to a new window", async () => {
  const { canvas, a } = await mount();
  canvas._linkPreview.showFor(a);
  opened = [];
  canvas._linkPreview.el.querySelector(".bp-link-preview__open").click();
  assert.deepEqual(opened, ["https://example.org/docs/page"]);
  canvas.remove();
});

await check("Edit on the link selects the whole link and opens the bubble's link row seeded with the href", async () => {
  const { canvas, a } = await mount();
  canvas._linkPreview.showFor(a);
  canvas._linkPreview.el.querySelector(".bp-link-preview__edit").click();
  const { from, to } = canvas._editor.state.selection;
  assert.equal(canvas._editor.state.doc.textBetween(from, to), "the docs");
  const input = document.body.querySelector(".bp-paper-format__link-input");
  assert.ok(input, "link row open");
  assert.equal(input.value, "https://example.org/docs/page");
  canvas.remove();
});

await check("Edit on the wikilink selects the whole wikilink text", async () => {
  const { canvas, w } = await mount();
  canvas._linkPreview.showFor(w);
  canvas._linkPreview.el.querySelector(".bp-link-preview__edit").click();
  const { from, to } = canvas._editor.state.selection;
  assert.equal(canvas._editor.state.doc.textBetween(from, to), "Target paper");
  canvas.remove();
});

for (const mark of [blocks[0].content[1], blocks[0].content[3]]) {
  const canvas = document.createElement("bp-paper-canvas");
  const text = (value) => ({ type: "text", value });
  canvas.blocks = [{ id: "twice", type: "paragraph", content: [
    { ...mark, children: [text("first"), { type: "strong", children: [text(" link")] }] },
    text(" and "),
    { ...mark, children: [text("second")] },
  ] }];
  document.body.appendChild(canvas);
  await tick();
  const preview = canvas._linkPreview;
  const selector = mark.type === "link" ? "a[href]" : "span[data-wikilink]";
  await check(`${mark.type}: Edit selects only the first occurrence across formatting`, () => {
    preview.showFor(canvas.querySelector(selector));
    preview.edit();
    const { doc, selection } = canvas._editor.state;
    const selected = doc.textBetween(selection.from, selection.to);
    assert.equal(selected, "first link", `Edit selected "${selected}"`);
  });
  await check(`${mark.type}: Remove leaves the second occurrence linked`, () => {
    preview.showFor(canvas.querySelector(selector));
    preview.remove();
    assert.equal(canvas._editor.state.doc.textContent, "first link and second");
    const remaining = [...canvas.querySelectorAll(selector)].map((el) => el.textContent);
    assert.deepEqual(remaining, ["second"], `Remove left ${remaining.length} links`);
  });
  canvas.remove();
}

await check("read-only: the card still shows the address but no Edit", async () => {
  const { canvas, a } = await mount(false);
  canvas._linkPreview.showFor(a);
  const card = canvas._linkPreview.el;
  assert.equal(card.querySelector(".bp-link-preview__addr").textContent, "https://example.org/docs/page");
  assert.equal(card.querySelector(".bp-link-preview__edit").style.display, "none");
  canvas.remove();
});

await check("mouseover shows after the delay, mouseout hides after its delay; a keypress hides at once; destroy removes the card", async () => {
  const { canvas, a } = await mount();
  const lp = canvas._linkPreview;
  lp._delay = 5; lp._hideDelay = 5;
  a.dispatchEvent(new window.MouseEvent("mouseover", { bubbles: true }));
  assert.equal(lp.isOpen(), false, "not yet");
  await tick(20);
  assert.equal(lp.isOpen(), true, "shown after the delay");
  a.dispatchEvent(new window.MouseEvent("mouseout", { bubbles: true, relatedTarget: document.body }));
  await tick(20);
  assert.equal(lp.isOpen(), false, "hidden after leaving");
  lp.showFor(a);
  canvas._editor.view.dom.dispatchEvent(new window.KeyboardEvent("keydown", { key: "a", bubbles: true }));
  assert.equal(lp.isOpen(), false, "a keypress hides it");
  canvas.remove();
  await tick(0);
  assert.equal(document.body.querySelector(".bp-link-preview"), null, "card removed on disconnect");
});

await check("over, out, over within the hide delay opens the card", async () => {
  const { canvas, a } = await mount();
  const lp = canvas._linkPreview;
  lp._delay = 40; lp._hideDelay = 20;
  a.dispatchEvent(new window.MouseEvent("mouseover", { bubbles: true }));
  a.dispatchEvent(new window.MouseEvent("mouseout", { bubbles: true, relatedTarget: document.body }));
  a.dispatchEvent(new window.MouseEvent("mouseover", { bubbles: true }));
  await tick(80);
  assert.equal(lp.isOpen(), true, "the pending hide must not cancel the new show");
  canvas.remove();
});

// Two links to one address in a paragraph: the card works on the one under the pointer only.
const HREF = "https://example.org/same";
const text = (value) => ({ type: "text", value });
const link = (...children) => ({ type: "link", href: HREF, children });
const paper = (value) => ({ type: "wikilink", target: "Target paper", docId: "target-paper", children: [text(value)] });
const LINK = "a[href]";
const PAPER = "span[data-wikilink]";

async function withContent(content, fn) {
  const canvas = document.createElement("bp-paper-canvas");
  canvas.blocks = [{ id: "p1", type: "paragraph", content }];
  document.body.appendChild(canvas);
  try {
    await tick(0);
    fn(canvas);
  } finally {
    canvas.remove();
  }
}
const words = (canvas, selector) => [...canvas.querySelectorAll(selector)].map((el) => el.textContent);
const press = (canvas, selector, index, action) => {
  assert.equal(canvas._linkPreview.showFor(canvas.querySelectorAll(selector)[index]), true);
  canvas._linkPreview.el.querySelector(`.bp-link-preview__${action}`).click();
};
const selected = (canvas) => {
  const { from, to } = canvas._editor.state.selection;
  return canvas._editor.state.doc.textBetween(from, to, "", "\n");
};

for (const [what, selector, content] of [
  ["links to one address", LINK, [text("See "), link(text("first")), text(" and "), link(text("second")), text(" or "), link(text("third")), text(".")]],
  ["document links to one paper", PAPER, [text("See "), paper("first"), text(" and "), paper("second"), text(" or "), paper("third"), text(".")]],
]) {
  const all = ["first", "second", "third"];
  for (const [index, word] of all.entries()) {
    await check(`three ${what}: Remove on the ${word} leaves the other two`, () => withContent(content, (canvas) => {
      assert.deepEqual(words(canvas, selector), all);
      press(canvas, selector, index, "remove");
      assert.deepEqual(words(canvas, selector), all.filter((w) => w !== word));
      assert.equal(canvas._editor.state.doc.textContent, "See first and second or third.");
    }));
    await check(`three ${what}: Edit on the ${word} selects that one`, () => withContent(content, (canvas) => {
      press(canvas, selector, index, "edit");
      assert.equal(selected(canvas), word);
    }));
  }
}

await check("a new address on the first of two links changes that link only, and not the words between", () => withContent([link(text("first")), text(" and "), link(text("second"))], (canvas) => {
  press(canvas, LINK, 0, "edit");
  const input = document.body.querySelector(".bp-paper-format__link-input");
  input.value = "https://example.org/new";
  input.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true }));
  assert.deepEqual([...canvas.querySelectorAll(LINK)].map((a) => [a.textContent, a.getAttribute("href")]), [["first", "https://example.org/new"], ["second", HREF]]);
}));

await check("one link with bold words inside is still one link", () => withContent([text("See "), link(text("the "), { type: "strong", children: [text("bold")] }, text(" docs")), text(".")], (canvas) => {
  press(canvas, LINK, 0, "edit");
  assert.equal(selected(canvas), "the bold docs");
  press(canvas, LINK, 0, "remove");
  assert.deepEqual(words(canvas, LINK), []);
}));

await check("one link set across a line break is still one link", () => withContent([text("onetwo")], (canvas) => {
  const editor = canvas._editor;
  editor.commands.setTextSelection(4);
  editor.commands.setHardBreak();
  editor.commands.setTextSelection({ from: 1, to: 8 });
  editor.commands.setLink({ href: HREF });
  assert.ok(canvas.querySelector("a br"), "the break is inside the link");
  press(canvas, LINK, 0, "edit");
  assert.equal(selected(canvas), "one\ntwo");
  press(canvas, LINK, 0, "remove");
  assert.deepEqual(words(canvas, LINK), []);
}));

if (failures) { console.log(`\n${failures} failing`); process.exit(1); }
console.log("\nOK");
