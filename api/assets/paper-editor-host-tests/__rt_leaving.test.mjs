// __rt_leaving.test.mjs (task-e20451ac7538b5ce): another editor's save drops
// a row with the same `_key` in front of A's row while A's last words wait
// on the 500 ms debounce. The patch takes A's rich text editor off the page,
// and LiveView drops a debounced change whose input has left it. The page
// reads the form before the patch and, when the editor left, posts that
// reading as the form's `autosave` under `_bp_left`.
//
// Runs the TRACKED asset api/priv/static/assets/bp-rt-leaving.js under jsdom,
// with root.html.heex's own onPatchStart / onPatchEnd callbacks, which send
// the bp:patch-start and bp:patch-end window events it listens to.
// Run: node ../paper-editor-host-tests/__rt_leaving.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const API = path.join(__dirname, "../..");
const ROOT = fs.readFileSync(path.join(API, "lib/barkpark_web/layouts/root.html.heex"), "utf8");
const RTE = fs.readFileSync(path.join(API, "priv/static/assets/bp-rich-text-editor.js"), "utf8");

const owner = (name, key, digest) => JSON.stringify([name, key, digest]).replace(/"/g, "&quot;");
const wrap = (id, name, digest, html, debounce = 500) =>
  `<div id="${id}" phx-update="ignore" phx-hook="BarkparkFieldBridge" data-pt-subfield="${name}">` +
  `<input type="hidden" id="bp-rt-hidden-${id}" name="${name}" value="${html}" phx-debounce="${debounce}">` +
  `<input type="hidden" name="_bp_rt_owner[]" value="${owner(name, "k", digest)}">` +
  `<input type="hidden" name="_bp_rt_seen[]" data-bp-rt-seen value="${name}|7">` +
  `</div>`;

const page = (debounce) =>
  `<!doctype html><html><body>` +
  `<form id="editor-form" phx-change="autosave" phx-value-_bp_doc="production|t|d1">` +
  `<input type="hidden" name="doc[rows][0]._key" value="k">` +
  wrap("w0", "doc[rows][0].rt", "d0", "&lt;p&gt;one&lt;/p&gt;", debounce) +
  `<input type="hidden" name="doc[rows][1]._key" value="k">` +
  wrap("w1", "doc[rows][1].rt", "d1", "&lt;p&gt;copy&lt;/p&gt;", debounce) +
  `<input type="text" name="doc[title]" value="T0">` +
  `<input type="hidden" name="_bp_doc_end" value="production|t|d1">` +
  `</form><form id="other"><div data-pt-subfield="x">` +
  `<input type="hidden" id="bp-rt-hidden-o" name="x" phx-debounce="500"></div></form>` +
  `</body></html>`;

// root.html.heex's callbacks, as written there.
const callback = (name) => {
  const at = ROOT.indexOf(`${name}: `);
  assert.ok(at > 0, `root.html.heex passes an ${name} to the LiveSocket`);
  return ROOT.slice(at + name.length + 2, ROOT.indexOf("\n", at)).replace(/,\s*$/, "");
};
const START = callback("onPatchStart");
const END = callback("onPatchEnd");

const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms));

// A fresh page with the asset loaded, a LiveSocket that records what it is
// asked to run, and LiveView's patch as root.html.heex brackets it.
const setup = (debounce = 500) => {
  const dom = new JSDOM(page(debounce), { runScripts: "outside-only" });
  const { window } = dom;
  window.eval(fs.readFileSync(path.join(API, "priv/static/assets/bp-rt-leaving.js"), "utf8"));
  const ran = [];
  window.liveSocket = { execJS: (el, js) => ran.push({ el, js: JSON.parse(js) }) };
  const start = window.eval(`(${START})`);
  const end = window.eval(`(() => { const liveSocket = window.liveSocket; return ${END}; })()`);
  const patch = (change) => {
    start();
    change(window.document);
    end();
  };
  // A keystroke in an editor: the field bridge writes its hidden input and
  // fires `input` on it (bp-paper-editor-hooks.js).
  const type = (id, html) => {
    const el = window.document.getElementById(id);
    el.value = html;
    el.dispatchEvent(new window.Event("input", { bubbles: true }));
  };
  return { window, document: window.document, ran, patch, type };
};

// B drops the first copy: A's row is the first copy now, the page keeps
// the dropped row's wrapper there, and A's is removed.
const dropFirst = (doc) => {
  doc.getElementById("w1").remove();
  doc.querySelector('input[name="doc[rows][1]._key"]').remove();
};

let failures = 0;
const check = async (name, fn) => {
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures += 1;
    console.log(`FAIL  ${name}\n      ${e.message}`);
  }
};

await check("root.html.heex sends every patch as window events, and the editor loads bp-rt-leaving.js", async () => {
  assert.match(START, /dispatchEvent\(new CustomEvent\("bp:patch-start"\)\)/);
  assert.match(END, /dispatchEvent\(new CustomEvent\("bp:patch-end", \{ detail: \{ liveSocket \} \}\)\)/);
  assert.doesNotMatch(START + END, /BarkparkRtLeaving/, "the root names no consumer");
  assert.match(RTE, /\["bp-rt-leaving\.js", "bpRtLeaving"\]/);
});

