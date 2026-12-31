// paste-says.js — the page says it when a paste lost something.
//
// A paste is what its own event did, and nothing else. What came is the text the clipboard showed. What was put in is the
// text in the places the paste's own steps wrote: the editor keeps a list of them from _onPaste, before anything has
// changed, until the browser's event is over and the rules that make marks of pasted signs are done. Every character that
// came must stand there, in its order, spaces aside, or the page says so. The rest of the page is not looked at, so an
// equal text beside the paste neither hides a loss nor makes one. What changes afterwards, as when [[Title]] becomes a
// link, is not the paste. Nothing here changes how a paste lands.

import { Extension } from "@tiptap/core";
import { closeHistory } from "@tiptap/pm/history";
import { Plugin, PluginKey } from "@tiptap/pm/state";
import { t } from "../i18n.js";
import { chordLabel, isMacPlatform } from "../slash-menu.js";
import { changedNumbers, numberedItems } from "./paste-numbers.js";
import { droppedNotice } from "./paste-vocabulary.js";
import { readHTML } from "./plain-paste.js";
import { markAllowed, parseVocabulary } from "./vocabulary.js";

const SOME = "Some of the text was left out.";
const SIGNS = "Read as Markdown: some signs became formatting.";
const NUMBER = "Read as Markdown: a number changed.";
const BOTH = "Read as Markdown: some signs became formatting, and a number changed.";
const LABEL = "A number or label in a list was changed or left out.";
const ADDRESS = "The address of a link was left out.";
// Not how many steps that is: a page link that landed since is one of its own.
const PLAIN = "To paste it as plain text: undo the paste, then %{keys}.";
export const NOTHING_HELD = "Nothing was pasted. This clipboard content cannot be represented here. Copy text or an image file to paste.";
const QUIET = 12_000; // ms a notice about signs stays

// The keys for Paste as plain text. In Safari on a Mac they are ⌥⇧⌘V (Edit > Paste and Match Style), and ⌘⇧V does nothing.
export function plainPasteKeys(nav = globalThis.navigator) {
  const mac = isMacPlatform(nav);
  return chordLabel(mac && /^Apple/.test(nav.vendor || "") ? "Alt-Shift-Mod-V" : "Mod-Shift-V", mac);
}

