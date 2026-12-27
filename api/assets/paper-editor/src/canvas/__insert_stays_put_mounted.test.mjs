// A block picked from "/" lands where the "/" line stood, also while a save is on its way.
//
//   save 1 (with "/image") ─► … the pick … ─► answer ─► save 2 (the list in two) ─► "insert after"
//
// The host here answers in order and one at a time, as Studio's hook does, and refuses an id it lacks.
//
// Run: node src/canvas/__insert_stays_put_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, type, words } from "./__mounted_canvas.mjs";

const KINDS = { checklist: { ordered: false, task: true }, bulleted: { ordered: false }, numbered: { ordered: true } };
const list = (kind, ...items) => ({ id: "list", type: "list", ...KINDS[kind],
  items: items.map((value) => ({ content: words(value), ...(kind === "checklist" ? { checked: value !== "" } : {}) })) });
const around = (...blocks) => [paragraph("above", "Above"), ...blocks, paragraph("below", "Below")];

const textOf = (nodes) => (nodes || []).map((node) => node.value ?? textOf(node.children)).join("");
const itemText = (item) => (item.checked ? "[x]" : "") + textOf(Array.isArray(item) ? item : item.content);
const line = (blocks) => blocks.flatMap((block) => (block.type === "list" ? block.items.map(itemText)
  : block.type === "paragraph" ? [textOf(block.content)] : [`<${block.type}>`])).join(" | ");

// The operations of a save, by id. An id that is not there is an error.
function save(blocks, ops) {
  const out = structuredClone(blocks);
  const at = (id) => { const index = out.findIndex((block) => block.id === id); assert.notEqual(index, -1, `the host has ${id}`); return index; };
  for (const op of ops) {
    if (op.op === "patch-block") Object.assign(out[at(op.id)], op.patch);
    else if (op.op === "remove-block") out.splice(at(op.id), 1);
    else if (op.op === "insert-after") out.splice(at(op.afterId) + 1, 0, op.block);
    else if (op.op === "append-block") out.push(op.block);
    else if (op.op === "move-block") {
      const [moved] = out.splice(at(op.id), 1);
      out.splice(op.after == null ? 0 : at(op.after) + 1, 0, moved);
    } else assert.fail(op.op);
  }
  return out;
}

async function open(blocks) {
  const canvas = await mount({ "data-server-insert": "" }, blocks);
  const acknowledge = canvas.acknowledgeOps.bind(canvas);
  canvas.acknowledgeOps = () => false; // the shared mount answers at once; this host answers when told to
  const host = { stored: structuredClone(blocks), queue: [], inserts: 0 };
  const page = canvas.parentElement || canvas; // above the canvas, where a real host listens
  const hear = (name, take) => page.addEventListener(name, (event) => { if (event.target === canvas) take(event.detail); });
  let count = 0;
  const next = (work) => { count += 1; const requestId = `request-${count}`; host.queue.push((how) => work(requestId, how)); return requestId; };
  const show = (requestId) => canvas.applyServerBlocks(structuredClone(host.stored), { mode: "own", requestId });
  hear("bp-canvas-ops", ({ ops, seq }) => {
    const requestId = next((id, how) => {
      if (how === "halted") return canvas.discardInflightOps(seq);
      host.stored = save(host.stored, ops);
      show(id);
      return acknowledge(seq, true);
    });
    canvas.identifyOpsRequest(seq, requestId);
  });
  const insert = (type) => ({ after_id }) => next((id) => {
    host.inserts += 1;
    host.stored = after_id == null ? [...host.stored, { id, type }] : save(host.stored, [{ op: "insert-after", afterId: after_id, block: { id, type } }]);
    show(id);
  });
  hear("bp-server-insert", insert("image"));
  hear("bp-master-insert", insert("master"));
  host.answer = async (how) => { assert.ok(host.queue.length, "something to answer"); host.queue.shift()(how); await tick(); };
  host.settle = async () => {
    for (let quiet = 0; quiet < 2;) {
      if (host.queue.length) { quiet = 0; await host.answer(); } else { quiet += 1; await tick(80); }
    }
    assert.equal(canvas.hasPendingChanges(), false, "all is saved");
  };
  return { canvas, host };
}

function write(canvas, after, ...lines) {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => { if (at == null && node.isTextblock && node.textContent === after) at = pos + 1 + node.content.size; });
  assert.notEqual(at, null, `a line reads "${after}"`);
  canvas._editor.view.focus();
  select(canvas, at);
  for (const text of lines) {
    if (after !== "") press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    type(canvas, text);
  }
}
const pick = (canvas, kind) => canvas._chooseSlash(kind === "master" ? { type: "master", master: "m-1" } : { type: "image" });