await check("any script can listen to the patch events: start, then end with the liveSocket (task-3469c917634da9d3)", async () => {
  const { window, patch } = setup();
  const seen = [];
  window.addEventListener("bp:patch-start", (e) => seen.push(["start", e.detail]));
  window.addEventListener("bp:patch-end", (e) => seen.push(["end", e.detail.liveSocket]));
  patch((doc) => seen.push(["patch", doc.getElementById("w1") != null]));
  assert.deepEqual(seen.map(([k]) => k), ["start", "patch", "end"]);
  assert.equal(seen[2][1], window.liveSocket);
});

await check("an editor a patch removes while A's words wait posts the form as the page held it", async () => {
  const { document, ran, patch, type } = setup();
  type("bp-rt-hidden-w1", "<p>copy</p><p>new A</p>");
  patch(dropFirst);
  assert.equal(ran.length, 0, "posted after LiveView finished its patch, not inside it");
  await tick();
  assert.equal(ran.length, 1);
  assert.equal(ran[0].el, document.getElementById("editor-form"));
  const [[op, args]] = ran[0].js;
  assert.equal(op, "push");
  assert.equal(args.event, "autosave");
  const read = new URLSearchParams(args.value._bp_left);
  // Before the patch: both rows, A's words in A's, under the names drawn.
  assert.equal(read.get("doc[rows][1].rt"), "<p>copy</p><p>new A</p>");
  assert.equal(read.get("doc[rows][0].rt"), "<p>one</p>");
  assert.equal(read.get("doc[rows][1]._key"), "k");
  assert.deepEqual(read.getAll("_bp_rt_owner[]").map((o) => JSON.parse(o)[0]), [
    "doc[rows][0].rt",
    "doc[rows][1].rt",
  ]);
  assert.deepEqual(read.getAll("_bp_rt_seen[]"), ["doc[rows][0].rt|7", "doc[rows][1].rt|7"]);
  assert.equal(read.get("doc[title]"), "T0");
  assert.equal(read.get("_bp_doc"), "production|t|d1");
  assert.equal(read.get("_bp_doc_end"), "production|t|d1");
  assert.equal(read.get("_target"), "doc[rows][1].rt");
});

await check("an editor that stays on the page posts as before: nothing is pushed", async () => {
  const { document, ran, patch, type } = setup();
  type("bp-rt-hidden-w1", "<p>copy</p><p>new A</p>");
  patch((doc) => doc.getElementById("w0").setAttribute("data-pt-subfield", "doc[rows][0].rt"));
  await tick();
  assert.equal(ran.length, 0);
  assert.ok(document.body.contains(document.getElementById("bp-rt-hidden-w1")));
});

await check("an editor removed with no words waiting pushes nothing", async () => {
  const { ran, patch } = setup();
  patch(dropFirst);
  await tick();
  assert.equal(ran.length, 0);
});

await check("words whose debounce has run were posted by LiveView: nothing is pushed", async () => {
  const { ran, patch, type } = setup(20);
  type("bp-rt-hidden-w1", "<p>copy</p><p>new A</p>");
  await tick(200);
  patch(dropFirst);
  await tick();
  assert.equal(ran.length, 0);
});

await check("words LiveView posted on the input's blur: nothing is pushed", async () => {
  const { window, document, ran, patch, type } = setup();
  type("bp-rt-hidden-w1", "<p>copy</p><p>new A</p>");
  document.getElementById("bp-rt-hidden-w1").dispatchEvent(new window.Event("blur"));
  patch(dropFirst);
  await tick();
  assert.equal(ran.length, 0);
});

await check("an editor blurred as the patch removes it (Chrome) was posted by LiveView then: nothing is pushed", async () => {
  const { window, document, ran, patch, type } = setup();
  type("bp-rt-hidden-w1", "<p>copy</p><p>new A</p>");
  patch((doc) => {
    // Chrome's focusout on the removed editor: the field bridge blurs its
    // input while it is still on the page, and LiveView posts it.
    doc.getElementById("bp-rt-hidden-w1").dispatchEvent(new window.Event("blur"));
    dropFirst(doc);
  });
  await tick();
  assert.equal(ran.length, 0);
});

await check("a removed editor is pushed once; the next patch pushes nothing more", async () => {
  const { ran, patch, type } = setup();
  type("bp-rt-hidden-w1", "<p>copy</p><p>new A</p>");
  patch(dropFirst);
  patch(() => {});
  await tick();
  assert.equal(ran.length, 1);
});

await check("an input outside the editor form is not read", async () => {
  const { ran, patch, type } = setup();
  type("bp-rt-hidden-o", "<p>x</p>");
  patch((doc) => doc.getElementById("other").remove());
  await tick();
  assert.equal(ran.length, 0);
});

if (failures) {
  console.log(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log("\nall passed");
