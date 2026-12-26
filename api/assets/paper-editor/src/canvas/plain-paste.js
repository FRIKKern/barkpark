// plain-paste.js — is a paste nothing but ordinary text?
//
// Only such a paste is taken apart or put after a list (canvas-methods-paste-media.js). Paragraphs, headings and list
// items with text, line breaks, and the marks the field has: nothing else, or the paste goes the way it always did.
// It is judged on what comes in, before anything is cleaned or fitted, and what is not known here is not ordinary.

import { DOMParser as PMDOMParser } from "@tiptap/pm/model";
import { markAllowed } from "./vocabulary.js";

const TAGS = /^(A|B|BR|CODE|DEL|DIV|EM|H[1-6]|I|LI|MARK|OL|P|S|SPAN|STRIKE|STRONG|SUB|SUP|U|UL)$/;
// They say how the text looks or where it leads. Any other attribute may hold words, as a title or a value does.
const ATTRIBUTES = /^(align|aria-level|class|dir|href|id|lang|name|rel|role|start|style|target|type|xml:lang)$/;

// The clipboard's HTML, read once for all who only look at it (paste-says.js): in a long paste each reading costs. Nobody
// may change what comes back. It is kept until the paste's own event is over, and only for the very same HTML.
let last = null;
export function readHTML(html) {
  if (last?.html !== html) {
    last = { html, body: new DOMParser().parseFromString(html, "text/html").body };
    queueMicrotask(() => { last = null; });
  }
  return last.body;
}

export function plainHTML(html) {
  if (!html) return true;
  const body = readHTML(html);
  return [...body.querySelectorAll("*")].every((el) => {
    // Word ends every paragraph with an empty one of these.
    if (el.tagName === "O:P") return el.textContent.trim() === "" && !el.childElementCount;
    return TAGS.test(el.tagName) && [...el.attributes].every(({ name }) => ATTRIBUTES.test(name));
  });
}

// Markdown is read without its numbers: a list is the numbered lines that follow each other, and counts from 1. So one
// that would get other numbers than it has is not ordinary: "2024. A year", or steps with text between them. (All 1 is
// the Markdown way to write a list that counts.)
export function countsFromOne(markdown) {
  let place = 0;
  let ones = true;
  return markdown.split(/\r\n?|\n/).every((line) => {
    const digits = /^(\d+)[.)]\s/.exec(line)?.[1];
    if (!digits) place = 0;
    else {
      const number = Number(digits);
      place += 1;
      ones = number === 1 && (place === 1 || ones);
      return ones || number === place;
    }
    return true;
  });
}

const NODES = new Set(["text", "hardBreak", "bpNewline", "paragraph", "heading", "bulletList", "orderedList", "listItem"]);
const MARKS = new Set(["bold", "code", "highlight", "italic", "link", "strike", "subscript", "superscript", "underline"]);
const NAMES = new Set(["bpId", "bpType", "textAlign", "type"]); // attributes whose string is a name
const STORED = new Set(["block", "children", "content", "href", "id", "item", "items", "level", "ordered", "path", "start", "text", "type", "value"]);

// What an ordinary block carries of its stored form: nothing under a key that is not its text or its shape.
const known = (value) => (Array.isArray(value) ? value.every(known)
  : !value || typeof value !== "object" || Object.entries(value).every(([key, part]) => STORED.has(key) && known(part)));

export function plainNodes(content, vocab) {
  let plain = true;
  const look = (node) => {
    const { name } = node.type;
    const { attrs } = node;
    if (!NODES.has(name)) plain = false;
    // Its first number would go with the numbers.
    if (name === "orderedList" && (attrs.start ?? 1) !== 1 && vocab && !vocab.lists.includes("number")) plain = false;
    for (const [key, value] of Object.entries(attrs)) if (value != null && !(typeof value === "string" ? NAMES.has(key) : known(value) && value !== true)) plain = false;
    for (const mark of node.marks) if (!MARKS.has(mark.type.name) || !markAllowed(mark.type.name, vocab)) plain = false;
  };
  content.descendants(look);
  return plain;
}

// Is the HTML itself ordinary, the marks it becomes included? `clean`: the same HTML, ready to parse.
export const ordinaryHTML = (html, clean, schema, vocab) => plainHTML(html)
  && plainNodes(PMDOMParser.fromSchema(schema).parse(new DOMParser().parseFromString(clean(html), "text/html").body).content, vocab);