// What a browser does not show as text, and the bullets and numbers Word writes as text.
const UNSEEN = "head, noscript, object, script, style, template, title, [hidden], [style*='display:none' i], [style*='display: none' i], [style*='mso-list:Ignore' i], [style*='mso-list: Ignore' i], [style*='mso-hide:all' i]";
// Attributes that say what a block is, not what it reads, and the words it stores that nobody sees (unseen-text.js).
const NO_WORDS = /^bp(Id|Type|SectionCell|StoredText)$|(Source|Key|Id)$|^(id|type|align|textAlign|tone|kind|variant|layout|lang|priority|config|cells|uploadError|previewUrl)$/;
// Where a block leads, or where its picture lies, which is an address and no text of its.
const PLACE = /^(href|url|src|poster)$/;
const SPACES = /[\s\u00ad\u200b-\u200f\u2060\ufeff]+/g;
// What Markdown takes away when it makes formatting of a line. Any other character that is missing was left out.
const SIGN = /[\\*_~`=[\]()#|<>!+-]+/g;
const BLOCKS = "p, li, td, th, dt, dd, div, h1, h2, h3, h4, h5, h6, blockquote, pre, caption, figcaption";

// ── the places the paste's own steps wrote ───────────────────────────────────

const stepsKey = new PluginKey("bpPasteSteps");

// The maps of every step since a paste began, those a rule adds to it included. Nothing is kept once it is through.
export const PasteSteps = Extension.create({
  name: "bpPasteSteps",
  addProseMirrorPlugins: () => [new Plugin({
    key: stepsKey,
    state: {
      init: () => null,
      apply(tr, steps) {
        const paste = tr.getMeta(stepsKey);
        if (paste) return { paste, maps: [] };
        if (!steps || steps.paste.through) return null;
        return tr.docChanged ? { paste: steps.paste, maps: steps.maps.concat(tr.mapping.maps) } : steps;
      },
    },
  })],
});

// The places in the page now that those steps wrote, first to last, as [from, to].
export function placesOf(maps) {
  let places = [];
  for (const map of maps) {
    places = places.map(([from, to]) => [map.map(from, -1), map.map(to, 1)]);
    map.forEach((_from, _to, from, to) => places.push([from, to]));
    places.sort((a, b) => a[0] - b[0]);
    const apart = [];
    for (const [from, to] of places) {
      const last = apart.at(-1);
      if (last && from <= last[1]) last[1] = Math.max(last[1], to);
      else apart.push([from, to]);
    }
    places = apart;
  }
  return places;
}

// ── what a page, or a clipboard, reads ───────────────────────────────────────

// The words in a value, and by themselves its addresses.
function strings(value, words, places) {
  if (typeof value === "string") words.push(value);
  else if (Array.isArray(value)) for (const part of value) strings(part, words, places);
  else if (value && typeof value === "object") for (const [key, part] of Object.entries(value)) if (!NO_WORDS.test(key)) strings(part, PLACE.test(key) ? places : words, places);
}

// What one node reads by itself: its letters, or what its attributes say, such as a title or code. `links`: where they
// lead too, as in Markdown, where the address is a part of what was pasted, and stands after the words.
function reads(node, out, links = false, text = node.text) {
  if (!node.isText) {
    const places = [];
    strings(node.attrs, out, places);
    if (links) out.push(...places);
    return;
  }
  // A page link written [[Page|words]] has the page's name first.
  if (links) for (const mark of node.marks) if (mark.type.name === "wikilink") out.push(mark.attrs.target || "");
  out.push(text);
  if (links) for (const mark of node.marks) if (mark.type.name === "link") out.push(mark.attrs.href || "");
}

// `numbers`: those a list shows too, as "1." or "1)". Tiptap makes a list of a pasted line that starts with one.
export function textIn(doc, places, links, numbers) {
  const out = [];
  for (const [from, to] of places) if (to > from) doc.nodesBetween(from, to, (node, pos, parent, index) => {
    if (numbers && pos >= from && parent?.type.name === "orderedList") out.push(`${(parent.attrs.start ?? 1) + index}.)`);
    if (node.isText) reads(node, out, links, node.text.slice(Math.max(0, from - pos), to - pos));
    else if (pos >= from) reads(node, out, links); // else it stood there before
  });
  return out.join("");
}

// Every node of our own copy. A block it starts or ends inside of is not a part of it, only what was selected there.
function nodesOf({ content, openStart, openEnd }) {
  const out = [];
  const walk = (fragment, start, end) => fragment.forEach((node, _offset, i) => {
    const [first, last] = [start > 0 && i === 0, end > 0 && i === fragment.childCount - 1];
    if (!node.isText && (first || last)) return walk(node.content, first ? start - 1 : 0, last ? end - 1 : 0);
    out.push(node);
    node.descendants((child) => { out.push(child); });
  });
  walk(content, openStart, openEnd);
  return out;
}

function sliceText(slice) {
  const out = [];
  for (const node of nodesOf(slice)) reads(node, out);
  return out.join("");
}

// Where none of these stands in the HTML, nothing in it is UNSEEN: a word for each of those above.
const MAY_HIDE = /hidden|display|mso-|<(?:noscript|object|script|style|template|title)/i;

// A line of nothing but signs, such as "***": when it is missing it was left out, and became no formatting.
const signsAlone = (body) => [...body.querySelectorAll(BLOCKS)].some((el) => solid(el.textContent) && !letters(solid(el.textContent)));

// Without the signs that make a block of a line, which stands there for all to see: a list, a heading, a quote, code, a
// divider, a table. A number stays unless the list shows that very number: a list is the numbered lines that follow each
// other, and counts from 1 (as in plain-paste.js). `any`: whatever number the list shows.
const LEAD = /^[ \t]*(?:>[ \t]?)*(?:\[!\w+\][+-]?[ \t]*|(?:#{1,6}|[-+*])[ \t]+(?:\[[ xX]\][ \t]+)?)?/;
function markdownText(text, numbered, any = false) {
  const lines = text.split(/\r\n?|\n/);
  const table = lines.some((line) => line.includes("|") && line.includes("-") && /^[\s|:-]*$/.test(line));
  let place = 0;
  let ones = true;
  return lines.map((line) => {
    const [whole, digits] = /^(\d+)[.)]\s/.exec(line) ?? [];
    if (!whole) place = 0;
    else {
      place += 1;
      ones = Number(digits) === 1 && (place === 1 || ones);
      return numbered && (any || ones || Number(digits) === place) ? line.slice(whole.length) : line;
    }
    const picture = /^!\[([^\]]*)\]\(([^\s()]+)\)\s*$/.exec(line); // as parse.js reads one
    if (picture) return picture[1] + picture[2];
    if (/^\s*(`{3,}.*|-{3,}|\*{3,}|_{3,}|<!--bp:.*-->)\s*$/.test(line)) return "";
    if (table && line.includes("|")) return /^[\s|:-]*$/.test(line) ? "" : line.replaceAll("\\|", "\u0000").replaceAll("|", "").replaceAll("\u0000", "|");
    return line.replace(LEAD, "");
  }).join("\n");
}

