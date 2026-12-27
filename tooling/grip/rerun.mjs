#!/usr/bin/env node
// rerun.mjs — THE EXECUTOR HALF of the source-of-truth grip gate.
//
// Given a literal rerun command, ACTUALLY RUN IT and return a structured result
// an adjudicator can rule on. This module deliberately does NOT import level.mjs:
// executing a command and ranking an authority level are separate concerns, and
// fusing them is how a level-skip becomes invisible.
//
//   import { runRerun, admitsPassClaim, admitsAbsenceClaim } from "./rerun.mjs";
//
// THE DEFECT THIS EXISTS TO NOT REPEAT. doc-truth's `verifyCommand`
// (tooling/doc-truth/verify-docs.mjs) checks only whether the binary resolves
// on PATH, so it "confirmed" commands guaranteed to fail (`git show
// origin/main:api/THIS_FILE_DOES_NOT_EXIST.ex`, `curl http://127.0.0.1:1/...`)
// because git and curl exist. PATH resolution is not execution. Everything
// below executes.
//
// Dependency-free. ESM, node: builtins only. No side effect on import.

import { shellScreened, spawnFixed } from "./exec.mjs";
import { screenForExecution } from "./screen-allow.mjs";
import { existsSync } from "node:fs";
import { join } from "node:path";

// ── verdicts ─────────────────────────────────────────────────────────────────
// Deliberately NOT a pass/fail boolean. The whole point of D5/D6 is that the
// interesting states live between "pass" and "fail", and collapsing them is what
// lets an outage forge a pass-shaped absence claim.
export const VERDICT = {
  OK: "OK",                                   // ran, reached the right thing
  FAILED: "FAILED",                           // ran, and genuinely refutes the claim
  WRONG_ROUTE: "REACHABLE-WRONG-ROUTE",       // the world is UP, your route is wrong
  UNREACHABLE: "HOST-UNREACHABLE",            // the world is DOWN — says nothing about the route
  UNAVAILABLE: "UNAVAILABLE",                 // the probe could not run here at all
  NULL_READ: "NULL-READ",                     // the read came back empty/broken — NOT an absence
  UNSAFE_RERUN: "UNSAFE-RERUN",               // write-shaped; refused BEFORE execution
  ASYNC_DEFERRED: "ASYNC-DEFERRED",           // too costly to re-run inline
};

export const SCOPE = { SYNC: "SYNC-ADMISSIBLE", ASYNC: "ASYNC-DEFERRED" };

// Hard ceiling for an inline re-run. Measured sync costs (git show, scoped
// grep, curl to prod) sit well under it; anything slower is ASYNC-DEFERRED,
// never a failure.
export const SYNC_TIMEOUT_MS = 2000;

// ── (a) SAFETY — refuse write-shaped commands BEFORE executing ───────────────
// Ordered denylist. Each entry is evidence-driven, not vibes: we refuse on the
// command's SHAPE, because a "read-only" comment is provably not evidence —
// tooling/research-coverage/coverage.mjs once documented `scan` as
// "(read-only)" while it rewrote coverage-report.json. Comments do not bind.
const WRITE_SHAPES = [
  [/\brm\s/, "rm"],
  [/\bmv\s/, "mv"],
  [/\btrash\s/, "trash"],
  [/\bdd\s/, "dd"],
  [/\b(mkdir|touch|chmod|chown|ln)\s/, "filesystem mutation"],
  [/\btee\b/, "tee"],
  [/\bsed\s+-[a-z]*i\b/, "sed -i"],
  // `merge(?!-base)` is the ONLY carve-out in this list: `git merge-base` only
  // READS (it prints a commit id and writes no ref, index or tree). The
  // lookahead is anchored to the exact characters that follow, so `git merge`,
  // `git merge --abort` and `git merge origin/main` stay refused (rerun.test.mjs
  // §6c). `mergetool` is listed explicitly, before `merge`, because `\bmerge\b`
  // never matched it (no word boundary between "merge" and "tool").
  // GIT'S GLOBAL OPTIONS SIT BETWEEN `git` AND ITS VERB, so they are consumed
  // first: otherwise `git -C /tmp/repo push origin main` or
  // `git --no-pager reset --hard origin/main` would classify SAFE, and runRerun
  // executes what this admits. The pair branch carries the same nine
  // value-taking globals as screen.mjs's GIT_VALUE_GLOBALS (`--git-dir <path>`
  // eats its next token); attached `=` forms ride the generic branch, and a
  // valueless global (`--no-pager`) must NOT eat the verb.
  [/\bgit\s+(?:(?:(?:-[cC]|--git-dir|--work-tree|--namespace|--exec-path|--super-prefix|--attr-source|--config-env)\s+\S+|-{1,2}[\w-]+(?:=\S+)?)\s+)*(push|commit|checkout|switch|reset|rebase|mergetool|merge(?!-base)|clean|apply|am|tag|stash)\b/, "git write verb"],
  [/\b(npm|pnpm|yarn)\s+(publish|install|add|remove)\b/, "package mutation"],
  [/--write\b/, "--write"],
  [/--fix\b/, "--fix"],
  [/\bmutate\b/, "mutate"],
  [/\bpublish\b/, "publish"],
  [/\b(DROP|DELETE|INSERT|UPDATE|TRUNCATE|ALTER)\s/i, "SQL write"],
  // The verbs above are SHELL verbs, so an interpreter's inline program
  // (`node -e 'require("fs").rmSync(…)'`, `python3 -c 'import os;
  // os.remove(…)'`) needs its host language's APIs named. Only an
  // interpreter's quoted code is scanned raw (`executesItsQuotedArgument`);
  // every other head is quote-blanked, and a bare grep PATTERN is handled by
  // `blankSearchTerms`. Same caveat as INTERPRETER_SHAPES: a denylist of
  // mutating APIs cannot be complete.
  [/\b(rmSync|unlinkSync|rmdirSync|writeFileSync|appendFileSync|renameSync|truncateSync)\b/, "fs mutation API"],
  [/\b(shutil\.rmtree|os\.(remove|unlink|rmdir|rename|truncate))\b/, "fs mutation API"],
  // Elixir/Erlang — this repo's primary runtime, so an `elixir -e` / `iex -e`
  // rerun is a realistic shape here in a way `perl -e` is not. `File.rm!` has
  // no trailing space, so the shell-verb `\brm\s` rule never saw it.
  [/\bFile\.(rm|rm_rf|rm!|rm_rf!|write|write!|mkdir|mkdir_p|cp|cp_r|rename|touch)\b!?/, "Elixir File mutation API"],
  [/\bRepo\.(insert|update|delete|insert_all|update_all|delete_all)\b!?/, "Ecto Repo write"],
  [/\b(file|filelib)\s*:\s*(delete|write_file|make_dir|del_dir|rename)\b/, "Erlang file mutation API"],
  [/\bcurl\b[^|]*\s-X\s*(POST|PUT|PATCH|DELETE)/i, "curl write method"],
  [/\bcurl\b[^|]*\s(-d|--data|--data-raw|--data-binary|-F|--form|-T|--upload-file)\b/, "curl request body"],
  [/\bbp\s+\w+\s+(create|publish|patch|delete|close|claim|stamp|pulse|set)\b/, "bp write verb"],
];

// Redirections that WRITE. `>/dev/null` and `2>&1` discard and are allowed;
// anything else redirecting into a path creates or truncates a file.
const WRITE_REDIRECT = /(^|[^0-9&])>>?\s*(?!\/dev\/(null|stderr|stdout)\b)(?!&)\S/;

