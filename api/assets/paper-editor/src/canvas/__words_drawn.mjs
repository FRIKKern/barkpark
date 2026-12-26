// __words_drawn.mjs — reads the words off what is drawn, and tells which of them came through the server's map.
import { readFileSync } from "node:fs";

const map = (locale) => JSON.parse(readFileSync(new URL(`../../../../priv/portable_doc/goldens/i18n/paper-canvas.${locale}.json`, import.meta.url), "utf8"));
export const [EN, NB] = [map("en"), map("nb-NO")];
const KEYS = Object.keys(EN);
// The Norwegian may fill a slot the English leaves out.
const slots = (key) => [...new Set(`${key} ${NB[key]}`.match(/%\{\w+\}/g))];

// The server's map with a mark for every word: ‹k12› for the twelfth key, ‹k12|2|3› when two slots are filled.
export const MARKED = Object.fromEntries(KEYS.map((key, at) => [key, `‹${["k" + at, ...slots(key)].join("|")}›`]));
const MARK = /‹k(\d+)((?:\|[^‹›]*)*)›/g;
// A marked text with each mark said by `say(key)`, the inner marks first.
function unmark(text, say) {
  for (;;) {
    const next = text.replace(MARK, (_mark, at, values) => {
      const key = KEYS[at], filled = values.split("|").slice(1);
      return slots(key).reduce((out, slot, n) => out.replace(slot, () => filled[n]), say(key));
    });
    if (next === text) return text;
    text = next;
  }
}
export const inLanguage = (text, strings) => unmark(text, (key) => strings[key]);
export const keysIn = (text) => { const keys = []; unmark(text, (key) => { keys.push(key); return ""; }); return keys; };
export const hasWords = (text) => /\p{L}/u.test(text ?? "");
/** It has words that never went through the map. */
export const pastTheMap = (text) => hasWords(unmark(text, () => ""));

/** Every text, label and name in `root` that has a letter, in the order it is drawn. */
export const wordsIn = (root) => [root, ...root.querySelectorAll("*")].flatMap((el) => [
  ...["placeholder", "title", "aria-label", "aria-description", "data-placeholder"].map((name) => el.getAttribute(name)),
  ...[...el.childNodes].filter((node) => node.nodeType === 3).map((node) => node.data),
]).filter(hasWords);
