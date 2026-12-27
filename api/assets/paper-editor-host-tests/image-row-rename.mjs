// The image of a row follows its row. On the desk the picker's wrapper is named
// by the row's `_key`, so LiveView keeps it with its row when another row is
// moved or removed. The hidden input inside is not patched (phx-update="ignore")
// and must take the name of the place the row has now, or the image is posted
// into another row, or into none.
//
// Four ways put a value there: the library, an upload, the focal point and the
// alt text. All of them run here through the shipped scripts: LiveView and its own
// patches, the field bridge, the picker and bp-rt-rename.js. The wrapper is drawn
// from the template in composite_field.ex. Only the server is a stand-in: it puts
// each posted image in the row whose `_key` came with it.
//
// Run by __rt_rename.test.mjs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "./jsdom.mjs";
import { paperHookSource } from "./paper-hook-source.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const scripts = [
  read("../../priv/static/assets/phoenix.js"),
  read("../../priv/static/assets/phoenix_live_view.js"),
  paperHookSource,
  read("../../priv/static/assets/bp-media-picker.js"),
  read("../../priv/static/assets/bp-rt-rename.js"),
];
const composite = read("../../lib/barkpark_web/components/fields/composite_field.ex");
const template = composite.match(/defp image_subfield_input\(assigns\) do\n\s+~H"""\n([\s\S]*?)\n\s+"""/);
assert.ok(template, "composite_field.ex draws an image in a row");
const inputs = read("../../lib/barkpark_web/components/field_inputs.ex");
const coverTemplate = inputs.match(/<div id=\{pick_wrap_id\("bp-mp-wrap"[\s\S]*?<\/bp-media-picker>\n\s+<\/div>/);
assert.ok(coverTemplate, "field_inputs.ex draws an image outside a row");

const quoted = (value) => value.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;");
const hash = (value) => [...value].reduce((h, c) => (h * 31 + c.charCodeAt(0)) >>> 0, 7);

// What each expression of the template draws; null leaves the attribute out.
const EXPR = {
  '"bp-mp-wrap-#{@input_id}-#{:erlang.phash2(@value)}"': (f) => `bp-mp-wrap-${f.id}-${hash(f.value)}`,
  '"bp-mp-hidden-#{@input_id}"': (f) => `bp-mp-hidden-${f.id}`,
  "@input_name": (f) => f.name,
  "@value": (f) => f.value,
  'String.starts_with?(@input_name, "doc[")': () => null,
  "Jason.encode!([@input_name, @value])": (f) => JSON.stringify([f.name, f.value]),
  "BarkparkWeb.StudioLocale.component_strings(:media)": () => "{}",
  "@dataset": () => "production",
  "@scope_prefix": () => "",
  "@api_token_raw": () => "",
  "@value_shape": (f) => f.shape ?? null,
  "@hotspot": () => "",
  "@alt": () => "",
  // Outside a row: drawn again when `gen` moves, not by the page's own save.
  'pick_wrap_id("bp-mp-wrap", @n, @doc_key, @form_gen, @pick_gens)': (f) => `bp-mp-wrap-${f.id}-g${f.gen}`,
  '"bp-mp-hidden-#{@n}"': (f) => `bp-mp-hidden-${f.id}`,
  '"doc[#{@n}]"': (f) => f.name,
  '"_bp_drawn[#{@n}]"': (f) => `_bp_drawn[${f.id}]`,
  '"_bp_drawn_at[#{@n}]"': (f) => `_bp_drawn_at[${f.id}]`,
  "pick_drawing(@form_gen, @pick_gens, @n)": (f) => `${f.gen}.0`,
  "@v": (f) => f.value,
  '@id_prefix == "" && DomId.desk_segment(@n)': () => null,
  '@id_prefix == "" && "bar"': (f) => (f.bar ? "bar" : null),
};
const draw = (field, markup = template[1]) =>
  markup.replace(/\s([\w:-]+)=\{((?:[^{}]|\{[^{}]*\})*)\}/g, (_all, attr, expr) => {
    assert.ok(expr in EXPR, `the template has an expression this test does not know: ${expr}`);
    const value = EXPR[expr](field);
    return value === null ? "" : ` ${attr}="${quoted(value)}"`;
  });

const wait = (ms) => new Promise((done) => setTimeout(done, ms));
// Past the picker's 500 ms delay and the answer to its post.
const SAVED = 750;

const image = (key) => JSON.stringify({ url: `/${key}.png`, assetId: key });

// A field with `valueShape: "assetRef"` holds a reference. The page posts the asset
// document's id, and the save stores the file's own (ImageMetadata.backfill/3).
const storedId = (key) => `image-${hash(key).toString(16).padStart(8, "0").repeat(5)}-10x20-png`;
const reference = (key, more) => ({ _type: "image", asset: { _ref: storedId(key), _type: "reference" }, ...more });
const savedAs = (pic, named) => {
  const value = pic.startsWith("{") ? JSON.parse(pic) : {};
  const ref = value.asset?._ref || "";
  if (!ref.startsWith("asset-")) return pic;
  named[ref] = value.asset._ref = storedId(ref.slice("asset-".length));
  return JSON.stringify(value);
};

// The library itself, with one picture in it, for the cases that ask for it.
const libraryScripts = [
  read("../../priv/static/assets/bp-modal-focus.js"),
  read("../../priv/static/assets/bp-asset-browser.js"),
];
const HIT = { id: "new", assetDocId: "asset-new", url: "/new.png", originalName: "New", mimeType: "image/png", kind: "image" };

function page({ realLibrary = false, cover = null, references = false, namesIds = true } = {}) {
  const { window } = new JSDOM('<div id="root" data-phx-session="session"></div>', {
    runScripts: "outside-only",
    url: "http://localhost/",
    pretendToBeVisual: true,
  });
  const { document } = window;
  window.CSS = { escape: (value) => String(value).replace(/[^\w-]/g, "\\$&") };
  let library = null;
  window.BpAssetBrowser = { ensure: () => ({ open: (opts) => (library = opts) }) };
  let answer = null;
  window.fetch = (url) =>
    String(url).includes("/search?")
      ? Promise.resolve({ ok: true, json: async () => ({ result: { hits: [HIT] } }) })
      : new Promise((done) => (answer = done));
  // jsdom draws no modal dialogs: which one was opened as one is noted here.
  const modals = [];
  window.HTMLDialogElement.prototype.showModal = function () {
    modals.push(this);
    this.setAttribute("open", "");
  };
  window.HTMLDialogElement.prototype.close = function () {
    this.removeAttribute("open");
  };
  for (const script of realLibrary ? [...libraryScripts, ...scripts] : scripts) window.eval(script);

  let doc = "d1";
  const holds = (key) => (references ? JSON.stringify(reference(key)) : image(key));
  const shape = references ? "asset-ref" : null;
  let rows = ["r1", "r2", "r3"].map((key) => ({ key, pic: holds(key) }));
  let theirs = null;
  const place = (i) => `doc[items][${i}]`;
  // The document's revision: a save that lands moves it, a refused one does not.
  let rev = 1;
  let refuses = false;
  const field = cover && { id: "cover", name: "doc[cover]", value: cover.value, bar: cover.bar, gen: 0 };
  const render = () =>
    `<form id="editor-form" phx-change="autosave" phx-value-_bp_doc="${doc}" data-bp-rev="${rev}">` +
    (field ? `<div id="cover">${draw(field, coverTemplate[0])}</div>` : "") +
    `<ol>` +
    rows
      .map(
        (row, i) =>
          `<li id="row-${row.key}" data-row-index="${i}">` +
          `<input type="hidden" name="${place(i)}._key" value="${row.key}">` +
          draw({ id: `items[_key=="${row.key}"].pic`, name: `${place(i)}.pic`, value: row.pic, shape }) +
          `</li>`,
      )
      .join("") +
    `</ol></form>`;

  const say = (name) => () => window.dispatchEvent(new window.CustomEvent(name));
  const socket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    hooks: window.BarkparkPaperEditorHooks,
    dom: { onPatchStart: say("bp:patch-start"), onPatchEnd: say("bp:patch-end") },
  });
  const root = document.getElementById("root");
  const view = socket.newRootView(root);
  view.onJoin({ rendered: { s: ["", ""], 0: render() }, liveview_version: socket.version() });
  view.channel.canPush = () => true;
  socket.bindForms();
  window.customElements.upgrade(root);

  const patch = () => {
    view.update({ 0: render() }, []);
    window.customElements.upgrade(root);
  };

  const posts = [];
  view.channel.push = (_kind, payload) => {
    const params = new URLSearchParams(payload.value);
    // The change of an input with no name, such as the alt text's own box, is
    // answered and not saved (`autosave/2` in handlers/fields.ex).
    const unnamed = payload.meta?._target === "undefined";
    if (!unnamed) posts.push(params);
    const callbacks = {};
    setTimeout(() => {
      if (unnamed) return callbacks.ok?.({});
      const named = {};
      for (let i = 0; !refuses && params.has(`${place(i)}._key`); i++) {
        const row = rows.find(({ key }) => key === params.get(`${place(i)}._key`));
        const pic = params.getAll(`${place(i)}.pic`).at(-1);
        if (row && pic !== undefined) row.pic = savedAs(pic, named);
      }
      if (!refuses && field) field.value = params.get(field.name);
      if (!refuses) rev += 1;
      if (theirs) rows = theirs(rows);
      theirs = null;
      // The answer names each id the save wrote anew, as `push_event` sends it.
      const events = namesIds && Object.keys(named).length > 0 ? [["bp:image-refs", { refs: named }]] : [];
      callbacks.ok?.({ diff: { 0: render(), e: events } });
    }, 20);
    const push = { receive: (status, fn) => ((callbacks[status] = fn), push) };
    return push;
  };

  const picker = (key = "r2") => document.getElementById(`row-${key}`).querySelector("bp-media-picker");
  return {
    window,
    posts,
    picker,
    hidden: () => document.getElementById(picker().dataset.bridgeTarget),
    // Somebody else's save, as the page is told of it.
    draws(keys) {
      rows = keys.map((key) => rows.find((row) => row.key === key));
      patch();
    },
    saves(key, value) {
      rows.find((row) => row.key === key).pic = JSON.stringify(value);
      rev += 1;
      patch();
    },
    // The same for the image outside the rows, and for another image there: the
    // page draws them all again.
    savesCover(value) {
      if (value) field.value = JSON.stringify(value);
      field.gen += 1;
      rev += 1;
      patch();
    },
    refuses: (on) => (refuses = on),
    cover: () => document.querySelector("#cover bp-media-picker"),
    coverHolds: () => JSON.parse(field.value),
    opensAnother() {
      doc = "d2";
      rows = [{ key: "x1", pic: image("x1") }];
      patch();
    },
    // Somebody else's save that is in the answer to the next post.
    meanwhile: (change) => (theirs = change),
    async posted(n) {
      for (let i = 0; posts.length < n && i < 2_000; i++) await wait(1);
      assert.equal(posts.length, n, "the post is on its way");
    },
    stored: () => Object.fromEntries(rows.map(({ key, pic }) => [key, pic])),
    opensLibrary() {
      picker().querySelector(".bp-mp-browse").click();
      assert.ok(library, "the library opened");
    },
    chooses: () =>
      library.onSelect({ id: "asset-new", url: "/new.png", title: "New", asset: { fileInfo: { width: 10, height: 20 } } }),
    startsUpload() {
      const input = picker().querySelector('input[type="file"]');
      const file = new window.File(["x"], "new.png", { type: "image/png" });
      Object.defineProperty(input, "files", { configurable: true, value: [file] });
      input.dispatchEvent(new window.Event("change", { bubbles: true }));
      assert.ok(answer, "the upload started");
    },
    async uploaded(ok = true) {
      const body = { url: "/new.png", mimeType: "image/png", assetDocId: "asset-new", fileInfo: { width: 10, height: 20 } };
      answer({ ok, status: ok ? 200 : 500, json: async () => body });
      await wait(20);
    },
    clicksImage() {
      const img = picker().querySelector(".bp-mp-preview-img");
      img.getBoundingClientRect = () => ({ left: 0, top: 0, width: 100, height: 100 });
      img.dispatchEvent(new window.MouseEvent("click", { bubbles: true, clientX: 25, clientY: 75 }));
    },
    typesAlt() {
      const alt = picker().querySelector(".bp-mp-alt");
      alt.value = "New words";
      alt.dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    modals,
    // The library itself, opened by the row's button as a person presses it.
    async pressesBrowse(key) {
      const button = picker(key).querySelector(".bp-mp-browse");
      button.focus();
      button.click();
      await wait(20);
      return document.querySelector("bp-asset-browser");
    },
    picks: () => document.querySelector("bp-asset-browser .bp-ab-card").click(),
    // The row and the control the focus is in.
    focus() {
      const at = document.activeElement;
      const box = at.closest("li, #cover");
      return box ? `${box.id} ${at.className.split(" ")[0]}` : at.tagName;
    },
    writesAlt(text) {
      const alt = document.activeElement;
      assert.equal(alt.className, "bp-mp-alt", "the caret is in an alt text");
      const at = alt.selectionStart;
      alt.value = alt.value.slice(0, at) + text + alt.value.slice(alt.selectionEnd);
      alt.setSelectionRange(at + text.length, at + text.length);
      alt.dispatchEvent(new window.Event("input", { bubbles: true }));
    },
    // The notices on the page itself, outside the pickers.
    told: () =>
      [...document.body.children].filter((el) => el.getAttribute("role") === "alert").map((el) => el.textContent),
    close: () => window.close(),
  };
}

const NEW_IMAGE = { url: "/new.png", assetId: "new" };
const FOCUS = { url: "/r2.png", assetId: "r2", focalX: 0.25, focalY: 0.75 };
const ALT = { url: "/r2.png", assetId: "r2", alt: "New words" };
// What is done before the other row moves, and after it.
const WAYS = [
  ["the library", (p) => p.opensLibrary(), (p) => p.chooses(), NEW_IMAGE],
  ["an upload", (p) => p.startsUpload(), (p) => p.uploaded(), NEW_IMAGE],
  ["the focal point", () => {}, (p) => p.clicksImage(), FOCUS],
  ["the focal point, set just before", (p) => p.clicksImage(), () => {}, FOCUS],
  ["the alt text", () => {}, (p) => p.typesAlt(), ALT],
  ["the alt text, typed just before", (p) => p.typesAlt(), () => {}, ALT],
];
const MOVES = [
  ["a row above is removed", ["r2", "r3"]],
  ["another row is moved above", ["r3", "r1", "r2"]],
];

const CASES = [];
for (const [way, before, after, wanted] of WAYS) {
  for (const [move, keys] of MOVES) {
    CASES.push([`${way}, and ${move}: it is saved in its own row`, async (p) => {
      const picker = p.picker();
      before(p);
      p.draws(keys);
      assert.equal(p.picker(), picker, "LiveView keeps the picker with its row");
      await after(p);
      await wait(SAVED);

      assert.ok(p.posts.length > 0, "nothing was posted");
      const { r2, ...others } = p.stored();
      const mine = JSON.parse(r2);
      for (const key of Object.keys(wanted)) assert.equal(mine[key], wanted[key], `${key} in ${r2}`);
      for (const key of Object.keys(others)) assert.equal(others[key], image(key), `row ${key} was changed`);

      // The value each picker was drawn with is read under the same name.
      const names = [...p.posts.at(-1).keys()].filter((name) => /^doc\[items\]\[\d+\]\.pic$/.test(name));
      const marks = p.posts.at(-1).getAll("_bp_drawn_in[]").map((mark) => JSON.parse(mark)[0]);
      assert.deepEqual(marks, names);
      assert.deepEqual(names, keys.map((_key, i) => `doc[items][${i}].pic`));
      assert.deepEqual(p.told(), []);
    }]);
  }
}

const kept = { r1: image("r1"), r3: image("r3") };
const NOT_ADDED = /The image was not added/;

for (const [way, before, after] of WAYS.slice(0, 2)) {
  CASES.push([`${way}, and the row itself is removed: no other row gets the image, and it is told`, async (p) => {
    before(p);
    p.draws(["r1", "r3"]);
    assert.deepEqual(p.told(), [], "nothing is chosen yet");
    await after(p);
    await wait(SAVED);
    assert.deepEqual(p.stored(), kept);
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], NOT_ADDED);
  }]);
}

