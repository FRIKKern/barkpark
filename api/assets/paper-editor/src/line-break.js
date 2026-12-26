// line-break.js — the two line breaks a stored text can hold, kept apart in the editor.
//
//   { "value": "one\ntwo" }                          an old newline: bpNewline, saved as the same "\n"
//   { "value": "\n", "marks": [{ "type": "br" }] }   the writer's own break: hardBreak, which remembers the marks
//
// The published paper draws the second and shows the first as a space, so one must never become the other
// unasked. Both are one long, as "\n" is: comments and carets keep their places. DOM-free, like convert.js; the
// nodes are in marks.js.
import { jsonEqual } from "./convert-json.js";

export const NEWLINE = "bpNewline";

// What a break made here with Shift+Enter is saved with: nothing yet, so it is a plain "\n". Every place that
// saves or compares a break asks savedRun, so the marks a new break is to have are named here and nowhere else.
const NEW_BREAK = null;

const isBreakMark = (mark) => mark?.type === "br";
const SHOWN_ONLY = ["blockref", "tag", "valueref"]; // their text is shown, and is not what is stored
const DRAWS_WORDS = ["wikilink", ...SHOWN_ONLY];

// The writer's own break, by the readers' rule (own_break? in render/inline.ex): exactly "\n" with the object mark
// `br`, and no mark that draws words of its own.
export const isOwnBreak = (leaf) => leaf.value === "\n" && Array.isArray(leaf.marks) && leaf.marks.some(isBreakMark) &&
  !leaf.marks.some((mark) => DRAWS_WORDS.includes(mark?.type ?? mark));

// "\r" is a character of its own, one that shows nothing, so "\r\n" stays two long and is saved as it was.
export const newlineText = (attrs) => (attrs?.cr ? "\r" : "\n");

// A run as it is saved: a break is the text it is stored as, with the marks it is stored with.
export function savedRun(node) {
  if (node.type !== NEWLINE && node.type !== "hardBreak") return node;
  const own = node.type === "hardBreak";
  const held = node.attrs?.bpBreakSource;
  const leaf = !own ? null : Array.isArray(held) && held.some(isBreakMark) ? held : NEW_BREAK;
  const marks = [...(node.marks || []), ...(leaf ? [{ type: "bpOpaqueMark", attrs: { mark: leaf.find(isBreakMark), leaf } }] : [])];
  return { type: "text", text: own ? "\n" : newlineText(node.attrs), ...(marks.length ? { marks } : {}) };
}

// Text runs as the editor holds them: each old newline an atom of its own.
export function splitNewlines(content) {
  return content.flatMap((node) => {
    if (node.type !== "text" || !/[\r\n]/.test(node.text) || node.marks?.some((mark) => SHOWN_ONLY.includes(mark.type))) return [node];
    return node.text.split(/([\r\n])/).filter(Boolean).map((text) => ({
      ...(/[\r\n]/.test(text) ? { type: NEWLINE, attrs: { cr: text === "\r" } } : { type: "text", text }),
      ...(node.marks ? { marks: node.marks.map((mark) => ({ ...mark })) } : {}),
    }));
  });
}

// And back: an old newline is part of the text around it again, where that has the same marks.
export function joinNewlines(content) {
  const out = [];
  let after = false;
  for (const node of content || []) {
    const run = savedRun(node);
    const last = out.at(-1);
    const here = node.type === NEWLINE;
    if ((here || after) && last?.type === "text" && run.type === "text" && jsonEqual(last.marks || [], run.marks || [])) {
      out[out.length - 1] = { ...last, text: last.text + run.text };
    } else out.push(run);
    after = here;
  }
  return out;
}
