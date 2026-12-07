// screen-allow.mjs — THE EXECUTION GATE. `screenForExecution` is what every
// command grip or pds RUNS must pass (exec.mjs is the only caller that spawns).
// It is `screenCommand` (classification: pre-filter, host bound, per-head
// rules) PLUS the shrunk allow-list below, shared with the Elixir screen
// (Barkpark.Plugins.Grip.Rerun's @allow_table): a command, verb or option
// outside the table is refused at the execution boundary, never evaluated.

import { screenCommand, maskQuotedSpans, splitSegments, tokenize } from "./screen.mjs";

/** @returns {{ok: boolean, reason: string}} the verdict for RUNNING `cmd` */
export function screenForExecution(cmd) {
  const first = screenCommand(cmd);
  if (!first.ok) return first;
  const raw = String(cmd ?? "").trim();
  for (const seg of splitSegments(raw, maskQuotedSpans(raw))) {
    const words = [];
    const argv = tokenize(seg);
    for (let i = 0; i < argv.length; i++) {
      const w = argv[i];
      if (/^\d*>{1,2}$/.test(w)) i++; // `>` / `2>` and the file after it
      else if (!/^\d*>/.test(w)) words.push(w); // `2>&1`, `>/dev/null`
    }
    if (!words.length) continue;
    const why = shrunkAllowReason(words[0].split("/").pop(), words);
    if (why) return { ok: false, reason: `execution allow-list: ${why}` };
  }
  return first;
}

// ─────────────────────────────────────────────────────────────────────────────
// THE SHRUNK ALLOW-LIST — the same table as the Elixir screen (minus ssh and
// its remote probes, which the host bound refuses here)
// ─────────────────────────────────────────────────────────────────────────────
//
// Ten review rounds each found an allowed option of an allowed tool that wrote
// a file or started a program. So the screen now admits only the commands,
// verbs and options in this table — the minimum the recorded reruns use —
// and refuses everything else without evaluating it. Rows: `key | field |
// list`; key is the head or head + verb; fields: short (boolean letters),
// value (letters that REQUIRE a value), long (never takes a value), longval
// (takes a value ONLY as --opt=VALUE), numeric (a bare -N count), none.
const ALLOW_TABLE = `
cat | short | n
head | value | nc
head | numeric |
tail | value | nc
tail | numeric |
wc | short | lcwm
grep | short | ncrlviEohwFqHsx
grep | value | ABC
grep | longval | --include --exclude --exclude-dir
sort | short | urn
uniq | short | c
cut | value | df
tr | short | d
ls | short | 1lah
diff | short | uq
jq | short | rsce
cd | none |
git show | short | s
git show | long | --stat --name-only --oneline
git show | longval | --format
git log | short | p
git log | value | nSL
git log | long | --oneline --no-merges --follow
git log | longval | --format --since --grep --date --max-count
git log | numeric |
git grep | short | nrclEhiwF
git grep | value | e
git diff | long | --stat --name-only --name-status
git ls-tree | short | r
git ls-tree | long | --name-only
git rev-parse | long | --verify --quiet --short --abbrev-ref --show-toplevel
git merge-base | long | --is-ancestor
git rev-list | long | --left-right --count
git rev-list | longval | --max-count
git cat-file | short | tesp
git ls-files | none |
gh pr view | long | --comments
gh pr view | longval | --json --jq --repo
gh run view | long | --log --log-failed
gh run view | longval | --json --jq --repo --job
gh api | value | q
gh api | longval | --jq
bp task get | value | o
bp task ready | value | o
bp task ready | longval | --limit
bp doc get | value | o
bp search query | value | o
bp search query | longval | --limit
curl | short | sSfiL
curl | value | Hw
curl | longval | --max-time
`;

const EMPTY = () => ({ short: "", value: "", long: [], longval: [], numeric: false });
export const ALLOW = ALLOW_TABLE.trim().split("\n").reduce((acc, line) => {
  const [key, field, list = ""] = line.split("|").map((s) => s.trim());
  const spec = acc.get(key) ?? EMPTY();
  if (field === "short") spec.short += list;
  else if (field === "value") spec.value += list;
  else if (field === "long") spec.long.push(...list.split(/\s+/).filter(Boolean));
  else if (field === "longval") spec.longval.push(...list.split(/\s+/).filter(Boolean));
  else if (field === "numeric") spec.numeric = true;
  acc.set(key, spec);
  return acc;
}, new Map());

const OWN_PARSER = new Set(["sed", "find"]);
const FIND_BOOL = new Set(["-not", "-o", "-print"]);
const FIND_VALUE = new Set(["-name", "-iname", "-path", "-maxdepth", "-mindepth", "-type"]);
const LOOPBACK = /^(localhost|127\.0\.0\.1|\[::1\]|::1)$/i;

function allowKey(head, argv) {
  let rest = argv.slice(1);
  if (head === "git") {
    while (rest[0] === "-C" || rest[0] === "--no-pager") rest = rest.slice(rest[0] === "-C" ? 2 : 1);
    return [`git ${rest[0] ?? ""}`.trim(), rest.slice(1)];
  }
  if (head === "gh" && rest[0] === "api") return ["gh api", rest.slice(1)];
  if (head === "gh" || head === "bp") return [`${head} ${rest[0] ?? ""} ${rest[1] ?? ""}`.trim(), rest.slice(2)];
  return [head, rest];
}

/** @returns {string|null} why the segment is outside the shrunk allow-list, or null */
export function shrunkAllowReason(head, argv) {
  if (head === "find") {
    for (let i = 1; i < argv.length; i++) {
      const t = argv[i];
      if (FIND_VALUE.has(t)) i++;
      else if (t.startsWith("-") && !FIND_BOOL.has(t)) return `find ${t} is not on the allow-list`;
    }
    return null;
  }
  if (OWN_PARSER.has(head)) return null;
  const [key, rest] = allowKey(head, argv);
  const spec = ALLOW.get(key);
  if (!spec) return `"${key}" is not on the allow-list`;
  const targets = [];
  for (let i = 0; i < rest.length; i++) {
    const t = rest[i];
    if (t === "--") {
      targets.push(...rest.slice(i + 1));
      break;
    }
    if (t === "-" || !t.startsWith("-")) {
      targets.push(t);
      continue;
    }
    if (t.startsWith("--")) {
      const [name, ...v] = t.split("=");
      if (v.length === 0 && spec.long.includes(name)) continue;
      if (v.length > 0 && spec.longval.includes(name)) continue;
      return `${key} option ${t} is not on the allow-list`;
    }
    if (spec.numeric && /^-\d+$/.test(t)) continue;
    const letters = [...t.slice(1)];
    for (let k = 0; k < letters.length; k++) {
      const c = letters[k];
      if (spec.short.includes(c)) continue;
      if (spec.value.includes(c)) {
        if (k === letters.length - 1) i++;
        break;
      }
      return `${key} option ${t} is not on the allow-list`;
    }
  }
  if (head === "curl") {
    if (!targets.length) return "curl names no target";
    for (const u of targets) {
      const host = (/^[a-z][a-z0-9+.-]*:\/\/([^/?#]*)/i.exec(u)?.[1] ?? u.split("/")[0]).split("@").pop().replace(/:\d+$/, "");
      if (!LOOPBACK.test(host)) return `curl to ${host}: only the local server is allowed`;
    }
  }
  return null;
}