CASES.push(
  ["the row is removed before the chosen image is posted: told once", async (p) => {
    p.opensLibrary();
    p.chooses();
    p.draws(["r1", "r3"]);
    await wait(SAVED);
    assert.deepEqual(p.stored(), kept);
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], NOT_ADDED);
  }],
  ["the row is removed after the image is saved: nothing to tell", async (p) => {
    p.opensLibrary();
    p.chooses();
    await wait(SAVED);
    assert.equal(JSON.parse(p.stored().r2).assetId, "new");
    p.draws(["r1", "r3"]);
    await wait(20);
    assert.deepEqual(p.told(), []);
  }],
  ["another document is opened right after a choice: the row was not removed, nothing is told", async (p) => {
    p.opensLibrary();
    p.chooses();
    p.opensAnother();
    await wait(20);
    assert.deepEqual(p.told(), []);
  }],
  ["an upload that fails after its row is gone says so on the page", async (p) => {
    p.startsUpload();
    p.draws(["r1", "r3"]);
    await p.uploaded(false);
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], /Upload failed \(500\)/);
  }],
  ["the desk says it in its own toast", async (p) => {
    const toasts = [];
    p.window.BarkparkDeskToast = { toast: (toast) => toasts.push(toast) };
    p.opensLibrary();
    p.draws(["r1", "r3"]);
    p.chooses();
    assert.equal(toasts.length, 1);
    assert.match(toasts[0].title, NOT_ADDED);
    assert.match(toasts[0].description, /library/);
    assert.deepEqual(p.told(), []);
  }],
  ["a loss of focus in the middle of a patch posts the image under its new name", async (p) => {
    const hidden = p.hidden();
    const names = [];
    hidden.addEventListener("blur", () => names.push(hidden.name));
    p.window.dispatchEvent(new p.window.Event("bp:patch-start"));
    hidden.dispatchEvent(new p.window.Event("blur"));
    hidden.parentNode.setAttribute("data-pick-subfield", "doc[items][7].pic");
    p.window.dispatchEvent(new p.window.Event("bp:patch-end"));
    assert.deepEqual(names, [], "it posted with the old name");
    await wait(0);
    assert.deepEqual(names, ["doc[items][7].pic"]);
  }],
);

