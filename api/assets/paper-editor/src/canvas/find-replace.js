// find-replace.js — find in the paper, step through the matches, replace one or all.
//
// A ProseMirror plugin holds the query and the match list (positions over text nodes,
// recomputed on every doc change) and paints them as inline decorations
// (`bp-find-match`, the active one `bp-find-match--active`). The host drives it through
// the canvas element's methods (findSet / findNext / findPrev / findClear / replaceCurrent
// / replaceAll / findState) and draws its own bar; the canvas owns no chrome for it.
// A replace is ONE transaction (all matches, in reverse, so positions stay valid), so
// undo restores it in one step and run-convert emits one patch per touched block.

import { Extension } from "@tiptap/core";
import { closeHistory } from "@tiptap/pm/history";
import { Plugin, PluginKey, TextSelection } from "@tiptap/pm/state";
import { Decoration, DecorationSet } from "@tiptap/pm/view";

export const findReplaceKey = new PluginKey("bpFindReplace");

const EMPTY = { query: "", caseSensitive: false, matches: [], active: -1 };

// Lowercase one character at a time, keeping every character's length, so an index in
// the folded text is the same index in the source. Plain toLowerCase() turns the dotted
// capital "İ" into two units ("i" + U+0307), which shifted every later match by one.
function foldCase(text) {
  let out = "";
  for (const ch of text) {
    const lower = ch.toLowerCase();
    out += lower.length >= ch.length ? lower.slice(0, ch.length) : ch;
  }
  return out;
}

// Marks split text without taking up a position. Blocks and inline objects leave
// a gap, so each contiguous run maps directly back to document positions.
export function findMatches(doc, query, caseSensitive) {
  if (!query || /[\r\n\u2028\u2029]/.test(query)) return [];
  const needle = caseSensitive ? query : foldCase(query);
  const matches = [];
  let start = 0, run = "";
  function flush() {
    const hay = caseSensitive ? run : foldCase(run);
    for (let i = hay.indexOf(needle); i !== -1; i = hay.indexOf(needle, i + needle.length)) {
      matches.push({ from: start + i, to: start + i + needle.length });
    }
    run = "";
  }
  doc.descendants((node, pos) => {
    if (!node.isText) return;
    if (pos !== start + run.length) {
      flush();
      start = pos;
    }
    run += node.text;
  });
  flush();
  return matches;
}

function decorate(doc, st) {
  if (!st.matches.length) return DecorationSet.empty;
  return DecorationSet.create(doc, st.matches.map((m, i) =>
    Decoration.inline(m.from, m.to, { class: i === st.active ? "bp-find-match bp-find-match--active" : "bp-find-match" }),
  ));
}

// The active match nearest AFTER the selection (or the first), so "next" starts where the caret is.
function nearestActive(matches, selection) {
  if (!matches.length) return -1;
  const at = selection ? selection.from : 0;
  const i = matches.findIndex((m) => m.from >= at);
  return i === -1 ? 0 : i;
}

export function findReplace() {
  return Extension.create({
    name: "bpFindReplace",
    addProseMirrorPlugins() {
      return [new Plugin({
        key: findReplaceKey,
        state: {
          init: () => ({ ...EMPTY, decorations: DecorationSet.empty }),
          apply(tr, prev, _old, newState) {
            const meta = tr.getMeta(findReplaceKey);
            let st = prev;
            if (meta && meta.type === "set") {
              const matches = findMatches(newState.doc, meta.query, meta.caseSensitive);
              st = { query: meta.query, caseSensitive: meta.caseSensitive, matches, active: nearestActive(matches, newState.selection) };
            } else if (meta && meta.type === "active") {
              st = { ...prev, active: prev.matches.length ? ((meta.index % prev.matches.length) + prev.matches.length) % prev.matches.length : -1 };
            } else if (meta && meta.type === "clear") {
              st = { ...EMPTY };
            } else if (tr.docChanged && prev.query) {
              const matches = findMatches(newState.doc, prev.query, prev.caseSensitive);
              const active = matches.length ? Math.min(Math.max(prev.active, 0), matches.length - 1) : -1;
              st = { ...prev, matches, active };
            } else {
              return prev;
            }
            return { ...st, decorations: decorate(newState.doc, st) };
          },
        },
        props: {
          decorations(state) {
            return findReplaceKey.getState(state).decorations;
          },
        },
      })];
    },
  });
}

// ── host-facing helpers (called from the canvas element's methods) ─────────────

export function findState(editor) {
  const st = findReplaceKey.getState(editor.state) || EMPTY;
  return { query: st.query, count: st.matches.length, index: st.active, caseSensitive: st.caseSensitive };
}

export function findSet(editor, query, { caseSensitive = false } = {}) {
  const { state, view } = editor;
  view.dispatch(state.tr.setMeta(findReplaceKey, { type: "set", query: String(query || ""), caseSensitive }));
  scrollToActive(editor);
  return findState(editor);
}

export function findClear(editor) {
  editor.view.dispatch(editor.state.tr.setMeta(findReplaceKey, { type: "clear" }));
}

export function findStep(editor, delta) {
  const st = findReplaceKey.getState(editor.state);
  if (!st || !st.matches.length) return findState(editor);
  editor.view.dispatch(editor.state.tr.setMeta(findReplaceKey, { type: "active", index: st.active + delta }));
  scrollToActive(editor);
  return findState(editor);
}

function scrollToActive(editor) {
  const st = findReplaceKey.getState(editor.state);
  if (!st || st.active < 0) return;
  const m = st.matches[st.active];
  if (!m) return;
  try {
    const tr = editor.state.tr.setSelection(TextSelection.create(editor.state.doc, m.from, m.to)).scrollIntoView();
    editor.view.dispatch(tr);
  } catch (_) {}
}

// Use the first letter's marks, including a link that ends inside the match.
function replaceHit(tr, { from, to }, text) {
  if (!text) return tr.delete(from, to);
  return tr.replaceWith(from, to, tr.doc.type.schema.text(text, tr.doc.nodeAt(from).marks));
}

// Replace the active match, then move to the next one. Returns the new state.
export function replaceCurrent(editor, replacement) {
  const st = findReplaceKey.getState(editor.state);
  if (!st || st.active < 0 || !st.matches[st.active]) return findState(editor);
  const tr = replaceHit(editor.state.tr, st.matches[st.active], String(replacement ?? ""));
  editor.view.dispatch(tr);
  return findStep(editor, 0);
}

// Replace every match in ONE transaction (reverse order keeps earlier positions valid).
export function replaceAll(editor, replacement) {
  const st = findReplaceKey.getState(editor.state);
  if (!st || !st.matches.length) return { replaced: 0, ...findState(editor) };
  const text = String(replacement ?? "");
  const tr = closeHistory(editor.state.tr);
  for (let i = st.matches.length - 1; i >= 0; i--) replaceHit(tr, st.matches[i], text);
  editor.view.dispatch(tr);
  editor.view.dispatch(closeHistory(editor.state.tr));
  return { replaced: st.matches.length, ...findState(editor) };
}
