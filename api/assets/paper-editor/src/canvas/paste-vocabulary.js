// paste-vocabulary.js — fit PASTED blocks to a field's vocabulary, node by node
// (task-76c5440175affe20).
//
// A field canvas carries its declared vocabulary on data-vocabulary, and the
// filterTransaction veto (vocabulary.js transactionVetoesVocabulary) drops a
// transaction that introduces anything outside it. That is right for a typed
// edit, and silent data loss for a paste: ONE out-of-vocabulary node (a markdown
// `> quote`, a table, a <pre>) took the whole clipboard with it, and a `code`
// block the veto cannot name landed only to be refused on save.
//
// fitBlocksToVocabulary(blocks, vocab) rewrites each pasted portable-doc block
// into the nearest shape the field admits, keeping its text:
//
//   heading at a level the field lacks → the nearest admitted level, else a paragraph
//   a list kind the field lacks        → the other kind, at every level (a checklist counts
//                                        as bulleted), else one paragraph per item, nested
//                                        items after their own
//   blockquote / pullquote             → the field's quote block, else a paragraph; the name
//                                        under it is a line after it, unless the copy ends before it
//   code                               → a paragraph with a code mark (plain when the
//                                        field has no code mark)
//   table                              → one paragraph per cell, header first
//   any other block                    → its words, by THE RULE
//
// and unwraps inline marks the field lacks (the text stays).
//
// THE RULE: of a pasted block that is not held, the words THE PAGE SHOWS land, in the order it shows them, and only
// they. Which they are, stands in one table, paste-shown.js; no key lands because it holds text. What the copy did not
// reach, above or below, does not land. When something the page shows did not land (a picture, a drawing), the block is
// named in `dropped`, as a person knows it, and so is any block the table does not know. A key the page does not show
// goes without a word. PURE: no DOM, no ProseMirror, so it unit-tests in plain Node.

import { WRAPS, asNamedNow, inlineShown, nameOf, rowOf, shownLine, tableRows } from "./paste-shown.js";
import { shownCode } from "./code-forms.js";
import { allowedBlockTypes, allowedHeadingLevels, allowedInlineTypes, quoteTypeFor } from "./vocabulary.js";
import { t } from "../i18n.js";

const LEAF_INLINES = new Set(["text", "code"]);
const NAMELESS = "an unknown block";
const IN_TEXT = "something in the text";

const isText = (value) => typeof value === "string" || typeof value === "number";
const LOCKED_IN = new Set(["blockref", "tag", "chip", "valueref"]); // they show a name of their own, never what is in them

// What a part of a line holds inside it. `content` is read as `children` is.
const kidsOf = (n) => [Array.isArray(n.content) ? n.content : null, n.children].find((kids) => (isText(kids) ? WRAPS.has(n.type) || n.type === "wikilink" : Array.isArray(kids) && kids.length) && !(kids === n.children && LOCKED_IN.has(n.type)));

// The text an inline part shows.
function shownText(n) {
  if (isText(n)) return String(n);
  if (Array.isArray(n)) return n.map(shownText).join("");
  if (!n || typeof n !== "object" || (!n.type && !kidsOf(n))) return "";
  if (n.type === "text") return [n.value, n.text].filter(isText).map(String).find((each) => each !== "") ?? "";
  if (n.type === "code") return isText(n.value) && n.value !== "" ? String(n.value) : shownText([kidsOf(n)].flat().map((kid) => (kid && typeof kid === "object" && !kid.type ? { ...kid, type: "text" } : kid)));
  return (n.type === "wikilink" && n.alias ? "" : shownText(kidsOf(n))) || inlineShown(n);
}
const plainText = (inline) => (isText(inline) || Array.isArray(inline) ? shownText(inline) : "");