// With the library itself.
const REAL = { realLibrary: true };
const chosenIn = (p, key) => JSON.parse(p.stored()[key]).assetId;

CASES.push(
  ["the library is the page's own modal dialog, so it is over a row's dialog", async (p) => {
    const library = await p.pressesBrowse("r2");
    const dialog = library.querySelector('[role="dialog"]');
    assert.equal(dialog.tagName, "DIALOG");
    assert.deepEqual(p.modals, [dialog]);
    assert.equal(p.window.document.activeElement, library.querySelector(".bp-ab-search"));
    library.querySelector(".bp-ab-close").click();
    assert.equal(library.hidden, true);
    assert.equal(dialog.open, false);
    assert.equal(p.focus(), "row-r2 bp-mp-browse");
  }, REAL],
  ["the browser closes the dialog itself: the library is closed", async (p) => {
    const library = await p.pressesBrowse("r2");
    const dialog = library.querySelector("dialog");
    dialog.close();
    dialog.dispatchEvent(new p.window.Event("close"));
    assert.equal(library.hidden, true);
    assert.equal(p.focus(), "row-r2 bp-mp-browse");
  }, REAL],
  ["two rows each get what was chosen for them, and the focus stays through the save", async (p) => {
    await p.pressesBrowse("r1");
    p.picks();
    assert.equal(p.focus(), "row-r1 bp-mp-browse");
    const before = p.picker("r1");
    await wait(SAVED);
    assert.notEqual(p.picker("r1"), before, "the save draws the picker again");
    assert.equal(p.focus(), "row-r1 bp-mp-browse");
    assert.deepEqual(["r1", "r2", "r3"].map((key) => chosenIn(p, key)), ["new", "r2", "r3"]);
    await p.pressesBrowse("r3");
    p.picks();
    await wait(SAVED);
    assert.equal(p.focus(), "row-r3 bp-mp-browse");
    assert.deepEqual(["r1", "r2", "r3"].map((key) => chosenIn(p, key)), ["new", "r2", "new"]);
  }, REAL],
  ["the row is moved while the library is open: its button gets the focus back", async (p) => {
    await p.pressesBrowse("r3");
    p.draws(["r3", "r1", "r2"]);
    p.picks();
    assert.equal(p.focus(), "row-r3 bp-mp-browse");
    await wait(SAVED);
    assert.deepEqual(["r1", "r2", "r3"].map((key) => chosenIn(p, key)), ["r1", "r2", "new"]);
  }, REAL],
  ["an alt text is written on while it is saved: no word and no caret is lost", async (p) => {
    p.picker("r2").querySelector(".bp-mp-alt").focus();
    p.writesAlt("A boat");
    // The post is on its way, and its answer draws the field again.
    await wait(510);
    p.writesAlt(" at sea");
    await wait(SAVED);
    assert.equal(p.focus(), "row-r2 bp-mp-alt");
    p.writesAlt(" today");
    await wait(SAVED);
    assert.equal(JSON.parse(p.stored().r2).alt, "A boat at sea today");
    assert.equal(chosenIn(p, "r2"), "r2");
  }, REAL],
  ["the person has scrolled on when the save draws the field again: the page stays where it is", async (p) => {
    const given = [];
    const proto = p.window.HTMLElement.prototype;
    const { focus } = proto;
    proto.focus = function (options) {
      // LiveView may try the control it has just taken out of the page.
      if (this.isConnected) given.push([this.className.split(" ")[0], options?.preventScroll === true]);
      return focus.call(this, options);
    };
    for (const [control, change] of [
      ["bp-mp-browse", { url: "/new.png", assetId: "new" }],
      ["bp-mp-alt", { url: "/new.png", assetId: "new", alt: "Theirs" }],
    ]) {
      p.picker("r2").querySelector(`.${control}`).focus();
      given.length = 0;
      p.saves("r2", change);
      await wait(20);
      assert.equal(p.focus(), `row-r2 ${control}`);
      assert.deepEqual(given, [[control, true]]);
    }
  }, REAL],
  ["another editor's alt text is not written over by one that was only read", async (p) => {
    p.picker("r2").querySelector(".bp-mp-alt").focus();
    p.saves("r2", { url: "/r2.png", assetId: "r2", alt: "Theirs" });
    await wait(SAVED);
    assert.equal(JSON.parse(p.stored().r2).alt, "Theirs");
    assert.equal(p.posts.length, 0);
  }, REAL],
  ["the focus the person has moved elsewhere is left there", async (p) => {
    await p.pressesBrowse("r2");
    p.picks();
    const elsewhere = p.window.document.body.appendChild(p.window.document.createElement("button"));
    elsewhere.focus();
    await wait(SAVED);
    assert.equal(p.window.document.activeElement, elsewhere);
  }, REAL],
);

