import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export const HERE = import.meta.dirname ?? __dirname;
export const PACK = join(HERE, "..", "goldens");
// Barkpark runners opt in to both trees. The synced public pack also runs on its own.
export const BARKPARK_PACKS = [
  { name: "public", pack: PACK },
  { name: "app", pack: join(HERE, "..", "..", "portable_doc_app_packs", "goldens") },
];
export const MISSING = Symbol("missing");
export const UNCHECKED = Symbol("unchecked");

const VERBATIM_TAGS = new Set(["pre", "textarea"]);
const DIFF_CAP = 12;

export function loadPack(dir = PACK) {
  const stampPath = join(dir, "stamp.json");
  const blocksDir = join(dir, "blocks");
  if (!existsSync(stampPath)) throw new Error(`no golden pack at ${dir}`);
  const cases = readdirSync(blocksDir)
    .filter((f) => f.endsWith(".golden.json"))
    .sort()
    .map((f) => JSON.parse(readFileSync(join(blocksDir, f), "utf8")));
  if (cases.length === 0) throw new Error(`golden pack at ${dir} has zero block cases`);
  return { stamp: packStamp(dir), cases };
}

export function loadLimits(dir = PACK) {
  const limitsDir = join(dir, "limits");
  const edges = readdirSync(limitsDir)
    .filter((f) => f.endsWith(".golden.json"))
    .sort()
    .map((f) => JSON.parse(readFileSync(join(limitsDir, f), "utf8")));
  const { docs } = JSON.parse(readFileSync(join(dir, "limit-docs.json"), "utf8"));
  return { edges, docs: docs.map(({ name, doc }) => ({ name, doc: expandLimitDoc(doc) })) };
}

const entriesMap = (v, f) => Object.fromEntries(Object.entries(v).map(([k, x]) => [k, f(x)]));

const fill = (v, inner) =>
  v === "$hole" ? inner : Array.isArray(v) ? v.map((x) => fill(x, inner)) : v && typeof v === "object" ? entriesMap(v, (x) => fill(x, inner)) : v;

export function expandLimitDoc(v) {
  if (Array.isArray(v)) return v.map(expandLimitDoc);
  if (!v || typeof v !== "object") return v;
  if ("$repeat" in v) {
    const x = expandLimitDoc(v.of);
    return Array.from({ length: v.$repeat }, () => x);
  }
  if ("$text" in v) return v.$text.repeat(v.times);
  if ("$concat" in v) {
    const parts = v.$concat.map(expandLimitDoc);
    return typeof parts[0] === "string" ? parts.join("") : parts.flat(1);
  }
  if ("$nest" in v) {
    let node = expandLimitDoc(v.leaf);
    for (let i = 0; i < v.$nest; i++) node = fill(v.wrap, node);
    return node;
  }
  return entriesMap(v, expandLimitDoc);
}

export function packStamp(dir = PACK) {
  return createHash("sha256").update(readFileSync(join(dir, "stamp.json"))).digest("hex");
}

const runs = (s) => s.replace(/\s+/g, " ");
const squash = (s) => runs(s).trim();

function parseStyle(raw) {
  const out = {};
  for (const decl of (raw || "").split(";")) {
    const at = decl.indexOf(":");
    if (at === -1) continue;
    const prop = decl.slice(0, at).trim().toLowerCase();
    if (prop) out[prop] = squash(decl.slice(at + 1));
  }
  return out;
}

function element(el, verbatim) {
  const tag = el.localName.toLowerCase();
  const attrs = {};
  for (const { name, value } of Array.from(el.attributes)) {
    const key = name.toLowerCase();
    if (key !== "class" && key !== "style") attrs[key] = squash(value);
  }
  const classes = [...new Set(el.classList)].sort();
  const children = tag === "template" && el.content ? el.content.childNodes : el.childNodes;
  return { tag, classes, attrs, style: parseStyle(el.getAttribute("style")), children: nodesOf(children, verbatim || VERBATIM_TAGS.has(tag)) };
}

function nodesOf(nodes, verbatim) {
  const out = [];
  for (const node of Array.from(nodes)) {
    const last = out.at(-1);
    if (node.nodeType === 3 && last && "text" in last) last.text += node.nodeValue;
    else if (node.nodeType === 3) out.push({ text: node.nodeValue });
    else if (node.nodeType === 1) out.push(element(node, verbatim));
  }
  if (verbatim) return out;
  out.forEach((n, i) => {
    if (!("text" in n)) return;
    n.text = runs(n.text);
    if (i === 0) n.text = n.text.trimStart();
    if (i === out.length - 1) n.text = n.text.trimEnd();
  });
  return out.filter((n) => n.text !== "");
}