// Commands measured to write despite documenting themselves as read-only. This
// list is the ONLY defensible way to catch a liar: it is grounded in a read of
// the implementation, not in what the tool says about itself.
const KNOWN_WRITERS = [
  // coverage.mjs's `scan` rewrites coverage-report.json (writeJsonAtomic). Its
  // header once called scan "(read-only)"; it now says NOT read-only.
  [/research-coverage\/coverage\.mjs\s+scan\b/, "coverage.mjs scan rewrites coverage-report.json (writeJsonAtomic in its scan arm)"],
];

// ── QUOTE AWARENESS — the shapes above describe SHELL SYNTAX, not TEXT ───────
//
// A `>` or the word `publish` inside a quoted argument is DATA the command
// reads, not syntax the shell executes. A raw scan refuses read-only commands
// like these:
//
//   grep -n "a > b" README.md                    → "output redirection to a file"
//   grep -rn "npm publish instructions" docs/    → "package mutation"
//   git log --grep="publish flow"                → "publish"
//
// and a gate that punishes honest work gets routed around (D3).
//
// THE TRAP INSIDE THE FIX. For some commands the quoted string IS the code
// being executed: `psql -c 'DROP TABLE docs'` and `sh -c 'rm -rf /tmp/y'` would
// become falsely safe under naive blanking. So an interpreter shape is scanned
// RAW.
//
// THIS DENYLIST IS NECESSARILY INCOMPLETE. There is no bounded list of every
// binary that will execute a string handed to it. It errs toward REFUSAL, but
// it must never be read as a proof of safety: the verdict it supports is "no
// write shape detected", never "this command cannot write".
const INTERPRETER_SHAPES = [
  /\b(sh|bash|zsh|dash|ksh)\s+(-[a-zA-Z]+\s+)*-c\b/,   // sh -c '<program>'
  /\bpsql\b[^|]*\s-c\b/,                                // psql -c '<SQL>'
  /\b(mysql|sqlite3)\b[^|]*\s-e\b/,                     // mysql -e '<SQL>'
  /\bnode\s+(-e|--eval)\b/,                             // node -e '<JS>'
  /\bpython[\d.]*\s+-c\b/,                              // python -c '<py>'
  /\b(perl|ruby)\s+-e\b/,                               // perl -e '<code>'
  /\bawk\b/,                                            // awk '{system("…")}'
  /\beval\b/,                                           // eval '<anything>'
  /\bxargs\b[^|]*\s-I\b/,                               // xargs -I{} '<cmd>'
  /\bssh\b[^|]*\s(["'])/,                               // ssh host '<remote cmd>'
  /\b(su|sudo)\s+(-[a-zA-Z]+\s+|\S+\s+)*-c\b/,          // su -c '<program>'
  /\b(watch|nohup|timeout|flock|chroot|nice|ionice)\b/, // wrappers that take a command
  /\b(elixir|iex|erl|mix\s+run)\b[^|]*\s(-e|--eval)\b/, // elixir -e '<code>'
];

// Heads whose -c / -e flag takes DATA, not code: -e is a pattern for grep, an
// expression for sed, and -c is a config assignment for git. These are the
// commands the quote-awareness fix exists to stop refusing, so they must not be
// swept up by the shape rule below.
const DATA_FLAG_HEADS = /^(grep|egrep|fgrep|rg|ag|ack|sed|git|jq|comm|cut|sort|uniq|wc|head|tail|tr|nl)$/;

// THE SHAPE RULE. A denylist of interpreter NAMES can never be complete (`su
// -c`, `watch`, `elixir -e` and `iex -e` all slipped past one), so the last
// line of defence keys on SHAPE: any head handed a quoted argument through the
// conventional inline-program flags (-c / -e / --eval / --command / --exec) is
// treated as an interpreter unless it is a known data-flag tool. An unknown
// binary is assumed to execute its quoted string.
//
// THE DIRECTION OF THE ERROR IS THE POINT. A wrong allowlist entry costs a
// visible FALSE REFUSAL; a wrong denylist entry costs a FALSE PERMISSION on a
// command about to run. So the unbounded set gets the conservative default.
const INLINE_PROGRAM_FLAG = /(?:^|[|;&(]\s*)([\w./-]+)(?:\s+[^|;&]*?)?\s(?:-c|-e|--eval|--command|--exec)\s*["']/g;

function headTakesCodeInQuotes(cmd) {
  INLINE_PROGRAM_FLAG.lastIndex = 0;
  for (let m; (m = INLINE_PROGRAM_FLAG.exec(cmd)) !== null; ) {
    const head = m[1].split("/").pop();
    if (!DATA_FLAG_HEADS.test(head)) return true;
  }
  return false;
}

/** Does this command hand its quoted argument to something that EXECUTES it? */
function executesItsQuotedArgument(cmd) {
  return INTERPRETER_SHAPES.some((re) => re.test(cmd)) || headTakesCodeInQuotes(cmd);
}

/**
 * Replace the CONTENTS of every quoted span with spaces, 1:1 (quote characters
 * included), leaving unquoted text — real shell syntax — byte-identical. Offsets
 * are preserved so a reported match still lines up with the original string.
 *
 * Returns null when the scan ends INSIDE an unterminated quote: that is a
 * malformed command, and blanking its tail would hide whatever follows the
 * stray quote. Callers fall back to the raw scan.
 */
export function blankQuotedSpans(command) {
  const cmd = String(command || "");
  let out = "";
  let quote = null;
  for (let i = 0; i < cmd.length; i++) {
    const ch = cmd[i];
    if (quote === "'") {
      // Single quotes are literal in POSIX sh — no escapes inside them.
      out += ch === "'" ? ((quote = null), " ") : " ";
    } else if (quote === '"') {
      if (ch === "\\" && i + 1 < cmd.length) { out += "  "; i++; continue; }
      out += ch === '"' ? ((quote = null), " ") : " ";
    } else if (ch === "'" || ch === '"') {
      quote = ch;
      out += " ";
    } else if (ch === "\\" && i + 1 < cmd.length) {
      // An escaped character outside quotes is literal data (`\>` is a `>`
      // glyph, not a redirect), so neutralise the pair — still 1:1.
      out += "  ";
      i++;
    } else {
      out += ch;
    }
  }
  return quote === null ? out : null;
}

// ── SEARCH TERMS ARE OPERANDS, NOT SYNTAX ───────────────────────────────────
//
// `blankQuotedSpans` makes text the author QUOTED data. A matcher's PATTERN is
// an operand without quotes too: `grep -rn rmSync tooling/grip/`,
// `grep -n publish docs/INDEX.md` and `git log --grep=publish -5` are reads
// whose only sin is what they search for, and quoting the pattern should not
// be what flips the verdict.
//
// So: inside a MATCHER segment, blank the pattern operand the same 1:1 way
// quoted spans are blanked. Three guards keep this from widening the gate:
//
//   • it runs ONLY on the quote-blanked string, so an interpreter shape (whose
//     quoted argument IS its program) never reaches it — see classifySafety;
//   • it blanks the PATTERN ONLY: one positional per segment, or the value of
//     `-e`/`--regexp`/`--grep`. Every other token — paths, redirects, the next
//     pipeline segment — is left byte-identical, so `grep -rn foo . > out` is
//     still refused for the redirect and `grep foo | rm -rf x` is still refused
//     for the `rm`;
//   • a token carrying ANY shell metacharacter is left RAW. If it is not a
//     plain word, this function does not claim to know it is data.
//
// The direction of the error stays where the rest of this file puts it: getting
// this wrong costs a FALSE REFUSAL of a read, never a false permission on a
// write.

const MATCHER_HEAD = /^(grep|egrep|fgrep|rg|ag|ack)$/;

// Flags whose VALUE is the pattern — blank the value, and the positional that
// follows is then a PATH, not a pattern.
const PATTERN_VALUE_FLAG = /^(-e|--regexp|--grep)$/;

// Flags whose value is NOT a pattern and must be stepped over so the positional
// scan does not mistake the value for the pattern.
const SKIP_VALUE_FLAG = /^(-f|--file|-m|--max-count|-A|-B|-C|--after-context|--before-context|--context|--include|--exclude|--exclude-dir|--include-dir|--binary-files|--color|--colour|--devices|--directories|-d|--label)$/;

// Anything that is not a plain word is not provably data.
const PLAIN_WORD = /^[^<>|;&$`()\'"]+$/;

function blankSpan(chars, start, end) {
  for (let i = start; i < end; i++) chars[i] = " ";
}

/**
 * Blank the PATTERN operand of every matcher segment, 1:1, so offsets survive.
 * Input MUST already be quote-blanked (never the raw string of an interpreter
 * shape). Pure.
 */
export function blankSearchTerms(scanned) {
  const src = String(scanned || "");
  const chars = [...src];

  // Quoted spans are already blanked, so a metacharacter here is real syntax:
  // segment boundaries are honest.
  let segStart = 0;
  const segments = [];
  for (let i = 0; i <= src.length; i++) {
    if (i === src.length || "|;&".includes(src[i])) {
      if (i > segStart) segments.push([segStart, i]);
      segStart = i + 1;
    }
  }

  for (const [from, to] of segments) {
    const tokens = [];
    const re = /\S+/g;
    re.lastIndex = 0;
    const seg = src.slice(from, to);
    for (let m; (m = re.exec(seg)) !== null; ) {
      tokens.push({ text: m[0], start: from + m.index, end: from + m.index + m[0].length });
    }
    if (!tokens.length) continue;

    // Step past leading `VAR=value` assignments to find the head.
    let i = 0;
    while (i < tokens.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(tokens[i].text)) i++;
    if (i >= tokens.length) continue;

    const head = tokens[i].text.split("/").pop();
    let patternIsPositional = true;

    if (MATCHER_HEAD.test(head)) {
      i++;
    } else if (head === "git") {
      // Find git's sub-verb, skipping globals (and their separated values).
      i++;
      while (i < tokens.length && tokens[i].text.startsWith("-")) {
        const g = tokens[i].text;
        i++;
        if (/^(-c|-C|--git-dir|--work-tree|--namespace|--exec-path|--super-prefix|--attr-source|--config-env)$/.test(g)) i++;
      }
      if (i >= tokens.length) continue;
      const verb = tokens[i].text;
      i++;
      if (verb === "grep") {
        // `git grep [flags] PATTERN [-- paths]` — same shape as grep.
      } else if (verb === "log" || verb === "show" || verb === "rev-list") {
        // Only `--grep`/`--author`-style pattern flags carry data here; there is
        // no positional pattern to blank.
        patternIsPositional = false;
      } else {
        continue;
      }
    } else {
      continue;
    }

    let seenPatternFlag = false;
    for (; i < tokens.length; i++) {
      const t = tokens[i].text;
      if (t === "--") break;                       // everything after is a path
      if (t.startsWith("-") && t !== "-") {
        const eq = t.indexOf("=");
        if (eq > 0 && PATTERN_VALUE_FLAG.test(t.slice(0, eq))) {
          const vStart = tokens[i].start + eq + 1;
          if (PLAIN_WORD.test(src.slice(vStart, tokens[i].end))) {
            blankSpan(chars, vStart, tokens[i].end);
            seenPatternFlag = true;
          }
          continue;
        }
        if (PATTERN_VALUE_FLAG.test(t)) {
          const v = tokens[i + 1];
          if (v && PLAIN_WORD.test(v.text)) { blankSpan(chars, v.start, v.end); i++; }
          seenPatternFlag = true;
          continue;
        }
        if (SKIP_VALUE_FLAG.test(t)) { i++; continue; }
        continue;                                   // valueless flag or cluster
      }
      if (!patternIsPositional || seenPatternFlag) break;
      if (PLAIN_WORD.test(t)) blankSpan(chars, tokens[i].start, tokens[i].end);
      break;                                        // exactly ONE positional pattern
    }
  }

  return chars.join("");
}

/**
 * Classify a command as safe to re-run, or refuse it. Pure; no execution.
 * @returns {{safe: boolean, reason: string}}
 */
export function classifySafety(command) {
  const cmd = String(command || "").trim();
  if (!cmd) return { safe: false, reason: "empty command" };

  // Scan the SYNTAX, not the text — except where the quoted text IS the syntax.
  const blanked = executesItsQuotedArgument(cmd) ? null : blankQuotedSpans(cmd);
  // A matcher's PATTERN is an operand whether or not the author quoted it, so
  // blank it too — but only on the path where quote-blanking already applied.
  const scanned = blanked === null ? cmd : blankSearchTerms(blanked);

  for (const [re, why] of KNOWN_WRITERS) {
    if (re.test(scanned)) return { safe: false, reason: `known writer: ${why}` };
  }
  for (const [re, why] of WRITE_SHAPES) {
    if (re.test(scanned)) return { safe: false, reason: `write-shaped verb: ${why}` };
  }
  if (WRITE_REDIRECT.test(scanned)) {
    return { safe: false, reason: "write-shaped verb: output redirection to a file" };
  }
  return { safe: true, reason: "no write shape detected" };
}

// ── (b) SCOPE + BUILD WARMTH classifier ──────────────────────────────────────
// Scope alone does not decide: BUILD WARMTH is a third input. A targeted
// single-file `mix test` takes seconds against a warm api/_build/test but over
// a minute on a fresh worktree's first run, because Elixir compiles every file
// first. So an Elixir command is ASYNC-DEFERRED unless its env's build is warm.

const ELIXIR = /\b(mix|iex)\b/;

// Commands measured to take tens of seconds or more.
const HEAVY_SHAPES = [
  [/doc-truth\/acceptance[\w-]*\.mjs/, "corpus-wide acceptance ≈39.3s"],
  [/research-coverage\/coverage\.mjs/, "coverage scan ≈28.7s"],
  [/\bdocker\b/, "docker"],
  [/\bmake\b/, "make wraps arbitrary cost"],
  [/\bgh\s+(run|workflow)\b/, "CI round-trip"],
];

/** Which MIX_ENV a command will build against. */
export function mixEnvOf(command) {
  const m = /MIX_ENV=(\w+)/.exec(command);
  if (m) return m[1];
  return /\bmix\s+test\b/.test(command) ? "test" : "dev";
}

/** Is the Elixir build warm for this env? Pure filesystem probe, no execution. */
export function isBuildWarm(command, root = process.cwd()) {
  return existsSync(join(root, "api", "_build", mixEnvOf(command), "lib", "barkpark"));
}

/**
 * SYNC-ADMISSIBLE (safe to re-run inline) vs ASYNC-DEFERRED (must be queued).
 * @returns {{scope: string, reason: string}}
 */
export function classifyScope(command, root = process.cwd()) {
  const cmd = String(command || "");

  if (ELIXIR.test(cmd)) {
    const env = mixEnvOf(cmd);
    if (!isBuildWarm(cmd, root)) {
      return { scope: SCOPE.ASYNC, reason: `Elixir on a COLD build: api/_build/${env}/lib/barkpark absent (first run compiles ~800 files, measured 81.74s)` };
    }
    return { scope: SCOPE.SYNC, reason: `Elixir on a WARM api/_build/${env} build (measured ≈4s targeted)` };
  }
  for (const [re, why] of HEAVY_SHAPES) {
    if (re.test(cmd)) return { scope: SCOPE.ASYNC, reason: `known heavy: ${why}` };
  }
  // An unscoped full-tree grep is a corpus walk, not a lookup.
  if (/\b(grep|rg)\b/.test(cmd) && /\s-[a-zA-Z]*r/.test(cmd) && !/\s(\.\/|[\w.-]+\/)/.test(cmd)) {
    return { scope: SCOPE.ASYNC, reason: "unscoped recursive grep walks the whole corpus" };
  }
  return { scope: SCOPE.SYNC, reason: "bounded lookup" };
}

// ── (c) REACHABILITY — keys on the PAIR (code, exit), never the code alone ───
//   code=200 exit=0    reachable, right route
//   code=404 exit=0    REACHABLE, WRONG ROUTE
//   code=000 exit=28   HOST UNREACHABLE (timeout)
//   code=000 exit=7    HOST UNREACHABLE (refused)
// Collapsing these to "non-200" merges "your route is wrong" with "the world is
// down", which lets an outage forge a pass-shaped absence claim.
const CURL_TRANSPORT_FAILURES = new Set([5, 6, 7, 28, 35, 52, 56]);

/**
 * Rule on an HTTP probe from the (code, exit) PAIR. Pure — the classifier is
 * separable from the network so it can be proven without one.
 * @returns {{verdict: string, reachable: boolean|null}}
 */
export function classifyHttp(code, exit) {
  if (exit !== 0) {
    if (CURL_TRANSPORT_FAILURES.has(exit)) return { verdict: VERDICT.UNREACHABLE, reachable: false };
    return { verdict: VERDICT.UNAVAILABLE, reachable: null }; // curl itself could not run
  }
  // exit 0 means a response came back: the host is UP whatever the status says.
  if (code >= 200 && code < 400) return { verdict: VERDICT.OK, reachable: true };
  return { verdict: VERDICT.WRONG_ROUTE, reachable: true };
}

// ── (d) execution ────────────────────────────────────────────────────────────

const HTTP_URL = /\bhttps?:\/\/[^\s'"|<>]+/;
const SSH_DENIED = /permission denied|no such identity|could not resolve hostname|host key verification failed/i;

// `cwd` makes opts.root the EXECUTION directory, not just a scope/warmth probe
// path, so a repo-relative rerun's verdict does not depend on where the caller
// was invoked.
function shell(cmd, timeoutMs, cwd) {
  return finishSpawn(Date.now(), shellScreened(cmd, {
    encoding: "utf8",
    timeout: timeoutMs,
    maxBuffer: 8 * 1024 * 1024,
    ...(cwd ? { cwd } : {}),
  }));
}

/**
 * Run one program with an ARGUMENT VECTOR — no shell, no word splitting, no
 * expansion. Every byte of every argv entry reaches the program as inert data.
 *
 * This exists because `shell()` is the wrong primitive for anything carrying
 * caller-supplied text. It is not a hardening layer on top of a gate; it is the
 * absence of the interpreter the gate would otherwise have to out-guess.
 */
function spawnArgv(file, args, timeoutMs) {
  return finishSpawn(Date.now(), spawnFixed(file, args, {
    encoding: "utf8",
    timeout: timeoutMs,
    maxBuffer: 8 * 1024 * 1024,
  }));
}

function finishSpawn(started, r) {
  return {
    exit: r.status,
    signal: r.signal,
    timedOut: r.error?.code === "ETIMEDOUT" || (r.status === null && r.signal === "SIGTERM"),
    stdout: r.stdout ?? "",
    stderr: r.stderr ?? "",
    ms: Date.now() - started,
    spawnError: r.error && r.error.code !== "ETIMEDOUT" ? String(r.error.code) : null,
  };
}

/**
 * Probe an HTTP URL for the (code, exit) pair. Separate minimal request so the
 * code is measured rather than scraped out of whatever the literal command
 * happened to print. Read-only GET.
 *
 * ARGV, NOT A SHELL STRING. `url` is untrusted input scanned out of a rerun
 * command. In a `/bin/sh -c` string, double quotes do NOT stop `$( )`, and the
 * substitution runs before curl does; classifySafety catches some payloads,
 * never the injection. An argument vector removes the interpreter, so every
 * metacharacter is inert data to curl.
 */
export function probeHttp(url, timeoutMs = SYNC_TIMEOUT_MS) {
  const secs = Math.max(1, Math.ceil(timeoutMs / 1000));
  const r = spawnArgv(
    "curl",
    ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", String(secs), String(url)],
    timeoutMs + 500,
  );
  const code = Number.parseInt(r.stdout.trim(), 10);
  return { code: Number.isNaN(code) ? 0 : code, exit: r.exit ?? -1, ms: r.ms };
}

// ── (d2) SILENCE — classified by TOOL FAMILY first, exit code second (D50) ───
//
// D6 — NULL-READ IS ITS OWN VERDICT. An empty stdout, a zero-byte read or a
// tool-level failure may NEVER become an admissible negative claim ("X is
// absent"): a read that came back empty once became a "0-byte file" fact about
// a file that was 2693 bytes everywhere.
//
// THERE IS NO FLAT RULE. A missing operand exits 2 with 0 bytes for both
// `diff` and `grep`, and must be a tool error for both, not an absence for one.
// grep's rc1 means "no match" (an ABSENCE answer) while diff's rc1 means
// "differences found", with content. Reading any rc1 as a real absence would
// let a diff that found differences be cited as proof something is missing.
// Family first, exit code second.
export const FAMILY = Object.freeze({
  MATCHER: "MATCHER",             // grep/rg   rc1 = a genuine no-match
  PREDICATE: "PREDICATE",         // is-ancestor/test  answers with the exit code alone
  DIFFER: "DIFFER",               // diff/cmp  rc1 = DIFFERENCES FOUND, not absence
  QUERY_LISTER: "QUERY-LISTER",   // git log/ls/go vet  rc0+empty = an EMPTY SET
  CONTENT_FETCH: "CONTENT-FETCH", // git show/cat-file  rc128 needs a stderr rule
  UNKNOWN: "UNKNOWN",             // unrecognised — keeps the conservative default
});

// DISPATCH ON THE HEAD TOKEN, never on a loose word match: `git log
// --grep=zzz` contains `grep` but is not a MATCHER. The head is the first real
// token, with leading `VAR=value` assignments stripped and a path reduced to
// its basename, so `LC_ALL=C /usr/bin/grep` is still a MATCHER.
const MATCHER_HEADS = new Set(["grep", "egrep", "fgrep", "rg", "ugrep", "ug", "ag", "ack"]);
const LISTER_HEADS = new Set(["ls", "find"]);
const GIT_CONTENT_FETCH = new Set(["show", "cat-file"]);
const GIT_LISTERS = new Set([
  "diff", "log", "ls-tree", "ls-files", "rev-list", "rev-parse",
  "status", "show-ref", "for-each-ref", "blame", "describe", "shortlog",
]);
const GO_LISTERS = new Set(["vet", "build", "list"]);
// `git grep` is a MATCHER: its exit-code grammar is grep's (rc1 is a genuine
// no-match), as census.mjs's GIT_MATCHER also says. As UNKNOWN, its rc128 (an
// unresolvable ref, a missing repo) would be ruled FAILED and absence-eligible:
// an environment fault laundered into a proven absence.
const GIT_MATCHERS = new Set(["grep"]);

/** Tokens of a command segment, with env assignments stripped. */
function tokens(segment) {
  const all = segment.trim().split(/\s+/).filter(Boolean);
  let i = 0;
  while (i < all.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(all[i])) i++;
  return all.slice(i);
}

/** git's first NON-option token — `git -C /tmp show` is still a `show`. */
function gitSubcommand(rest) {
  for (let i = 0; i < rest.length; i++) {
    const t = rest[i];
    if (!t.startsWith("-")) return { verb: t, args: rest.slice(i + 1) };
    // `-C <path>` and `-c <k=v>` consume the token after them.
    if (t === "-C" || t === "-c") i++;
  }
  return { verb: "", args: [] };
}

// A pipeline's exit code is its LAST command's, so the family must be read from
// the last stage: `git show HEAD:x | grep -c foo` exits 1 as a grep no-match,
// not as a git failure. `||`, `&&` and `;` are NOT pipes — for `a || b` the exit
// code belongs to a when a succeeds and to b when it does not, so the provenance
// is genuinely ambiguous and the family stays UNKNOWN (the conservative default)
// rather than being guessed.
const AMBIGUOUS_LIST = /\|\||&&|;/;

/** Which tool family's exit-code grammar governs this command? Pure. */
function lastStageParts(command) {
  const cmd = String(command || "").trim();
  if (!cmd) return null;
  // Scan SYNTAX, not text — a `|` or the word `diff` inside a quoted pattern is
  // data, exactly as in classifySafety. An unterminated quote falls back to raw.
  const blanked = blankQuotedSpans(cmd) ?? cmd;
  if (AMBIGUOUS_LIST.test(blanked)) return null;

  // Find the pipe on the BLANKED text (a quoted `|` is data, not a pipeline),
  // then slice the ORIGINAL at that offset — blanking is 1:1, so the offsets
  // line up. Tokenising the blanked text instead DELETES quoted arguments
  // entirely, and `git -C "<path>" show X` then reads its own subcommand as the
  // argument to -C: the whole command falls to UNKNOWN.
  const pipe = blanked.lastIndexOf("|");
  const parts = tokens(pipe === -1 ? cmd : cmd.slice(pipe + 1));
  if (parts.length === 0) return null;
  return { head: parts[0].split("/").pop(), rest: parts.slice(1) };
}

export function classifyFamily(command) {
  const stage = lastStageParts(command);
  if (!stage) return FAMILY.UNKNOWN;
  const { head, rest } = stage;
  const has = (...flags) => rest.some((t) => flags.some((f) => t === f || t.startsWith(`${f}=`)));

  if (MATCHER_HEADS.has(head)) return FAMILY.MATCHER;
  if (head === "test" || head === "[") return FAMILY.PREDICATE;
  // `cmp -s` answers with its exit code alone; bare `cmp` prints the first
  // difference, so it reads as a DIFFER.
  if (head === "cmp") return has("-s", "--quiet", "--silent") ? FAMILY.PREDICATE : FAMILY.DIFFER;
  if (head === "diff") return FAMILY.DIFFER;
  if (LISTER_HEADS.has(head)) return FAMILY.QUERY_LISTER;

  if (head === "git") {
    const { verb, args } = gitSubcommand(rest);
    const hasArg = (...flags) => args.some((t) => flags.some((f) => t === f || t.startsWith(`${f}=`)));
    if (verb === "merge-base") return hasArg("--is-ancestor") ? FAMILY.PREDICATE : FAMILY.QUERY_LISTER;
    if (GIT_MATCHERS.has(verb)) return FAMILY.MATCHER;
    if (GIT_CONTENT_FETCH.has(verb)) return FAMILY.CONTENT_FETCH;
    if (verb === "diff" && hasArg("--quiet", "--exit-code")) return FAMILY.DIFFER;
    if (GIT_LISTERS.has(verb)) return FAMILY.QUERY_LISTER;
    return FAMILY.UNKNOWN;
  }
  if (head === "go") {
    const verb = rest.find((t) => !t.startsWith("-")) ?? "";
    return GO_LISTERS.has(verb) ? FAMILY.QUERY_LISTER : FAMILY.UNKNOWN;
  }
  return FAMILY.UNKNOWN;
}

// ── SILENT BY DESIGN — a predicate that answers with its exit code alone ─────
//
// D6 says a silent success is a broken read, but two of the best-polarised
// spellings are silent on request:
//
//   git cat-file -e origin/main:<path>   rc0 present / rc128 absent, 0 bytes
//   grep -q <pat> <file>                 rc0 match  / rc1 no-match,  0 bytes
//
// The suppression is NARROW ON PURPOSE: it fires only when the flag that
// demands silence is on the command line, so a plain `grep` that exits 0 with
// no output keeps its NULL-READ ruling.
const QUIET_CLUSTER = /^-[A-Za-z]*q[A-Za-z]*$/;
const QUIET_LONG = new Set(["--quiet", "--silent"]);
const isQuietFlag = (t) => QUIET_LONG.has(t) || QUIET_CLUSTER.test(t);

/** Is this command's silence at exit 0 the ANSWER rather than a failed read? */
export function isSilentByDesign(command) {
  const stage = lastStageParts(command);
  if (!stage) return false;
  const { head, rest } = stage;
  if (head === "git") {
    const { verb, args } = gitSubcommand(rest);
    // `cat-file -e` prints nothing by contract; `cat-file -t` prints the type.
    if (verb === "cat-file") return args.includes("-e");
    if (GIT_MATCHERS.has(verb)) return args.some(isQuietFlag);
    return false;
  }
  if (MATCHER_HEADS.has(head)) return rest.some(isQuietFlag);
  return false;
}

// ── A TOOLCHAIN FAULT IS NOT A REFUTATION ────────────────────────────────────
//
// A `go test` whose package never built exits 1, and as UNKNOWN that would
// rule FAILED and absence-eligible, which tooling/pds/adjudicate.mjs turns into
// "the command ran and REFUTES the claim" when no test binary was produced and
// nothing was asserted. A host whose `cc` is a shim must not become evidence
// that a guard is broken.
//
// THE EXIT CODE CANNOT BE THE DISCRIMINATOR. Both of these exit 1, measured
// side by side on this host:
//
//   a genuine assertion failure  --- FAIL: TestGenuineFailure (0.00s)
//                                FAIL\tprobe\t0.152s
//   a package that never built   FAIL\tprobe [setup failed]
//                                # probe
//                                p_test.go:5:3: no required module provides package …
//
// So the discriminator is the OUTPUT MARKER, and the marker table is keyed BY
// HEAD rather than being one flat regex list: `node --test` printing the string
// "[build failed]" out of a FIXTURE must not be read as Go's build-failure
// banner. A toolchain's own dialect only speaks for that toolchain.
//
// Fails CLOSED in one direction only: a matched marker demotes a decisive
// verdict to UNAVAILABLE (inadmissible for a pass AND for an absence). It can
// never promote anything, and it is inert at exit 0.
const TOOLCHAIN_FAULTS = new Map([
  ["go", [
    [/\[build failed\]/, "the Go package failed to BUILD — the test binary was never produced"],
    [/\[setup failed\]/, "the Go package failed to SET UP — the test binary was never produced"],
    [/^# \S*cgo\b/m, "cgo could not be compiled by this host's C driver"],
    [/no required module provides package/, "a module dependency is not present on this host"],
    [/cannot find package|package \S+ is not in (?:GOROOT|std)/, "a package could not be resolved on this host"],
    [/build constraints exclude all Go files/, "no Go file in the package builds on this host"],
    [/go: (?:updates to go\.mod needed|cannot find main module|download|module .* found .* but does not contain)/, "the Go module graph could not be resolved on this host"],
    [/go: -.*flag provided but not defined|flag provided but not defined: -/, "the toolchain rejected the recipe's own flags — nothing was run"],
  ]],
  ["mix", [
    [/== Compilation error/, "Elixir compilation failed — no test was run"],
    [/\*\* \(Mix\)/, "mix could not set the run up"],
    [/Could not compile dependency|could not compile dependency/, "a dependency failed to compile on this host"],
  ]],
  ["npm", JS_FAULTS()],
  ["pnpm", JS_FAULTS()],
  ["yarn", JS_FAULTS()],
  ["node", JS_FAULTS()],
  ["cargo", [
    [/^error\[E\d+\]|could not compile/m, "the Rust crate failed to compile — no test binary was produced"],
  ]],
]);

/**
 * `Cannot find module` and friends are the JS toolchain's build faults: the
 * module graph never resolved, so no test ever ran. Anchored to a stderr-shaped
 * line so a test that PRINTS the phrase in an assertion message is not caught.
 */
function JS_FAULTS() {
  return [
    [/^\s*(?:Error: )?Cannot find module /m, "a JS module could not be resolved on this host"],
    [/ERR_MODULE_NOT_FOUND|code: 'MODULE_NOT_FOUND'/, "a JS module could not be resolved on this host"],
    [/npm ERR! (?:code )?E(?:NOENT|RESOLVE|ACCES)/, "npm could not set the run up on this host"],
  ];
}

/**
 * Did this command fail to BUILD/SET UP rather than to ASSERT? Pure.
 *
 * @returns {string|null} the reason, or null when this is not a toolchain fault
 */
export function classifyToolchainFault(command, run = {}) {
  const stage = lastStageParts(command);
  if (!stage) return null;
  const markers = TOOLCHAIN_FAULTS.get(stage.head);
  if (!markers) return null;
  // Inert at success and when nothing was measured. A fault is only ever read
  // out of a run that ALREADY failed — this never manufactures a failure.
  if (run.exit === 0 || run.exit === null || run.exit === undefined) return null;
  const text = `${String(run.stdout ?? "")}\n${String(run.stderr ?? "")}`;
  for (const [pattern, why] of markers) {
    if (pattern.test(text)) return why;
  }
  return null;
}

// ── A REFUSED bp READ IS NOT AN ANSWER ───────────────────────────────────────
//
// `bp … -o json` tells a refusal as a JSON body on stdout and exits nonzero, but
// a pipe keeps only its LAST stage's exit code: `bp … | head` prints the refusal
// and exits 0, and `bp … | jq -r .x` prints `null` and exits 0. `pipefail` is no
// way out: `git log | head` would then exit 141. So this reads the output, and
// only when bp stands in front of a pipe. What it cannot see is a filter that
// drops the refusal (`| wc -l`, `| jq '.docs | length'`).

/** The stages of the pipeline bp feeds, from bp on, or null. Heads only. */
function stagesFromBp(command) {
  const cmd = String(command || "");
  // `2>&1` is a redirect, not a list separator. Only heads are read here, so the
  // blanked text will do.
  const syntax = (blankQuotedSpans(cmd) ?? cmd).replace(/\d*>&\d+/g, " ");
  for (const pipeline of syntax.split(/\|\||&&|[;&\n]/)) {
    const heads = pipeline.split("|").map((stage) => (tokens(stage)[0] ?? "").split("/").pop());
    const at = heads.indexOf("bp");
    if (at !== -1 && at < heads.length - 1) return heads.slice(at);
  }
  return null;
}

/** Is this text bp's error body — whole, or cut short by the next stage? */
function isBpRefusal(text) {
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    return /^\{\s*"error"\s*:\s*\{\s*"(bp_remedy|code)"\s*:/.test(text);
  }
  return body?.ok === false && typeof body.error === "object" && body.error !== null;
}

/**
 * Did bp's refusal, or the `null` jq makes of it, come out of a pipe that exited
 * 0? Pure. It can only demote an OK, never promote anything.
 *
 * @returns {string|null} the reason, or null
 */
function classifyBpRefusal(command, run) {
  if (run.exit !== 0) return null;
  const text = String(run.stdout ?? "").trim();
  if (!text) return null;
  const stages = stagesFromBp(command);
  if (!stages) return null;
  if (isBpRefusal(text)) return "bp refused the read, and the pipe's exit 0 belongs to its last stage";
  if (stages.includes("jq") && text.split("\n").every((line) => line.trim() === "null")) {
    return "jq printed only `null` — bp refused the read, or the field is not there";
  }
  return null;
}

/** Is git the tool that produced this exit code? (rc128 is git's dialect.) */
function isGitLed(command) {
  const stage = lastStageParts(command);
  return !!stage && stage.head === "git";
}

// FOUR SEMANTICS SHARE EXIT 128, and only one of them is decay. Keying decay on
// the exit code alone lets a worktree that never fetched `origin` report the
// ENTIRE ledger as decayed. rc128 is a NECESSARY PRECONDITION; the stderr
// pattern is the discriminator:
//   fatal: path 'x' does not exist in 'HEAD'                    → PATH-GONE
//   fatal: path 'x' exists on disk, but not in 'HEAD'           → PATH-GONE
//   fatal: invalid object name 'no-such-ref'.                   → REF-GONE
//   fatal: not a git repository (or any of the parent …)        → WRONG-CWD
const GIT_PATH_GONE = /does not exist in|exists on disk, but not in/i;
const GIT_REF_GONE = /invalid object name|unknown revision or path not in the working tree|bad revision|ambiguous argument/i;
const GIT_WRONG_CWD = /not a git repository/i;

/**
 * The rc128 discriminator, shared by every git-led family, so a MATCHER whose
 * head is `git` reaches the same rules as CONTENT_FETCH.
 */
function gitExit128(stderr, ok) {
  if (GIT_WRONG_CWD.test(stderr)) {
    return ok(VERDICT.UNAVAILABLE, "not a git repository here — an environment fault, never decay", false);
  }
  if (GIT_REF_GONE.test(stderr)) {
    return ok(VERDICT.UNAVAILABLE, `the ref could not be resolved here (unfetched or renamed): ${firstLine(stderr)} — an environment fault, never decay`, false);
  }
  if (GIT_PATH_GONE.test(stderr)) {
    return ok(VERDICT.FAILED, `the ref resolved and the path is NOT in it: ${firstLine(stderr)}`);
  }
  return ok(VERDICT.UNAVAILABLE, `git exited 128 with an unrecognised reason: ${firstLine(stderr) || "(no stderr)"}`, false);
}

/**
 * Rule on a completed run's (family, exit, output) triple. Pure — separable from
 * execution so every branch is provable without spawning anything.
 *
 * `absenceEligible: false` marks a result that RAN and answered decisively but
 * whose answer is not an absence — DIFFER's rc1 is "these differ", with content,
 * and citing it as "X is not there" is the polarity inversion this table exists
 * to prevent. It is a SEPARATE channel from the verdict on purpose: the verdict
 * vocabulary is shared with adjudicate.mjs (EXECUTION_MAP), and a new enum name
 * would fail closed to UNKNOWN-VERDICT there — correct, but it would silently
 * make the whole DIFFER family unusable downstream.
 *
 * @returns {{family: string, verdict: string, reason: string, absenceEligible: boolean}}
 */
export function classifySilence(command, run = {}) {
  const family = classifyFamily(command);
  const exit = run.exit;
  const stdout = String(run.stdout ?? "");
  const stderr = String(run.stderr ?? "");
  const empty = stdout.trim() === "";
  const bytes = Buffer.byteLength(stdout, "utf8");
  const ok = (verdict, reason, absenceEligible = true) => ({ family, verdict, reason, absenceEligible });

  // A BUILD THAT NEVER RAN IS NOT A REFUTATION. This runs BEFORE the family
  // switch on purpose: the fault is a property of the RUN, not of the family,
  // and every family's nonzero branch (UNKNOWN's default FAILED, QUERY-LISTER's
  // `exited N`) would otherwise convert it into a decisive answer. UNAVAILABLE
  // is INADMISSIBLE for a pass AND for an absence, so downstream it reads as
  // "says nothing either way" rather than "REFUTES the claim".
  const toolchainFault = classifyToolchainFault(command, run);
  if (toolchainFault) {
    return ok(
      VERDICT.UNAVAILABLE,
      `${toolchainFault} — the command never reached an assertion, so this is an environment fault, never a refutation`,
      false,
    );
  }

  // Above the switch for the same reason: whichever tool stands last in the
  // pipe, a refusal it passed on is nothing read.
  const bpRefusal = classifyBpRefusal(command, run);
  if (bpRefusal) return ok(VERDICT.NULL_READ, bpRefusal, false);

  switch (family) {
    // grep rc0 must PRINT: "matched" with nothing to show is a broken read.
    case FAMILY.MATCHER:
      if (exit === 0 && empty) {
        // `-q` was asked for: the exit code IS the output.
        if (isSilentByDesign(command)) return ok(VERDICT.OK, "the matcher matched and was told to answer with its exit code alone (-q) — silence is the designed answer");
        return ok(VERDICT.NULL_READ, "grep exited 0 (match) yet produced no output");
      }
      if (exit === 0) return ok(VERDICT.OK, `matched, ${bytes} bytes of output`);
      if (exit === 1) return ok(VERDICT.FAILED, "ran fine and matched nothing — a genuine no-match");
      // `git grep` is a MATCHER whose ERRORS are spoken in git's dialect: an
      // unresolvable ref and a missing repo both exit 128, and reading either
      // as a matcher tool-error (let alone as the UNKNOWN default's "FAILED,
      // absence-eligible") is an environment fault dressed as proof.
      if (exit === 128 && isGitLed(command)) return gitExit128(stderr, ok);
      // ugrep (this host's `grep`) words its rc2 warning differently from GNU
      // grep, so this keys on the EXIT CODE, never on the message.
      return ok(VERDICT.NULL_READ, `the matcher errored (exit ${exit}) — a tool error is not an absence`, false);

    // The exit code IS the answer, so silence is expected and admissible.
    case FAMILY.PREDICATE:
      if (exit === 0) return ok(VERDICT.OK, "the predicate holds (exit 0)");
      if (exit === 1) return ok(VERDICT.FAILED, "the predicate does not hold (exit 1)");
      return ok(VERDICT.NULL_READ, `the predicate errored (exit ${exit}) — neither true nor false`, false);

    // rc1 means DIFFERENCES FOUND — a presence answer carrying content, and the
    // single most dangerous cell in this table to get wrong.
    case FAMILY.DIFFER:
      if (exit === 0) return ok(VERDICT.OK, "identical — no differences (an answer, not an empty read)");
      if (exit === 1) return ok(VERDICT.FAILED, `differences found (${bytes} bytes) — a DIFFERENCE, never an absence`, false);
      return ok(VERDICT.NULL_READ, `the differ errored (exit ${exit}): ${firstLine(stderr) || "(no stderr)"} — it never compared anything`, false);

    // rc0 + empty is the EMPTY SET: a clean `go vet` is the canonical green.
    case FAMILY.QUERY_LISTER:
      if (exit === 0 && empty) return ok(VERDICT.OK, "exited 0 with no rows — an EMPTY SET, which is the answer");
      if (exit === 0) return ok(VERDICT.OK, `exited 0 with ${bytes} bytes of output`);
      return ok(VERDICT.FAILED, `exited ${exit}: ${firstLine(stderr) || "(no stderr)"}`);

    case FAMILY.CONTENT_FETCH:
      if (exit === 0 && empty) {
        // `git cat-file -e <ref>:<path>` is an EXISTENCE CHECK: rc0 means the
        // blob is there and printing nothing is the contract, not a null read.
        if (isSilentByDesign(command)) return ok(VERDICT.OK, "the existence check passed — `cat-file -e` answers with its exit code alone, so silence is the designed answer");
        return ok(VERDICT.NULL_READ, "the fetch exited 0 but returned no bytes");
      }
      if (exit === 0) return ok(VERDICT.OK, `fetched ${bytes} bytes`);
      if (exit === 128) return gitExit128(stderr, ok);
      return ok(VERDICT.FAILED, `exited ${exit}: ${firstLine(stderr) || "(no stderr)"}`);

    // Unrecognised: keep the pre-existing conservative default exactly. An
    // unknown tool's silence proves nothing, so it stays a NULL-READ.
    default:
      if (exit === 0 && empty) return ok(VERDICT.NULL_READ, "command succeeded but produced no output");
      if (exit === 0) return ok(VERDICT.OK, `exited 0 with ${bytes} bytes of output`);
      return ok(VERDICT.FAILED, `exited ${exit}: ${firstLine(stderr) || "(no stderr)"}`);
  }
}

/**
 * Execute a rerun command and return a structured result.
 *
 * `code`, `exit` and `reachable` are SEPARATE fields, never fused into a
 * pass/fail. `reachable` is TRI-STATE: true / false / null (not applicable or
 * unknown) — a boolean would force "unknown" to impersonate "down".
 *
 * @param {string} command  the literal command to re-run
 * @param {{root?: string, timeoutMs?: number}} [opts]
 */
export function runRerun(command, opts = {}) {
  const cmd = String(command || "").trim();
  const root = opts.root ?? process.cwd();
  const timeoutMs = opts.timeoutMs ?? SYNC_TIMEOUT_MS;

  const base = {
    command: cmd,
    verdict: null,
    scope: null,
    code: null,
    exit: null,
    reachable: null,
    ran: false,
    ms: 0,
    stdoutBytes: null,
    stdout: "",
    stderr: "",
    reason: "",
    family: null,
    // Defaults TRUE so an untouched shape behaves exactly as it did before the
    // family table existed; only a family rule that has PROVEN the answer is not
    // an absence ever sets it false.
    absenceEligible: true,
  };

  // 1. SAFETY FIRST — refuse before executing, never after.
  const safety = classifySafety(cmd);
  if (!safety.safe) {
    return decorate({ ...base, verdict: VERDICT.UNSAFE_RERUN, scope: null, reason: safety.reason });
  }

  // 2. SCOPE + WARMTH — never start a run we already know is too expensive.
  const scoped = classifyScope(cmd, root);
  if (scoped.scope === SCOPE.ASYNC) {
    return decorate({ ...base, verdict: VERDICT.ASYNC_DEFERRED, scope: SCOPE.ASYNC, reason: scoped.reason });
  }

  // 2b. THE EXECUTION GATE — the same one every grip/pds spawn passes. Nothing
  //     below (the HTTP probe included) runs unless screenForExecution admits
  //     the command; a refusal never spawns.
  const screened = screenForExecution(cmd);
  if (!screened.ok) {
    return decorate({ ...base, verdict: VERDICT.UNSAFE_RERUN, scope: null, reason: `screen: ${screened.reason}` });
  }

  // 3. HTTP PROBE FIRST — rule on the (code, exit) PAIR before running the
  //    literal command. Order matters: a literal `curl` without `--max-time`
  //    against an unroutable host blocks until the sync ceiling and would come
  //    back ASYNC-DEFERRED, i.e. "too expensive" when the truth is "the world
  //    is down". Both are inadmissible so nothing unsafe leaks either way, but
  //    the adjudicator deserves the real reason. The probe carries its own
  //    --max-time, so it always answers.
  const url = HTTP_URL.exec(cmd);
  if (/\b(curl|wget)\b/.test(cmd) && url) {
    const probe = probeHttp(url[0], timeoutMs);
    const { verdict, reachable } = classifyHttp(probe.code, probe.exit);
    const httpOut = {
      ...base, scope: SCOPE.SYNC, ran: true, code: probe.code, exit: probe.exit,
      reachable, ms: probe.ms, verdict,
      literalExit: null,
      reason: `code=${probe.code} exit=${probe.exit} — ${verdict}`,
    };
    // Only bother running the literal command when the host actually answered.
    if (reachable) {
      const lit = shell(cmd, timeoutMs, root);
      httpOut.stdout = lit.stdout;
      httpOut.stderr = lit.stderr;
      httpOut.stdoutBytes = Buffer.byteLength(lit.stdout ?? "", "utf8");
      httpOut.ms += lit.ms;
      httpOut.literalExit = lit.exit;

      // THE PROBE'S AUTHORITY IS NOT THE LITERAL COMMAND'S AUTHORITY. The probe
      // answers only "did the host respond, and on which route". A pipeline like
      // `curl … | grep -q NEEDLE` reaches a live 200 host and still exits
      // nonzero when the needle is absent, so the literal exit governs the
      // verdict whenever the host answered; the probe governs only reachability.
      if (lit.timedOut) {
        httpOut.verdict = VERDICT.ASYNC_DEFERRED;
        httpOut.scope = SCOPE.ASYNC;
        httpOut.ran = false;
        httpOut.reason = `host answered code=${probe.code}, but the literal command exceeded the ${timeoutMs}ms sync ceiling — deferred, not failed`;
      } else {
        // NULL-READ applies only to a PIPED command. An unpiped curl's read is
        // the HTTP response itself, which the probe already measured — and
        // `curl -o /dev/null` deliberately discards stdout, so testing it for
        // emptiness would reject an honest probe (D3: never punish honest work).
        const silence = cmd.includes("|")
          ? classifySilence(cmd, { exit: lit.exit, stdout: lit.stdout, stderr: lit.stderr })
          : null;
        if (silence?.verdict === VERDICT.NULL_READ) {
          httpOut.verdict = VERDICT.NULL_READ;
          httpOut.reason = `host answered code=${probe.code}, but the read was null: ${silence.reason}`;
        } else if (silence && silence.absenceEligible === false) {
          // The filter RAN and answered, but its answer is not an absence.
          httpOut.verdict = silence.verdict;
          httpOut.absenceEligible = false;
          httpOut.reason = `host answered code=${probe.code}; ${silence.reason}`;
        } else if (lit.exit !== 0) {
          httpOut.verdict = VERDICT.FAILED;
          httpOut.reason = `host answered code=${probe.code} (reachable) but the literal command exited ${lit.exit}: ${firstLine(lit.stderr) || "(no stderr)"}`;
        }
      }
    } else {
      httpOut.stdoutBytes = 0;
    }
    return decorate(httpOut);
  }

  // 4. EXECUTE. Actually. This is the whole point.
  const run = shell(cmd, timeoutMs, root);
  const out = {
    ...base,
    scope: SCOPE.SYNC,
    ran: !run.spawnError,
    exit: run.exit,
    ms: run.ms,
    stdout: run.stdout,
    stderr: run.stderr,
    stdoutBytes: Buffer.byteLength(run.stdout, "utf8"),
  };

  // A run that outlived the sync ceiling is DEFERRED, not failed. Timing out is
  // a statement about cost, never about truth.
  if (run.timedOut) {
    return decorate({ ...out, verdict: VERDICT.ASYNC_DEFERRED, scope: SCOPE.ASYNC, exit: null, ran: false,
      reason: `exceeded the ${timeoutMs}ms sync ceiling — deferred, not failed` });
  }
  if (run.spawnError) {
    return decorate({ ...out, verdict: VERDICT.UNAVAILABLE, reason: `could not spawn: ${run.spawnError}` });
  }

  // 5. UNAVAILABLE — the probe cannot run HERE. Never a pass, never a rejection.
  //
  // ssh is ambient HOST state, not repo state: whether `ssh <host> true` works
  // depends on the machine's keys, and CI has none. So ssh availability is
  // probed at RUNTIME and never hardcoded; a hardcoded answer would invert the
  // gate's behaviour between environments.
  if (run.exit === 127) {
    return decorate({ ...out, verdict: VERDICT.UNAVAILABLE, reason: "command not found on this host" });
  }
  if (/\bssh\b/.test(cmd) && (run.exit === 255 || SSH_DENIED.test(run.stderr))) {
    return decorate({ ...out, verdict: VERDICT.UNAVAILABLE, reason: "ssh credentials are ambient host state and are absent here" });
  }

  // 6. FAMILY-DISPATCHED SILENCE (D50). One table rules on every remaining
  //    outcome, so a tool error can never be laundered into an absence claim and
  //    a legitimately silent answer (a clean `go vet`, a byte-identical `diff`,
  //    an ancestry predicate) is not discarded as a null read.
  const silence = classifySilence(cmd, run);
  return decorate({
    ...out,
    verdict: silence.verdict,
    family: silence.family,
    absenceEligible: silence.absenceEligible,
    reason: silence.reason,
  });
}

function firstLine(s) { return String(s || "").split("\n").find(Boolean)?.trim() ?? ""; }

// ── (e) ADMISSIBILITY — what claim is this result allowed to support? ────────
// The grip layer's entire job. A verdict is not a claim; this is the seam where
// a level-skip would otherwise happen silently.

/** Verdicts that may never support ANY durable claim, positive or negative. */
const INADMISSIBLE = new Set([
  VERDICT.UNAVAILABLE,     // could not run — says nothing either way
  VERDICT.NULL_READ,       // read nothing — says nothing either way
  VERDICT.UNREACHABLE,     // the world was down — says nothing about the route
  VERDICT.ASYNC_DEFERRED,  // never ran inline
  VERDICT.UNSAFE_RERUN,    // refused before execution
]);

/** May this result be cited as a PASS (the claim holds)? */
export function admitsPassClaim(result) {
  return result?.verdict === VERDICT.OK;
}

/**
 * May this result be cited as an ABSENCE / negative claim ("X is not there")?
 *
 * Only a probe that demonstrably RAN and produced a real read may. Notably
 * REACHABLE-WRONG-ROUTE qualifies (the host answered 404: the route really is
 * absent) while HOST-UNREACHABLE does not (the host said nothing at all). That
 * single distinction is what stops an outage from forging a pass-shaped
 * absence claim.
 *
 * `absenceEligible: false` is the family table's veto (D50): a DIFFER that
 * exited 1 RAN and answered decisively, but its answer is "these differ" with
 * content attached, never "X is not there". A bare `{verdict}` object without
 * the field is unaffected.
 */
export function admitsAbsenceClaim(result) {
  if (!result || INADMISSIBLE.has(result.verdict)) return false;
  if (result.absenceEligible === false) return false;
  return result.verdict === VERDICT.FAILED || result.verdict === VERDICT.WRONG_ROUTE;
}

/** Throw rather than let an inadmissible result become a durable fact. */
export class GripError extends Error {}

export function assertAbsenceClaim(result, claim = "an absence claim") {
  if (!admitsAbsenceClaim(result)) {
    throw new GripError(
      `REFUSED: ${result?.verdict ?? "no result"} may not support ${claim} — ${result?.reason ?? "no reason recorded"}`
    );
  }
  return result;
}

function decorate(r) {
  r.admits = { pass: admitsPassClaim(r), absence: admitsAbsenceClaim(r) };
  return r;
}
