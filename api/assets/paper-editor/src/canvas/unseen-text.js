// unseen-text.js — a block may store words nobody sees.
//
// An ingress, pullquote, blockquote or callout shows its `content`; an older, different `text` stored beside it is
// shown to nobody (markdown/reader-inline.js, unseenWords). Writing in the block must not take those words away:
//   - the block's node remembers them (bpStoredText, reader-inline.js rememberedText), so every save sends them too;
//   - when a person clears the block and leaves it, they come into view as the block's words, where they can be kept
//     or cleared. Until then the block is empty for the reader as well, and the words stay stored.
import { Extension } from "@tiptap/core";
import { Fragment } from "@tiptap/pm/model";
import { Plugin } from "@tiptap/pm/state";
import { isHistoryTransaction } from "@tiptap/pm/history";
import { inlineArrayToTiptap } from "../convert.js";

const TYPES = ["ingress", "pullquote", "blockquote", "callout"];
const authored = (tr) => tr.docChanged && tr.getMeta("addToHistory") !== false && !isHistoryTransaction(tr);
const caretBlock = (state) => state.selection.$from.parent;
const holdsUnseen = (node) => !!node.attrs.bpStoredText && node.content.size === 0;

export const UnseenText = Extension.create({
  name: "unseenText",
  addGlobalAttributes() {
    // Never written to the page's or the clipboard's HTML attributes. Enter inside the block and Duplicate give both
    // blocks the words; a change of kind drops them.
    return [{ types: TYPES, attributes: { bpStoredText: { default: null, rendered: false, keepOnSplit: false } } }];
  },
  addProseMirrorPlugins() {
    const { editor } = this;
    const cleared = new Set();
    const seen = new Set(); // Brought into view once; cleared after that, they are not brought back.
    // The cleared blocks the caret has left (all of them when the editor is left) show their stored words.
    const show = (state, leaving) => {
      const stay = leaving ? null : caretBlock(state).attrs.bpId;
      const tr = state.tr;
      const shown = [];
      state.doc.descendants((node, pos) => {
        const id = node.attrs.bpId;
        if (!cleared.has(id) || id === stay || !TYPES.includes(node.type.name)) return;
        cleared.delete(id);
        seen.add(id);
        if (holdsUnseen(node)) shown.push([pos, node]);
      });
      for (const [pos, node] of shown.reverse()) {
        const words = inlineArrayToTiptap(node.attrs.bpStoredText).map((each) => state.schema.nodeFromJSON(each));
        tr.insert(pos + 1, Fragment.from(words));
        // From here they are the words shown. A section's schema does not list the blockquote it may hold, and refuses
        // a step on the blocks beside one; there they go on being remembered, and stay stored when cleared again.
        try { tr.setNodeAttribute(pos, "bpStoredText", ""); } catch { /* still remembered: nothing is lost */ }
      }
      return tr.docChanged ? tr : null;
    };
    return [new Plugin({
      appendTransaction(transactions, before, state) {
        const node = caretBlock(state);
        const id = node.attrs.bpId;
        const was = caretBlock(before);
        if (id && transactions.some(authored) && holdsUnseen(node) && was.attrs.bpId === id && was.content.size && !seen.has(id)) cleared.add(id);
        return cleared.size && !editor.view.composing ? show(state, false) : null;
      },
      props: {
        handleDOMEvents: {
          blur(view) {
            const tr = cleared.size && !view.composing && show(view.state, true);
            if (tr) view.dispatch(tr);
            return false;
          },
        },
      },
    })];
  },
});
