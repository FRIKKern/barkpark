// __section_saves_server.mjs — what the server does with a save (portable_doc/patch.ex), for tests: a patch is a
// shallow merge that finds its block at any depth and never changes its type; the rest is about whole blocks.
import assert from "node:assert/strict";

function find(value, id) {
  if (!value || typeof value !== "object") return null;
  if (value.id === id && value.type) return value;
  for (const each of Object.values(value)) { const hit = find(each, id); if (hit) return hit; }
  return null;
}

export function applyOps(blocks, ops) {
  const out = structuredClone(blocks);
  const at = (id) => { const index = out.findIndex((block) => block.id === id); assert.ok(index >= 0, `the server has no block ${id}`); return index; };
  for (const op of structuredClone(ops)) {
    if (op.op === "patch-block") { const block = find(out, op.id); assert.ok(block, `the server has no block ${op.id}`); Object.assign(block, op.patch, { type: block.type }); }
    else if (op.op === "replace-block") { const block = find(out, op.id); assert.ok(block, `the server has no block ${op.id}`); for (const key of Object.keys(block)) delete block[key]; Object.assign(block, op.block); }
    else if (op.op === "remove-block") out.splice(at(op.id), 1);
    else if (op.op === "insert-after") out.splice(op.afterId == null ? 0 : at(op.afterId) + 1, 0, op.block);
    else if (op.op === "append-block") out.push(op.block);
    else if (op.op === "move-block") { const [block] = out.splice(at(op.id), 1); out.splice(op.after == null ? 0 : at(op.after) + 1, 0, block); }
    else assert.fail(`an operation nobody knows: ${op.op}`);
  }
  return out;
}
