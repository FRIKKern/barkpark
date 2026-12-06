// screen-shell.mjs — shell-syntax and option-parser checks used by screen.mjs.
//
// Each closes a place where the screen's model of a command disagreed with how
// sh, or a tool's own option parser, reads the same string. They live here so
// screen.mjs does not grow; screen.mjs imports them and re-exports the two the
// tests name.

// ─────────────────────────────────────────────────────────────────────────────
// THE DOUBLE-QUOTE HOLE — masking is only sound for spans sh cannot expand
// ─────────────────────────────────────────────────────────────────────────────
//
// `maskQuotedSpans` blanked double-quoted spans IDENTICALLY to single-quoted
// ones. For single quotes that is correct — a single-quoted span is inert in
// every POSIX shell. For double quotes it is FALSE, and the falsehood was an
// arbitrary-execution primitive on the census's own supposedly fail-closed path:
//
//     grep -n "$(id > /tmp/DQ_MARK)" .
//
// went through `censusOne` returning screened:true AND executed:true, and wrote
// /tmp/DQ_MARK carrying live `id` output. Every layer below saw `grep -n QQQQ .`
// — an ordinary read. sh saw a command substitution and ran it.
//
// The fix is NOT to refuse quoting. `grep -n "func handle" x.go` is the single
// most ordinary read shape there is, and blanket-refusing double quotes would
// cost most of the census's reach to close a hole with three characters in it.
// The fix is to scan double-quoted spans for the constructs sh EXPANDS there —
// `$(…)` and backticks — and refuse only those. Single-quoted `$( )` stays
// ADMITTED, because it genuinely cannot run.
//
// BOUND, stated honestly: this refuses EXECUTION inside double quotes, not
// EXPANSION. `"$HOME"` and `"${X}"` are still admitted, exactly as bare `$HOME`
// is admitted outside quotes today — `metacharacterReason` has never caught a
// plain parameter expansion either. A variable expands to DATA; a substitution
// expands to the OUTPUT OF A COMMAND THAT RAN. Only the second is this layer's
// business, and the asymmetry is deliberate rather than an oversight.

/** @returns {string|null} why a double-quoted span would execute, or null */
export function doubleQuoteExpansionReason(command) {
  const cmd = String(command ?? "");
  let quote = null;
  for (let i = 0; i < cmd.length; i++) {
    const ch = cmd[i];
    if (quote === "'") {
      if (ch === "'") quote = null;
      continue;
    }
    if (quote === '"') {
      // Inside double quotes, a backslash escapes `$`, `` ` ``, `"` and `\`.
      if (ch === "\\" && i + 1 < cmd.length) {
        i++;
        continue;
      }
      if (ch === '"') quote = null;
      else if (ch === "$" && (cmd[i + 1] === "{" || cmd[i + 1] === "[")) {
        // zsh's ${(e)…} and bash's ${x@P} re-expand an ESCAPED \$(…) here.
        return "a ${…} or $[…] expansion inside a DOUBLE-quoted span — zsh (e) and bash @P run what it holds";
      } else if (ch === "$" && cmd[i + 1] === "(") {
        return "command substitution $( ) inside a DOUBLE-quoted span — sh expands it there (only single quotes are inert)";
      } else if (ch === "`") {
        return "command substitution with backticks inside a DOUBLE-quoted span — sh expands it there (only single quotes are inert)";
      }
      continue;
    }
    if (ch === "'" || ch === '"') quote = ch;
    else if (ch === "\\" && i + 1 < cmd.length) i++;
  }
  return null;
}

