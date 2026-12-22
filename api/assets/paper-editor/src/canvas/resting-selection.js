import { Extension } from "@tiptap/core";
import { AllSelection, Plugin, PluginKey, Selection, TextSelection } from "@tiptap/pm/state";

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
// a heading, a new block's id, an upload that ends. When another person's edit arrives
// it becomes an ordinary selection of the words that were selected: what the other adds
// before or after them stays outside, and the next key does not take it. What they add or
// change among those words is inside, as in any selection. An AllSelection nobody set
// collapses to the first text position at the next change. Replacing the whole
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

// The first and last text position of the old document, where they are after the change;
// a caret when nothing between them is left.
function wordsSelected(transactions, oldState, newState) {
  const first = Selection.findFrom(oldState.doc.resolve(0), 1, true);
  const last = Selection.findFrom(oldState.doc.resolve(oldState.doc.content.size), -1, true);
  if (!first || !last) return null;
  const from = transactions.reduce((pos, tr) => tr.mapping.map(pos, 1), first.from);
  const to = transactions.reduce((pos, tr) => tr.mapping.map(pos, -1), last.to);
  return TextSelection.between(newState.doc.resolve(from), newState.doc.resolve(Math.max(from, to)));
}

// canvas-server.js marks another person's edit so; the author's own steps, an id and an upload are not.
const fromSomebodyElse = (tr) => tr.docChanged && tr.getMeta("preventUpdate") === true;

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
      appendTransaction(transactions, oldState, newState) {
        if (!(newState.selection instanceof AllSelection)) return null;
        if (key.getState(newState)) {
          const words = transactions.some(fromSomebodyElse) ? wordsSelected(transactions, oldState, newState) : null;
          return words && newState.tr.setSelection(words).setMeta("addToHistory", false);
        }
        if (!transactions.some((tr) => tr.docChanged)) return null;
        const caret = Selection.findFrom(newState.doc.resolve(0), 1, true);
        if (!caret) return null;
        return newState.tr.setSelection(caret).setMeta("addToHistory", false);
      },
    })];
  },
});
