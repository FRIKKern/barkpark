// __rt_rename.test.mjs (task-d24c493daaefc627, K2): another editor's save
// reorders keyed rows on the desk; LiveView moves each row's ignored rich
// text wrapper with its row and patches only the wrapper's
// `data-pt-subfield`. The inputs inside must take that name before the
// page's next post reads the form, or each moved row's text is posted
// under the other row's index.
//
// Runs the TRACKED asset api/priv/static/assets/bp-rt-rename.js under jsdom.
// Run: node ../paper-editor-host-tests/__rt_rename.test.mjs
import assert from "node:assert/strict";
import { imageRows } from "./image-row-rename.mjs";
import { JSDOM } from "./jsdom.mjs";

const owner = (name, key, digest) => JSON.stringify([name, key, digest]).replace(/"/g, "&quot;");
const wrap = (id, name, key, digest, html) =>
  `<div id="${id}" phx-update="ignore" data-pt-subfield="${name}">` +
  `<input type="hidden" id="bp-rt-hidden-${id}" name="${name}" value="${html}">` +
  `<input type="hidden" name="_bp_rt_owner[]" value="${owner(name, key, digest)}">` +
  `<input type="hidden" name="_bp_rt_seen[]" data-bp-rt-seen value="${name}|7">` +
  `<input type="hidden" name="_bp_rt_drew[]" data-bp-rt-drew value="${name}|${digest}">` +
  `</div>`;

const dom = new JSDOM(
  `<!doctype html><html><body><form id="editor-form">` +
    `<input type="hidden" name="doc[rows][0]._key" value="r1">` +
    wrap("w1", "doc[rows][0].rt", "r1", "d1", "&lt;p&gt;one&lt;/p&gt;") +
    `<input type="hidden" name="doc[rows][1]._key" value="r2">` +
    wrap("w2", "doc[rows][1].rt", "r2", "d2", "&lt;p&gt;three&lt;/p&gt;") +
    `<div id="w3" data-pt-subfield="doc[meta].rt"><input type="hidden" id="bp-rt-hidden-w3" name="doc[meta].rt" value="x"></div>` +
    `</form></body></html>`,
);
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
globalThis.MutationObserver = window.MutationObserver;
globalThis.Event = window.Event;

await import("../../priv/static/assets/bp-rt-rename.js");

const form = () => [...new window.FormData(document.getElementById("editor-form"))];
const byName = () => Object.fromEntries(form().filter(([k]) => k.startsWith("doc[")));
const owners = () => form().filter(([k]) => k === "_bp_rt_owner[]").map(([, v]) => JSON.parse(v));
const seen = () => form().filter(([k]) => k === "_bp_rt_seen[]").map(([, v]) => v);
const drew = () => form().filter(([k]) => k === "_bp_rt_drew[]").map(([, v]) => v);
const tick = () => new Promise((r) => setTimeout(r, 0));

// What LiveView's patch does for B's reorder [r1, r2] -> [r2, r1]: the
// keyed wrappers move with their rows, the `_key` inputs and the wrappers'
// `data-pt-subfield` are patched, the ignored inputs are not.
const reorder = () => {
  const f = document.getElementById("editor-form");
  const [k0, w1, k1, w2] = [...f.children];
  f.insertBefore(k1, k0);
  f.insertBefore(w2, k0);
  k1.name = "doc[rows][0]._key";
  k0.name = "doc[rows][1]._key";
  w2.setAttribute("data-pt-subfield", "doc[rows][0].rt");
  w1.setAttribute("data-pt-subfield", "doc[rows][1].rt");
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

await check("a post read after the reorder's patch names each row's text under its row's index", async () => {
  // The page's pending post: a timer set before the patch (the 500 ms
  // debounce firing next) reads the form after it.
  let posted = null;
  setTimeout(() => {
    posted = { values: byName(), owners: owners(), seen: seen(), drew: drew() };
  }, 0);
  reorder();
  await tick();
  assert.ok(posted, "the pending post never ran");
  assert.equal(posted.values["doc[rows][0]._key"], "r2");
  assert.equal(posted.values["doc[rows][0].rt"], "<p>three</p>");
  assert.equal(posted.values["doc[rows][1]._key"], "r1");
  assert.equal(posted.values["doc[rows][1].rt"], "<p>one</p>");
  // The owner entry takes the new name; its key and draw stay.
  assert.deepEqual(posted.owners, [
    ["doc[rows][0].rt", "r2", "d2"],
    ["doc[rows][1].rt", "r1", "d1"],
  ]);
  assert.deepEqual(posted.seen, ["doc[rows][0].rt|7", "doc[rows][1].rt|7"]);
  // What each editor last drew goes with it too.
  assert.deepEqual(posted.drew, ["doc[rows][0].rt|d2", "doc[rows][1].rt|d1"]);
});

await check("the editors are moved, not replaced: the same elements carry the new names", async () => {
  assert.equal(document.getElementById("bp-rt-hidden-w2").name, "doc[rows][0].rt");
  assert.equal(document.getElementById("bp-rt-hidden-w1").name, "doc[rows][1].rt");
});

await check("a wrapper whose name did not change is left as drawn", async () => {
  assert.equal(document.getElementById("bp-rt-hidden-w3").name, "doc[meta].rt");
  document.getElementById("w3").setAttribute("data-pt-subfield", "doc[meta].rt");
  await tick();
  assert.equal(document.getElementById("bp-rt-hidden-w3").name, "doc[meta].rt");
});

await check("an owner entry naming another input is not rewritten", async () => {
  const w = document.getElementById("w1");
  const o = w.querySelector('input[name="_bp_rt_owner[]"]');
  o.value = JSON.stringify(["doc[other].rt", "r1", "d1"]);
  w.setAttribute("data-pt-subfield", "doc[rows][0].rt");
  await tick();
  assert.equal(document.getElementById("bp-rt-hidden-w1").name, "doc[rows][0].rt");
  assert.deepEqual(JSON.parse(o.value), ["doc[other].rt", "r1", "d1"]);
});

// The editor with the focus loses it while its row is moved: the field bridge
// then sends `blur` on the hidden input, and LiveView posts the form at once.
await check("a loss of focus in the middle of a patch posts after the inputs have their names", async () => {
  const input = document.getElementById("bp-rt-hidden-w2");
  const posts = [];
  const listen = () => posts.push(byName());
  input.addEventListener("blur", listen);
  const before = input.name;
  const now = "doc[rows][7].rt";

  window.dispatchEvent(new window.Event("bp:patch-start"));
  input.dispatchEvent(new window.Event("blur"));
  document.getElementById("w2").setAttribute("data-pt-subfield", now);
  assert.equal(input.name, before);
  window.dispatchEvent(new window.Event("bp:patch-end"));
  assert.equal(posts.length, 0, "it posted with the old name");

  await tick();
  await tick();
  assert.equal(posts.length, 1);
  assert.equal(posts[0][now], "<p>three</p>");

  // Outside a patch it posts at once, as before.
  input.dispatchEvent(new window.Event("blur"));
  assert.equal(posts.length, 2);
  input.removeEventListener("blur", listen);
});

// A page can be left right after a patch: no timer runs then, a microtask does.
await check("a held post goes out before anything else can happen on the page", async () => {
  const input = document.getElementById("bp-rt-hidden-w2");
  const posts = [];
  const listen = () => posts.push(byName());
  input.addEventListener("blur", listen);
  window.dispatchEvent(new window.Event("bp:patch-start"));
  input.dispatchEvent(new window.Event("blur"));
  window.dispatchEvent(new window.Event("bp:patch-end"));
  // A second patch in the same go: the post waits for it too.
  window.dispatchEvent(new window.Event("bp:patch-start"));
  document.getElementById("w2").setAttribute("data-pt-subfield", "doc[rows][8].rt");
  window.dispatchEvent(new window.Event("bp:patch-end"));
  assert.equal(posts.length, 0);
  for (let i = 0; i < 5; i++) await Promise.resolve();
  assert.equal(posts.length, 1, "it waited for a timer");
  assert.equal(posts[0]["doc[rows][8].rt"], "<p>three</p>");
  input.removeEventListener("blur", listen);
});

await check("an error in the middle of a patch holds no post back", async () => {
  const input = document.getElementById("bp-rt-hidden-w2");
  let posts = 0;
  const listen = () => (posts += 1);
  input.addEventListener("blur", listen);
  window.dispatchEvent(new window.Event("bp:patch-start"));
  input.dispatchEvent(new window.Event("blur"));
  // No `bp:patch-end`.
  for (let i = 0; i < 5; i++) await Promise.resolve();
  assert.equal(posts, 1, "the held post never went out");
  input.dispatchEvent(new window.Event("blur"));
  assert.equal(posts, 2, "a later post was held back");
  input.removeEventListener("blur", listen);
});

await check("an input the patch took off the page posts nothing", async () => {
  const w = document.getElementById("w3");
  const input = document.getElementById("bp-rt-hidden-w3");
  let posts = 0;
  input.addEventListener("blur", () => (posts += 1));
  window.dispatchEvent(new window.Event("bp:patch-start"));
  input.dispatchEvent(new window.Event("blur"));
  w.remove();
  window.dispatchEvent(new window.Event("bp:patch-end"));
  await tick();
  await tick();
  assert.equal(posts, 0);
});

// The image of a row follows it the same way, on pages of their own.
failures += await imageRows();

if (failures) {
  console.log(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log("\nall passed");
