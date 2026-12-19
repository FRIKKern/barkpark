// design/emit/marks.mjs — the inline mark table, read from the block spec.
// design/emit.mjs imports this module and re-exports its public names.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { repoRoot } from "./source.mjs";

// ── the source: api/lib/barkpark/portable_doc/spec/marks.ex ──────────────────
// Spec.Marks is the one list of the marks a span can carry: each mark's name,
// its kind (style or link-like) and its other spellings (aliases). The clients
// that draw marks read that list from the files emitted below, so a mark added
// to the spec cannot reach one client and miss another.
//
// specMarks() is the ONE reader of that file. Every emitted mark table (React,
// mobile, Go, and the paper editor's next) builds from what it returns, so no
// emitter parses Elixir on its own.
//
// The reader is strict on purpose. It reads EVERY module attribute declaration
// (a line that starts with `@name`, any valid attribute name: a leading `_` or
// a capital inside counts), not the first of each:
//   • an attribute it does not know is refused (a mark kept somewhere this
//     reader cannot see would be in the spec and in no client);
//   • @style, @link_like and @aliases may each be declared ONCE, as a plain
//     literal on one line (`~w(...)` or `%{"a" => "b", ...}`). A second
//     declaration (`@style @style ++ ~w(x)`) or any other right-hand side
//     (`Map.put(@aliases, ...)`) is refused, because reading only the literal
//     would silently drop the mark it adds;
//   • Module.put_attribute / register_attribute are refused for the same reason;
//   • a name listed twice, or an alias whose target is not a mark, is refused.
// Text inside a """heredoc""" (the @moduledoc) is not read for declarations.
export const MARKS_SPEC_PATH = "api/lib/barkpark/portable_doc/spec/marks.ex";

const KIND_ATTRS = { style: "style", link_like: "link-like" };
const LIST_ATTRS = new Set([...Object.keys(KIND_ATTRS), "aliases"]);
const DOC_ATTRS = new Set(["moduledoc", "doc"]);
const NAME_RE = /^[a-z][a-z0-9_]*$/;
const LITERAL = {
  style: /^~w\(([^)]*)\)$/,
  link_like: /^~w\(([^)]*)\)$/,
  aliases: /^%\{([^}]*)\}$/,
};

/** Parse Spec.Marks source text. Pure (no file access), so a test can feed it
 *  any text. Returns `{ marks: [{ name, kind }], aliases: [[spelling, target]] }`
 *  in the order the module lists them, or throws naming what it refused. */
export function parseSpecMarks(src, label = MARKS_SPEC_PATH) {
  const refuse = (why) => { throw new Error(`design/emit.mjs: ${label} — ${why}`); };
  const code = src.replace(/"""[\s\S]*?"""/g, '""');

  if (/\bModule\.(put_attribute|register_attribute)\b/.test(code)) {
    refuse("sets an attribute through Module.put_attribute/register_attribute; this reader only reads `@name literal` lines.");
  }

  const rhs = {};
  for (const [, attr, rest] of code.matchAll(/^[ \t]*@([a-z_][a-zA-Z0-9_]*)\b(.*)$/gm)) {
    if (DOC_ATTRS.has(attr)) continue;
    if (!LIST_ATTRS.has(attr)) {
      refuse(`@${attr} is an attribute this reader does not know. The marks live in ` +
        `@style, @link_like and @aliases only; teach design/emit/marks.mjs the new one before adding it.`);
    }
    if (attr in rhs) {
      refuse(`@${attr} is declared more than once. Keep one literal declaration; a second one ` +
        `(\`@${attr} @${attr} ++ ...\`, \`Map.put(@${attr}, ...)\`) would be dropped by this reader.`);
    }
    rhs[attr] = rest.trim();
  }

  const literal = (attr) => {
    if (!(attr in rhs)) refuse(`no @${attr} declaration.`);
    const m = rhs[attr].match(LITERAL[attr]);
    if (!m) {
      refuse(`@${attr} is ${JSON.stringify(rhs[attr])}, not a one-line literal ` +
        `(${attr === "aliases" ? '%{"spelling" => "mark", ...}' : "~w(...)"}).`);
    }
    return m[1].trim();
  };

  const marks = [];
  for (const [attr, kind] of Object.entries(KIND_ATTRS)) {
    const names = literal(attr).split(/\s+/).filter(Boolean);
    if (names.length === 0) refuse(`@${attr} lists no mark.`);
    for (const name of names) marks.push({ name, kind });
  }

  const aliases = [];
  const body = literal("aliases");
  if (body !== "") {
    for (const pair of body.split(",")) {
      const p = pair.trim().match(/^"([^"]+)"\s*=>\s*"([^"]+)"$/);
      if (!p) refuse(`cannot read the @aliases entry ${JSON.stringify(pair.trim())}.`);
      aliases.push([p[1], p[2]]);
    }
  }

  const seen = new Set();
  for (const name of [...marks.map((m) => m.name), ...aliases.map(([s]) => s)]) {
    if (!NAME_RE.test(name)) refuse(`${JSON.stringify(name)} is not a plain lower-case mark name.`);
    if (seen.has(name)) refuse(`${JSON.stringify(name)} is named twice.`);
    seen.add(name);
  }
  const markNames = new Set(marks.map((m) => m.name));
  for (const [spelling, target] of aliases) {
    if (!markNames.has(target)) refuse(`the alias ${JSON.stringify(spelling)} points at ${JSON.stringify(target)}, which is not a mark.`);
  }
  return { marks, aliases };
}

