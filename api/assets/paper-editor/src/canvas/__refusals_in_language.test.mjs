// What the editor refuses is said in the page's language: no refusal in these files reaches the page past t(), and each
// sentence stands in the map the server sends, in English as it is written here and in Norwegian. Reads the source only.
// (paper_canvas_t_keys_test.exs holds the same keys against the map itself.)
// Run: node src/canvas/__refusals_in_language.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const strings = (locale) => JSON.parse(read(`../../../../priv/portable_doc/goldens/i18n/paper-canvas.${locale}.json`));
const [en, nb] = [strings("en"), strings("nb-NO")];

// Per file: what hands its first argument to t(), and everything a notice may be given beside t(…).
const FILES = {
  "../portable-text-boundary.js": { says: ["t"], given: [""] },
  "./clipboard-paste-policy.js": { says: ["t"], given: [""] },
  "./html-table-paste.js": { says: ["t", "blocked"], given: [""] },
  "./canvas-lifecycle.js": { says: ["t"], given: ["", "readOnlyBlockText(block)"] },
  "./canvas-methods-paste-media.js": { says: ["t"], given: [
    "", "true", // figurePastePlan's flag; _onPaste says the sentence
    "policy.blocked", "plan.blocked ??", // made by t() in the two files above
    "droppedNotice(names, false)", "droppedNotice(Array(lost).fill(QUOTE_NAME))", // paste-vocabulary.js
    "message", "message === FIGURE_KEEPS_ONE ? : message", // the notice itself: what its caller gave it
  ] },
};
const GIVEN = /(?<!function )(?:\b_showHTMLPasteNotice|\b_showFigureConstraint)\(|\btextContent = |\bblocked: /g;
const SENTENCE = /^[A-Z][^]*\s[^]*\.$/;

// The end of the expression that starts at `from`: the bracket that closes around it, or a comma or semicolon beside it.
function endOf(blank, from) {
  let depth = 0;
  for (let at = from; at < blank.length; at++) {
    if ("([{".includes(blank[at])) depth++;
    else if (")]}".includes(blank[at])) { if (depth-- === 0) return at; }
    else if (depth === 0 && ",;".includes(blank[at])) return at;
  }
  return blank.length;
}

// What a file says, and where it says it past t().
function readRefusals(source, { says, given }) {
  const text = source.replace(/(^|\s)\/\/.*$/gm, (comment, lead) => lead + " ".repeat(comment.length - lead.length));
  const literals = [...text.matchAll(/"((?:[^"\\\n]|\\.)*)"|`((?:[^`\\]|\\.)*)`/g)].map((m) => ({ at: m.index, end: m.index + m[0].length, value: m[1] ?? m[2] }));
  let blank = text;
  for (const { at, end } of literals) blank = `${blank.slice(0, at + 1)}${" ".repeat(end - at - 2)}${blank.slice(end - 1)}`;
  const past = [];
  const sentences = [];
  const named = [];
  // Every call that says its argument, blanked with all it holds: what is left is past t().
  let left = blank;
  for (const m of blank.matchAll(new RegExp(`(?<![\\w$.])(?:${says.join("|")})\\(`, "g"))) {
    const end = endOf(blank, m.index + m[0].length);
    let close = end;
    while (blank[close] !== ")") close = endOf(blank, close + 1);
    left = left.slice(0, m.index) + " ".repeat(close + 1 - m.index) + left.slice(close + 1);
  }
  for (const { at, value } of literals) {
    if (!SENTENCE.test(value)) continue;
    sentences.push(value);
    if (left[at] === " ") continue; // inside such a call
    const name = /(?:const (\w+) = |^ {2}\w+: )$/m.exec(left.slice(0, at));
    if (name) named.push(name[1] ?? "REFUSALS");
    else past.push(`"${value}"`);
  }
  // A sentence with a name is read by t(), compared, handed on or a default: nothing else may have it.
  for (const name of new Set(named)) {
    const rest = left.replace(new RegExp(`(?:export )?const ${name} = |=== ${name}\\b|\\(message = ${name}\\)|^ {2}\\w+: ${name},$`, "gm"), "");
    if (new RegExp(`\\b${name}\\b`).test(rest)) past.push(name);
    if (!new RegExp(`(?<![\\w$.])t\\([^)]*\\b${name}\\b|^ {2}\\w+: ${name},$`, "m").test(blank)) past.push(`${name}, never said`);
  }
  for (const m of left.matchAll(GIVEN)) {
    const from = m.index + m[0].length;
    const what = left.slice(from, endOf(left, from)).replace(/\s+/g, " ").trim();
    if (!given.includes(what)) past.push(`${m[0]}${what}`);
  }
  return { past, sentences };
}

let said = 0;
for (const [file, rules] of Object.entries(FILES)) {
  const { past, sentences } = readRefusals(read(file), rules);
  assert.deepEqual(past, [], `${file} says these past t()`);
  assert.ok(sentences.length, `${file}: no sentence was found, so the reading is broken`);
  for (const sentence of sentences) {
    said += 1;
    assert.equal(en[sentence], sentence, `${file}: the English is sent as it is written`);
    assert.ok(nb[sentence] && nb[sentence] !== sentence, `${file}: in Norwegian: ${sentence}`);
    assert.deepEqual(nb[sentence].match(/%\{\w+\}/g), sentence.match(/%\{\w+\}/g), `${file}: the same slots: ${sentence}`);
  }
}
assert.ok(said >= 23, `only ${said} sentences were found, so the reading is broken`);
console.log(`PASS  ${said} refusals are said through t(), and stand in both maps`);

// index.js hands the notice its English when the caller names no reason; the notice knows it by that.
const FIGURE = /_showFigureConstraint\(message = "([^"]+)"\)/.exec(read("./index.js"))?.[1];
assert.ok(FIGURE && read("./canvas-methods-paste-media.js").includes(`const FIGURE_KEEPS_ONE = "${FIGURE}";`), "index.js and the notice hold the same sentence");
console.log("PASS  the Figure sentence in index.js is the one the notice translates");

// The reading finds what it is there for.
const RULES = { says: ["t"], given: ["", "message"] };
for (const [line, found] of [
  ['this._showHTMLPasteNotice("This was not pasted.");', true],
  ["this._showHTMLPasteNotice(`${why} It was not pasted.`);", true],
  ['return { blocked: "This was not pasted." };', true],
  ['notice.textContent = open ? t("It is open.") : "It is shut.";', true],
  ['const SHUT = "It is shut.";\nif (t(SHUT)) notice.textContent = SHUT;', true],
  ["this._showFigureConstraint(reason);", true],
  ['this._showHTMLPasteNotice(t("This was not pasted.", { keys: keys() }));', false],
  ['const SHUT = "It is shut.";\nnotice.textContent = t(SHUT);', false],
  ['const SHUT = "It is shut.";', true],
  ['console.error("the canvas: it could not open");', false],
]) assert.equal(readRefusals(line, RULES).past.length > 0, found, line);
console.log("PASS  the reading finds a refusal that goes past t()");
