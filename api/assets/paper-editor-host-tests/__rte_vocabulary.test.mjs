// __rte_vocabulary.test.mjs — stage S3 of the Portable Text plan: the Classic
// rich-text editor's toolbar reads the field's declared vocabulary
// (data-vocabulary). It offers only the declared styles, lists and
// decorators, one button per declared annotation and an "Insert inline" menu
// of the declared inline objects. A field with no data-vocabulary keeps the
// toolbar it always had. The schemas and text are made up.
//
// Runs the TRACKED static asset under jsdom.
// Run: node ../paper-editor-host-tests/__rte_vocabulary.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><body></body></html>", { url: "http://localhost/" });
const { window } = dom;
for (const name of ["customElements", "CustomEvent", "document", "Element", "Event", "HTMLElement", "MouseEvent", "KeyboardEvent", "Node", "MutationObserver", "CSS"]) {
  if (window[name]) globalThis[name] = window[name];
}
if (!globalThis.CSS) globalThis.CSS = { escape: (s) => String(s).replace(/["\\]/g, "\\$&") };
globalThis.window = window;
window.document.execCommand = () => true;
await import("../../priv/static/assets/bp-rich-text-editor.js");

const simple = { styles: ["normal"], lists: ["bullet", "number"], decorators: ["strong", "em", "underline"], annotations: [], inline: [] };
const doc = {
  styles: ["normal", "h1", "h2", "h3", "h4", "h5", "h6"],
  lists: ["bullet", "number"],
  decorators: ["strong", "em", "code", "strike-through"],
  annotations: [{ name: "docLink", title: "Doc link" }],
  inline: [{ name: "docBreak", title: "Line break" }]
};

function mount(value, vocab) {
  const el = document.createElement("bp-rich-text-editor");
  el.setAttribute("value", value);
  if (vocab) el.setAttribute("data-vocabulary", JSON.stringify(vocab));
  document.body.appendChild(el);
  return el;
}

function collect(el, name) {
  const seen = [];
  el.addEventListener(name, (e) => seen.push(e.detail));
  return seen;
}

function select(el, node, start, end) {
  const editor = el.querySelector(".bp-rte-body");
  editor.focus();
  const r = document.createRange();
  r.setStart(node, start);
  r.setEnd(node, end);
  const sel = window.getSelection();
  sel.removeAllRanges();
  sel.addRange(r);
  el._lastRange = r.cloneRange();
}

const press = (b) => b.dispatchEvent(new window.MouseEvent("mousedown", { bubbles: true, cancelable: true }));
const args = (el) => Array.from(el.querySelectorAll(".bp-rte-toolbar [data-arg]")).map((b) => b.dataset.arg);
const cmds = (el) => Array.from(el.querySelectorAll(".bp-rte-toolbar [data-cmd]")).map((b) => b.dataset.cmd);

let passed = 0;
const check = (label, fn) => {
  fn();
  passed += 1;
  console.log("PASS ", label);
};

check("no data-vocabulary keeps today's toolbar", () => {
  const el = mount("<p>Plain text</p>");
  assert.deepEqual(args(el), ["p", "h2", "h3", "h4"]);
  assert.deepEqual(cmds(el), ["bold", "italic", "underline", "strikeThrough", "formatBlock", "formatBlock", "formatBlock", "formatBlock", "insertUnorderedList", "insertOrderedList"]);
  assert.ok(el.querySelector(".bp-rte-link"), "the link button stays");
  assert.equal(el.querySelector(".bp-rte-annot"), null);
  assert.equal(el.querySelector(".bp-rte-insert-inline"), null);
  el.remove();
});

check("a field that declares only normal offers no heading and no style button", () => {
  const el = mount("<p>Short answer</p>", simple);
  assert.deepEqual(args(el), []);
  assert.deepEqual(cmds(el), ["bold", "italic", "underline", "insertUnorderedList", "insertOrderedList"]);
  assert.equal(el.querySelector(".bp-rte-link"), null, "no annotation declared, no link button");
  assert.equal(el.querySelector(".bp-rte-annot"), null);
  el.remove();
});

check("declared styles, lists and decorators are the buttons", () => {
  const el = mount("<p>Doc text</p>", doc);
  assert.deepEqual(args(el), ["p", "h1", "h2", "h3", "h4", "h5", "h6"]);
  assert.ok(cmds(el).includes("strikeThrough"));
  assert.ok(!cmds(el).includes("underline"));
  assert.ok(el.querySelector('.bp-rte-toolbar [data-wrap="code"]'), "code is a wrap button");
  el.remove();
});

check("code wraps the selection in <code> and unwraps it again", () => {
  const el = mount("<p>Run make now</p>", doc);
  const text = el.querySelector(".bp-rte-body p").firstChild;
  const changes = collect(el, "bp-change");
  select(el, text, 4, 8);
  press(el.querySelector('[data-wrap="code"]'));
  assert.equal(el.value, "<p>Run <code>make</code> now</p>");
  select(el, el.querySelector("code").firstChild, 1, 2);
  press(el.querySelector('[data-wrap="code"]'));
  assert.equal(el.value, "<p>Run make now</p>");
  assert.equal(changes.length, 2);
  el.remove();
});

check("an annotation button marks the selection under a new key and asks the host", () => {
  const el = mount("<p>See the guide here</p>", doc);
  const inserts = collect(el, "bp-pt-def-insert");
  const btn = el.querySelector('.bp-rte-annot[data-annot="docLink"]');
  assert.ok(btn, "one button per declared annotation");
  assert.match(btn.getAttribute("aria-label"), /Doc link/);
  select(el, el.querySelector(".bp-rte-body p").firstChild, 8, 13);
  press(btn);
  assert.equal(inserts.length, 1);
  assert.equal(inserts[0].type, "docLink");
  assert.match(inserts[0].key, /^[0-9a-f]{12}$/);
  assert.equal(inserts[0].html, `<p>See the <span data-pt-def="${inserts[0].key}">guide</span> here</p>`);
  // Refused: the mark comes off and the text stays.
  el.ptDefReady(inserts[0].key, false);
  assert.equal(el.value, "<p>See the guide here</p>");
  el.remove();
});

check("the caret in an annotation opens it; a removed one leaves its text", () => {
  const el = mount('<p>See <span data-pt-def="k1">the guide</span></p>', doc);
  const opens = collect(el, "bp-pt-def-open");
  select(el, el.querySelector("[data-pt-def]").firstChild, 2, 2);
  press(el.querySelector(".bp-rte-annot"));
  assert.deepEqual(opens.map((o) => o.key), ["k1"]);
  el.ptDefRemove("k1");
  assert.equal(el.value, "<p>See the guide</p>");
  el.remove();
});

check("a saved link annotation shows its new address", () => {
  const el = mount('<p><a href="https://old.example" data-pt-def="k2">Site</a></p>', { ...doc, annotations: [{ name: "link", title: "Link" }] });
  el.ptDefUpdate("k2", "https://new.example");
  assert.equal(el.querySelector("a").getAttribute("href"), "https://new.example");
  el.remove();
});

check("Insert inline places a placeholder at the caret and the answer replaces it", () => {
  const el = mount("<p>Line one</p>", doc);
  const inserts = collect(el, "bp-pt-inline-insert");
  select(el, el.querySelector(".bp-rte-body p").firstChild, 4, 4);
  const menu = el.querySelector(".bp-rte-insert-inline");
  assert.ok(menu, "declared inline objects get a menu");
  assert.deepEqual(Array.from(menu.options).map((o) => o.value), ["", "docBreak"]);
  menu.value = "docBreak";
  menu.dispatchEvent(new window.Event("change", { bubbles: true }));
  assert.equal(inserts.length, 1);
  const key = inserts[0].key;
  assert.equal(inserts[0].type, "docBreak");
  assert.match(inserts[0].html, new RegExp(`data-pt-object="\\{&quot;_key&quot;:&quot;${key}&quot;\\}"`));
  const chip = `<span data-pt-object="{&quot;_type&quot;:&quot;docBreak&quot;,&quot;_key&quot;:&quot;${key}&quot;}" contenteditable="false">[docBreak]</span>`;
  el.ptInlineReady(key, chip);
  assert.equal(el.value, `<p>Line${chip} one</p>`);
  el.remove();
});

check("clicking an inline object opens it", () => {
  const chip = '<span data-pt-object="{&quot;_type&quot;:&quot;docBreak&quot;,&quot;_key&quot;:&quot;i1&quot;}" contenteditable="false">[docBreak]</span>';
  const el = mount(`<p>A${chip}B</p>`, doc);
  const opens = collect(el, "bp-pt-inline-open");
  el.querySelector("[data-pt-object]").dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));
  assert.deepEqual(opens.map((o) => o.key), ["i1"]);
  el.remove();
});

check("with no declared inline objects a click on one does nothing, as before", () => {
  const chip = '<span data-pt-object="{&quot;_type&quot;:&quot;chip&quot;,&quot;_key&quot;:&quot;i2&quot;}" contenteditable="false">Chip</span>';
  const el = mount(`<p>A${chip}B</p>`);
  const opens = collect(el, "bp-pt-inline-open");
  el.querySelector("[data-pt-object]").dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));
  assert.equal(opens.length, 0);
  el.remove();
});

