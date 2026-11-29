// __rt_remote_drew.test.mjs (task-016c8bbb86652a74): each editor's
// `_bp_rt_drew[]` reports the digest of the value it last DREW: its owner
// entry's before any push, a drawn push's `digest` after, never a value
// still waiting. After a rejoin the server reads the post's base from it.
//
// Runs the TRACKED asset api/priv/static/assets/bp-rt-remote.js under jsdom.
// Run: node ../paper-editor-host-tests/__rt_remote_drew.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const NAME = "doc[rows][0].rt";
const OWNER = JSON.stringify([NAME, "r1", "00000000000000aa"]).replace(/"/g, "&quot;");
const dom = new JSDOM(
  `<!doctype html><html><body><div data-pt-subfield="${NAME}">` +
    `<input type="hidden" name="_bp_rt_owner[]" value="${OWNER}">` +
    '<bp-rich-text-editor data-bridge-target="h"><div class="bp-rte-body"><p>one</p></div></bp-rich-text-editor>' +
    '<input type="hidden" id="h"></div></body></html>',
);
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
globalThis.NodeFilter = window.NodeFilter;

window.customElements.define(
  "bp-rich-text-editor",
  class extends window.HTMLElement {
    get value() {
      return this.querySelector(".bp-rte-body").innerHTML;
    }
    set value(html) {
      this.querySelector(".bp-rte-body").innerHTML = html;
    }
  },
);

await import("../../priv/static/assets/bp-rt-remote.js");

const editor = document.querySelector("bp-rich-text-editor");
const drew = () => {
  const input = document.querySelector("input[data-bp-rt-drew]");
  return input ? input.value : null;
};
const push = (v) =>
  window.dispatchEvent(new window.CustomEvent("phx:bp:rt-remote", { detail: { values: { [NAME]: v } } }));
const typed = () => editor.querySelector(".bp-rte-body").dispatchEvent(new window.Event("input", { bubbles: true }));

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

await check("a value waiting (A typing): not drawn; the owner entry's digest (the server's draw)", () => {
  typed();
  push({ seq: 5, html: "<p>one five</p>", digest: "00000000000000cc" });
  assert.equal(editor.value, "<p>one</p>");
  assert.equal(drew(), `${NAME}|00000000000000aa`);
});

await check("drawn once A is idle: its digest", async () => {
  await new Promise((r) => setTimeout(r, 1800));
  assert.equal(editor.value, "<p>one five</p>");
  assert.equal(drew(), `${NAME}|00000000000000cc`);
});

await check("a value the editor already shows: its digest", () => {
  push({ seq: 9, html: "<p>one five</p>", digest: "00000000000000dd" });
  assert.equal(drew(), `${NAME}|00000000000000dd`);
});

await check("a drawn push with no digest: none reported, not the owner's", async () => {
  push({ seq: 12, html: "<p>one twelve</p>" });
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(editor.value, "<p>one twelve</p>");
  assert.equal(drew(), null);
});

if (failures) {
  console.log(`\n${failures} failing`);
  process.exit(1);
}
console.log("\nall pass");
process.exit(0);
