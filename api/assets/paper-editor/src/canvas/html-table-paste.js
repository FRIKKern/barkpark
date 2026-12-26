import { t } from "../i18n.js";
import { stripPastedImages } from "./clipboard-paste-policy.js";
import { cleanPastedHTML } from "./paste-html.js";
import { plainPasteKeys } from "./paste-says.js";
import { ordinaryHTML } from "./plain-paste.js";
import { allowedBlockTypes } from "./vocabulary.js";
import { normalizeWordListHTML } from "./word-paste.js";

// Pasted HTML, ready to parse: `html`, how many images were left out (`count`), and `asText` when
// it held a table and the vocabulary holds none, so its cells are paragraphs now.
export function preparePastedHTML(raw, vocab, schema) {
  if (!vocab || allowedBlockTypes(vocab).has("table") || !holdsTable(raw, vocab, schema)) {
    return { ...stripPastedImages(cleanPastedHTML(raw)), asText: false };
  }
  // Before the cleaning, which takes a table inside a quote apart.
  const { html, count } = stripPastedImages(normalizeWordListHTML(raw));
  return { html: cleanPastedHTML(tablesAsParagraphs(html)), count, asText: true };
}

// The word may also stand in a comment beside ordinary text: then there is no table.
const cleaned = (html) => cleanPastedHTML(normalizeWordListHTML(html));
const holdsTable = (html, vocab, schema) => !!html && /<table[\s>]/i.test(html) && !ordinaryHTML(html, cleaned, schema, vocab);

const LINE = /^(ADDRESS|ARTICLE|ASIDE|BLOCKQUOTE|CAPTION|CENTER|DD|DETAILS|DIV|DL|DT|FIELDSET|FIGCAPTION|FIGURE|FOOTER|FORM|H[1-6]|HEADER|HR|LI|MAIN|NAV|OL|P|PRE|SECTION|SUMMARY|TABLE|TBODY|TD|TFOOT|TH|THEAD|TR|UL)$/;
const UNSEEN = /^(NOSCRIPT|SCRIPT|STYLE|SVG|TEMPLATE|TITLE)$/i;

// Every table as paragraphs: the caption, then each cell once in reading order, one paragraph per
// line of blocks inside it. Inline markup stays, whatever the cell holds and however it is merged.
function tablesAsParagraphs(html) {
  const doc = new DOMParser().parseFromString(html, "text/html");
  for (const table of doc.querySelectorAll("table")) {
    if (doc.contains(table)) table.replaceWith(...tableLines(doc, table));
  }
  return doc.body.innerHTML;
}

function tableLines(doc, table) {
  const lines = [];
  let line = null;
  let breaks = 0;
  let copies = new Map();
  const end = () => {
    if (line) lines.push(line);
    line = null;
    breaks = 0;
    copies = new Map();
  };
  // The open line's copy of an element: inline markup as it is, a block for its text style alone.
  const place = (el) => {
    if (el === table) return (line ??= doc.createElement("p"));
    if (copies.has(el)) return copies.get(el);
    const at = place(el.parentNode);
    const style = LINE.test(el.tagName) ? textStyle(el) : null;
    if (style === "") return at;
    const copy = style === null ? el.cloneNode(false) : doc.createElement("span");
    if (style !== null) copy.setAttribute("style", style);
    at.append(copy);
    copies.set(el, copy);
    return copy;
  };
  const walk = (node) => {
    if (node.nodeType === 3) {
      const blank = !node.data.trim();
      if (blank && (!line || breaks)) return;
      const at = place(node.parentNode);
      for (; breaks; breaks -= 1) at.append(doc.createElement("br"));
      at.append(node.cloneNode());
    } else if (node.nodeType === 1 && !UNSEEN.test(node.tagName)) {
      // A line break counts once text follows it on the same line.
      if (node.tagName === "BR") breaks += line ? 1 : 0;
      const block = LINE.test(node.tagName);
      if (block) end();
      const parts = node.tagName === "TABLE" ? [node.caption, ...node.rows].filter(Boolean) : node.childNodes;
      for (const child of parts) walk(child);
      if (block) end();
    }
  };
  walk(table);
  return lines;
}

const textStyle = (el) => ["font-style", "font-weight", "text-decoration"]
  .filter((name) => el.style.getPropertyValue(name))
  .map((name) => `${name}:${el.style.getPropertyValue(name)}`)
  .join(";");

