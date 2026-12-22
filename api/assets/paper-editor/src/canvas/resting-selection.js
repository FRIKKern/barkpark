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
// Rule: an AllSelection somebody set (Mod-a) is kept through the author's own changes:
// bold, a heading, a list. Any other change collapses it to the first text position: a
// page that loads, another person's edit, and whatever does not say that it is the
// author's. Those must never end up selected, or the next key deletes words the author
// has not seen. For the same reason nothing is kept while such an edit is on hold and
// does not show (canvas-server.js drops the selection when one is put on hold). A change the canvas makes to the author's own blocks (an id stamp in
// canvas-server.js, an upload that ends in canvas-methods-paste-media.js) keeps the
// selection by setting it again.
const key = new PluginKey("restingSelection");

// Everything the canvas applies for somebody else, or for a page that loads, stays out of
// the author's undo history (canvas-server.js, canvas-lifecycle.js, source-mode.js).
const authored = (tr) => tr.getMeta("addToHistory") !== false && tr.getMeta("preventUpdate") !== true;

export const RestingSelection = Extension.create({
  name: "restingSelection",
  addProseMirrorPlugins() {
    const onHold = () => this.editor.options.pendingInput?.host._pendingServerBlocks != null;
    return [new Plugin({
      key,
      // Did somebody set the AllSelection the state holds, and has only the author changed the text since?
      state: {
        init: () => false,
        apply: (tr, chosen) => tr.selection instanceof AllSelection &&
          (tr.selectionSet || (chosen && (!tr.docChanged || (authored(tr) && !onHold())))),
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
