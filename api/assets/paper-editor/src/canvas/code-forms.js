// code-forms.js — the four keys a code block's code may be stored under.
//
// The readers (compose.ex code_source/1, code.go codeSource, inline.tsx codeSource) show the first that is not
// blank, in this order; api/test/support/fixtures/code-source-aliases.json holds all of us to it. The editor shows
// that one and writes in that one. No code is moved to another key, and no other key is touched.
//
// So a code node has an attribute for each key, null where the block has none, and `bpCodeRest` for what else the
// block holds, such as the emphasis on its lines.

import { canonicalJSON } from "./projection-json.js";

export const CODE_FORMS = ["value", "code", "content", "text"];

const str = (value) => (typeof value === "string" ? value : typeof value === "number" ? String(value) : "");
const blank = (text) => text.trim() === "";
const same = (a, b) => canonicalJSON(a ?? null) === canonicalJSON(b ?? null);
// Something to show and to write in. Anything else under one of the keys stays among the rest.
const isForm = (value) => typeof value === "string" || typeof value === "number" || Array.isArray(value);

// One form as text. `content` is a list of inline nodes.
export function textOf(form) {
  if (!Array.isArray(form)) return str(form);
  return form.map((node) => (typeof node === "string" ? node : str(node?.value) || str(node?.text))).join("");
}

// The key of the code that is shown, in a block or in a node's attributes.
export function shownKey(forms) {
  return CODE_FORMS.find((key) => !blank(textOf(forms?.[key]))) ?? CODE_FORMS.find((key) => isForm(forms?.[key])) ?? "value";
}

// An author who empties the box to write anew must not find the next form there under their fingers. So the box stays
// with its form while that one, and every one before it, is empty.
export const staysWith = (key, forms) => CODE_FORMS.slice(0, CODE_FORMS.indexOf(key) + 1).every((one) => blank(textOf(forms?.[one])));

export const shownCode = (forms) => textOf(forms?.[shownKey(forms)]);

// Does it hold other code than what it shows?
export function hasOtherCode(forms) {
  const shown = shownCode(forms);
  return CODE_FORMS.some((key) => !blank(textOf(forms?.[key])) && textOf(forms[key]) !== shown);
}

// `text` in the shape the form has: a list stays a list.
export const inShape = (form, text) => (!Array.isArray(form) ? text : text === "" ? [] : [{ type: "text", value: text }]);

const NOT_REST = new Set(["id", "type", "locked", "role"]);

// What a block, or HTML from anywhere, holds beside its code and its language; null for nothing.
export function codeRest(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return null;
  const rest = Object.entries(body).filter(([key, value]) => !NOT_REST.has(key)
    && !(CODE_FORMS.includes(key) && isForm(value)) && !(key === "lang" && (value == null || typeof value === "string")));
  return rest.length ? Object.fromEntries(rest) : null;
}

const formOf = (value) => (isForm(value) ? value : null);

// A stored block as the attributes of its node. Only `value` is said to be missing; the others are when they are not there.
export function codeAttrs(block) {
  const attrs = { value: formOf(block?.value) };
  for (const key of CODE_FORMS.slice(1)) if (isForm(block?.[key])) attrs[key] = block[key];
  if (typeof block?.lang === "string" && block.lang !== "") attrs.lang = block.lang;
  // A block with no code key at all is not a new one, whose code will be in `value`: {} says so.
  const rest = codeRest(block) ?? (CODE_FORMS.some((key) => key in (block ?? {})) ? null : {});
  if (rest) attrs.bpCodeRest = rest;
  return attrs;
}

// And back: everything but id and type. Nodes come from the clipboard too, so what is no form of code, and what
// would name or place a block, goes no further than here.
export function codeBody(attrs) {
  const body = { ...codeRest(attrs?.bpCodeRest) };
  for (const key of CODE_FORMS) if (isForm(attrs?.[key])) body[key] = attrs[key];
  if (typeof attrs?.lang === "string" && attrs.lang) body.lang = attrs.lang;
  return body;
}

// What the author did to the code between two nodes: { key: form }. `next.bpCodeWrote` names the forms their own steps
// touched, undo included (pending-input.js): those are theirs. For the rest, they write in the code that is shown, and
// come to the next one only by emptying it, so what stands behind the shown one is not theirs. An older copy of the
// block, back by undo, may lack a key or hold an old one there: nobody here did that.
export function writtenForms(prev, next) {
  const shown = CODE_FORMS.findIndex((key) => !blank(textOf(next?.[key])));
  const wrote = (key) => next?.bpCodeWrote?.includes(key) ?? false;
  return Object.fromEntries(CODE_FORMS.filter((key, at) => !same(prev?.[key], next?.[key])
    // A key can not be taken away again. The first code in a block, undone, is sent as emptied.
    && (wrote(key) || (next?.[key] != null && (shown < 0 || at <= shown)))).map((key) => [key, next[key] ?? inShape(prev[key], "")]));
}

// Two people have written in one block, and the other's code would stand where the author's was shown.
export function codesClash(base, mine, theirs) {
  const changed = (block) => CODE_FORMS.some((key) => !same(base[key], block[key]));
  const [was, my, their] = [base, mine, theirs].map(shownCode);
  return changed(mine) && changed(theirs) && their !== was && their !== my;
}

// Two nodes that hold the same, however nothing is written.
const orNothing = (value) => (value === "" ? null : value);
export const sameCode = (a, b) => ["lang", "bpCodeRest", ...CODE_FORMS].every((key) => same(orNothing(a?.[key]), orNothing(b?.[key])));

// As a text field holds it.
export const asLines = (text) => text.replace(/\r\n?/g, "\n");

// `typed`, a code block that says its code and language alone, written over the block with its id. `unwritten` is what
// the block itself reads as in a text field, where a \r goes missing: that is no edit.
export function retypedCode(block, typed, unwritten) {
  const { id, type, value, lang, ...more } = typed;
  if (typeof value !== "string" || Object.keys(more).length) return typed;
  const { id: _id, type: _type, lang: had, ...body } = block;
  const key = shownKey(body);
  if (value !== unwritten) body[key] = inShape(body[key], value);
  return { id, type, ...body, ...(lang ? { lang } : had == null || typeof had === "string" ? {} : { lang: had }) };
}
