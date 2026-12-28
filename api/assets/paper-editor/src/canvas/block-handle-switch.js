// block-handle-switch.js — the block gutter, as the host wants it (`block-handle`, host-switches.js):
// + to add below, ⋮⋮ to drag or open the block menu.
import { BlockHandle } from "./block-handle.js";
import { isOff } from "./host-switches.js";
import { canEditObjectBlock, editObjectBlockAt } from "./inline-object.js";

export function syncBlockHandle(host) {
  if (isOff(host, "block-handle")) {
    host._handle?.destroy();
    host._handle = null;
    return;
  }
  if (host._handle || !host._editable || !host._editor || host._editor.isDestroyed) return;
  host._handle = new BlockHandle({
    host,
    editor: host._editor,
    openSlash: () => host._openSlash(""),
    // Paper masters: "Save as master" in the block menu, offered only where the editor carries the
    // masters carrier (the pane may write) and the block is one the server already holds.
    canSaveMaster: (node) => host._canSaveMaster(node),
    saveMaster: (node) => host._saveMaster(node),
    // A declared object block's Edit opens its field editor, as a double-click does.
    canEdit: (node) => host._editable && canEditObjectBlock(host, node),
    edit: (pos) => editObjectBlockAt(host, host._editor, pos),
  });
}
