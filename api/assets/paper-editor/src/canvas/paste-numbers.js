// paste-numbers.js — did the numbered items of pasted HTML keep their numbers?
//
// A list here shows 1, 2, 3 from its start, and nothing else. What the clipboard showed is read from its lists, and from
// the markers Word writes as text: "1.1", "(1)", "a)", "Step 1:". An item has kept its number when a line the paste put
// in reads its words and shows that number, or has Word's marker as text. The same words may stand on more lines: it is
// enough that one of them does, for each item. `read` gives a text as paste-says.js compares it.

const BLOCK = /^(BLOCKQUOTE|DIV|H[1-6]|OL|P|PRE|TABLE|UL)$/;
const LIST = /^(OL|UL)$/;
const IGNORED = /mso-list: ?Ignore/i;
const WORD_LINES = ["p", "h1", "h2", "h3", "h4", "h5", "h6"].map((tag) => `${tag}[style*='mso-list' i]`).join();
const SIGNS_FONT = /(wing|web)dings|symbol/i;

// The text of a node without `parts`.
function textWithout(node, parts) {
  if (node.nodeType === 8 || parts.includes(node)) return "";
  if (!parts.some((part) => node.contains(part))) return node.textContent;
  return [...node.childNodes].map((child) => textWithout(child, parts)).join("");
}

// The text of an item's first line, without the marker Word wrote before it.
function firstLine(el, marker = []) {
  let text = "";
  for (const node of el.childNodes) {
    const block = node.nodeType === 1 && BLOCK.test(node.tagName);
    if (block && text.trim()) break;
    if (block) return LIST.test(node.tagName) ? "" : firstLine(node, marker);
    text += textWithout(node, marker);
  }
  return text;
}

// Word's lines: what is marked in each as no text of its, and the fonts of signs in it, on the line itself too.
function wordLines(body) {
  const lines = new Map([...body.querySelectorAll(WORD_LINES)].map((line) => [line, { ignored: [], fonts: [] }]));
  const lineOf = (el) => (!el || lines.has(el) ? lines.get(el) : lineOf(el.parentElement));
  for (const el of body.querySelectorAll("[style], [face]")) {
    const style = el.getAttribute("style") || "";
    if (IGNORED.test(style)) lineOf(el)?.ignored.push(el);
    if (SIGNS_FONT.test(style || el.getAttribute("face") || "")) lineOf(el)?.fonts.push(el);
  }
  return lines;
}