// Two paragraphs can use one _key for an annotation, an inline object or a block
// box (task-0d92fbfe339e82d6). The press says where in the posted HTML the pressed
// one is, and the answer changes that one alone. Before, every element with the
// key took the new address, and Remove took the annotation off all of them.
const vocab = {
  styles: ["normal"], lists: ["bullet"], decorators: ["strong"],
  annotations: [{ name: "note", title: "Note" }, { name: "link", title: "Link" }],
  inline: [{ name: "chip", title: "Chip" }]
};
const mountOne = (value) => { document.body.innerHTML = ""; return mount(value, vocab); };
const body = (el) => el.querySelector(".bp-rte-body");

// Presses `target` as an editor does, and returns what the host is told.
function pressOne(el, target, event) {
  const seen = [];
  const listen = (e) => seen.push(e.detail);
  el.addEventListener(event, listen);
  if (event === "bp-pt-def-open") {
    const r = document.createRange();
    r.setStart(target.firstChild, 1);
    r.collapse(true);
    window.getSelection().removeAllRanges();
    window.getSelection().addRange(r);
    el._lastRange = r.cloneRange();
    el._annotate("note");
  } else {
    target.dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));
  }
  el.removeEventListener(event, listen);
  assert.equal(seen.length, 1);
  return seen[0];
}