export const shapeOf = (nodes) => nodesOf(nodes, false);

const label = (n) => ("text" in n ? "#text" : n.classes.length ? `${n.tag}.${n.classes.join(".")}` : n.tag);

function diffMap(a, b, path, kind, out) {
  for (const k of [...new Set([...Object.keys(a), ...Object.keys(b)])].sort()) {
    if (!(k in a)) out.push(`${path}: ${kind} ${k}="${b[k]}" missing`);
    else if (!(k in b)) out.push(`${path}: ${kind} ${k}="${a[k]}" extra`);
    else if (a[k] !== b[k]) out.push(`${path}: ${kind} ${k} "${a[k]}" != "${b[k]}"`);
  }
}

function diffList(actual, golden, path, out) {
  if (actual.length !== golden.length)
    out.push(`${path}: ${actual.length} children [${actual.map(label)}] != ${golden.length} [${golden.map(label)}]`);
  for (let i = 0; i < Math.min(actual.length, golden.length); i++) diffNode(actual[i], golden[i], `${path} > ${label(golden[i])}[${i}]`, out);
}

function diffNode(a, b, path, out) {
  if ("text" in a || "text" in b) {
    if (a.text !== b.text) out.push(`${path}: ${"text" in a ? `"${a.text}"` : `<${a.tag}>`} != ${"text" in b ? `"${b.text}"` : `<${b.tag}>`}`);
    return;
  }
  if (a.tag !== b.tag) return void out.push(`${path}: <${a.tag}> != <${b.tag}>`);
  if (a.classes.join(" ") !== b.classes.join(" ")) out.push(`${path}: class {${a.classes.join(" ")}} != {${b.classes.join(" ")}}`);
  diffMap(a.attrs, b.attrs, path, "attr", out);
  diffMap(a.style, b.style, path, "style", out);
  diffList(a.children, b.children, path, out);
}

export function diffShapes(actual, golden) {
  const out = [];
  diffList(actual, golden, "root", out);
  return out;
}

const words = (s) =>
  s
    .toLowerCase()
    .split(/\s+/)
    .map((w) => w.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, ""))
    .filter(Boolean);

const wordsSplitPunctuation = (s) => s.toLowerCase().split(/[^\p{L}\p{N}]+/gu).filter(Boolean);

export const htmlText = (html) => html.replace(/<[^>]*>/g, "").replaceAll("&lt;", "<").replaceAll("&gt;", ">").replaceAll("&amp;", "&");

export function goldenWords(shape) {
  const leaves = [];
  const walk = (nodes) => nodes.forEach((n) => ("text" in n ? leaves.push(n.text) : walk(n.children)));
  walk(shape);
  return words(leaves.join(" "));
}

export function diffWords(actualText, expected) {
  return diffWordsFrom(words(actualText), expected);
}

export function diffWordsSplitPunctuation(actualText, expected) {
  return diffWordsFrom(normalizeFigureWords(wordsSplitPunctuation(actualText)), wordsSplitPunctuation(expected.join(" ")));
}

function diffWordsFrom(seen, expected) {
  if (expected.length === 0) return UNCHECKED;
  const out = [];
  let at = 0;
  expected.forEach((word, i) => {
    const found = seen.indexOf(word, at);
    if (found === -1) out.push(`word ${i + 1}/${expected.length} "${word}" not found in order`);
    else at = found + 1;
  });
  return out;
}

export function diffWordsUnordered(actualText, expected) {
  if (expected.length === 0) return UNCHECKED;
  const available = new Map();
  for (const word of normalizeFigureWords(words(actualText))) available.set(word, (available.get(word) || 0) + 1);
  const out = [];
  expected.forEach((word, i) => {
    if (!available.get(word)) out.push(`word ${i + 1}/${expected.length} "${word}" not found`);
    else available.set(word, available.get(word) - 1);
  });
  return out;
}

const normalizeFigureWords = (seen) => seen.map((word) => word === "kilde" ? "source" : word === "kilder" ? "sources" : word);

export function diffFigureWords(actualText, expected) {
  return diffWordsFrom(normalizeFigureWords(words(actualText)), expected);
}