// An image outside a row. The page's own save does not draw it again: the picker
// stays, with the value it was drawn with. Another editor's save does.
const COVER = { realLibrary: true, cover: { value: JSON.stringify({ url: "/c.png", assetId: "c" }) } };
const coverWith = (alt) => (alt ? { url: "/c.png", assetId: "c", alt } : { url: "/c.png", assetId: "c" });
const coverBox = (p) => p.cover().querySelector(".bp-mp-alt");
const written = async (p, text) => {
  coverBox(p).focus();
  p.writesAlt(text);
  await wait(SAVED);
};

for (const [theirs, alt] of [["is newer", "New"], ["is emptied", ""]]) {
  CASES.push([`an alt text is saved, and another editor's ${theirs}: theirs stands, with the caret in the box`, async (p) => {
    await written(p, "Old");
    assert.equal(p.coverHolds().alt, "Old");
    const { length } = p.posts;
    p.savesCover(coverWith(alt));
    await wait(SAVED);
    assert.equal(p.focus(), "cover bp-mp-alt");
    assert.equal(coverBox(p).value, alt);
    assert.deepEqual(p.coverHolds(), coverWith(alt));
    assert.equal(p.posts.length, length, "the page posted by itself");
    assert.deepEqual(p.told(), []);
  }, COVER]);
}