// ─────────────────────────────────────────────────────────────────────────────
// TWO MORE WAYS A MASK CAN DISAGREE WITH sh — `$'…'` and `#`
// ─────────────────────────────────────────────────────────────────────────────
//
// `maskQuotedSpans` models POSIX single and double quotes. bash (and the
// /bin/sh it provides on macOS) also has ANSI-C quoting, in which a backslash
// escapes the closing quote: `$'\''` is ONE quoted `'`. The mask instead
// closes the span at the escaped quote and opens a NEW one at the real close,
// so in
//
//     grep x $'\'' ; touch /tmp/MARK ; echo \'
//
// every layer below saw one quoted argument while sh saw two commands in the
// clear. And an unquoted `#` starts a COMMENT, which sh ends at the newline:
//
//     grep -n x f #'<newline>touch /tmp/MARK<newline>#'
//
// masks as one grep with a quoted argument (the newline is inside the "span"),
// while sh comments out the quote and runs the middle line. Both are refused
// here, on the raw string, before anything trusts the mask. `$'…'` has no
// honest use in a recipe that a plain quote cannot serve, and a trailing
// comment is prose, not part of the command.

/** @returns {string|null} why the raw command's quoting cannot be masked soundly, or null */
export function quotingHazardReason(command) {
  const cmd = String(command ?? "");
  let quote = null;
  for (let i = 0; i < cmd.length; i++) {
    const ch = cmd[i];
    if (quote === "'") {
      if (ch === "'") quote = null;
      continue;
    }
    if (quote === '"') {
      if (ch === "\\" && /[\n\r]/.test(cmd[i + 1] ?? "")) {
        return "a backslash-newline line continuation inside double quotes — sh deletes it";
      }
      if (ch === "\\" && i + 1 < cmd.length) i++;
      else if (ch === '"') quote = null;
      continue;
    }
    if (ch === "\\" && /[\n\r]/.test(cmd[i + 1] ?? "")) {
      return "a backslash-newline line continuation — sh deletes it, the mask and tokenizer keep it";
    } else if (ch === "\\" && i + 1 < cmd.length) i++;
    else if (ch === "'" || ch === '"') quote = ch;
    else if (ch === "$" && (cmd[i + 1] === "'" || cmd[i + 1] === '"')) {
      return "ANSI-C or locale quoting $'…' / $\"…\" — its escapes can close a span the mask keeps open";
    } else if (ch === "#" && (i === 0 || /[\s;&|()<>]/.test(cmd[i - 1]))) {
      return "a # comment — sh ends it at a newline the mask may have hidden inside a quote";
    }
  }
  return null;
}

// GNU getopt_long and git's parse-options both accept ANY UNAMBIGUOUS PREFIX of
// a long option: `sort --compress-prog=sh`, `ag --pag=sh` and `git grep
// --open=sh` all run `sh`. Comparing names exactly let every abbreviation past.
/** @returns {string|null} the dangerous long flag `token` abbreviates, or null */
export function abbreviatedLongFlag(token, flags) {
  const name = String(token ?? "").split("=")[0];
  if (!/^--[^-]/.test(name)) return null;
  for (const flag of flags) if (flag.startsWith(name)) return flag;
  return null;
}

/** `date` token that sets the clock: `-s`, a cluster carrying `s`, or `--set` abbreviated. */
export function dateSetsClock(t) {
  if (abbreviatedLongFlag(t, ["--set"])) return true;
  const m = /^-([A-Za-z]+)/.exec(t);
  if (!m) return false;
  for (const c of m[1]) {
    if (c === "s") return true;
    if ("dfrI".includes(c)) return false;
  }
  return false;
}

const GIT_BRANCH_WRITE_LONG = [
  "--delete", "--move", "--copy", "--edit-description", "--set-upstream-to", "--unset-upstream",
  "--force", "--create-reflog", "--track", "--annotate", "--sign", "--message", "--file", "--local-user",
];

