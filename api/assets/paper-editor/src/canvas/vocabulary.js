// vocabulary.js — Gyldendal parity stage E1: the PURE field-vocabulary decisions
// for a canvas that edits ONE schema field.
//
// A schema `richText` field with `"editor": "blocks"` declares what an author may
// put in it, in the shape Sanity's block-content registry uses:
//
//   { styles: ["normal","h2","h3","blockquote"], lists: ["bullet","number"],
//     marks: ["strong","em"], annotations: [{ name: "link" }], of: ["image"] }
//
// The server (Barkpark.PortableDoc.FieldVocabulary) is the truth and refuses an
// out-of-vocabulary op by name. The LiveView stamps the SAME declaration JSON on
// the canvas host as `data-vocabulary` (the twin of `data-constraints`), and this
// module turns it into the two calm client decisions — WITHOUT any DOM or
// ProseMirror import, so it unit-tests in plain Node like constraints.js:
//
//   1. slashItemsForVocabulary(items, vocab) — which slash rows to OFFER.
//   2. transactionVetoesVocabulary(tr, state, vocab) — the CALM VETO: a user edit
//      that would introduce an out-of-vocabulary node, heading level, list kind
//      or mark is dropped as a local no-op (a pasted h1 into an h2/h3-only field
//      simply does not land). Only NEWLY-introduced violations veto, so a doc the
//      server already holds never freezes the editor.
//
// Additive: an ABSENT `data-vocabulary` (null / "" / malformed) means "no field
// vocabulary" — nothing is filtered, nothing is vetoed, the paper canvas is
// byte-unchanged (the same D3 posture constraints.js keeps).

import { CONVERTIBLE_KINDS, CONVERTIBLE_NODE_KIND } from "./run-kinds.js";

const HEADING_STYLES = new Set(["h1", "h2", "h3", "h4", "h5", "h6"]);
const STYLE_TYPES = { normal: "paragraph", blockquote: "pullquote" };

// TipTap mark name → portable-doc inline type (convert.js keeps the same table).
const MARK_TO_PD = {
  bold: "strong",
  italic: "em",
  strike: "strikethrough",
  underline: "underline",
  highlight: "highlight",
  subscript: "sub",
  superscript: "sup",
  code: "code",
  link: "link",
  wikilink: "wikilink",
  blockref: "blockref",
  tag: "tag",
  valueref: "valueref",
};

function stringList(v) {
  return Array.isArray(v) ? v.filter((s) => typeof s === "string") : [];
}