CASES.push(
  ["words not sent yet are kept when the image is drawn again, and they are saved", async (p) => {
    await written(p, "Old");
    p.writesAlt(" boat");
    p.savesCover();
    await wait(20);
    assert.equal(p.focus(), "cover bp-mp-alt");
    p.writesAlt(" at sea");
    await wait(SAVED);
    assert.equal(p.coverHolds().alt, "Old boat at sea");
    assert.deepEqual(p.told(), []);
  }, COVER],
  ["words not sent yet, and another editor's newer text: this page's are kept, and theirs is told", async (p) => {
    await written(p, "Old");
    p.writesAlt(" boat");
    p.savesCover(coverWith("New"));
    await wait(SAVED);
    assert.equal(coverBox(p).value, "Old boat");
    assert.equal(p.coverHolds().alt, "Old boat");
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], /New/);
  }, COVER],
  ["a refused save leaves the words not saved: they are kept, and another editor's newer text is told", async (p) => {
    p.refuses(true);
    await written(p, "Old");
    p.refuses(false);
    assert.deepEqual(p.coverHolds(), coverWith());
    p.savesCover(coverWith("New"));
    await wait(SAVED);
    assert.equal(coverBox(p).value, "Old");
    assert.equal(p.coverHolds().alt, "Old");
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], /New/);
  }, COVER],
  ["in a row: words not sent yet are kept, and another editor's newer text is told", async (p) => {
    p.picker("r2").querySelector(".bp-mp-alt").focus();
    p.writesAlt("Mine");
    p.saves("r2", { url: "/r2.png", assetId: "r2", alt: "Theirs" });
    await wait(SAVED);
    assert.equal(p.focus(), "row-r2 bp-mp-alt");
    assert.equal(JSON.parse(p.stored().r2).alt, "Mine");
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], /Theirs/);
  }, REAL],
  ["in a row: the answer to the page's own save is not told as another editor's text", async (p) => {
    p.picker("r2").querySelector(".bp-mp-alt").focus();
    p.writesAlt("A boat");
    await wait(510);
    p.writesAlt(" at sea");
    await wait(SAVED);
    assert.equal(JSON.parse(p.stored().r2).alt, "A boat at sea");
    assert.deepEqual(p.told(), []);
  }, REAL],
);