/** `git branch|tag` writes in every spelling, or null. */
export function gitRefWriteReason(verb, argv) {
  // The exact GIT_WRITE_FLAGS list missed `--del x` (an abbreviation), `-rd x`
  // (a cluster) and the plainest write of all, `git branch NAME`. A branch/tag
  // READ lists, so a positional is admitted only as a `--list`/`-l` pattern.
  if (verb !== "branch" && verb !== "tag") return null;
  const rest = argv.slice(argv.indexOf(verb) + 1);
  const longWrite = rest.find((t) => abbreviatedLongFlag(t, GIT_BRANCH_WRITE_LONG));
  if (longWrite) return `git ${verb} ${longWrite} is a write`;
  const readCluster = (t) => (verb === "branch" ? /^-[avr]+$/ : /^-n\d*$/).test(t);
  const cluster = rest.find((t) => /^-[A-Za-z]+$/.test(t) && /[dDmMcCfuasn]/.test(t.slice(1)) && !readCluster(t));
  if (cluster) return `git ${verb} ${cluster} may delete, move, copy, force or annotate`;
  const listing = rest.some((t) => t === "--list" || /^-[A-Za-z]*l/.test(t));
  const positional = rest.find((t) => !t.startsWith("-"));
  if (positional && !listing) return `git ${verb} ${positional} CREATES a ref — only a --list pattern is a read`;
  return null;
}