// The declaration JSON → a normalized vocabulary, or null when there is none.
export function parseVocabulary(json) {
  if (json == null || json === "") return null;
  let parsed;
  try {
    parsed = typeof json === "string" ? JSON.parse(json) : json;
  } catch (_e) {
    return null;
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return null;
  const annotations = Array.isArray(parsed.annotations)
    ? parsed.annotations
        .map((a) => (a && typeof a === "object" ? a.name : a))
        .filter((n) => typeof n === "string")
    : [];
  // An annotation's schema title, by name (the link pill names it so: contract 1.14.0).
  const annotationTitles = {};
  for (const a of Array.isArray(parsed.annotations) ? parsed.annotations : []) {
    if (a && typeof a === "object" && typeof a.name === "string" && typeof a.title === "string" && a.title.trim()) annotationTitles[a.name] = a.title.trim();
  }
  const objects = objectEntries(parsed.of);
  return {
    styles: stringList(parsed.styles),
    lists: stringList(parsed.lists),
    marks: stringList(parsed.marks),
    annotations,
    annotationTitles,
    of: [...stringList(parsed.of), ...objects.map((o) => o.name)],
    objects,
    inlineObjects: inlineObjectEntries(parsed.inline),
  };
}

// Inline object types (task-85fee859cf3bfef6): a `blocks.inline` entry is
// `{name, title?, fields}`, or a bare name with no fields. The server admits
// the name inside prose and checks the fields (FieldVocabulary). An inline
// object is stored flat in a paragraph: `{type: name, ...fields}`.
function inlineObjectEntries(list) {
  if (!Array.isArray(list)) return [];
  const out = [];
  const seen = new Set();
  for (const e of list) {
    const name = typeof e === "string" ? e : e && typeof e === "object" && !Array.isArray(e) ? e.name : null;
    if (typeof name !== "string" || name === "" || seen.has(name)) continue;
    seen.add(name);
    const entry = typeof e === "object" ? e : {};
    out.push({
      name,
      title: typeof entry.title === "string" && entry.title !== "" ? entry.title : name,
      fields: Array.isArray(entry.fields) ? entry.fields.filter((f) => f && typeof f === "object" && typeof f.name === "string") : [],
    });
  }
  return out;
}

// The declared inline object type `name`, or null.
export function inlineObjectFor(vocab, name) {
  if (!vocab || !Array.isArray(vocab.inlineObjects)) return null;
  return vocab.inlineObjects.find((o) => o.name === name) || null;
}

// Custom object blocks (task-96fce87b7b71c288): a `blocks.of` entry may be
// `{name, title?, fields}` (Sanity's object array member). The server already
// admits the name as a block type and checks the fields
// (Barkpark.PortableDoc.FieldVocabulary); the canvas admits the same names.
function objectEntries(of) {
  if (!Array.isArray(of)) return [];
  return of
    .filter((e) => e && typeof e === "object" && !Array.isArray(e) && typeof e.name === "string" && e.name !== "")
    .map((e) => ({
      name: e.name,
      title: typeof e.title === "string" && e.title !== "" ? e.title : e.name,
      fields: Array.isArray(e.fields) ? e.fields : [],
    }));
}

// Portable-doc block types the vocabulary admits.
export function allowedBlockTypes(vocab) {
  const out = new Set();
  for (const s of vocab.styles) {
    if (HEADING_STYLES.has(s)) out.add("heading");
    else if (STYLE_TYPES[s]) out.add(STYLE_TYPES[s]);
  }
  if (vocab.lists.length > 0) out.add("list");
  for (const t of vocab.of) out.add(t);
  return out;
}

export function allowedHeadingLevels(vocab) {
  const out = new Set();
  for (const s of vocab.styles) if (HEADING_STYLES.has(s)) out.add(Number(s.slice(1)));
  return out;
}

// Portable-doc inline types the vocabulary admits (text always). A declared
// `internalLink` annotation (Sanity's link to a document) is portable-doc's
// `wikilink`: the same document link, stored as { target, docId } (FieldVocabulary).
export function allowedInlineTypes(vocab) {
  return new Set([
    "text",
    ...vocab.marks,
    ...vocab.annotations,
    ...(vocab.annotations.includes("internalLink") ? ["wikilink"] : []),
    ...(vocab.inlineObjects || []).map((o) => o.name),
  ]);
}

// May a TipTap mark of this name sit in the field? (A paste unwraps the ones that
// may not, keeping their text — paste-vocabulary.js.)
export function markAllowed(markName, vocab) {
  if (!vocab) return true;
  return allowedInlineTypes(vocab).has(MARK_TO_PD[markName] || markName);
}

// The portable-doc type a TipTap node JSON stands for, or null when unknown. A canvas node
// carries it on attrs.bpType. A turn-into keeps the stamp of the block it began as, so between
// the kinds the canvas turns into each other the node's own type counts, as run-node-core.js's
// classifyNode reads it: a paragraph turned into a heading is a heading.
export function pdTypeOf(node) {
  if (!node) return null;
  const a = node.attrs || {};
  const stamp = typeof a.bpType === "string" && a.bpType !== "" ? a.bpType : null;
  const prose = CONVERTIBLE_NODE_KIND[node.type];
  return prose && (!stamp || CONVERTIBLE_KINDS.has(stamp)) ? prose : stamp;
}

// A checklist is stored as a bulleted list, and the server counts it as one.
function listKind(node, vocab) {
  const kind = node.type === "orderedList" ? "number" : "bullet";
  return vocab.lists.includes(kind) ? null : `${kind === "number" ? "numbered" : "bulleted"} list`;
}

const LIST_NODES = new Set(["bulletList", "orderedList", "taskList"]);

// The list `node` and every list nested in it, depth-first.
function* listsOf(node) {
  if (LIST_NODES.has(node.type)) yield node;
  for (const child of Array.isArray(node.content) ? node.content : []) yield* listsOf(child);
}

// Every text node's marks under `node`, depth-first.
function* marksOf(node) {
  if (!node) return;
  if (node.type === "text" && Array.isArray(node.marks)) {
    for (const m of node.marks) yield m && m.type;
  }
  if (Array.isArray(node.content)) {
    for (const child of node.content) yield* marksOf(child);
  }
}

// Every inline object atom's stored type under `node`, depth-first.
function* inlineAtomTypesOf(node) {
  if (!node) return;
  if (node.type === "bpInlineOpaque") {
    const stored = node.attrs && node.attrs.node;
    if (stored && typeof stored.type === "string") yield stored.type;
  }
  if (Array.isArray(node.content)) {
    for (const child of node.content) yield* inlineAtomTypesOf(child);
  }
}

// The FIRST vocabulary violation in a doc JSON ({ type:"doc", content:[…] }), as
// a short reason string — or null when the doc is inside the vocabulary. Pure.
export function docVocabularyViolation(docJson, vocab) {
  return blockViolation(docJson, vocab) ?? listViolation(docJson, vocab);
}

const topNodes = (docJson) => (docJson && Array.isArray(docJson.content) && docJson.content) || [];

// The kinds of the lists inside lists, and of checklists. The server does not look inside a list, so a
// document may come with one of a kind the field lacks. It is judged apart: such a document is still
// held to the rest of its vocabulary.
function listViolation(docJson, vocab) {
  if (!vocab) return null;
  for (const node of topNodes(docJson)) {
    if (!LIST_NODES.has(node.type)) continue;
    for (const list of listsOf(node)) {
      const violation = listKind(list, vocab);
      if (violation) return violation;
    }
  }
  return null;
}

function blockViolation(docJson, vocab) {
  if (!vocab) return null;
  const types = allowedBlockTypes(vocab);
  const levels = allowedHeadingLevels(vocab);
  const inlines = allowedInlineTypes(vocab);
  for (const node of topNodes(docJson)) {
    const t = pdTypeOf(node);
    if (t == null) continue; // a node the canvas owns but the vocabulary cannot name (e.g. an empty seed paragraph shell)
    if (!types.has(t)) return `block type ${t}`;
    if (t === "heading") {
      const level = Number((node.attrs && node.attrs.level) || 1);
      if (!levels.has(level)) return `heading level ${level}`;
    }
    const listed = t === "list" && node.type !== "taskList" ? listKind(node, vocab) : null;
    if (listed) return listed;
    for (const markName of marksOf(node)) {
      const pd = MARK_TO_PD[markName] || markName;
      if (!inlines.has(pd)) return `inline ${pd}`;
    }
    // An inline object atom (bpInlineOpaque) carries its stored type.
    for (const kind of inlineAtomTypesOf(node)) {
      if (!inlines.has(kind)) return `inline ${kind}`;
    }
  }
  return null;
}

// THE CALM VETO. Only a NEWLY-introduced violation vetoes: a transaction that
// leaves the doc no worse than it was passes (a calm content edit inside a doc
// the server already holds), exactly the "only newly-broken" rule
// constraints.js applies to relative order.
export function transactionVetoesVocabulary(tr, state, vocab) {
  if (!vocab) return false;
  if (!tr || !tr.docChanged) return false;
  // Undo and redo go back to what the document already was, also what it came with.
  if (tr.getMeta?.("history$")) return false;
  // A paste is fitted before it gets here (paste-vocabulary.js). A list it left alone lands as it is.
  const pasted = tr.getMeta?.("paste") || tr.getMeta?.("bpPasted") || tr.getMeta?.("uiEvent") === "drop";
  const after = tr.doc.toJSON();
  let before;
  return [blockViolation, ...(pasted ? [] : [listViolation])].some((violation) => {
    if (violation(after, vocab) == null) return false;
    before ??= state && state.doc ? state.doc.toJSON() : {};
    return violation(before, vocab) == null;
  });
}

// The block a quote gesture (`> `, the slash menu's Quote) makes in this canvas. A
// field's `blockquote` STYLE is the portable-doc `pullquote` block (STYLE_TYPES, and the
// server's FieldVocabulary), so a field that admits the pullquote and not the plain
// blockquote gets a pullquote; everywhere else the plain quote (task-071f8c843336d12e).
export function quoteTypeFor(vocab) {
  if (!vocab) return "blockquote";
  const types = allowedBlockTypes(vocab);
  return !types.has("blockquote") && types.has("pullquote") ? "pullquote" : "blockquote";
}

// Which slash rows to OFFER: the canvas's insertable items narrowed to the
// vocabulary's block types. Compound "Starters" rows (whole subtrees) are never
// offered inside a field. An absent vocabulary passes the items through intact.
//
// A declared object block with no canvas item of its own gets a row of its own,
// marked `object: true`: the canvas inserts it as a verbatim block of that type
// (index.js _insertObjectBlock), and the server checks its fields.
export function slashItemsForVocabulary(items, vocab) {
  if (!vocab) return items;
  const types = allowedBlockTypes(vocab);
  const quoteAs = quoteTypeFor(vocab);
  // A declared object block wins over a same-named built-in (task-5bc7771edf30199a):
  // the built-in row is dropped and the declared one offered in its place.
  const declared = new Set((vocab.objects || []).map((o) => o.name));
  const kept = (items || [])
    .filter((it) => it && !it.compound && !declared.has(it.type))
    .filter((it) => types.has(it.type) || (it.type === "blockquote" && quoteAs === "pullquote"))
    // The Quote row stays a Quote row; the pick makes the block the field admits.
    .map((it) => (it.type === "blockquote" && quoteAs === "pullquote" ? { ...it, quoteAs } : it));
  const offered = new Set(kept.map((it) => it.type));
  const objectRows = (vocab.objects || [])
    .filter((o) => !offered.has(o.name))
    .map((o) => ({ group: "Blocks", type: o.name, label: o.title, hint: "◇", desc: "custom block", object: true }));
  // One row per DECLARED inline object type, and only those: picking it puts the
  // object at the caret inside the paragraph (index.js _insertInlineObject).
  const inlineRows = inlineSlashRows(vocab);
  return [...kept, ...objectRows, ...inlineRows];
}

// The slash / palette rows for the declared inline object types. `type` is
// prefixed so a row never collides with a block row of the same name.
export function inlineSlashRows(vocab) {
  return ((vocab && vocab.inlineObjects) || []).map((o) => ({
    group: "Inline",
    type: `inline:${o.name}`,
    label: o.title,
    hint: "◦",
    desc: "inside the paragraph",
    inline: o.name,
  }));
}
