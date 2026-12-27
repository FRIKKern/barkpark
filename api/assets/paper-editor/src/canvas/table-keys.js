// table-keys.js — deleting letters never deletes a table's cells.
//
// To ProseMirror a cell is one more line of text: Backspace first in it joins it to the cell before, Delete in an empty one
// removes it, and a selection over several cells leaves one of them. The row is then too short, and every word to the right
// stands under the wrong heading. Here the letters go and the cells stay. Every place that holds BpTable gets this with it.
import { Extension } from "@tiptap/core";
import { Plugin, Selection, TextSelection } from "@tiptap/pm/state";
import { joinWay, takesTurnBack } from "./joining.js";

// The table round a place, where it stands, and the text of each of its cells.
function tableAt($pos) {
  for (let depth = $pos.depth; depth > 0; depth--) {
    const table = $pos.node(depth);
    if (table.type.name !== "bpTable") continue;
    const from = $pos.before(depth);
    const cells = [];
    table.descendants((node, pos) => {
      if (!node.isTextblock) return true;
      cells.push({ from: from + pos + 2, to: from + pos + 2 + node.content.size });
      return false;
    });
    return { from, to: $pos.after(depth), cells };
  }
  return null;
}

export const inTable = ({ $from, $to }) => !!(tableAt($from) || tableAt($to));

// Takes what stands from `from` to `to` when an end of it is in a table and it is more than words in one line. Null: it
// is not, and goes as anywhere else. Cells are emptied and keep their own settings. A table goes only when all its cells
// are taken from outside it. The line at the other end is not joined to a cell: it stays, with the words that are left.
export function clearCells(state, from = state.selection.from, to = state.selection.to) {
  const { doc, tr } = state;
  const $from = doc.resolve(from);
  const $to = doc.resolve(to);
  if ($from.sameParent($to) && $from.parent.isTextblock) return null;
  let first = tableAt($from);
  let last = tableAt($to);
  if (!first && !last) return null;
  if (first && last && first.from === last.from) last = first;
  const all = (table) => !!table && first !== last && table.cells[0].from >= from && table.cells.at(-1).to <= to;
  const [firstGoes, lastGoes] = [all(first), all(last)];
  const empty = ({ cells }) => {
    for (const cell of cells.filter((each) => each.from <= to && each.to >= from).reverse()) tr.delete(Math.max(cell.from, from), Math.min(cell.to, to));
  };

  // From the end, so the places before stay true.
  let start = first && (firstGoes ? first.from : first.to);
  let end = last && (lastGoes ? last.to : last.from);
  if (last && !lastGoes) empty(last);
  if (first !== last) {
    if (!last) {
      tr.delete($to.start(), to);
      end = $to.before();
    }
    if (!first) start = $from.after();
    // Only blocks between go: a list or a section that just ends or begins there is left alone.
    let between = false;
    doc.nodesBetween(start, end, (node, pos) => {
      between ||= pos >= start && pos + node.nodeSize <= end;
      return !between;
    });
    // Two whole tables leave a line to write in.
    if (firstGoes && lastGoes) tr.replaceWith(start, end, state.schema.nodes.paragraph.create());
    else if (between) tr.delete(start, end);
    if (!first) tr.delete(from, $from.end());
  }
  if (first && !firstGoes && first !== last) empty(first);

  let caret = from;
  if (first && !firstGoes) caret = Math.max(from, first.cells.find((each) => each.to >= from).from);
  else if (firstGoes) caret = lastGoes ? first.from + 1 : tr.mapping.map(last ? last.cells[0].from : $to.start(), 1);
  const $caret = tr.doc.resolve(caret);
  return tr.setSelection($caret.parent.isTextblock ? TextSelection.create(tr.doc, caret) : Selection.near($caret)).scrollIntoView();
}

// `way`: -1 back, 1 forward, 0 only what is selected. True: nothing is left for the browser to delete.
function erases(view, way) {
  const { state } = view;
  const cleared = clearCells(state);
  if (cleared) {
    view.dispatch(cleared);
    return true;
  }
  const { $cursor } = state.selection;
  if (!way || !$cursor || !tableAt($cursor) || $cursor.parentOffset !== (way < 0 ? 0 : $cursor.parent.content.size)) return false;
  return way > 0 || !takesTurnBack(state);
}

function writes(view, from, to, text) {
  const { state } = view;
  const tr = clearCells(state, from, to);
  if (!tr) return false;
  const { $head } = tr.selection;
  const marks = state.storedMarks || state.doc.resolve(from).marksAcross(state.doc.resolve(to)) || [];
  tr.insert($head.pos, state.schema.text(text, $head.parent.type.allowedMarks(marks)));
  view.dispatch(tr.setSelection(TextSelection.create(tr.doc, $head.pos + text.length)));
  return true;
}

export const TableKeys = Extension.create({
  name: "bpTableKeys",
  // Before the typed marks and the keys that act on any selection.
  priority: 1000,
  addProseMirrorPlugins() {
    return [new Plugin({
      props: {
        handleKeyDown(view, event) {
          const { selection } = view.state;
          if (event.key === "Enter" && !event.metaKey && !event.ctrlKey && !event.altKey) {
            // In a table Enter does nothing. Otherwise the cells are emptied, and the line is broken as anywhere.
            const cleared = (event.shiftKey || !tableAt(selection.$from)) && clearCells(view.state);
            if (cleared) view.dispatch(cleared);
            return false;
          }
          // Shift+Delete on a selection is the browser's cut.
          if (event.key === "Delete" && event.shiftKey && !selection.empty) return false;
          const way = joinWay(event);
          return way !== 0 && erases(view, way);
        },
        handleTextInput: (view, from, to, text) => writes(view, from, to, text),
        handleDOMEvents: {
          // As ProseMirror cuts, but for what is taken away.
          cut(view, event) {
            const cleared = view.editable && event.clipboardData && clearCells(view.state);
            if (!cleared) return false;
            const { dom, text } = view.serializeForClipboard(view.state.selection.content());
            event.preventDefault();
            event.clipboardData.clearData();
            event.clipboardData.setData("text/html", dom.innerHTML);
            event.clipboardData.setData("text/plain", text);
            view.dispatch(cleared.setMeta("uiEvent", "cut"));
            return true;
          },
          // An input method or a dead key: ProseMirror deletes what is selected as it starts, and the browser writes.
          compositionstart(view) {
            const cleared = view.editable && clearCells(view.state);
            if (!cleared) return false;
            view.dispatch(cleared);
            // Refused, such as in a protected cell: then nothing is selected any more, so nothing is deleted.
            const { doc, tr } = view.state;
            if (clearCells(view.state)) view.dispatch(tr.setSelection(TextSelection.near(doc.resolve(cleared.selection.head))));
            return false;
          },
          // A phone, the browser's Edit menu and Ctrl+K on a Mac delete without a key that says so.
          beforeinput(view, event) {
            if (!view.editable || view.composing || !event.cancelable) return false;
            const { inputType, data } = event;
            let taken = false;
            if (/^delete(?!By|Composition)/.test(inputType)) taken = erases(view, /Backward/.test(inputType) ? -1 : /Forward/.test(inputType) ? 1 : 0);
            else if (inputType === "insertText" && data) taken = writes(view, view.state.selection.from, view.state.selection.to, data);
            if (taken) event.preventDefault();
            return taken;
          },
        },
      },
    })];
  },
});