// Until the library is shut, a browser lets nothing on the page under it be changed.
CASES.push(
  ["the library is shut before the choice is used, and the focus is on the row's button", async (p) => {
    const dialog = (await p.pressesBrowse("r2")).querySelector("dialog");
    const open = [];
    p.picker("r2").addEventListener("bp-change", () => open.push(dialog.open));
    p.picks();
    assert.equal(open[0], false);
    assert.equal(p.focus(), "row-r2 bp-mp-browse");
    await wait(SAVED);
    assert.deepEqual(["r1", "r2", "r3"].map((key) => chosenIn(p, key)), ["r1", "new", "r3"]);
  }, REAL],
  ["an image outside a row, as the desk draws it: its own choice, and the focus is on its menu", async (p) => {
    p.cover().querySelector(".bp-mp-bar-select").click();
    await wait(20);
    p.picks();
    assert.equal(p.focus(), "cover bp-mp-options");
    await wait(SAVED);
    assert.equal(p.coverHolds().assetId, "new");
    assert.deepEqual(["r1", "r2", "r3"].map((key) => chosenIn(p, key)), ["r1", "r2", "r3"]);
  }, { realLibrary: true, cover: { value: "", bar: true } }],
);

// In a field that holds references the save stores the picture under another id
// than it was posted with.
const REFERENCES = { realLibrary: true, references: true };
const altBox = (p) => p.picker("r2").querySelector(".bp-mp-alt");
const theWords = (p, words) => p.told().filter((notice) => notice.includes(words)).length;

