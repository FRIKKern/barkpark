// Mounted sweep (task-d170de40027ea448): every slash-menu item inserts blocks
// that validate under the packs its host declares.
//
// Found by the barkpark-studio slash sweep: in a host that saves `bp-canvas-ops`
// over HTTP (EMBED-CONTRACT "an HTTP host"), Terminal and Stage removed the "/"
// line and inserted nothing. The canvas handed them to the host as
// `bp-server-insert`, which only Barkpark's own LiveView hook answers; that hook
// marks its editor `data-server-insert`. Without the mark, the canvas inserts the
// node itself and the insert rides the next ops batch, as image and equation did.
//
// The sweep picks every row the "/" menu offers, so a new item that inserts
// nothing reds here too.

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { JSDOM } from "jsdom";
import { applyOps } from "./patch-fold.js";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event",
  "EventTarget", "HTMLElement", "KeyboardEvent", "MutationObserver", "Node",
  "NodeFilter", "Selection", "Text",
]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
globalThis.fetch = async () => ({ ok: true, json: async () => ({ documents: [] }) });
window.fetch = globalThis.fetch;
window.HTMLElement.prototype.scrollIntoView ||= function scrollIntoView() {};
window.BP_PAPER_EDITOR_NO_INJECT = true;
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });

await import("./index.js");

const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms));
const BLOCKS = [
  { id: "p-a", type: "paragraph", content: [{ type: "text", value: "Alpha" }] },
  { id: "p-b", type: "paragraph", content: [{ type: "text", value: "Beta" }] },
];

// The server validates these same documents in BulldocsPortableDocRatchetTest.
// Preserve repeated IDs so the validator can detect accidental duplicates.
const fixtures = JSON.parse(readFileSync(new URL("./slash-inserts.json", import.meta.url)));
const key = (row) => row.level ? `${row.type}-${row.level}` : row.type;
const publicPacks = ["developer-docs", "data-viz"];
const isPublic = ({ packs }) => packs.every((name) => publicPacks.includes(name));
const documents = {};
function stableIds(blocks) {
  const ids = new Map();
  return JSON.parse(JSON.stringify(blocks, (name, value) => {
    if (name !== "id" || typeof value !== "string" || !value) return value;
    if (!ids.has(value)) ids.set(value, `b${ids.size + 1}`);
    return ids.get(value);
  }));
}

async function mount(packs) {
  const canvas = document.createElement("bp-paper-canvas");
  if (packs) canvas.setAttribute("data-paper-packs", JSON.stringify(packs));
  canvas.blocks = JSON.parse(JSON.stringify(BLOCKS));
  document.body.appendChild(canvas);
  await tick(350);
  assert.ok(canvas._editor?.view?.dom?.isConnected, "the TipTap canvas editor is mounted");
  return canvas;
}

function openSlash(canvas) {
  const editor = canvas._editor;
  const first = editor.state.doc.child(0);
  editor.chain().focus().setTextSelection(first.nodeSize - 1).splitBlock().insertContent("/").run();
  return canvas._slash && canvas._slash.isOpen() ? canvas._slash._items : [];
}

const probe = await mount();
const publicRows = openSlash(probe).map(key);
probe.remove();
const allPacks = [...new Set(Object.values(fixtures).flatMap((doc) => doc.packs))];
const full = await mount();
const host = full.parentElement;
host.setAttribute("data-paper-packs", JSON.stringify(allPacks));
const rows = openSlash(full).map((item) => ({ ...item }));

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`PASS  ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL  ${name}`);
    console.log(`      ${error.message}`);
  }
}