// A letter-spaced kicker joins a word's letters with one space and widens a
// space between words to three, so each run between two or more spaces that is
// all single letters is one word.
export function diffTrackedEyebrow(actualText, expected) {
  const seen = actualText.split(/ {2,}/).flatMap((group) => {
    const groupWords = words(group);
    return groupWords.length > 1 && groupWords.every((word) => [...word].length === 1) ? [groupWords.join("")] : groupWords;
  });
  return diffWordsFrom(seen, expected);
}

const hasClass = (node, name) => !("text" in node) && (node.classes || []).includes(name);

export function tabPanelWords(shape) {
  const panels = [];
  const collect = (node) => "text" in node ? words(node.text) : (node.children || []).flatMap(collect);
  const walk = (node) => {
    if (hasClass(node, "bp-code-tabs__panel") || hasClass(node, "bp-tabs__panel")) {
      panels.push(collect(node));
      return;
    }
    for (const child of node.children || []) if (!("text" in child)) walk(child);
  };
  for (const node of shape) walk(node);
  return panels;
}

export function diffTabSections(actualText, labels, panels) {
  if (labels.length !== panels.length) return [`tab labels/panels: ${labels.length} != ${panels.length}`];
  const expected = labels.flatMap((label, i) => [...words(label), ...panels[i]]);
  return diffWordsFrom(words(actualText), expected);
}

const SCRIPT_DIGITS = new Map([..."⁰¹²³⁴⁵⁶⁷⁸⁹₀₁₂₃₄₅₆₇₈₉"].map((digit, i) => [digit, String(i % 10)]));

const equationRunes = (text) => [...text.toLowerCase()]
  .map((rune) => SCRIPT_DIGITS.get(rune) || rune)
  .filter((rune) => /[\p{L}\p{N}]/u.test(rune));

export function diffEquation(actualText, expected) {
  return diffWordsFrom(equationRunes(actualText), equationRunes(expected.join(" ")));
}

const structuralTypes = new Set(["divider", "image", "video"]);

export function pdrenderStructuralVerdict(golden, actualText, renderedInput = golden.input) {
  if (!structuralTypes.has(golden.type)) return undefined;
  const diff = [];
  const require = (ok, message) => { if (!ok) diff.push(message); };
  const requireBox = (name) => require(actualText.includes("╭") && actualText.includes("╰"), `${name}: missing visible box`);

  if (golden.type === "divider") {
    const at = actualText.indexOf("§");
    require(actualText.split("§").length === 2, "divider: missing single section mark");
    require(at > 0 && actualText.slice(0, at).includes("─") && actualText.slice(at + 1).includes("─"), "divider: missing rule on both sides of mark");
  }

  if (golden.type === "image") {
    require(renderedInput.src === golden.input.src, `image src: ${JSON.stringify(renderedInput.src)} != ${JSON.stringify(golden.input.src)}`);
    let head = `🖼 ${String(golden.input.alt || "").trim()}`;
    if (Number(golden.input.width) > 0 && Number(golden.input.height) > 0) head += ` · ${golden.input.width}×${golden.input.height}`;
    head += " (view in Studio)";
    require(actualText.includes(head), `image: missing canonical placeholder ${JSON.stringify(head)}`);
    requireBox("image");
  }

  if (golden.type === "video") {
    require(renderedInput.src === golden.input.src, `video src: ${JSON.stringify(renderedInput.src)} != ${JSON.stringify(golden.input.src)}`);
    require(actualText.includes("▶ Video"), "video: missing honest degrade label");
    const captions = Array.isArray(golden.input.captions) ? golden.input.captions.filter((caption) => caption && typeof caption === "object").length : 0;
    if (captions > 0) {
      const label = `${captions} caption track${captions === 1 ? "" : "s"}`;
      require(actualText.includes(label), `video: missing ${label}`);
    }
    require(actualText.includes("open in browser"), "video: missing handoff label");
    requireBox("video");
  }

  return { via: "native-structure", diff };
}

export function columnMajorText(actualText) {
  const lines = actualText.split("\n");
  // A column starts on the first line after a gap of three or more spaces; a
  // cell's own runs (a stat bar, then its "3/5 live") sit closer than that.
  const starts = [];
  for (const line of lines) {
    let end = 0;
    for (const match of line.matchAll(/\S+/g)) {
      if (starts.length === 0 || match.index - end >= 3) starts.push(match.index);
      end = match.index + match[0].length;
    }
    break;
  }
  if (starts.length < 2) return actualText;
  const cells = [];
  const footer = [];
  starts.forEach((start, column) => {
    const end = starts[column + 1];
    for (const line of lines) {
      const trimmed = line.trim();
      if (/^(?:Kilde|Kilder|Source|Sources):/.test(trimmed)) {
        if (column === 0) footer.push(trimmed);
        continue;
      }
      const part = line.slice(start, end).trim();
      if (part) cells.push(part);
    }
  });
  return [...cells, ...footer].join("\n");
}