// The HTML from the pressed place on.
const from = (d) => new TextDecoder().decode(new TextEncoder().encode(d.html).slice(d.here));

const link = (n, words) => `<a href="https://${n}.example/" data-pt-def="m">${words}</a>`;
const links = `<p>blåbær 👍 ${link(1, "one")}</p><p>x ${link(2, "two")}<strong>${link(2, "bold")}</strong></p><ul><li>${link(3, "three")}</li></ul>`;
const chip = (n) => `<span data-pt-object="{&quot;_key&quot;:&quot;m&quot;,&quot;n&quot;:${n}}" contenteditable="false">C${n}</span>`;
const box = (n) => `<div data-pt-block="m" data-pt-type="pic" class="bp-pt-block" contenteditable="false"><strong>pic</strong> P${n}</div>`;

check("a press in one of several says where it is, in bytes", () => {
  const el = mountOne(links);
  const all = body(el).querySelectorAll("a");
  for (const [i, start] of [[0, link(1, "one")], [1, link(2, "two")], [2, link(2, "bold")], [3, link(3, "three")]]) {
    const d = pressOne(el, all[i], "bp-pt-def-open");
    assert.equal(d.key, "m");
    assert.equal(d.html, body(el).innerHTML);
    assert.ok(from(d).startsWith(start), from(d));
  }
});