try {
  check("every slash row has a server validation fixture", () => {
    assert.deepEqual(rows.map(key).sort(), Object.keys(fixtures).sort());
  });
  check("a default host offers only publicly valid inserts", () => {
    const expected = Object.keys(fixtures).filter((name) => isPublic(fixtures[name]));
    assert.deepEqual(publicRows.sort(), expected.sort());
  });

  // LiveView can patch the ancestor while the author is choosing a row.
  // Do not type or reopen the menu between these changes.
  host.removeAttribute("data-paper-packs");
  await tick();
  check("the open menu drops app rows when the host removes its declaration", () => {
    assert.deepEqual(full._slash._items.map(key).sort(), publicRows);
  });
  host.setAttribute("data-paper-packs", JSON.stringify(allPacks));
  await tick();
  check("the open menu restores every declared insert", () => {
    assert.deepEqual(full._slash._items.map(key), rows.map(key));
  });
  full._openSlash("sheet");
  full.setAttribute("data-paper-packs", "[]");
  await tick();
  check("an explicit core-only canvas hides the filtered Sheet row", () => {
    assert.deepEqual(full._slash._items, []);
  });
  full.removeAttribute("data-paper-packs");
  await tick();
  check("removing the override restores the host row and preserves the query", () => {
    assert.deepEqual(full._slash._items.map(key), ["sheet"]);
  });
  full._closeSlash();
  full.remove();
  host.removeAttribute("data-paper-packs");

  for (const packs of [
    [], ["developer-docs"], ["data-viz"], ["tasks"], ["sheets"], ["schema-fields"], ["tasks", "data-viz"],
  ]) {
    const canvas = await mount(packs);
    check(`a paper declaring ${JSON.stringify(packs)} offers only supported inserts`, () => {
      const expected = Object.keys(fixtures).filter((name) => fixtures[name].packs.every((p) => packs.includes(p)));
      assert.deepEqual(openSlash(canvas).map(key).sort(), expected.sort());
    });
    canvas.remove();
  }

  for (const wanted of rows) {
    const label = `${wanted.label || wanted.title || wanted.type} (${wanted.type})`;
    const doc = fixtures[key(wanted)];
    const canvas = await mount(isPublic(doc) ? undefined : doc.packs);
    const editor = canvas._editor;
    const ops = [];
    const asks = [];
    canvas.addEventListener("bp-canvas-ops", (e) => ops.push(...e.detail.ops));
    canvas.addEventListener("bp-server-insert", (e) => asks.push(e.detail));
    const row = openSlash(canvas).find((item) => key(item) === key(wanted));
    canvas._chooseSlash(row);
    canvas.flushPendingChanges();
    await tick(350);

    check(`/${label} inserts a block the ops batch carries`, () => {
      assert.equal(row.type, wanted.type, "the same row");
      assert.deepEqual(asks, [], "no request to a host that builds nothing");
      assert.ok(!editor.state.doc.textContent.includes("/"), "the slash line is gone");
      const known = new Set(BLOCKS.map((block) => block.id));
      const added = ops.filter((op) => op.block && !known.has(op.block.id));
      assert.ok(added.length > 0, `an op carries the new block (ops: ${ops.map((op) => op.op || op.type).join(",") || "none"})`);
      documents[key(wanted)] = {
        packs: JSON.parse(canvas.getAttribute("data-paper-packs")) ?? publicPacks,
        blocks: applyOps(BLOCKS, ops),
      };
      assert.deepEqual(stableIds(added.map((op) => op.block)), doc.blocks);
      if (wanted.type === "terminal" || wanted.type === "stage") {
        assert.ok(added.some((op) => op.block.type === wanted.type), `the batch carries a ${wanted.type} block`);
      }
    });
    canvas.remove();
  }
} finally {
  dom.window.close();
}

// From api/, run node assets/paper-editor/src/canvas/__slash_every_item_inserts.test.mjs --validate.
// The standalone package suite still runs without a Mix project.
if (process.argv.includes("--validate")) {
  assert.equal(Object.keys(documents).length, rows.length);
  assert.ok(rows.length > 0);
  const validate = `
    [docs, public_rows] = IO.read(:stdio, :eof) |> Jason.decode!()
    public = Barkpark.PortableDoc.Spec.Packs.public_names()
    for {row, doc} <- docs do
      case Barkpark.PortableDoc.Validate.validate(doc) do
        :ok -> :ok
        failure -> raise "#{row}: #{inspect(failure)}"
      end
      public_doc = Map.put(doc, "packs", public)
      accepted = Barkpark.PortableDoc.Validate.validate(public_doc) == :ok
      if accepted != (row in public_rows), do: raise("public menu disagrees with validator for #{row}")
    end
    IO.puts("PortableDoc validated #{map_size(docs)} complete documents")
  `;
  execFileSync("mix", ["run", "--no-start", "-e", validate], {
    input: JSON.stringify([documents, publicRows]),
    stdio: ["pipe", "inherit", "inherit"],
    env: { ...process.env, MIX_ENV: "test" },
  });
}

if (failures) {
  console.log(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log(`\nslash_every_item_inserts: all ${rows.length} items match server fixtures (${publicRows.length} public)`);
process.exit(0);