export function columnWiseText(actualText) {
  const columns = [];
  for (const raw of actualText.split("\n")) {
    const line = raw.replace(/[ \t]+$/, "");
    if (!line) continue;
    const parts = line.split(/[ \t]{3,}/);
    while (columns.length < parts.length) columns.push([]);
    parts.forEach((part, i) => {
      part = part.trim();
      if (part) columns[i].push(part);
    });
  }
  return columns.flat().join("\n");
}

function row(type, verdict) {
  if (verdict === MISSING) return { type, status: "missing" };
  if (verdict === UNCHECKED) return { type, status: "unchecked" };
  const { via, diff } = Array.isArray(verdict) ? { diff: verdict } : verdict;
  const tag = via ? { type, via } : { type };
  if (diff.length === 0) return { ...tag, status: "pass" };
  const capped = diff.length > DIFF_CAP ? [...diff.slice(0, DIFF_CAP), `… ${diff.length - DIFF_CAP} more`] : diff;
  return { ...tag, status: "fail", diff: capped };
}

function headSha() {
  try {
    return execFileSync("git", ["rev-parse", "HEAD"], { cwd: HERE, encoding: "utf8" }).trim();
  } catch {
    return "unknown";
  }
}

export async function conform({ renderer, compare, judge, pack = PACK }) {
  const { stamp, cases } = loadPack(pack);
  const probe = { type: "conformance-unknown", input: { type: "conformance-unknown" }, expectedHtml: "", shape: [] };
  if ((await judge(probe)) !== MISSING) throw new Error("the runner cannot see a missing type: an unknown block did not read as missing");
  const rows = [];
  for (const c of cases) rows.push(row(c.type, await judge(c)));
  return { renderer, compare, pack_stamp: stamp, ran_at_sha: headSha(), rows };
}

export const reportPath = (renderer, pack = PACK) => join(pack, "..", "conformance", `${renderer}.json`);

export function settle(report, { write = false, strict = false, path = reportPath(report.renderer) } = {}) {
  const problems = [];
  if (write) writeFileSync(path, JSON.stringify(report, null, 2) + "\n");
  else if (!existsSync(path)) problems.push(`${path} is not committed; run with CONFORMANCE_WRITE=1`);
  else {
    const committed = JSON.parse(readFileSync(path, "utf8"));
    for (const key of ["renderer", "compare", "pack_stamp"])
      if (committed[key] !== report[key]) problems.push(`${key}: committed ${committed[key]} != now ${report[key]}`);
    const before = new Map(committed.rows.map((r) => [r.type, JSON.stringify(r)]));
    for (const r of report.rows) if (before.get(r.type) !== JSON.stringify(r)) problems.push(`row ${r.type} drifted: committed ${before.get(r.type) ?? "absent"} now ${JSON.stringify(r)}`);
    if (committed.rows.length !== report.rows.length) problems.push(`committed ${committed.rows.length} rows, pack has ${report.rows.length}`);
  }
  if (strict) for (const r of report.rows) if (r.status !== "pass") problems.push(`strict: ${r.type} is ${r.status}`);
  return problems;
}

export function counts(report) {
  const c = { pass: 0, fail: 0, missing: 0, unchecked: 0 };
  for (const r of report.rows) c[r.status]++;
  return c;
}

export const modeFromEnv = (env = process.env) => ({ write: env.CONFORMANCE_WRITE === "1", strict: env.CONFORMANCE_STRICT === "1" });

export async function cli(runs) {
  process.exitCode = 0;
  for (const options of Array.isArray(runs) ? runs : [runs]) {
    const { renderer, pack = PACK } = options;
    try {
      const report = await conform(options);
      const problems = settle(report, { ...modeFromEnv(), path: reportPath(renderer, pack) });
      const c = counts(report);
      console.log(`${renderer} (${pack}): ${c.pass} pass, ${c.fail} fail, ${c.missing} missing, ${c.unchecked} unchecked of ${report.rows.length}`);
      for (const p of problems) console.error(p);
      if (problems.length) process.exitCode = 1;
    } catch (e) {
      console.error(`${renderer} (${pack}): ${e.message}`);
      process.exitCode = 1;
    }
  }
}