// What a field keeps of each part of a line, beside its text. Any other key is seen by nobody.
const KEPT = { text: ["value", "text"], code: ["value"], link: ["href"], bold: [], italic: [], wikilink: ["target", "alias", "docId", "doc_id"], blockref: ["target", "anchor"], tag: ["name"], valueref: ["target", "field", "as", "fallback", "label"] };
function known(part) {
  if (!part || typeof part !== "object" || !(WRAPS.has(part.type) || Object.hasOwn(KEPT, part.type))) return part;
  const out = { type: part.type };
  for (const key of KEPT[part.type] ?? []) if (part[key] !== undefined) out[key] = part[key];
  return out;
}

// A mark may say the same in `attrs`, where the page and the editor look first. An address there has been through the
// check of our copy like any other (clipboard-slice.js safeAttrs).
function knownMark(mark) {
  const out = known(mark);
  const attrs = Object.entries(mark?.attrs ?? {}).filter(([key, value]) => KEPT[mark.type]?.includes(key) && value !== undefined);
  return out !== mark && attrs.length ? { ...out, attrs: Object.fromEntries(attrs) } : out;
}

const SAME_MARK = { bold: "strong", italic: "em", strike: "strikethrough", s: "strikethrough" };
// The marks a text has on itself, as a name or a record: those the field holds, and the writer's own line break (line-break.js). One it lacks would have the whole paste refused.
function heldMarks({ marks }, allowed) {
  const held = (Array.isArray(marks) ? marks : []).filter((mark) => mark?.type === "br" || allowed.has(SAME_MARK[mark?.type ?? mark] ?? mark?.type ?? mark)).map(knownMark);
  return held.length ? { marks: held } : {};
}

// Unwrap the marks the field lacks. Text always survives; a part that shows no text is told of in `dropped`.
function fitInline(inline, allowed, dropped = []) {
  if (isText(inline)) return inline === "" ? [] : [{ type: "text", value: String(inline) }];
  if (!Array.isArray(inline)) return [];
  const out = [];
  for (const n of inline) {
    if (isText(n)) out.push(...fitInline(n));
    else if (Array.isArray(n)) out.push(...fitInline(n, allowed, dropped));
    if (!n || typeof n !== "object" || Array.isArray(n)) continue;
    if (n.type === "text") {
      out.push({ ...(n.value === undefined && isText(n.text) ? { type: "text", value: String(n.text) } : known(n)), ...heldMarks(n, allowed) });
    } else if (n.type === "code") {
      const value = shownText(n);
      if (value) out.push(allowed.has("code") ? { ...known(n), value } : { type: "text", value });
    } else if (allowed.has(n.type) && !LEAF_INLINES.has(n.type)) {
      const kids = kidsOf(n);
      out.push(kids ? { ...known(n), children: fitInline(kids, allowed, dropped) } : known(n));
    } else if (kidsOf(n) && !(n.type === "wikilink" && n.alias)) {
      out.push(...fitInline(kidsOf(n), allowed, dropped));
    } else {
      const text = shownText(n);
      if (text) out.push({ type: "text", value: text });
      else if (n.type && !Array.isArray(n.children) && Object.entries(n).some(([key, value]) => key !== "type" && holds(value))) dropped.push(IN_TEXT);
    }
  }
  return out;
}

const paragraph = (id, content) => ({ id, type: "paragraph", content });

// A fresh id for the extra paragraphs one block becomes (table cells, list items).
function childId(id, i) {
  return i === 0 || id == null ? id : `${id}-${i}`;
}

const holds = (value) => (Array.isArray(value) ? value.some(holds) : value && typeof value === "object" ? Object.values(value).some(holds)
  : typeof value === "string" ? value.trim() !== "" : typeof value === "number");
const isLine = (part) => part.type !== "paragraph" || plainText(part.content).trim() !== "";

function holdsAny(holder, part) {
  const value = part.each ? part.each(holder) : part.blocks ? part.blocks(holder) : part.words ? part.words(holder) : holder[part];
  return part.words || typeof part === "string" ? plainText(value).trim() !== "" : Array.isArray(value) && value.some(Boolean);
}

