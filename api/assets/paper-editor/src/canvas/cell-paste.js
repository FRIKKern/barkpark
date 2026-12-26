// cell-paste.js — what is pasted or dropped in a table's cell stays in that cell.
//
// A cell holds one run of words, and ProseMirror takes the table apart to make room for more. Here each line of a paste
// becomes a line of the cell. The line break is "\n" in the text, as the table is stored and as a pasted table has it
// (html-table-paste.js); a break node is refused there (portable-text-boundary.js).
import { Fragment, Slice } from "@tiptap/pm/model";
import { isList } from "../portable-text-boundary.js";

export const inCell = ({ $from, $to }) => /^bpTable(Header)?Cell$/.test($from.parent.type.name) && $from.sameParent($to);

// Blocks that are nothing but their words. What else a quote holds is who said it.
const WORDS = new Set(["paragraph", "heading", "eyebrow", "byline", "ingress", "blockquote", "pullquote", "bpTableCell", "bpTableHeaderCell"]);
const AROUND = new Set(["listItem", "taskItem", "bpTable", "bpTableRow"]);

// A cell shows no list, so an item says its number, or whether it is done, in words. A bullet says nothing.
function before(list, index) {
  if (list.type.name === "orderedList") return `${(list.attrs.start ?? 1) + index}. `;
  if (list.type.name === "taskList") return list.child(index).attrs.checked ? "[x] " : "[ ] ";
  return "";
}

// The lines of `content`, each an array of inline nodes, or null where it holds more than words, or more than one cell.
function linesOf(content) {
  const lines = [];
  let cells = 0;
  let whole = true;
  const read = (fragment, lead = "") => {
    let line = null;
    const begin = () => { lines.push(line = []); };
    fragment.forEach((node, _offset, index) => {
      const first = index === 0 ? lead : "";
      if (node.isInline) {
        if (!line) begin();
        if (node.type.name === "hardBreak") begin();
        else line.push(node);
        return;
      }
      line = null;
      if (WORDS.has(node.type.name) && !node.attrs.cite) {
        if (node.type.name.endsWith("Cell")) cells += 1;
        const at = lines.length;
        if (node.childCount) read(node.content);
        else begin();
        if (first) lines[at].unshift(node.type.schema.text(first));
        line = null;
      } else if (isList(node)) node.forEach((item, _at, place) => read(item.content, before(node, place)));
      else if (AROUND.has(node.type.name)) read(node.content, first);
      else whole = false;
    });
  };
  read(content);
  while (lines.length && !lines[0].length) lines.shift();
  while (lines.length && !lines.at(-1).length) lines.pop();
  return whole && cells < 2 ? lines : null;
}

// Words that need no help: they go in as words do in any line, and take the marks they are put among.
const oneRun = ({ content, openStart, openEnd }, lines) => lines.length === 1 && content.childCount === 1 && (content.firstChild.isInline || (openStart > 0 && openEnd > 0));

// `slice` as the inline content of one cell. Undefined: it is words that go in as they are. Null: a cell can't hold it.
export function asCellLines(slice) {
  const lines = linesOf(slice.content);
  if (!lines || oneRun(slice, lines)) return lines && undefined;
  const { schema } = slice.content.firstChild.type;
  return new Slice(Fragment.fromArray(lines.flatMap((line, at) => (at ? [schema.text("\n"), ...line] : line))), 0, 0);
}
