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
  "@value_shape": () => null,
  "@hotspot": () => "",
  "@alt": () => "",
};
const draw = (field) =>
  template[1].replace(/\s([\w:-]+)=\{((?:[^{}]|\{[^{}]*\})*)\}/g, (_all, attr, expr) => {
    assert.ok(expr in EXPR, `the template has an expression this test does not know: ${expr}`);
    const value = EXPR[expr](field);
    return value === null ? "" : ` ${attr}="${quoted(value)}"`;
  });

const wait = (ms) => new Promise((done) => setTimeout(done, ms));
// Past the picker's 500 ms delay and the answer to its post.
const SAVED = 750;

const image = (key) => JSON.stringify({ url: `/${key}.png`, assetId: key });

function page() {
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
  window.fetch = () => new Promise((done) => (answer = done));
  for (const script of scripts) window.eval(script);

  let doc = "d1";
  let rows = ["r1", "r2", "r3"].map((key) => ({ key, pic: image(key) }));
  const place = (i) => `doc[items][${i}]`;
  const render = () =>
    `<form id="editor-form" phx-change="autosave" phx-value-_bp_doc="${doc}"><ol>` +
    rows
      .map(
        (row, i) =>
          `<li id="row-${row.key}" data-row-index="${i}">` +
          `<input type="hidden" name="${place(i)}._key" value="${row.key}">` +
          draw({ id: `items[_key=="${row.key}"].pic`, name: `${place(i)}.pic`, value: row.pic }) +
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
    posts.push(params);
    const callbacks = {};
    setTimeout(() => {
      for (let i = 0; params.has(`${place(i)}._key`); i++) {
        const row = rows.find(({ key }) => key === params.get(`${place(i)}._key`));
        const pic = params.getAll(`${place(i)}.pic`).at(-1);
        if (row && pic !== undefined) row.pic = pic;
      }
      callbacks.ok?.({ diff: { 0: render() } });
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
    opensAnother() {
      doc = "d2";
      rows = [{ key: "x1", pic: image("x1") }];
      patch();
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

// Runs the cases and gives the number that failed.
export async function imageRows() {
  let failures = 0;
  for (const [name, run] of CASES) {
    const p = page();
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