// Clipboard-only normalization into the existing inline-cell table schema.
// Source identities and private metadata never come from foreign HTML.
export function prepareHTMLTablePaste(html) {
  if (!html || !/<table[\s>]/i.test(html)) return null;
  const doc = new DOMParser().parseFromString(html, "text/html");
  const tables = [...doc.body.querySelectorAll("table")];
  if (!tables.length) return null;
  // All the page says of a refused table, in its language.
  const blocked = (said) => ({ blocked: t(said, { keys: plainPasteKeys() }) });
  for (const table of tables) {
    if (table.querySelector("table, ul, ol, pre, blockquote, img, video, audio, iframe")) {
      return blocked("This table contains content that cannot fit inside a table cell. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
    }
    if (table.caption?.textContent.trim()) return blocked("This table has a caption that cannot be kept inside the table. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
    const rows = [...table.rows];
    if (!rows.length || rows.some((row) => !row.cells.length)) return blocked("This table has an empty row that cannot be represented. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
    const header = [...rows[0].cells].every((cell) => cell.tagName === "TH" && cell.getAttribute("scope") !== "row");
    const body = rows.slice(header ? 1 : 0);
    if (rows.some((row) => [...row.cells].some((cell) => cell.rowSpan === 0))) return blocked("Open-ended row spans cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
    // The storage grid's width comes from visible span sums. Reject malformed
    // overlaps/overflow before its forgiving converter could drop a source cell.
    const width = Math.max(...rows.map((row) => [...row.cells].reduce((sum, cell) => sum + cell.colSpan, 0)));
    const covered = new Set();
    for (const [rowIndex, row] of body.entries()) {
      let column = 0;
      for (const cell of row.cells) {
        while (covered.has(`${rowIndex},${column}`)) column++;
        if (column + cell.colSpan > width) return blocked("This table has an irregular span layout that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
        for (let c = column; c < column + cell.colSpan; c++) {
          if (covered.has(`${rowIndex},${c}`)) return blocked("This table has overlapping cells that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
          for (let r = rowIndex; r < rowIndex + cell.rowSpan; r++) covered.add(`${r},${c}`);
        }
        column += cell.colSpan;
      }
    }
    for (const [index, row] of rows.entries()) {
      for (const cell of row.cells) {
        if (header && index === 0 && (cell.colSpan > 1 || cell.rowSpan > 1)) return blocked("Merged header cells are not supported. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
        if (!(header && index === 0) && cell.tagName === "TH" && cell.getAttribute("scope") !== "row") return blocked("Only a first header row or a first header column can be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
        if (!(header && index === 0) && cell.rowSpan > rows.length - index) return blocked("This table has a cell spanning beyond its last row. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
        if ([...cell.querySelectorAll("*")].some((el) => !/^(A|SPAN|B|STRONG|I|EM|S|DEL|STRIKE|U|CODE|MARK|SUB|SUP|BR|P|DIV|FONT)$/.test(el.tagName))) return blocked("This table contains unsupported cell structure. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
        const align = cell.style.textAlign || cell.getAttribute("align") || cell.getAttribute("data-align");
        // HTML block wrappers inside a cell represent line boundaries, not sibling blocks.
        cell.replaceChildren(flattenCell(doc, [...cell.childNodes]));
        // PortableDoc stores line breaks as literal text, not PM hardBreak nodes.
        if (cell.querySelector("p, div")) return blocked("This table contains nested paragraph structure that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
        for (const br of cell.querySelectorAll("br")) br.replaceWith(doc.createTextNode("\n"));
        for (const el of [cell, ...cell.querySelectorAll("*")]) {
          for (const attr of [...el.attributes]) if (attr.name.startsWith("data-bp-")) el.removeAttribute(attr.name);
        }
        cell.removeAttribute("data-align");
        if (align === "center" || align === "right") cell.setAttribute("data-align", align);
      }
    }
    const rowHeaders = body.map((row) => [...row.cells].map((cell, index) => cell.getAttribute("scope") === "row" ? index : -1).filter((index) => index >= 0));
    if (rowHeaders.some((indices) => indices.some((index) => index !== 0)) || (rowHeaders.some((indices) => indices.length) && rowHeaders.some((indices) => !indices.length))) return blocked("Only a consistent first header column can be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.");
    for (const attr of [...table.attributes]) table.removeAttribute(attr.name);
    table.setAttribute("data-bp-type", "table");
    if (rowHeaders.length && rowHeaders.every((indices) => indices.length === 1)) table.setAttribute("data-head-col", "true");
  }
  return { dom: doc.body };
}

function flattenCell(doc, nodes) {
  const result = doc.createDocumentFragment();
  let previousBlock = false;
  let seen = false;
  for (const node of nodes) {
    if (node.nodeType === 3 && !node.textContent.trim()) {
      // Formatting whitespace between HTML block wrappers is not a new authored line.
      if (previousBlock || nodes.some((child) => child.nodeType === 1 && /^(P|DIV)$/.test(child.tagName))) continue;
    }
    const block = node.nodeType === 1 && /^(P|DIV)$/.test(node.tagName);
    if (seen && (previousBlock || block)) result.append(doc.createElement("br"));
    if (block) {
      const children = [...node.childNodes];
      // A lone BR in an empty paragraph is its browser placeholder.
      if (!(children.length === 1 && children[0].nodeName === "BR")) result.append(flattenCell(doc, children));
    } else {
      result.append(node);
    }
    previousBlock = block;
    seen = true;
  }
  return result;
}
