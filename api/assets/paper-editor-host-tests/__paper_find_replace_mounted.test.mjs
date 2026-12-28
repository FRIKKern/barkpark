import assert from "node:assert/strict";
import { mount, paragraph, press, run, tick, type, window } from "../paper-editor/src/canvas/__mounted_canvas.mjs";
await import("../../priv/static/assets/bp-paper-find-bar.js");

window.scrollBy = () => {}; // jsdom has no layout for scrolling on undo.
document.body.classList.add("bp-paper-editor");
const part = (name) => document.querySelector(`[data-find="${name}"]`);

const cases = [["replace", "owl"], ["replace", "birdhouse"], ["replace-all", "owl"]];
await run(cases.map(([action, word]) => [`${action} with ${word}, Escape and typing append after the last replacement`, async () => {
  const all = action === "replace-all";
  const c = await mount({}, [paragraph("p", all ? "bird bird!" : "bird!")]);
  press(c, "f", { code: "KeyF", ctrlKey: true, altKey: true });
  part("query").value = "bird";
  part("query").dispatchEvent(new window.Event("input", { bubbles: true }));
  await tick(160);
  part("replacement").value = word;
  part(action).click();
  part("replacement").dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
  assert.equal(part("query"), null);
  const doc = () => c._editor.state.doc.textContent;
  assert.equal(doc(), all ? "owl owl!" : word + "!");
  type(c, "s");
  assert.equal(doc(), all ? "owl owls!" : word + "s!");
  // Only Replace All separates the replacement from immediate typing.
  if (all) {
    c.undo();
    assert.equal(doc(), "owl owl!");
  }
  c.undo();
  assert.equal(doc(), all ? "bird bird!" : "bird!");
  c.redo();
  if (all) {
    assert.equal(doc(), "owl owl!");
    c.redo();
  }
  assert.equal(doc(), all ? "owl owls!" : word + "s!");
}]));