// What `row` says is shown of `holder` (a block, or a record in one), as blocks the field holds. `open`, `end`: how
// many levels inside of it the copy began and ended. `body`: what stands between, already fitted.
function wordsOf(holder, row, field, open, end, body) {
  if (row.when && !row.when(holder)) return { blocks: [], dropped: [] };
  const dropped = [];
  const lines = (part, from, to) => {
    if (part.each) {
      const records = part.each(holder);
      return records.flatMap((record, i) => {
        const inner = wordsOf(record, part, field, i ? 0 : from, i < records.length - 1 ? 0 : to);
        dropped.push(...inner.dropped);
        return inner.blocks;
      });
    }
    if (part.blocks) {
      const held = part.blocks(holder);
      const fitted = fitBlocksToVocabulary(Array.isArray(held) ? held : [], field.vocab, false, from, to);
      dropped.push(...fitted.dropped);
      return fitted.blocks.filter(isLine);
    }
    const value = part.words ? part.words(holder) : isText(holder[part]) ? holder[part] : "";
    return [paragraph(null, fitInline(value, field.allowed, dropped))].filter(isLine);
  };
  const all = (parts) => (parts ?? []).flatMap((part) => lines(part, 0, 0));
  // The copy began in the first part that holds anything, and ended in the last.
  const held = (row.in ?? []).filter((part) => holdsAny(holder, part));
  const inside = body ?? held.flatMap((part) => lines(part, part === held[0] ? open - 1 : 0, part === held[held.length - 1] ? end - 1 : 0));
  // What stands above is not copied when the copy began inside, nor what stands below when it ended there.
  const blocks = [...(open > 0 ? [] : all(row.over)), ...inside, ...(end > 0 ? [] : all(row.under))];
  return { blocks, dropped };
}

// The inline content of a table cell: `content` when it is a list, else `text`, or the cell itself. The one text that
// lands though the page leaves it blank: `content` that is a bare text, in a cell or a list item. It is the cell's own.
function partInline(part) {
  if (!part || typeof part !== "object" || Array.isArray(part)) return part;
  if (Array.isArray(part.content)) return part.content.flatMap((n) => (n?.type === "paragraph" ? n.content ?? [] : [n]));
  return isText(part.content) ? part.content : part.text;
}

const partLines = (part, field, dropped) => [paragraph(null, fitInline(partInline(part), field.allowed, dropped))].filter(isLine);

const LISTS = new Set(["bulletList", "orderedList", "taskList"]);
const isList = (node) => LISTS.has(node.type);

// A stored list item holds one line and then lists. Does this pasted node (editor JSON) hold an item with more, or no item?
export function holdsMore(node) {
  return isList(node) && (!node.content?.length || node.content.some((item) =>
    (item.content ?? []).some((part, i) => (isList(part) ? holdsMore(part) : i > 0 || part.type !== "paragraph"))));
}

// A pasted list as the nodes that hold all of it, in order: what an item cannot hold stands on its own after
// it, and the list goes on in a new one, with its numbers. An item that starts with a list, as a browser copies an inner one,
// gets the empty line it lacks; one that starts with a heading has that as its line. Any other node is
// answered as it is.
export function spreadList(node) {
  if (!isList(node)) return [node];
  const out = [];
  let open = null; // the list being filled
  let number = node.attrs?.start ?? 1;
  const add = (item) => {
    if (!open) out.push((open = { ...node, ...(node.type === "orderedList" && { attrs: { ...node.attrs, start: number } }), content: [] }));
    open.content.push(item);
    number += 1;
  };
  for (const item of node.content ?? []) {
    const parts = item.content ?? [];
    const [first] = parts;
    const line = first?.type === "paragraph" ? first : { type: "paragraph", ...(first?.type === "heading" && { content: first.content }) };
    const rest = first && ["paragraph", "heading"].includes(first.type) ? parts.slice(1) : parts;
    let held = null; // the item, while lists can still go into it
    if (rest === parts && first && !isList(first)) open = null;
    else add((held = { ...item, content: [line] }));
    for (const part of rest) for (const piece of spreadList(part)) {
      if (held && isList(piece)) held.content.push(piece);
      else {
        out.push(piece);
        held = open = null;
      }
    }
  }
  return out;
}