/** Unquoted parameter or brace expansion in a MASKED command, or null. */
export function unquotedExpansionReason(m) {
  // An UNQUOTED expansion is split into words AFTER the screen has read them:
  // `find . $IFS-exec …` hands find a separate `-exec` no rule ever saw. Inside
  // double quotes an expansion stays one word, which is why only the unquoted
  // form is refused here.
  if (/\$[A-Za-z_{[0-9@*#?$!-]/.test(m)) return "unquoted parameter expansion (it word-splits into arguments the screen never read)";
  // Brace expansion: `{-exec,}` becomes `-exec` in bash. `{}` alone (find's
  // placeholder) is not an expansion and stays admitted.
  if (/\{[^{}\s]*(,|\.\.)[^{}\s]*\}/.test(m)) return "brace expansion (it becomes arguments the screen never read)";
  // History expansion (`!!`, `!$`, `!-1`) rewrites the line in an interactive shell.
  if (/!/.test(m)) return "an unquoted ! (history expansion in an interactive shell)";
  return null;
}

// A BRACKET EXPRESSION in a regex is skipped whole. One that holds the
// delimiter is AMBIGUOUS: POSIX/BSD sed read `[/]` as a literal `/`, other
// seds end the regex there, so `s/[/]/g;s|a|/w FILE|` is two harmless
// commands to this scanner and a file write to the sed that disagrees.
// Returns the index after `]`, or -1 (refuse).
export function skipSedBracket(s, from, delim) {
  let j = from + 1;
  if (s[j] === "^") j++;
  if (s[j] === "]") j++;
  while (j < s.length) {
    if (s[j] === "[" && /[:.=]/.test(s[j + 1] ?? "")) {
      const close = s.indexOf(`${s[j + 1]}]`, j + 2);
      if (close < 0) return -1;
      j = close + 2;
      continue;
    }
    if (s[j] === "]") return j + 1;
    if (s[j] === delim) return -1;
    j++;
  }
  return -1;
}

/** `date` that SETS the clock: `-s`/`--set` (clustered, abbreviated) or a bare time operand. */
export function dateRuleReason(argv) {
  const valueFlags = new Set(["-d", "--date", "-r", "--reference", "-f", "--file"]);
  for (let i = 1; i < argv.length; i++) {
    const t = argv[i];
    if (dateSetsClock(t)) return "date -s SETS the system clock";
    if (valueFlags.has(t)) i++;
    else if (!t.startsWith("-") && !t.startsWith("+")) return `date ${t} is a time operand — it SETS the system clock`;
  }
  return null;
}

const goName = (t) => (/^--?[^-]/.test(t) ? t.replace(/^-+/, "").split("=")[0] : null);

/** go flags that rewrite go.mod or the go env, swap the linker, or serve and open a browser. */
export function goExtraReason(verb, argv) {
  for (let i = 1; i < argv.length; i++) {
    const name = goName(argv[i]);
    if (!name) continue;
    const inline = argv[i].includes("=") ? argv[i].slice(argv[i].indexOf("=") + 1) : null;
    const value = inline ?? argv[i + 1] ?? "";
    if (verb === "env" && (name === "w" || name === "u")) return "go env -w/-u REWRITES the persistent go environment file";
    if (name === "mod" && !["readonly", "vendor"].includes(value)) return "go -mod=mod can REWRITE go.mod";
    if (name === "modfile") return "go -modfile points the build at another go.mod";
    // Tool flags hand arbitrary flags to the compiler/linker (-json=, -linkobj=,
    // -cpuprofile= all write files): refused outright, never evaluated.
    if (/^(ldflags|gcflags|asmflags)$/.test(name)) return `go -${name} passes flags to the toolchain unread`;
    // Off-checkout module queries fill the module cache and may fall back to git.
    if (verb === "list" && (name === "versions" || name === "u" || name === "retracted")) return `go list -${name} queries modules beyond the checkout`;
    if (/^(ldflags|gcflags|asmflags)$/.test(name) && /extld|linkmode|toolexec|profile|asmhdr|(^|\s)-o\b|-buildid|-dump/.test(value)) return `go -${name} ${value} swaps the linker or writes a file`;
    if (name === "args") return "go -args hands the rest to the test binary unread";
    if (verb === "doc" && name === "http") return "go doc -http serves documentation and opens a browser";
    // go's flag parser lets a later `-n=false` undo `-n`, so fmt rewrites files.
    if (verb === "fmt" && (name === "n" || name === "l") && inline !== null && inline !== "true") return `go fmt -${name}=${inline} lets fmt REWRITE files`;
  }
  return null;
}

// curl guesses a scheme from a host prefix when none is given (`dict.x.org`).
const CURL_GUESSED = /^(dict|gopher|ftp|ftps|ldap|ldaps|imap|imaps|smtp|smtps|pop3|pop3s|tftp|telnet|mqtt|rtsp|smb|smbs)\./i;

/** curl token at i that selects a non-http(s) protocol, or null. */
export function curlProtocolReason(argv, i) {
  const t = argv[i];
  // `--expand-<opt>` (curl 8.3+) is <opt> with variables expanded: every rule
  // keyed on the plain name misses it, so the whole family is refused.
  if (/^--expand-/.test(t)) return `curl ${t} is an option spelling the screen cannot bound`;
  const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//.exec(t);
  if (scheme && !["http", "https"].includes(scheme[1].toLowerCase())) return `curl ${scheme[1]}:// is not an http(s) read`;
  if (abbreviatedLongFlag(t, ["--proto-default"])) {
    const value = t.includes("=") ? t.slice(t.indexOf("=") + 1) : argv[i + 1] ?? "";
    if (!["http", "https"].includes(value.toLowerCase())) return `curl --proto-default ${value} is not an http(s) read`;
  }
  if (!scheme && CURL_GUESSED.test(t)) return `curl ${t} has no scheme and curl GUESSES a non-http one from its host`;
  return null;
}

/** `tree -R` re-runs tree in every directory writing `00Tree.html`. */
export function treeRecursiveReason(argv) {
  if (argv.slice(1).some((t) => /^-[A-Za-z]*R/.test(t))) return "tree -R WRITES 00Tree.html into every directory";
  // tree 1.x takes a value from the NEXT word, not the cluster tail: `-Lo 1 F` writes F.
  if (argv.slice(1).some((t) => /^-[A-Za-z]*[LPIHTo][A-Za-z]/.test(t))) return "tree option cluster with a value letter before its end";
  return null;
}

/**
 * The prefix regex reads a value as `\S*` on the RAW string, so a quoted or
 * escaped space ends it early: `MIX_ENV="x cat " id` screens `cat …` while sh
 * runs `id`. A value is admitted only when it is one plain word, optionally
 * wrapped whole in quotes.
 */
export function envValueShapeReason(name, value) {
  // cgo runs CC/CXX: a compiler name, bare or under a system bin directory.
  const bare = value.replace(/^(["'])(.*)\1$/, "$2");
  if ((name === "CC" || name === "CXX") && !/^(\/(s?bin|usr\/s?bin|usr\/local\/bin|opt\/homebrew\/bin)\/)?((clang|gcc|cc)(\+\+)?|[gc]\+\+)$/.test(bare)) {
    return `${name}=${value} is not a known C compiler`;
  }
  if (/^(["'])[^"'\s\\]*\1$/.test(value) || /^[^"'\s\\]*$/.test(value)) return null;
  return `environment value "${name}=${value}" carries a quote or backslash the prefix scan cannot bound`;
}

/**
 * npm/pnpm: every option must be on a short READ list — an option the screen
 * does not know may take the next word as its value and swallow the real verb
 * (`npm --editor ls install pkg` ran an install). Unknown means refused.
 */
const NPM_OPTIONS = {
  npm: { long: ["--json", "--all", "--depth", "--long", "--parseable", "--global", "--omit", "--include", "--no-color", "--version"], short: "aglpv" },
  pnpm: { long: ["--json", "--long", "--recursive", "--dev", "--prod", "--global", "--depth", "--version"], short: "rDPgv" },
};

// Remote hops: these flags make the tool start ssh (or a daemon socket) to an
// arbitrary host — past the host bound, which only reads the masked string.
const REMOTE_HOP = {
  docker: { long: ["--host", "--context"], short: "Hc" },
  systemctl: { long: ["--host", "--machine"], short: "HM" },
  journalctl: { long: ["--host", "--machine"], short: "HM" },
  loginctl: { long: ["--host", "--machine"], short: "HM" },
};

// Abbreviated curl long options that name a write, a body, a method or a route.
const CURL_SENSITIVE = ["--output", "--dump-header", "--cookie-jar", "--trace", "--trace-ascii", "--stderr", "--request", "--data", "--data-binary", "--data-raw", "--data-urlencode", "--data-ascii", "--json", "--form", "--upload-file", "--config", "--connect-to", "--resolve", "--proxy", "--remote-name", "--write-out", "--libcurl", "--etag-save", "--hsts", "--alt-svc", "--engine", "--output-dir", "--create-dirs"];

export function leadingArgReason(head, argv) {
  const hop = REMOTE_HOP[head];
  if (hop) {
    for (const t of argv.slice(1)) {
      const name = t.split("=")[0];
      if (abbreviatedLongFlag(name, hop.long) || (/^-[A-Za-z]+/.test(t) && !t.startsWith("--") && [...t.slice(1)].some((c) => hop.short.includes(c)))) {
        return `${head} ${t} reaches another host — the screen does not follow a second hop`;
      }
    }
  }
  // diff -l/--paginate forks `pr`; git %G placeholders and --show-signature run gpg.
  if (head === "diff" && argv.slice(1).some((t) => /^-[A-Za-z]*l/.test(t) || abbreviatedLongFlag(t, ["--paginate"]))) return "diff -l/--paginate starts pr";
  if (head === "git" && argv.some((t) => t.includes("%G") || abbreviatedLongFlag(t, ["--show-signature"]))) return "git signature checks run gpg";
  if (head === "curl") {
    for (const t of argv.slice(1)) {
      const name = t.split("=")[0];
      if (name === "--engine") return "curl --engine loads a shared object";
      if (["--ssl-sessions", "--hsts", "--alt-svc", "--etag-save", "--libcurl"].includes(name)) return `curl ${name} writes a file`;
      if (/^--[^-]/.test(name) && CURL_SENSITIVE.some((f) => f !== name && f.startsWith(name))) return `curl ${t} abbreviates a write, body, method or route option`;
    }
  }
  const spec = NPM_OPTIONS[head];
  if (!spec) return null;
  for (const t of argv.slice(1)) {
    if (t === "--") break;
    if (t.startsWith("--") && !spec.long.includes(t.split("=")[0])) return `${head} option ${t} is not on its read list — unknown options are refused`;
    if (/^-[^-]/.test(t) && ![...t.slice(1)].every((c) => spec.short.includes(c))) return `${head} option ${t} is not on its read list — unknown options are refused`;
  }
  if (argv.length > 1 && argv[1].startsWith("-") && !["--version", "-v"].includes(argv[1])) {
    return `${head} ${argv[1]} before the verb may take the next word as its value`;
  }
  return null;
}

// ─────────────────────────────────────────────────────────────────────────────
// THE FAIL-CLOSED PRE-FILTER — runs before any parse, and evaluates nothing
// ─────────────────────────────────────────────────────────────────────────────
//
// Four review rounds each found a high by teaching the screen one more way a
// shell string can mean something else. So these shapes are refused outright,
// without asking what they would expand to: a `$` or backtick outside single
// quotes, a backslash escape, `<(`/`>(`, a quote that opens or closes
// mid-word, an environment prefix, a glob in the command position, and the
// builtins and wrappers that run another command. The tokenizer behind this
// only has to be right for the plain case.

const RUNS_ANOTHER = new Set(["eval", "source", ".", "exec", "xargs", "env", "builtin", "nohup", "sudo", "doas", "timeout", "time", "nice", "setsid", "chroot", "su", "npx", "yarn"]);
const WORD_END = /[\s|&;)]/;

/** @returns {string|null} why the raw command is refused before any parse, or null */
export function failClosedReason(command) {
  const cmd = String(command ?? "");
  let quote = null;
  let prev = " ";
  let masked = "";
  for (let i = 0; i < cmd.length; i++) {
    const ch = cmd[i];
    const next = cmd[i + 1] ?? "";
    if (quote) {
      if (ch === quote) {
        quote = null;
        if (next && !WORD_END.test(next)) return "a quote that closes mid-word";
      } else if (quote === '"' && (ch === "$" || ch === "`" || ch === "\\" || ch === "!")) {
        return `a ${ch === "\\" ? "backslash" : ch} inside double quotes`;
      }
      masked += "Q";
      continue;
    }
    if (ch === "'" || ch === '"') {
      if (!/[\s=|&;(]/.test(prev)) return "a quote that opens mid-word";
      quote = ch;
      masked += "Q";
      prev = ch;
      continue;
    }
    if (ch === "$") return "a $ outside single quotes";
    if (ch === "!") return "a ! outside single quotes (history expansion when pasted into a terminal)";
    if (ch === "`") return "a backtick";
    if (ch === "\\") return "a backslash escape";
    if ((ch === "<" || ch === ">") && next === "(") return `process substitution ${ch}(`;
    masked += ch;
    prev = ch;
  }
  if (quote) return null; // unterminated: the existing parse refuses it
  let at = 0;
  for (const seg of masked.split(/[|&;\n]/)) {
    const lead = /^[\s(!{]*/.exec(seg)[0].length;
    const word = /^\S*/.exec(seg.slice(lead))[0];
    const rawWord = cmd.slice(at + lead, at + lead + word.length).replace(/['"]/g, "");
    at += seg.length + 1;
    if (!word) continue;
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(rawWord)) return `an environment prefix (${rawWord})`;
    if (/[*?[]/.test(word)) return "a glob in the command position";
    if (RUNS_ANOTHER.has(rawWord.split("/").pop())) return `\`${rawWord}\` runs a command the screen does not read`;
  }
  return null;
}

// Heads whose QUOTED arguments are data (patterns, text): the host bound reads
// them masked. Every other head's arguments are targets, re-checked unmasked —
// `git remote show 'root@<host>:repo'` connects exactly as unquoted does.
export const QUOTED_DATA_HEADS = new Set(["grep", "egrep", "fgrep", "rg", "ag", "ack", "cat", "head", "tail", "sed", "jq", "echo", "printf", "sort", "uniq", "cut", "tr", "nl", "comm", "column", "rev", "wc", "find", "ls", "stat", "file", "tree", "diff", "basename", "dirname", "realpath", "readlink", "date", "cd", "pwd", "true", "false", "type", "which"]);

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
grep | short | ncrlviEohwFqHs
grep | value | ABC
grep | longval | --include --exclude --exclude-dir
sort | short | urn
uniq | short | c
cut | value | df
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
git status | long | --porcelain --short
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