const solid = (text) => text.normalize("NFC").replace(SPACES, "");
const letters = (text) => text.replace(SIGN, "");
const read = (text) => letters(solid(text));

// ── what is missing ──────────────────────────────────────────────────────────

// Do the characters of `part` stand in `whole`, in their order?
function within(part, whole) {
  let at = 0;
  for (let k = 0; k < part.length; k += 1, at += 1) {
    at = whole.indexOf(part[k], at);
    if (at < 0) return false;
  }
  return true;
}

// The very same characters, moved: a table's last row may stand before the others in its HTML.
const moved = (a, b) => a.length === b.length && [...a].sort().join("") === [...b].sort().join("");

// What of `came` is not in what was `put` in: "words", "signs" or null.
export function lost(came, put) {
  const [all, there] = [solid(came), solid(put)];
  if (within(all, there) || moved(all, there)) return null;
  return within(letters(all), letters(there)) ? "signs" : "words";
}

// Does the plain text have something before the words of each of these items, as "1.1 Coat"?
function standsBefore(plain, items) {
  const after = new Set();
  for (const line of plain.split(/\r\n?|\n/)) for (const { index } of line.slice(0, 24).matchAll(/\S\s/g)) after.add(read(line.slice(index + 1)));
  return items.every(({ text }) => after.has(text));
}