function startsAlt(p, text) {
  altBox(p).focus();
  altBox(p).select();
  p.writesAlt(text);
}

// A picture is chosen in row r2 and its alt text begun; the two are posted, and the
// text is written on before the answer comes.
async function writesOn(p) {
  await p.pressesBrowse("r2");
  p.picks();
  startsAlt(p, "A boat");
  await p.posted(1);
  p.writesAlt(" at sea");
  await wait(SAVED);
}

CASES.push(
  ["a reference: an alt text is written on while its new picture is saved: no word and no caret is lost", async (p) => {
    await writesOn(p);
    assert.equal(p.focus(), "row-r2 bp-mp-alt");
    assert.equal(altBox(p).value, "A boat at sea");
    p.writesAlt(" today");
    await wait(SAVED);
    assert.deepEqual(JSON.parse(p.stored().r2), reference("new", { alt: "A boat at sea today" }));
    assert.deepEqual(p.told(), []);
  }, REFERENCES],
  ["a reference: the row is moved in the same answer: the words stay in their own row", async (p) => {
    const before = p.stored();
    p.meanwhile(([r1, r2, r3]) => [r3, r1, r2]);
    await writesOn(p);
    assert.equal(p.focus(), "row-r2 bp-mp-alt");
    const now = p.stored();
    assert.deepEqual(Object.keys(now), ["r3", "r1", "r2"]);
    assert.deepEqual(JSON.parse(now.r2), reference("new", { alt: "A boat at sea" }));
    assert.deepEqual([now.r1, now.r3], [before.r1, before.r3]);
    assert.deepEqual(p.told(), []);
  }, REFERENCES],
  ["a reference: another editor changed the picture: it does not get the words, and they are told", async (p) => {
    const other = reference("other", { alt: "Theirs" });
    p.meanwhile((rows) => rows.map((row) => (row.key === "r2" ? { key: "r2", pic: JSON.stringify(other) } : row)));
    await writesOn(p);
    assert.deepEqual(JSON.parse(p.stored().r2), other);
    assert.equal(altBox(p).value, "Theirs");
    assert.equal(theWords(p, "A boat at sea"), 1);
  }, REFERENCES],
  ["a reference: the person chose another picture meanwhile: the first does not get its words, and they are told", async (p) => {
    await p.pressesBrowse("r2");
    p.picks();
    await p.posted(1);
    p.picker("r2")._selectAsset({ id: "asset-two", url: "/two.png", title: "Two", asset: { fileInfo: { width: 10, height: 20 } } });
    startsAlt(p, "Two trains");
    await wait(SAVED);
    assert.deepEqual(JSON.parse(p.stored().r2), reference("new", { alt: "New" }));
    assert.equal(altBox(p).value, "New");
    assert.equal(theWords(p, "Two trains"), 1);
  }, REFERENCES],
  ["a reference: the row is removed: no other row gets the words, and they are told", async (p) => {
    const { r1, r3 } = p.stored();
    p.meanwhile((rows) => rows.filter((row) => row.key !== "r2"));
    await writesOn(p);
    assert.deepEqual(p.stored(), { r1, r3 });
    assert.equal(theWords(p, "A boat at sea"), 1);
  }, REFERENCES],
  ["a reference: nothing says that the two ids are one picture: the words are not put on it, and are told", async (p) => {
    await writesOn(p);
    assert.deepEqual(JSON.parse(p.stored().r2), reference("new", { alt: "A boat" }));
    assert.equal(altBox(p).value, "A boat");
    assert.equal(theWords(p, "A boat at sea"), 1);
  }, { ...REFERENCES, namesIds: false }],
  ["a reference: another editor saved a newer alt text on the same picture: the words are kept, and theirs is told", async (p) => {
    const newer = reference("new", { alt: "Theirs" });
    p.meanwhile((rows) => rows.map((row) => (row.key === "r2" ? { key: "r2", pic: JSON.stringify(newer) } : row)));
    await writesOn(p);
    assert.equal(p.focus(), "row-r2 bp-mp-alt");
    assert.equal(altBox(p).value, "A boat at sea");
    assert.deepEqual(JSON.parse(p.stored().r2), reference("new", { alt: "A boat at sea" }));
    assert.equal(p.told().length, 1);
    assert.match(p.told()[0], /Theirs/);
  }, REFERENCES],
);

// Runs the cases and gives the number that failed.
export async function imageRows() {
  let failures = 0;
  for (const [name, run, options] of CASES) {
    const p = page(options);
    try {
      await run(p);
      console.log(`PASS  ${name}`);
    } catch (e) {
      failures += 1;
      console.log(`FAIL  ${name}\n      ${e.message}`);
    } finally {
      p.close();
    }
  }
  return failures;
}