let cache = null;

/** The marks Spec.Marks declares, read from MARKS_SPEC_PATH (see parseSpecMarks). */
export function specMarks() {
  if (cache) return cache;
  let src;
  try { src = readFileSync(join(repoRoot, MARKS_SPEC_PATH), "utf8"); }
  catch (e) { throw new Error(`${MARKS_SPEC_PATH} is unreadable: ${e.message}`); }
  cache = parseSpecMarks(src);
  return cache;
}

const HEADER = `Code generated by design/emit.mjs from ${MARKS_SPEC_PATH}. DO NOT EDIT.`;

// ── surfaces: React and mobile (js/packages/react/src/marks.gen.ts,
//    apps/mobile/src/papers/portabledoc/marks.gen.ts) ───────────────────────
// One file, two homes: both packages are single-quote / no-semicolon prettier
// at printWidth 100, and each draws marks with its own table keyed by
// MarkName (`satisfies Record<MarkName, …>`), so a mark added here and not
// drawn there fails that package's type check.
export function marksTs() {
  const { marks, aliases } = specMarks();
  const q = (s) => `'${s}'`;
  return [
    `// ${HEADER}`,
    "// Regenerate: node design/emit.mjs --write",
    "//",
    "// The marks a span can carry (definitions.marks in the block spec). Hand-editing",
    "// this file, or adding a mark to the spec without regenerating it, is caught by",
    "// design/check.mjs Part A.",
    "",
    "/** Every mark by its own name, in spec order (aliases excluded). */",
    "export const MARK_NAMES = [",
    ...marks.map((m) => `  ${q(m.name)},`),
    "] as const",
    "",
    "export type MarkName = (typeof MARK_NAMES)[number]",
    "",
    "/** A style mark changes how its text looks; a link-like mark points somewhere or",
    " *  stands for a value. */",
    "export type MarkKind = 'style' | 'link-like'",
    "",
    "export const MARK_KIND: Record<MarkName, MarkKind> = {",
    ...marks.map((m) => `  ${m.name}: ${q(m.kind)},`),
    "}",
    "",
    "/** Another spelling of a mark → the mark it renders as (`x-alias-of`). */",
    "export const MARK_ALIASES: Readonly<Record<string, MarkName>> = {",
    ...aliases.map(([s, t]) => `  ${s}: ${q(t)},`),
    "}",
    "",
    "const own = (o: object, k: string): boolean => Object.prototype.hasOwnProperty.call(o, k)",
    "",
    "/** The mark a stored name renders as, or undefined for a name the spec does not know. */",
    "export function canonicalMark(name: string): MarkName | undefined {",
    "  if (own(MARK_KIND, name)) return name as MarkName",
    "  if (own(MARK_ALIASES, name)) return MARK_ALIASES[name]",
    "  return undefined",
    "}",
    "",
  ].join("\n");
}

// ── surface: Go pdrender (internal/pdrender/marks_gen.go) ────────────────────
// gofmt-clean as emitted: map keys are padded so the values line up.
export function pdrenderMarksGo() {
  const { marks, aliases } = specMarks();
  const rows = (pairs) => {
    const w = Math.max(...pairs.map(([k]) => k.length + 3));
    return pairs.map(([k, v]) => `\t${`"${k}":`.padEnd(w)} ${v},`);
  };
  return [
    `// ${HEADER}`,
    "// Regenerate: node design/emit.mjs --write",
    "",
    "package pdrender",
    "",
    "// The marks a span can carry (definitions.marks in the block spec). Hand-editing",
    "// this file, or adding a mark to the spec without regenerating it, is caught by",
    "// design/check.mjs Part A; a mark here with no draw arm is caught by",
    "// TestEveryMarkHasADrawArm.",
    "",
    "const (",
    "\tmarkKindStyle    = \"style\"",
    "\tmarkKindLinkLike = \"link-like\"",
    ")",
    "",
    "// genMarkNames is every mark by its own name, in spec order (aliases excluded).",
    "var genMarkNames = []string{",
    ...marks.map((m) => `\t"${m.name}",`),
    "}",
    "",
    "// genMarkKind maps each mark to markKindStyle or markKindLinkLike.",
    "var genMarkKind = map[string]string{",
    ...rows(marks.map((m) => [m.name, m.kind === "style" ? "markKindStyle" : "markKindLinkLike"])),
    "}",
    "",
    "// genMarkAliases maps another spelling of a mark to the mark it renders as.",
    "var genMarkAliases = map[string]string{",
    ...rows(aliases.map(([s, t]) => [s, `"${t}"`])),
    "}",
    "",
    "// canonicalMark is the mark a stored name renders as, or \"\" for a name the",
    "// spec does not know.",
    "func canonicalMark(name string) string {",
    "\tif _, ok := genMarkKind[name]; ok {",
    "\t\treturn name",
    "\t}",
    "\treturn genMarkAliases[name]",
    "}",
    "",
  ].join("\n");
}