check("one alone says nothing; one cut in parts by bold words, or on two words, says where", () => {
  const alone = mountOne(`<p>x ${link(2, "two")}</p>`);
  assert.equal(pressOne(alone, body(alone).querySelector("a"), "bp-pt-def-open").here, undefined);
  for (const more of [`<strong>${link(2, "bold")}</strong>`, ` and ${link(2, "again")}`]) {
    const el = mountOne(`<p>x ${link(2, "two")}${more}</p>`);
    const d = pressOne(el, body(el).querySelector("a"), "bp-pt-def-open");
    assert.ok(from(d).startsWith(link(2, "two")), from(d));
  }
});

// Backspace between two paragraphs, or a link dragged into another one's paragraph.
// The host stores the second one under a key of its own; the page still has "m" on both.
check("two brought together in one paragraph: the page says it does not know which", () => {
  const span = '<span data-pt-def="m">second</span>';
  const texts = [
    `<p>x ${link(1, "one")} y ${link(2, "two")}</p>`,
    `<p>x ${link(1, "one")} y ${link(2, "two")}</p><p>${link(3, "three")}</p>`,
    `<p>${link(1, "dragged")} ${span}</p>`,
    `<p>${span} ${link(1, "dragged")}</p>`,
    `${link(1, "one")} ${link(2, "two")}<p>x</p>`
  ];
  for (const html of texts) for (const i of [0, 1]) {
    const el = mountOne("");
    body(el).innerHTML = html;
    assert.equal(pressOne(el, body(el).querySelectorAll("[data-pt-def]")[i], "bp-pt-def-open").here, -1, html);
  }
  const el = mountOne("");
  body(el).innerHTML = texts[1];
  const d = pressOne(el, body(el).querySelectorAll("a")[2], "bp-pt-def-open");
  assert.ok(from(d).startsWith(link(3, "three")), from(d));
});

check("brought together while the dialog was open: neither is touched, the text is the host's", () => {
  const joined = `<p>x ${link(1, "one")} y ${link(2, "two")}</p>`;
  for (const answer of [
    (el, text) => el.ptDefRemove("m", text),
    (el, text) => el.ptDefUpdate("m", "https://new.example/", text)
  ]) for (const text of [undefined, "<p>the host's</p>"]) {
    const el = mountOne("");
    body(el).innerHTML = joined;
    pressOne(el, body(el).querySelector("a"), "bp-pt-def-open");
    answer(el, text);
    assert.equal(body(el).innerHTML, text || joined);
  }
});

check("one in no paragraph, cut in parts by bold words: Save and Remove take all of it, and no other", () => {
  const html = `${link(1, "one")}<strong>${link(1, "bold")}</strong><p>${link(2, "two")}</p>`;
  for (const i of [0, 1]) {
    const saved = mountOne("");
    body(saved).innerHTML = html;
    pressOne(saved, body(saved).querySelectorAll("a")[i], "bp-pt-def-open");
    saved.ptDefUpdate("m", "https://new.example/", "<p>unused</p>");
    assert.deepEqual(Array.from(body(saved).querySelectorAll("a")).map((a) => a.getAttribute("href")),
      ["https://new.example/", "https://new.example/", "https://2.example/"]);
    const el = mountOne("");
    body(el).innerHTML = html;
    pressOne(el, body(el).querySelectorAll("a")[i], "bp-pt-def-open");
    el.ptDefRemove("m", "<p>unused</p>");
    assert.equal(body(el).innerHTML, `one<strong>bold</strong><p>${link(2, "two")}</p>`);
  }
});

