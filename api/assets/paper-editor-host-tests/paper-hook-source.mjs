import { readFileSync } from "node:fs";

// Studio and the editable reader load these classic scripts in this order.
export const paperHookSource = [
  readFileSync(new URL("../../priv/static/assets/bp-paper-canvas-review.js", import.meta.url), "utf8"),
  readFileSync(new URL("../../priv/static/assets/bp-paper-field-words.js", import.meta.url), "utf8"),
  readFileSync(new URL("../../priv/static/assets/bp-paper-editor-hooks.js", import.meta.url), "utf8"),
].join("\n");