// Where an address leads, however it is written: with http or https, its letters as they are or as %C3%A5, and with a
// slash last or not.
export function leadsTo(address) {
  const written = solid(address || "");
  if (/^[/#?]/.test(written)) return written;
  for (const whole of [written, `https://${written}`]) {
    try {
      return new URL(whole).href.replace(/^(mailto:|https?:\/\/)/i, "").replace(/\/$/, "");
    } catch (_) { /* no address by itself */ }
  }
  return written;
}

// Not what a script or a mail program put there for itself: Apple's makes a link of a date.
const OWN = /^(javascript|x-apple-data-detectors):/i;
const addresses = (body) => [...body.querySelectorAll("a[href]")]
  .filter((a) => a.textContent.trim()).map((a) => a.getAttribute("href").trim()).filter((href) => href && !OWN.test(href));

// Where one node of ours leads: its links, to a page too, and what a button or a card has beside its words.
function hrefs(value, out) {
  if (value && typeof value === "object") for (const [key, part] of Object.entries(value)) {
    if (key === "href" && typeof part === "string") out.push(part);
    else if (!NO_WORDS.test(key)) hrefs(part, out);
  }
}
function leads(node) {
  const out = [];
  if (!node.isText) hrefs(node.attrs, out);
  else if (node.text.trim()) for (const { type, attrs } of node.marks) {
    if (type.name === "link") out.push(attrs.href);
    if (type.name === "wikilink") out.push(`[[${attrs.target}]]`);
  }
  return out.filter((href) => href && !OWN.test(href));
}

// Where the links in those places lead.
function linksIn(doc, places) {
  const found = new Set();
  for (const [from, to] of places) if (to > from) doc.nodesBetween(from, to, (node, pos) => {
    if (node.isText || pos >= from) for (const href of leads(node)) found.add(leadsTo(href));
  });
  return found;
}

// ── before the paste, and when it is through ─────────────────────────────────

// What a notice says, for a screen reader: an area that stands there, empty, from the start, and is filled.
export function pasteStatus(canvas) {
  let status = canvas.querySelector("[data-bp-paste-status]");
  if (status) return status;
  status = document.createElement("div");
  status.dataset.bpPasteStatus = "";
  status.setAttribute("aria-live", "polite");
  status.setAttribute("aria-atomic", "true");
  return canvas.appendChild(status);
}

// Fills it, or empties it. It is a status only while it says something: others are looked for by that role.
export function readAloud(canvas, message) {
  const status = message ? pasteStatus(canvas) : canvas.querySelector("[data-bp-paste-status]");
  if (!status) return;
  if (message) status.setAttribute("role", "status");
  else status.removeAttribute("role");
  status.textContent = message;
}

// Read before a paste. `asText`: it takes the clipboard's plain text, whatever else is there. `written(state, text)`: the
// page as a paste as plain text would leave it, and the maps of its steps, or null.
export function beforePaste(canvas, view, data, slice, asText, written) {
  const inCode = !!view.state.selection.$from.parent.type.spec.code;
  const html = asText || inCode ? "" : data?.getData("text/html") || "";
  const plain = data?.getData("text/plain") || "";
  // A clipboard that gave nothing is read by ProseMirror in a second try, and the slice is all there is.
  const paste = begin(canvas, view, html ? shown(html) : plain ? { came: plain, links: true } : { came: sliceText(slice) });
  Object.assign(paste, { plain, written, over: view.state.selection });
}

// Text dragged in from elsewhere. It lands where it is dropped, and what is selected stays.
export function beforeDrop(canvas, view, event) {
  if (!canvas._editable || view.dragging || !view.posAtCoords({ left: event.clientX, top: event.clientY })) return;
  const html = event.dataTransfer?.getData("text/html") || "";
  const plain = event.dataTransfer?.getData("text/plain") || "";
  if (html || plain) begin(canvas, view, html ? shown(html) : { came: plain, links: true });
}

function shown(html) {
  const hides = MAY_HIDE.test(html);
  const body = hides ? new DOMParser().parseFromString(html, "text/html").body : readHTML(html);
  const items = numberedItems(html, body, read); // while the numbers Word writes as text are still there
  if (hides) for (const el of body.querySelectorAll(UNSEEN)) el.remove();
  return { came: body.textContent, body, hrefs: addresses(body), items };
}

function begin(canvas, view, paste) {
  // What an earlier paste said is not about this one. What this one leaves out may be said already.
  if (!canvas._leftOut) canvas._clearHTMLPasteNotice();
  canvas.querySelector("[data-bp-text-boundary]")?.remove();
  // A step of its own to undo, and not one with what was typed right before it, or right after (below).
  view.dispatch(closeHistory(view.state.tr).setMeta(stepsKey, paste));
  Object.assign(paste, { before: view.state, names: canvas._leftOut || [] });
  canvas._paste = paste;
  // After what else waits for the paste to be through.
  queueMicrotask(() => queueMicrotask(() => {
    paste.through = true;
    if (canvas._paste !== paste) return;
    canvas._paste = null;
    if (view.isDestroyed) return;
    const steps = stepsKey.getState(view.state);
    view.dispatch(closeHistory(view.state.tr));
    if (steps?.paste === paste) say(canvas, view.state.doc, steps.maps, paste);
  }));
  return paste;
}

export function leftOut(canvas, names) {
  // Our own copy is fitted twice: as HTML, before it is known whose it is, and then as it was copied, which counts.
  if (canvas._paste) canvas._paste.names = names;
  else if (names.length) {
    canvas._leftOut = names;
    queueMicrotask(() => { canvas._leftOut = null; });
  }
}

export function ownCopy(canvas, slice) {
  if (canvas._paste) Object.assign(canvas._paste, { came: sliceText(slice), hrefs: nodesOf(slice).flatMap(leads), links: false, body: null, own: true });
}

// Our own copy, as it was copied (`nodes`, clipboard-slice.js), into a field. Every letter in it must land. What a block
// holds beside its letters, such as a title, is read from the table of what the page shows (paste-shown.js), and told of
// by name where it does not land: some of it nobody has seen, and that is nothing to tell of.
export function copiedLetters(canvas, nodes) {
  const all = (each) => (each.text ?? "") + (each.content ?? []).map(all).join("");
  if (canvas._paste && nodes) Object.assign(canvas._paste, { came: nodes.map(all).join(""), links: false, body: null, own: true });
}

export function readAsMarkdown(canvas, text, vocab) {
  if (!canvas._paste) return;
  const numbered = !vocab || vocab.lists.includes("number");
  // Where a field has bullets alone, the numbers go. Else a list may show others.
  Object.assign(canvas._paste, { came: markdownText(text, numbered), unnumbered: markdownText(text, true, true), bullets: !numbered });
}

function say(canvas, doc, maps, { before, came, unnumbered, bullets, links, body, hrefs = [], items = [], own, over, plain, written, names, where }) {
  const places = placesOf(maps);
  // Markdown is read without the numbers that its lists show (markdownText).
  const put = textIn(doc, places, links, links && unnumbered === undefined);
  let what = lost(came, put);
  // Nothing was put in where the words it was pasted over stand as they were. An address makes a link of them, and it is
  // as well when they are the very same words.
  const covered = over && !over.empty ? [[maps.reduce((at, map) => map.map(at, -1), over.from), maps.reduce((at, map) => map.map(at, 1), over.to)]] : [];
  const lead = linksIn(doc, [...places, ...covered]);
  const refused = !!what && !solid(textIn(doc, places, true));
  if (refused && (lead.has(leadsTo(came)) || lost(came, textIn(doc, covered, links)) === null)) what = null;
  // Beside the numbers of a list, which may be all that is missing: the list shows others.
  const beside = what === "words" && unnumbered != null ? lost(unnumbered, put) : what;
  const without = beside !== what && bullets;
  const renumbered = beside !== what && !bullets;
  const signs = beside === "signs" && !own && !(body && signsAlone(body));
  const labels = changedNumbers(items, doc, places, read);
  const labelled = labels.length > 0 || without;
  let unlinked = false;
  if (!what) {
    unlinked = markAllowed("link", parseVocabulary(canvas.getAttribute("data-vocabulary")))
      && !hrefs.map(leadsTo).every((address) => lead.has(address) || solid(put).includes(address));
    if (!unlinked && !labelled) return;
  } else if (refused) {
    // Whoever refused it may have said why.
    if (!canvas.querySelector("[data-bp-paste-notice], [data-bp-text-boundary], [data-bp-figure-constraint]")) canvas._showHTMLPasteNotice(t(NOTHING_HELD));
    return;
  }
  const also = droppedNotice(names, false);
  // A paste can be done again as plain text, where that holds all the words that came and this field takes all of it as
  // it is written. It must have the numbers too when they are all that is missing. A drop has no `plain`: it is not on
  // the clipboard.
  const instead = () => {
    const page = plain && written ? written(before, plain) : null;
    return page && within(solid(came), solid(plain)) && lost(plain, textIn(page.doc, placesOf(page.maps))) === null
      && (what || !labels.length || standsBefore(plain, labels));
  };
  // `where` its picture went is told together with what was left out: one notice, and it holds both.
  canvas._showHTMLPasteNotice([where, renumbered ? (signs ? t(BOTH) : t(NUMBER)) : signs ? t(SIGNS) : what && !without ? t(SOME) : unlinked && t(ADDRESS), labelled && t(LABEL), also, (what || labelled) && instead() && t(PLAIN, { keys: plainPasteKeys() })].filter(Boolean).join(" "));
  if (signs && !renumbered && !labelled && !also && !where) goesAway(canvas);
}

// By itself after so long, unless somebody is at it. (Any notice goes when the person writes on: _clearFigureConstraint.)
function goesAway(canvas) {
  const notice = canvas.querySelector("[data-bp-paste-notice]");
  setTimeout(() => {
    if (!notice.isConnected) return;
    if (notice.matches(":hover") || notice.contains(document.activeElement)) goesAway(canvas);
    else canvas._clearHTMLPasteNotice();
  }, QUIET);
}