check("two that are in no paragraph, on each side of a box, say where they are", () => {
  const el = mountOne("");
  body(el).innerHTML = `${link(1, "one")}${box(1)}${link(2, "two")}`;
  const d = pressOne(el, body(el).querySelectorAll("a")[1], "bp-pt-def-open");
  assert.ok(from(d).startsWith(link(2, "two")), from(d));
  el.ptDefUpdate("m", "https://new.example/", "<p>unused</p>");
  assert.deepEqual(Array.from(body(el).querySelectorAll("a")).map((a) => a.getAttribute("href")),
    ["https://1.example/", "https://new.example/"]);
});

check("an object and a box say where they are, in the HTML without what a box is dressed in", () => {
  const el = mountOne(`<p>x ${chip(1)}</p><p>y ${chip(2)}</p>${box(1)}<p>z</p>${box(2)}`);
  const d = pressOne(el, body(el).querySelectorAll("[data-pt-object]")[1], "bp-pt-inline-open");
  assert.ok(from(d).startsWith(chip(2)), from(d));
  const b = pressOne(el, body(el).querySelectorAll(".bp-pt-block")[1], "bp-pt-block-open");
  assert.ok(from(b).startsWith(box(2)), from(b));
});

check("Save changes the pressed link alone, in all its parts", () => {
  const el = mountOne(links);
  pressOne(el, body(el).querySelectorAll("a")[2], "bp-pt-def-open");
  el.ptDefUpdate("m", "https://new.example/", "<p>unused</p>");
  assert.deepEqual(Array.from(body(el).querySelectorAll("a")).map((a) => a.getAttribute("href")),
    ["https://1.example/", "https://new.example/", "https://new.example/", "https://3.example/"]);
});

check("Remove takes the pressed one off its words alone", () => {
  const el = mountOne(links);
  pressOne(el, body(el).querySelectorAll("a")[1], "bp-pt-def-open");
  el.ptDefRemove("m", "<p>unused</p>");
  assert.deepEqual(Array.from(body(el).querySelectorAll("a")).map((a) => a.textContent), ["one", "three"]);
  assert.match(body(el).textContent, /x twobold/);
});

check("a saved object and a saved box are drawn again where they were", () => {
  const el = mountOne(`<p>x ${chip(1)}</p><p>y ${chip(2)}</p>${box(1)}${box(2)}`);
  pressOne(el, body(el).querySelectorAll("[data-pt-object]")[1], "bp-pt-inline-open");
  el.ptInlineUpdate("m", chip(9), "<p>unused</p>");
  pressOne(el, body(el).querySelectorAll(".bp-pt-block")[1], "bp-pt-block-open");
  el.ptBlockUpdate("m", box(9), "<p>unused</p>");
  assert.deepEqual(Array.from(body(el).querySelectorAll("[data-pt-object]")).map((e) => e.textContent), ["C1", "C9"]);
  assert.deepEqual(Array.from(body(el).querySelectorAll(".bp-pt-block")).map((e) => e.textContent), ["pic P1", "pic P9"]);
});

check("drawn anew while the dialog was open: the text is the host's", () => {
  for (const answer of [
    (el, text) => el.ptDefRemove("m", text),
    (el, text) => el.ptDefUpdate("m", "https://new.example/", text)
  ]) {
    const el = mountOne(links);
    pressOne(el, body(el).querySelectorAll("a")[1], "bp-pt-def-open");
    el.value = links.replace("blåbær", "bringebær");
    const posted = [];
    el.addEventListener("bp-change", (e) => posted.push(e.detail.value));
    const text = `<p>bringebær ${link(1, "one")}</p><p>x two</p>`;
    answer(el, text);
    assert.equal(body(el).innerHTML, text);
    assert.deepEqual(posted, [text]);
  }
});

check("one alone, as before: with no text from the host, all with the key", () => {
  const el = mountOne(`<p>${link(1, "one")} ${link(1, "two")}</p>`);
  el.ptDefUpdate("m", "https://new.example/");
  assert.equal(body(el).querySelectorAll('a[href="https://new.example/"]').length, 2);
  el.ptDefRemove("m");
  assert.equal(body(el).querySelectorAll("a").length, 0);
});

console.log(`\nall ${passed} rich-text vocabulary checks passed`);
