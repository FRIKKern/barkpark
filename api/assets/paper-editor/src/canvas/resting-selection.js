import { Extension } from "@tiptap/core";
import { AllSelection, Plugin, PluginKey, Selection } from "@tiptap/pm/state";

// A hydrated run must rest on a caret, never on the whole run (task-a4a6773110a20b23).
//
// Studio mounts <bp-paper-canvas> empty and assigns `blocks` afterwards. The empty
// mount starts with an AllSelection, and the hydrating setContent (one replace over
// the whole document) maps an AllSelection to itself. Left alone, the canvas rests
// with every block of the run selected, and the next focus that brings no fresh DOM
// caret types over all of it: Tab into the canvas (ProseMirror's focus handler
// paints the stored selection into the DOM), or a key that beats a click's
// selectionchange (ProseMirror's keypress handler replaces a non-text selection).
// The batch is then remove-block for every block in the run plus one append-block.
//
// Rule: an AllSelection somebody set (Mod-a) is kept through every later change: bold,
// a heading, a new block's id, an upload that ends, another person's edit. One nobody
// set collapses to the first text position at the next change. Replacing the whole
// document is loading a page, so it forgets that the one before was selected, also
// when the author pressed Mod-a, or focused the canvas, before the page came.
const key = new PluginKey("restingSelection");

function replacesDocument(tr) {
  return tr.mapping.maps.some((map, index) => {
    const { size } = tr.docs[index].content;
    let whole = false;
    map.forEach((from, to) => { whole ||= from === 0 && to === size; });
    return whole;
  });
}

export const RestingSelection = Extension.create({
  name: "restingSelection",
  addProseMirrorPlugins() {
    return [new Plugin({
      key,
      // Did somebody set the AllSelection the state holds?
      state: {
        init: () => false,
        apply: (tr, chosen) => tr.selection instanceof AllSelection && (tr.selectionSet || (chosen && !replacesDocument(tr))),
      },
      appendTransaction(transactions, _oldState, newState) {
        if (!(newState.selection instanceof AllSelection) || key.getState(newState)) return null;
        if (!transactions.some((tr) => tr.docChanged)) return null;
        const caret = Selection.findFrom(newState.doc.resolve(0), 1, true);
        if (!caret) return null;
        return newState.tr.setSelection(caret).setMeta("addToHistory", false);
      },
    })];
  },
});