// The marker Word wrote before a line: the parts it stands in, and what it reads. A bullet, which may be a letter in a
// font of signs, reads "".
function wordMarker(line, { ignored, fonts }) {
  const parts = [];
  let inside = false;
  for (const node of line.childNodes) {
    if (node.nodeType === 8 && /^\[(if\s+!supportLists|endif)/i.test(node.data.trim())) inside = /^\[if/i.test(node.data.trim());
    else if (inside && node.nodeType !== 8) parts.push(node);
  }
  for (const span of ignored) if (!parts.some((part) => part.contains(span))) parts.push(span);
  const label = parts.map((part) => part.textContent).join("").replace(/\s+/g, " ").trim();
  // The font may stand on the marker, on what is in it, or on what is around it.
  const sign = label === "o" || !/[\p{L}\p{N}]/u.test(label) || parts.some((part) => fonts.some((el) => el.contains(part) || part.contains(el)));
  return { parts, label: sign ? "" : label };
}

const plainNumber = (marker) => (/^(0|[1-9]\d{0,8})[.)]$/.test(marker) ? parseInt(marker, 10) : null);

// What a style says an item has before it: "number", "label" (a letter, a roman number and the like) or "sign". Undefined
// for one that does not say, such as `inside` or `inherit`.
const LABELS = /^((lower|upper)-(alpha|latin|roman|greek|armenian)|decimal-leading-zero|armenian|georgian|hebrew|hiragana|katakana|cjk-.+)$/;
const NO_NUMBER = /^(none|disc|circle|square|initial|disclosure-open|disclosure-closed|sign)$/;
function saidBy(el) {
  const [, value] = /list-style(?:-type)?\s*:((?:"[^"]*"|'[^']*'|\([^)]*\)|[^;"'(])*)/i.exec(el.getAttribute("style") || "") ?? [];
  if (!value) return undefined;
  const names = value.toLowerCase().replace(/"[^"]*"|'[^']*'|url\([^)]*\)/g, " sign ").trim().split(/\s+/);
  if (names.includes("decimal")) return "number";
  if (names.some((name) => LABELS.test(name))) return "label";
  return names.some((name) => NO_NUMBER.test(name)) ? "sign" : undefined;
}

// The number each item of the lists shows: null for another label, and none for a sign. A row of a block of our own,
// such as a step (rows-node.js), is no item: its number is the look of the block, and is not told of where only its
// words land.
function listNumbers(body) {
  const shown = new Map();
  for (const list of body.querySelectorAll("ol, ul")) {
    const items = [...list.childNodes].filter((el) => el.tagName === "LI" && !el.dataset.bpType);
    const step = list.hasAttribute("reversed") ? -1 : 1;
    const start = parseInt(list.getAttribute("start"), 10);
    const letters = list.tagName === "OL" && /^[ai]$/i.test(list.getAttribute("type") || "") ? "label" : undefined;
    const kind = saidBy(list) ?? letters ?? (list.tagName === "OL" ? "number" : "sign");
    let number = Number.isNaN(start) ? (step < 0 ? items.length : 1) : start;
    for (const item of items) {
      const own = parseInt(item.getAttribute("value"), 10);
      if (!Number.isNaN(own)) number = own;
      const its = saidBy(item) ?? kind;
      if (its !== "sign") shown.set(item, its === "number" ? number : null);
      number += step;
    }
  }
  return shown;
}

// The numbered items of a clipboard's `html`, in order. `body` is what it reads as: others read it too, and nothing here
// changes it. `number` is null where a list here cannot show the label, and `label` is what Word wrote.
export function numberedItems(html, body, read) {
  if (!/<li|mso-list/i.test(html)) return [];
  const numbers = listNumbers(body);
  const lines = /mso-list/i.test(html) ? wordLines(body) : new Map();
  const items = [];
  for (const el of body.querySelectorAll(lines.size ? `li, ${WORD_LINES}` : "li")) {
    const { parts, label } = lines.has(el) ? wordMarker(el, lines.get(el)) : { label: "" };
    const number = label ? plainNumber(label) : numbers.get(el);
    const text = read(firstLine(el, parts));
    if (number !== undefined && text) items.push({ text, number, label });
  }
  return items;
}

// The lines in those places, with the number each shows. `old`: it goes on with the numbers of a list that stood there.
function linesIn(doc, places, read) {
  const lines = [];
  let seen = -1; // the paste may have written two places in one line
  let item = null; // the one around the line, and the list around that
  const starts = new Map(); // where each list stands
  for (const [from, to] of places) if (to > from) doc.nodesBetween(from, to, (node, pos, parent, index) => {
    if (node.type.name === "orderedList") starts.set(node, pos);
    if (node.type.name === "listItem") item = { list: parent, index };
    if (!node.isTextblock || pos <= seen) return;
    seen = pos;
    const line = { text: read(node.textContent), number: null, old: false };
    if (parent.type.name === "listItem" && index === 0) {
      const { list } = item;
      if (list.type.name === "orderedList") {
        const start = starts.get(list);
        line.number = (list.attrs.start ?? 1) + item.index;
        line.old = !places.some((place) => place[0] <= start && start < place[1]);
      }
    }
    lines.push(line);
  });
  return lines;
}

// The items that show another number or label than they had, or none. One whose words are not there is not answered: they
// are missing, and that is told.
export function changedNumbers(items, doc, places, read) {
  if (!items.length) return [];
  const lines = linesIn(doc, places, read);
  const there = new Map(); // how many lines read this, and show that number
  const count = (key, by) => there.set(key, (there.get(key) ?? 0) + by);
  const take = (key) => there.get(key) > 0 && (count(key, -1), true);
  const keyOf = (text, number) => `${number} ${text}`;
  const texts = new Map(); // text → does one of its lines go on with old numbers?
  for (const { text, number, old } of lines) {
    count(keyOf(text, number), 1);
    texts.set(text, texts.get(text) || old);
  }
  return items.filter(({ text, number, label }, i) => {
    if (number !== null && take(keyOf(text, number))) return false;
    if (label && take(keyOf(read(label + text), null))) return false;
    // The first and the last line of a paste can become one with the line they land in. The first is a part of that line.
    const [first, last] = [lines[0], lines.at(-1)];
    const joined = !!first && i === 0 && first.text !== text && (first.text.endsWith(text) || (lines.length === 1 && first.text.includes(text)));
    if (joined) return number === null || (first.number !== null && first.number !== number && !first.old);
    const ends = !!last && i === items.length - 1 && last.text !== text && last.text.startsWith(text);
    if (ends && number !== null && (last.number === number || last.old)) return false; // whatever else reads the same
    return texts.has(text) ? number === null || !texts.get(text) : ends;
  });
}