// When the pick comes, seen from the save that holds the "/image" line.
const TIMES = {
  "not sent yet": async () => {},
  "on its way": async ({ host }) => { await tick(400); assert.equal(host.queue.length, 1, "the save is on its way"); },
  answered: async ({ host }) => { await tick(400); await host.answer(); },
};
async function lands(blocks, after, lines, when, kind, want) {
  const page = await open(blocks);
  write(page.canvas, after, ...lines);
  await TIMES[when](page);
  pick(page.canvas, kind);
  await page.host.settle();
  assert.equal(line(page.host.stored), want.replace("*", `<${kind}>`));
  assert.equal(page.host.inserts, 1, "asked once");
  const ids = page.host.stored.map((block) => block.id);
  assert.equal(new Set(ids).size, ids.length, `every block has its own id: ${ids}`);
  if (blocks.some((block) => block.id === "list")) assert.ok(ids.includes("list"), "the list keeps its id");
  page.canvas.remove();
}

const cases = [];
for (const when of Object.keys(TIMES)) for (const kind of ["image", "master"]) {
  cases.push([`${kind}, the save ${when}: first, middle and last in each kind of list`, async () => {
    for (const each of Object.keys(KINDS)) {
      const [milk, bread] = each === "checklist" ? ["[x]Milk", "[x]Bread"] : ["Milk", "Bread"];
      await lands(around(list(each, "", "Milk", "Bread")), "", ["/image"], when, kind, `Above | * | ${milk} | ${bread} | Below`);
      await lands(around(list(each, "Milk", "Bread")), "Milk", ["/image"], when, kind, `Above | ${milk} | * | ${bread} | Below`);
      await lands(around(list(each, "Milk", "Bread")), "Bread", ["/image"], when, kind, `Above | ${milk} | ${bread} | * | Below`);
    }
  }]);
  cases.push([`${kind}, the save ${when}: between two paragraphs, and below one written just before`, async () => {
    await lands(around(), "Above", ["/image"], when, kind, "Above | * | Below");
    await lands(around(), "Above", ["New", "/image"], when, kind, "Above | New | * | Below");
  }]);
}

await run([
  ...cases,

  ["two picks, one right after the other: each in its place, and each once", async () => {
    for (const when of Object.keys(TIMES)) {
      const page = await open(around(list("checklist", "Milk", "Bread")));
      write(page.canvas, "Milk", "/image");
      await TIMES[when](page);
      pick(page.canvas, "image");
      write(page.canvas, "Bread", "/image");
      pick(page.canvas, "image");
      await page.host.settle();
      assert.equal(line(page.host.stored), "Above | [x]Milk | <image> | [x]Bread | <image> | Below", when);
      assert.equal(page.host.inserts, 2);
      page.canvas.remove();
    }
  }],

  ["a refused save: the block comes once, after a block the host has, and no word is lost", async () => {
    for (const lines of [["/image"], ["New", "/image"]]) for (const when of ["not sent yet", "on its way"]) {
      const page = await open(around());
      write(page.canvas, "Above", ...lines);
      await TIMES[when](page);
      pick(page.canvas, "image");
      if (page.host.queue.length) await page.host.answer("halted");
      await tick(130);
      page.canvas.resendPendingOps();
      await page.host.settle();
      const now = line(page.host.stored);
      for (const each of ["Above", "<image>", "Below", ...(lines.length > 1 ? ["New"] : [])]) assert.equal(now.split(each).length, 2, `${each} once: ${now}`);
      assert.ok(!now.includes("/"), now);
      page.canvas.remove();
    }
  }],

  ["undo while the pick waits: the block still comes, once, and the line is back", async () => {
    const page = await open(around(list("checklist", "Milk", "Bread")));
    write(page.canvas, "Milk", "/image");
    await TIMES["on its way"](page);
    pick(page.canvas, "image");
    while (!page.canvas._editor.state.doc.textContent.includes("/image")) assert.equal(page.canvas._editor.commands.undo(), true);
    await tick(400);
    await page.host.settle();
    const now = line(page.host.stored);
    for (const each of ["Above", "[x]Milk", "[x]Bread", "<image>", "Below"]) assert.equal(now.split(each).length, 2, `${each} once: ${now}`);
  }],

  ["the palette's pick lands below the caret's own block, which stays", async () => {
    for (const when of Object.keys(TIMES)) {
      const page = await open(around());
      write(page.canvas, "Above");
      type(page.canvas, "!");
      await TIMES[when](page);
      page.canvas._insertViaServer("image", { replaceSlashLine: false });
      await page.host.settle();
      assert.equal(line(page.host.stored), "Above! | <image> | Below", when);
      page.canvas.remove();
    }
  }],
]);