const itemsOf = ({ items }) => (Array.isArray(items) ? items : isText(items) ? [String(items)] : []);
const EVERY_KIND = { lists: ["bullet", "number"] };

// A list in a field that holds one kind or both: of a kind it holds, at every level, with its items. A
// checklist where only numbers are held loses its boxes.
function fitList(list, field, plain, dropped) {
  const { vocab, allowed } = field;
  const want = list.ordered ? "number" : "bullet";
  const kind = vocab.lists.includes(want) ? want : vocab.lists.includes("bullet") ? "bullet" : "number";
  const unboxed = plain && list.task === true && kind === "number";
  const items = itemsOf(list).map((it) => {
    if (Array.isArray(it)) return fitInline(it, allowed, dropped);
    if (!it || typeof it !== "object") return it;
    const out = { ...it };
    if (unboxed) delete out.checked;
    if (Array.isArray(it.content)) out.content = fitInline(it.content, allowed, dropped);
    // A stored item shows its line and the lists in it. Anything else in it would be stored where nobody sees it.
    if (Array.isArray(it.children)) out.children = it.children.flatMap((child) => {
      if (Array.isArray(child?.items)) return [fitList(child, plain ? field : { ...field, vocab: { ...vocab, ...EVERY_KIND } }, plain, dropped)];
      if (child && typeof child === "object") dropped.push(droppedName(asNamedNow(child).type));
      return [];
    });
    return out;
  });
  const out = { ...list, ordered: kind === "number", items };
  if (unboxed) delete out.task;
  if (plain && kind !== "number") delete out.start;
  return out;
}

// Every item of a list the field does not hold, as paragraphs, each followed by what is nested in it.
function itemLines(block, field, dropped) {
  return itemsOf(block).flatMap((it) => [
    ...partLines(it && typeof it === "object" && !Array.isArray(it) && !isText(it.content) ? shownLine(it) : it, field, dropped),
    ...(Array.isArray(it?.children) ? it.children.flatMap((child) => {
      const inner = fitBlocksToVocabulary([child], field.vocab);
      dropped.push(...inner.dropped);
      return inner.blocks;
    }) : []),
  ]);
}

function nearestLevel(level, levels) {
  const sorted = [...levels].sort((a, b) => Math.abs(a - level) - Math.abs(b - level) || b - a);
  return sorted[0];
}

// The words of these were here before, with an article.
const DROP_NAMES = { Image: "an image", Video: "a video", Embed: "an embed", Diagram: "a diagram" };
export const QUOTE_NAME = "the name on a quote";

function droppedName(type) {
  const name = nameOf(type);
  return name ? DROP_NAMES[name] ?? `block:${name}` : NAMELESS;
}

