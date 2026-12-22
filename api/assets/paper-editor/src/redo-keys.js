// redo-keys.js: Shift+Mod+Z with nothing left to redo changes nothing.
//
// Browsers report that key as "Z", or as "z" (Caps Lock, for one). A redo with nothing to do leaves
// the key unhandled, and prosemirror-keymap then tries a lower-case letter again without its Shift:
// that is undo, which took the last words away. (Cmd on a Mac was spared: there the keymap works out
// Shift itself.) Such a press is kept from the editor's own keymaps here, and still reaches the host
// unprevented, as "Z" does. "я" is Tiptap's Russian name for the key.
import { Extension } from "@tiptap/core";
import { redoDepth } from "@tiptap/pm/history";
import { Plugin } from "@tiptap/pm/state";

const isRedo = ({ key, metaKey, ctrlKey, shiftKey, altKey }) =>
  shiftKey && (metaKey || ctrlKey) && !altKey && (key === "z" || key === "я");

export const RedoKeys = Extension.create({
  name: "bpRedoKeys",
  addProseMirrorPlugins: () => [
    new Plugin({
      props: {
        handleDOMEvents: { keydown: (view, event) => isRedo(event) && redoDepth(view.state) === 0 },
      },
    }),
  ],
});