// `plain`: the paste is nothing but ordinary text (plain-paste.js). Any other keeps the lists inside its lists as they are.
// `open`, `end`: how many levels inside of the first block the copy began, and of the last block it ended.
export function fitBlocksToVocabulary(blocks, vocab, plain = false, open = 0, end = 0) {
  if (!vocab || !Array.isArray(blocks)) return { blocks: blocks || [], dropped: [] };
  const types = allowedBlockTypes(vocab);
  const levels = allowedHeadingLevels(vocab);
  const allowed = allowedInlineTypes(vocab);
  const quoteAs = quoteTypeFor(vocab);
  const field = { vocab, allowed };
  const out = [];
  const dropped = [];

  blocks.forEach((stored, index) => {
    if (!stored || typeof stored !== "object") return;
    const block = asNamedNow(stored);
    const t = block.type;
    const [from, to] = [index ? 0 : open, index < blocks.length - 1 ? 0 : end];
    // The block as the words the page shows, and its name when that is not all it shows.
    const unpack = (body, bodyDropped = []) => {
      const row = rowOf(t);
      if (!row) return dropped.push(NAMELESS);
      const fitted = wordsOf(block, row, field, from, to, body);
      let own = fitted.blocks.some((part) => part.id === block.id) ? 1 : 0;
      out.push(...fitted.blocks.map((part) => ({ ...part, id: part.id ?? childId(block.id, own++) })));
      dropped.push(...bodyDropped, ...fitted.dropped);
      if ((!row.when || row.when(block)) && row.unsaid?.(block)) dropped.push(droppedName(t));
    };

    if (t === "paragraph") {
      const { text, ...rest } = block;
      out.push({ ...(text === undefined ? block : rest), content: fitInline(shownLine(block), allowed, dropped) });
    } else if (t === "heading") {
      const level = Number(block.level || 1);
      if (types.has("heading") && levels.size) out.push({ ...block, level: levels.has(level) ? level : nearestLevel(level, levels) });
      else out.push(paragraph(block.id, fitInline(plainText(shownLine(block)))));
    } else if (t === "list" && vocab.lists.length) {
      out.push(fitList(block, field, plain, dropped));
    } else if (t === "list") {
      const inner = [];
      unpack(itemLines(block, field, inner), inner);
    } else if (t === "blockquote" || t === "pullquote") {
      const content = fitInline(shownLine(block), allowed, dropped);
      // Nobody sees the name that is kept on a pullquote, so it does not land; it is told of when the copy reached it.
      if (t === "pullquote" && to <= 0 && plainText(block.cite).trim()) dropped.push(QUOTE_NAME);
      // The name under a quote is a line after it, unless the field has no line to put it on.
      if (types.has(t) && !types.has("paragraph")) out.push({ ...block, content });
      else unpack([types.has(t) || types.has(quoteAs) ? { id: block.id, type: types.has(t) ? t : quoteAs, content } : paragraph(null, content)]);
    } else if (t === "code" && !types.has("code")) {
      const value = shownCode(block);
      unpack(value.trim() ? [paragraph(null, [{ type: allowed.has("code") ? "code" : "text", value }])] : []);
    } else if (t === "table" && !types.has("table")) {
      const inner = [];
      unpack(tableRows(block).flatMap((row) => row.flatMap((cell) => partLines(cell, field, inner))), inner);
    } else if (types.has(t)) {
      out.push(block);
    } else {
      unpack();
    }
  });
  return { blocks: out, dropped };
}

// Would these blocks need fitting? A cheap pre-check so an in-vocabulary paste
// keeps ProseMirror's native slice (and its open ends) untouched.
export function blocksNeedFitting(blocks, vocab, plain) {
  if (!vocab || !Array.isArray(blocks)) return false;
  const fitted = fitBlocksToVocabulary(blocks, vocab, plain);
  return fitted.dropped.length > 0 || JSON.stringify(fitted.blocks) !== JSON.stringify(blocks);
}

// The notice for what a paste had to leave out, or null. Its words ride the
// canvas strings (StudioLocale.component_strings(:paper_canvas)). When nothing landed
// the first sentence, that the text was pasted, is not said.
export function droppedNotice(dropped, landed = true) {
  if (!dropped || !dropped.length) return null;
  const counts = new Map();
  for (const d of dropped) counts.set(d, (counts.get(d) || 0) + 1);
  // Each entry is an English key ("an image") or `block:` and the name of a kind of block; both translate.
  const name = (d) => (d.startsWith("block:") ? t("a %{type} block", { type: t(d.slice(6)) }) : t(d));
  const parts = [...counts].map(([d, n]) => (n === 1 ? name(d) : t("%{what} (×%{count})", { what: name(d), count: n })));
  const said = t("Pasted the text. Left out: %{what}. Add it separately: drag the image file in, or insert the block from the menu.", { what: parts.join(", ") });
  return landed ? said : said.slice(said.indexOf(". ") + 2);
}
