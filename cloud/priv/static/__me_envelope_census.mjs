// __me_envelope_census.mjs — THE /v1/me ENVELOPE CENSUS over the preview corpus.
//
// Charter D478/D480/D481 (wave 43). The law this instrument enforces:
//
//     A CORPUS THAT MINTS A DIFFERENT ACCOUNT THAN THE SERVER MINTS
//     IS A GATE CERTIFYING A CONSOLE NOBODY WILL EVER RUN.
//
// The Console gate is a REQUIRED context on a protected main. Everything it
// certifies about how the console renders, it certifies against ONE fixture
// producer: `me()` in __preview__/scenarios.mjs, the single builder behind every
// logged-in scenario's GET /v1/me. Before wave 43 that producer emitted FOUR of
// the SIX top-level keys the server sends — no `teams`, no `team_authority` —
// so every rendered scenario took app.js's pre-wave-42 compatibility floors,
// the `grant` band had never been painted by any instrument, and the gate told
// every merge the console renders correctly for an account it had never once
// rendered.
//
// This census makes that class of lie reddable: it diffs the key paths the
// SERVER states against the key paths the CORPUS serves, and reports both
// directions by name.
//
//     MISSING  — a key path /v1/me states that no scenario serves. The corpus
//                renders an account the control plane cannot mint, so every
//                assertion downstream of that key is untested.
//     INVENTED — a key path the corpus serves that /v1/me does not state. The
//                corpus renders an account the control plane will never send,
//                so every assertion downstream of that key is fiction.
//
// ── WHY IT IS A RUNTIME CENSUS, NOT A SOURCE SCAN (charter D480) ────────────
//
// The obvious cheap form — parse `me()`'s object literal out of scenarios.mjs
// and diff its keys — is WRONG, and wrong in the direction that manufactures a
// finding. `user.platform_operator` does NOT appear in me()'s literal, but it
// is not missing: `operatorMe()` wraps me() and raises it, and the operator
// scenarios serve it. A source scan reports it as a hole; the corpus serves it.
//
// So both sides are taken from the thing itself. The corpus side calls the
// exported `route(name, "GET", "/v1/me", state)` over EVERY scenario and reads
// the body that actually comes back — which covers mock.js (the browser
// harness) and smoke.mjs (the render harness) in one pass, because both
// delegate to that same route() (scenarios.mjs is, in mock.js's own words, "the
// single source of truth"). The server side is parsed out of the `get "/v1/me"`
// clause's own response map in router.ex.
//
// ── UNION SEMANTICS, AND WHY ────────────────────────────────────────────────
//
// A key path counts as SERVED if ANY scenario serves it. That is not laxity: it
// is what "the corpus has rendered this" means. `user.platform_operator` is
// served by the operator scenarios and by no others, and that is correct — a
// per-scenario intersection would demand every fixture be an operator.
//
// ── OPAQUE NODES, AND THE ONE KIND THAT IS NOT ALLOWED TO BE ────────────────
//
// The server side is a tree, and a node has children only where router.ex spells
// a map literal (`%{...}`) for it. A value with no `%{` in it — `user.email`,
// `Accounts.two_factor_enabled?(user)` — states a scalar this census cannot see
// through, so it is censused as PRESENT and its subtree is not compared in
// either direction.
//
// `onboarding:` used to be counted in that bucket and it did not belong there.
// `onboarding: team && onboarding_json(Accounts.onboarding_status(team))` hides
// a five-key MAP, and `onboarding_json/1` is a `defp` in THIS file — the shape
// is right there. Treating it as opaque cost SEVEN key paths compared in
// NEITHER direction (MISSING vacuous because no sub-path was ever derived,
// INVENTED suppressed outright by `underOpaque`) while the report printed a
// clean `ok  onboarding` line and the gate printed PASS. That is the exact lie
// this instrument exists to make reddable, told by the instrument itself.
//
// So a BARE lowercase call — `foo_json(...)`, an unqualified local function of
// this module — is RESOLVED: its single clause is found in the same file, its
// map literal is walked by the same walkMap, and its keys join the census under
// the calling key's prefix. Refusal, never degradation: a bare local name that
// cannot be resolved to a one-clause helper opening on `%{` exits 2 naming the
// symbol and the file searched.
//
// The discriminator is SYNTACTIC and narrow, and it has to be. Five /v1/me
// values are legitimate scalar-returning REMOTE calls (`Accounts.*`, `Authz.*`,
// `Notifications.*`); "any unresolved call dies" would refuse on unmodified
// main. A DOTTED call is excluded BY CONSTRUCTION — not by an allowlist that
// would rot — because this census can only read one file and a remote callee
// lives in another. Bare Kernel calls (`is_nil/1`) are the one thing that looks
// local and is not, so KERNEL_BARE names them; that list is load-bearing, not
// decoration (drop `is_nil` and the census refuses on unmodified main at
// `user.confirmed`).
//
// THAT RESIDUAL IS CLOSED (cch-w44-bl-me-envelope-census-blindness-is-dodgeable-by-dotting).
// It used to read: moving `onboarding_json/1` into another module — making the
// call DOTTED — restores the blindness and greens, and nothing reds when it
// does. This census now carries the module→file map __binding_census.mjs's
// CONTEXT_SOURCES already carried, with the same fail-closed rule: a top-level
// dotted call whose module is neither mapped nor signed exits 2 NAMING the
// module and the function. See the MODULE_SOURCES block below.
//
// ── NO COUNT LITERAL, EITHER SIDE ───────────────────────────────────────────
//
// Both sides are DERIVED sets and the gate is their symmetric difference. There
// is no expected total anywhere in this file — a count gate is fail-green (drop
// one key, add another, the count holds over a live regression) and a pinned
// expected-missing list would have to be edited by the same commit that fixes
// the hole, which is a gate that cannot lose.
//
// ── IT REFUSES RATHER THAN PASSING ──────────────────────────────────────────
//
// If the `get "/v1/me"` clause, its response map, or any key inside it cannot
// be parsed, this exits 2 and measures nothing. A parser that silently derives
// an EMPTY server-side set would green on every corpus, which is the worst
// failure a census can have: it would go quiet at exactly the moment the file
// it reads was restructured.
//
// USAGE
//   node cloud/priv/static/__me_envelope_census.mjs [<router.ex>]
//
// EXIT
//   0 — the corpus serves exactly what /v1/me states
//   1 — MISSING and/or INVENTED key paths (both named)
//   2 — refused to measure (router.ex unreadable / unparseable)

import fs from "node:fs";
import path from "node:path";
import { SCENARIO_NAMES, route } from "./__preview__/scenarios.mjs";

const here = path.dirname(new URL(import.meta.url).pathname);
const ROUTER = process.argv[2] || path.join(here, "../../lib/barkpark_cloud/web/router.ex");

// ── THE MODULE→FILE MAP, AND THE FAIL-CLOSED RULE IT CARRIES (cch-w44-bl) ───
//
// The header above states an HONEST RESIDUAL: moving `onboarding_json/1` into
// another module — making the call DOTTED — restored the blindness and greened,
// and nothing red when it did. This is that residual closed, under the rule
// __binding_census.mjs already states for its own CONTEXT_SOURCES, quoted
// verbatim (re-derive it with
// `grep -n 'would be the way to buy silence' cloud/priv/static/__binding_census.mjs`):
//
//     "A module-qualified context_fn whose module is absent here is a FAILURE,
//      not a skip — otherwise naming an unmapped module would be the way to buy
//      silence from the check."
//
// So a TOP-LEVEL dotted call in a /v1/me value is now exactly one of three
// things, never a silent fourth:
//
//   mapped     — its module is in MODULE_SOURCES, so that file is read and the
//                callee's clauses are walked by the SAME resolver that walks a
//                bare local. A map literal joins the census under the calling
//                key's prefix; a clause set with no `%{` anywhere is opaque and
//                is opaque BECAUSE IT WAS SEEN, not because it was skipped.
//   signed     — its module is in MODULE_ALLOWLIST, a committed list a PERSON
//                edited, whose length is pinned by the LITERAL below.
//   a refusal  — exit 2, naming the module AND the function, so the red says
//                what to do instead of printing a bare exit code.
//
// TOP-LEVEL is the discriminator, and it is the right one: the OUTERMOST call
// of a value is the one that states the value's shape, and everything inside
// its parens is an argument to it. `onboarding: team &&
// onboarding_json(Accounts.onboarding_status(team))` states its shape through
// the BARE local `onboarding_json`; `Accounts.onboarding_status` sits in
// argument position and says nothing about the JSON. Rewrite that value as
// `Onboarding.json(Accounts.onboarding_status(team))` and `Onboarding.json`
// becomes the top-level call — unmapped, unsigned — and this census exits 2
// instead of greening on a five-key subtree it can no longer see. That is the
// whole dodge the header confessed to, closed.
//
// SIGNING IS THE LAST RESORT, AND NOTHING IN THIS REPO IS SIGNED. All five
// legitimate scalar-returning remote calls in the /v1/me map —
// `Accounts.two_factor_enabled?/1`, `Accounts.team_role/2`,
// `Authz.team_admin?/2`, `Authz.team_owner?/2` and
// `PlatformAdmins.admin?/1` — are MAPPED, not signed: this census
// opens their modules, reads every clause head, and PROVES none returns a map
// literal. So are the three the SIBLING census reaches (`Sites.Deploy`,
// `DeployLedger`, `FailureCopy`). The only signed entries are `Atom` and
// `Enum`, ELIXIR STDLIB modules whose source this repo does not hold and which
// cannot state a router map at all — the one shape that is genuinely beyond
// the map rather than merely inconvenient to add to it. A repo module in this
// list would be exactly the silence the rule forbids, bought one line lower
// down.
//
// The pin is a LITERAL, never derived, on the `check-doc-budgets.sh
// CAPS_ROWS_EXPECTED=28` model: an entry cannot be added without a person
// moving the number beside it in the same commit. Derive the expectation from
// the list and a blind reader can make both sides agree at ANY length, which
// is the failure the allowlist exists to prevent.
const MODULE_SOURCES = {
  Accounts: path.join(here, "../../lib/barkpark_cloud/accounts.ex"),
  Authz: path.join(here, "../../lib/barkpark_cloud/accounts/authz.ex"),
  Notifications: path.join(here, "../../lib/barkpark_cloud/notifications.ex"),
  PlatformAdmins: path.join(here, "../../lib/barkpark_cloud/platform_admins.ex"),
  // Reached only by the SIBLING census (__envelope_census.mjs), whose
  // /v1/sites serializer states `url:` through a remote call. Mapped here
  // rather than signed, for the same reason as the five above: this census
  // can open the file and PROVE the callee returns no map literal.
  "Sites.Deploy": path.join(here, "../../lib/barkpark_cloud/sites/deploy.ex"),
  DeployLedger: path.join(here, "../../lib/barkpark_cloud/deploy_ledger.ex"),
  FailureCopy: path.join(here, "../../lib/barkpark_cloud/failure_copy.ex"),
};
const MODULE_ALLOWLIST = ["Atom", "Enum"];
const MODULE_ALLOWLIST_EXPECTED = 2;

// ── THIS FILE IS ALSO A PARSER LIBRARY (cch-w43-bl) ─────────────────────────
//
// Everything below the header is reused verbatim by __envelope_census.mjs, the
// GENERALIZED census that runs the same three-way diff over /v1/sites and
// /v1/sites/:id/deployments. That census is a SIBLING and not a rewrite for one
// reason: a second copy of this Elixir map-literal walker would drift from this
// one, and the two would then disagree about what the server states — a census
// whose two halves disagree is the failure this instrument exists to catch,
// wearing the instrument's own coat.
//
// The /v1/me behaviour of THIS file is byte-identical to what it was before the
// split. The main block is guarded by IS_MAIN so an `import` measures nothing,
// and the shared walkers take their refusal vocabulary from CTX so the sibling
// refuses in its OWN name (`!! ENVELOPE CENSUS (exit 2): …`) rather than
// mis-attributing a deployments-map parse failure to the /v1/me census.
const IS_MAIN = (() => {
  try {
    return !!process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname);
  } catch {
    return false;
  }
})();


// ── THE ONE REFUSAL VOCABULARY (cch-w63-bl) ─────────────────────────────────
// EVERY exit-2 path in this file ends with exactly ONE line, on STDERR:
//
//     !! ME ENVELOPE CENSUS (exit 2): REFUSED TO MEASURE — <reason>
//
// It is the same shape __preview__/exit-vocabulary.mjs already emits for the
// browser instruments, so ONE reader covers the whole console fence. Before
// this, six of console-unit's nine exit-2 sites spoke a private vocabulary
// (`REFUSED (2): …` on **STDOUT**, invisible to any stderr-only capture) that no `!!`-anchored capture could see — a gate that CAPTURES the
// refusing instrument's own summary line would have replaced a wrong sentence
// with NO sentence, in the wave about silence.
//
// THE READER IS scripts/console-refusal-capture.mjs, and its unit test
// ENUMERATES this file from source: a new exit-2 path that does not go through
// `refuse2` reds that test. Do not add one.
const REFUSAL_NAME = "ME ENVELOPE CENSUS";
const refuse2 = (reason) => {
  process.stderr.write(`!! ${REFUSAL_NAME} (exit 2): REFUSED TO MEASURE — ${reason}\n`);
  process.exit(2);
};

function die2(lines) {
  console.log("── /v1/me ENVELOPE CENSUS ───────────────────────────────────────────────────");
  for (const l of lines) console.log(l);
  console.log("");
  // The prose above stays on stdout (it is this census's report); the SUMMARY
  // line moves to stderr, where a capture can see it.
  refuse2(String(lines[0] || "the census could not measure the /v1/me envelope").replace(/^FAIL\(2\):\s*/, ""));
}

// The refusal vocabulary + router path the SHARED walkers below speak. Default
// is this census's own, so nothing about `node __me_envelope_census.mjs`
// changes; the sibling census swaps both before it parses anything, so a
// deployments-map parse failure refuses as ENVELOPE CENSUS and names the
// deployments serializer rather than /v1/me.
let CTX = { router: ROUTER, die2, subject: "/v1/me" };
export function useCensusContext(over) {
  CTX = Object.assign({}, CTX, over || {});
  return CTX;
}

// ── the server side ─────────────────────────────────────────────────────────
// Blank out Elixir comments and string bodies so brace/paren depth counting and
// `key:` matching see structure only. Length is preserved so every index into
// the blanked text is an index into the original.
export function blank(src) {
  const out = src.split("");
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (c === "#") {
      while (i < src.length && src[i] !== "\n") { out[i] = " "; i++; }
    } else if (c === '"') {
      i++;
      while (i < src.length && src[i] !== '"') {
        if (src[i] === "\\") { out[i] = " "; i++; }
        if (i < src.length) { out[i] = " "; i++; }
      }
      i++;
    } else if (c === "?" && src[i + 1] === '"') {
      out[i + 1] = " ";
      i += 2;
    } else {
      i++;
    }
  }
  return out.join("");
}

// The balanced `%{ … }` region starting at `open` (the index of `{`).
export function balanced(text, open) {
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    const c = text[i];
    if (c === "{") depth++;
    else if (c === "}") { depth--; if (depth === 0) return { start: open + 1, end: i }; }
  }
  return null;
}

// Split a map body at its TOP-LEVEL commas — the ones outside every nested
// map, list, tuple and call. Each segment carries the offset it starts at
// WITHIN the body, because a later `indexOf(segment)` would find the FIRST
// textual occurrence and could silently walk the wrong nested map: the one
// failure a census must never have is a confident wrong answer.
export function topLevelSplit(text) {
  const parts = [];
  let depth = 0, from = 0;
  const push = (to) => {
    const slice = text.slice(from, to);
    if (slice.trim().length) parts.push({ text: slice, at: from });
  };
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === "{" || c === "[" || c === "(") depth++;
    else if (c === "}" || c === "]" || c === ")") depth--;
    else if (c === "," && depth === 0) { push(i); from = i + 1; }
  }
  push(text.length);
  return parts;
}

// Bare lowercase calls that are Kernel, not local — they LOOK like a local
// helper (no module qualifier) and are not one, so the resolver would hunt a
// `defp` that will never exist and refuse. Every entry is a scalar-returning
// Kernel function: none of them can hide a map, so skipping them claims
// nothing. This list is LOAD-BEARING, not decoration — `is_nil` is spelled in
// the /v1/me map today (`confirmed: not is_nil(user.confirmed_at)`) and
// removing it makes this census exit 2 on unmodified main. The others are here
// because they are the plausible next scalar Kernel call in a JSON map; a bare
// name that is neither Kernel nor resolvable REFUSES, which is the safe way to
// be wrong about this list.
const KERNEL_BARE = new Set(["is_nil", "length", "map_size", "byte_size"]);

// The bare lowercase calls inside a value — `foo_json(` — i.e. unqualified
// functions of THIS module. A DOTTED call (`Accounts.onboarding_status(`) is
// excluded BY CONSTRUCTION: the preceding `.` fails the boundary class. That
// exclusion is the whole reason this rule does not refuse on unmodified main,
// where five /v1/me values are legitimate scalar-returning remote calls.
function bareLocalCalls(value) {
  const names = [];
  const re = /(^|[^\w.])([a-z_][A-Za-z0-9_]*[?!]?)\s*\(/g;
  let m;
  while ((m = re.exec(value)) !== null) {
    const name = m[2];
    if (KERNEL_BARE.has(name)) continue;
    if (!names.includes(name)) names.push(name);
  }
  return names;
}

// An Elixir function name may end in `?` or `!`, and BOTH are regex
// metacharacters. Interpolating `two_factor_enabled?` raw turns the final `d?`
// into a quantifier, so the head regex matches `def two_factor_enable` — a
// name that does not exist — and the resolver reports NO CLAUSE for a function
// that has two. Before the module map below, no /v1/me name ended in `?` and
// the bug was unreachable; `Accounts.two_factor_enabled?/1` and
// `Authz.team_admin?/2` are the first names this census resolves that do.
const reName = (n) => n.replace(/[?!]/g, "\\$&");

// Names currently being resolved, so a helper that (directly or through another
// helper) calls itself refuses instead of recursing forever.
const RESOLVING = new Set();

// Resolve a bare local call to the map literal its single clause returns.
// Refuses — never degrades back to "opaque" — because this census is on the
// hook for the subtree the moment it can see the helper at all.
export function localHelperMap(blanked, name, self) {
  const searched = `${path.relative(process.cwd(), CTX.router)} (searched for \`defp ${name}(\`)`;
  if (RESOLVING.has(name)) {
    CTX.die2([
      `FAIL(2): \`${name}/1\`, reached from \`${self}\`, resolves through itself — this census cannot`,
      `         state a shape for a recursive builder.`,
      `         ${searched}`,
    ]);
  }
  // Two shapes count as a clause head, and BOTH must, or the count is a lie:
  // the paren'd form `defp foo(args)` (the only one we can walk) and the
  // paren-LESS form `defp foo, do: …` / `defp foo do`. Counting only the first
  // means a helper with one paren'd clause and one paren-less clause looks
  // SINGLE-clause, and this census would walk one of two and call it the shape
  // — the confident wrong answer its own header forbids. Paren-less heads are
  // counted for the arity check and are never walked: with >1 clause we refuse,
  // and with a lone paren-less clause `clauses` is empty and the "no clause"
  // arm below refuses too.
  const paren = new RegExp(`(^|\\n)\\s*defp?\\s+${reName(name)}\\s*\\(`, "g");
  const bare = new RegExp(`(^|\\n)\\s*defp?\\s+${reName(name)}\\s*(,|do\\b)`, "g");
  const clauses = [];
  let m;
  while ((m = paren.exec(blanked)) !== null) clauses.push(m.index + m[0].length - 1); // index of `(`
  let bareClauses = 0;
  while (bare.exec(blanked) !== null) bareClauses++;
  if (clauses.length + bareClauses > 1) {
    CTX.die2([
      `FAIL(2): \`${name}/…\` has ${clauses.length + bareClauses} clause heads in ${searched} and \`${self}\` could take`,
      `         any of them. This census will not pick one and call it the shape.`,
    ]);
  }
  if (!clauses.length) {
    CTX.die2([
      `FAIL(2): \`${self}\` is built by the bare local call \`${name}(...)\` and no walkable clause of it`,
      `         exists in ${searched}`,
      bareClauses
        ? `         (its only clause head takes no parens, so this census cannot read its arguments).`
        : `         .`,
      `         A bare (unqualified) call is a function of this module by construction, so it is`,
      `         resolvable in principle — reporting the subtree as opaque here would hide however`,
      `         many key paths it states behind a clean line.`,
    ]);
  }
  const open = clauses[0];
  let depth = 0, close = -1;
  for (let i = open; i < blanked.length; i++) {
    if (blanked[i] === "(") depth++;
    else if (blanked[i] === ")") { depth--; if (depth === 0) { close = i; break; } }
  }
  if (close === -1) CTX.die2([`FAIL(2): the head of \`${name}\` in ${searched} has unbalanced parens.`]);
  const nl = blanked.indexOf("\n", close);
  const headerTail = nl === -1 ? blanked.slice(close + 1) : blanked.slice(close + 1, nl);
  if (!/\bdo\s*$/.test(headerTail)) {
    CTX.die2([
      `FAIL(2): \`${name}\` in ${searched} is not a plain \`… do\`-block helper (its head continues past`,
      `         the clause line), so \`${self}\`'s shape cannot be read off it.`,
      `         The head, verbatim: ${headerTail.trim().slice(0, 120)}`,
    ]);
  }
  let i = nl + 1;
  while (i < blanked.length && /\s/.test(blanked[i])) i++;
  if (blanked.slice(i, i + 2) !== "%{") {
    CTX.die2([
      `FAIL(2): \`${name}\` in ${searched} does not open on a \`%{\` map literal, so this census cannot`,
      `         say what key paths \`${self}\` carries. It states the subtree or it states nothing.`,
    ]);
  }
  const nested = balanced(blanked, i + 1);
  if (!nested) CTX.die2([`FAIL(2): the map returned by \`${name}\` in ${searched} is unbalanced — refusing to guess its keys.`]);
  return nested;
}

// ── THE SAME RESOLUTION, ADDRESSED BY NAME/ARITY (cch-w43-bl) ───────────────
//
// `localHelperMap` above answers "what shape does the ONE clause of this bare
// call return", and refuses the moment a name has two clause heads. That is the
// right rule for a call site: a call whose callee has two clauses could take
// either, and picking one would be a confident wrong answer.
//
// A GENERALIZED census asks a different question. It names a serializer up
// front — `site_json/2` — and `site_json` has TWO heads on main:
//
//     defp site_json(s), do: site_json(s, nil)      # the /1 delegator
//     defp site_json(s, bp) do  %{ … }              # the /2 shape
//
// There is no ambiguity to refuse: the arity picks the clause. So this resolver
// selects heads by ARITY (top-level commas in the parameter list + 1) and then
// applies the SAME refusals as localHelperMap — >1 head at that arity, a head
// that continues past `do`, a body that does not open on `%{`, an unbalanced
// map. It never falls back to "opaque": the whole point of naming a serializer
// is that this census is on the hook for its keys.
export function namedHelperMap(blanked, name, arity) {
  const searched = `${path.relative(process.cwd(), CTX.router)} (searched for \`defp ${name}/${arity}\`)`;
  const head = new RegExp(`(^|\\n)\\s*defp?\\s+${reName(name)}\\s*\\(`, "g");
  const matches = [];
  let m;
  while ((m = head.exec(blanked)) !== null) {
    const open = m.index + m[0].length - 1; // index of `(`
    let depth = 0, close = -1;
    for (let i = open; i < blanked.length; i++) {
      if (blanked[i] === "(") depth++;
      else if (blanked[i] === ")") { depth--; if (depth === 0) { close = i; break; } }
    }
    if (close === -1) CTX.die2([`FAIL(2): a head of \`${name}\` in ${searched} has unbalanced parens.`]);
    const params = blanked.slice(open + 1, close);
    const n = params.trim().length ? topLevelSplit(params).length : 0;
    if (n === arity) matches.push({ open, close });
  }
  if (!matches.length) {
    CTX.die2([
      `FAIL(2): no \`defp ${name}/${arity}\` clause in ${searched}.`,
      `         This census names that serializer as the server side of an endpoint diff. A`,
      `         serializer it cannot find would derive an EMPTY server key set, and an empty`,
      `         server side reports every corpus key as INVENTED and no key as missing — a`,
      `         result, not a measurement.`,
    ]);
  }
  if (matches.length > 1) {
    CTX.die2([
      `FAIL(2): \`${name}/${arity}\` has ${matches.length} clause heads in ${searched} and a caller could take`,
      `         any of them. This census will not pick one and call it the shape.`,
    ]);
  }
  const { close } = matches[0];
  const nl = blanked.indexOf("\n", close);
  const headerTail = nl === -1 ? blanked.slice(close + 1) : blanked.slice(close + 1, nl);
  if (!/\bdo\s*$/.test(headerTail)) {
    CTX.die2([
      `FAIL(2): \`${name}/${arity}\` in ${searched} is not a plain \`… do\`-block serializer (its head`,
      `         continues past the clause line), so its shape cannot be read off it.`,
      `         The head, verbatim: ${headerTail.trim().slice(0, 120)}`,
    ]);
  }
  let i = nl + 1;
  while (i < blanked.length && /\s/.test(blanked[i])) i++;
  if (blanked.slice(i, i + 2) !== "%{") {
    CTX.die2([
      `FAIL(2): \`${name}/${arity}\` in ${searched} does not open on a \`%{\` map literal, so this census`,
      `         cannot say what key paths it states. It states the shape or it states nothing.`,
    ]);
  }
  const nested = balanced(blanked, i + 1);
  if (!nested) CTX.die2([`FAIL(2): the map returned by \`${name}/${arity}\` in ${searched} is unbalanced — refusing to guess its keys.`]);
  return nested;
}

// ── A BARE LOCAL CALL THAT IS PROVABLY A SCALAR (cch-w43-bl) ────────────────
//
// `localHelperMap` refuses whenever a bare local name has more than one clause
// head, and for /v1/me that is exactly right: `onboarding_json/1` has one, and a
// second head would mean a shape this census cannot pin.
//
// The serializers the generalized census walks call bare helpers /v1/me never
// does, and some have two heads:
//
//     defp preview_url(nil, _), do: nil
//     defp preview_url(host, scheme), do: "#{scheme}://#{host}"
//
// NEITHER clause opens on `%{`. There is no hidden map, nothing is being
// degraded, and refusing here would stop the census measuring the endpoint
// rather than protect it. So this resolver LOOKS AT EVERY CLAUSE and answers:
//
//   a region — exactly one clause returns a map literal (walk it)
//   null     — EVERY clause is a scalar (a `, do:` one-liner or a `do` block
//              that does not open on `%{`): genuinely opaque, and provably so
//   refusal  — the name has no clause here at all (a remote helper this census
//              cannot read), or MORE THAN ONE clause returns a map and picking
//              one would be the confident wrong answer the header forbids
//
// The difference from localHelperMap is the direction of the default. There, an
// unresolvable name refuses. Here too — what changed is that "resolved, and it
// is a scalar" became an ANSWER instead of a refusal. A name that cannot be
// seen still refuses, so the dodge this closes stays closed.
export function scalarOrMapHelper(blanked, name, self) {
  const searched = `${path.relative(process.cwd(), CTX.router)} (searched for \`defp ${name}\`)`;
  const head = new RegExp(`(^|\\n)\\s*defp?\\s+${reName(name)}\\s*(\\(|,|do\\b)`, "g");
  let seen = 0;
  const maps = [];
  let m;
  while ((m = head.exec(blanked)) !== null) {
    seen++;
    let after = m.index + m[0].length - 1; // index of `(`, `,` or `d`
    if (blanked[after] === "(") {
      let depth = 0, close = -1;
      for (let i = after; i < blanked.length; i++) {
        if (blanked[i] === "(") depth++;
        else if (blanked[i] === ")") { depth--; if (depth === 0) { close = i; break; } }
      }
      if (close === -1) CTX.die2([`FAIL(2): a head of \`${name}\` in ${searched} has unbalanced parens.`]);
      after = close + 1;
    }
    const nl = blanked.indexOf("\n", after);
    const tail = nl === -1 ? blanked.slice(after) : blanked.slice(after, nl);
    if (/\bdo\s*$/.test(tail)) {
      // A `… do` block: the shape is whatever the first non-blank line opens on.
      let i = nl + 1;
      while (i < blanked.length && /\s/.test(blanked[i])) i++;
      if (blanked.slice(i, i + 2) === "%{") {
        const nested = balanced(blanked, i + 1);
        if (!nested) CTX.die2([`FAIL(2): the map returned by \`${name}\` in ${searched} is unbalanced — refusing to guess its keys.`]);
        maps.push(nested);
      }
      continue;
    }
    // A `, do: …` one-liner. It is a map only if the expression itself opens one.
    const oneLiner = tail.replace(/^\s*,\s*do:\s*/, "");
    if (/^%\{/.test(oneLiner.trim())) {
      const at = blanked.indexOf("%{", after);
      const nested = balanced(blanked, at + 1);
      if (!nested) CTX.die2([`FAIL(2): the map returned by \`${name}\` in ${searched} is unbalanced — refusing to guess its keys.`]);
      maps.push(nested);
    }
  }
  if (!seen) {
    CTX.die2([
      `FAIL(2): \`${self}\` is built by the bare local call \`${name}(...)\` and no clause of it exists in`,
      `         ${searched}`,
      `         A bare (unqualified) call is a function of this module by construction, so it is`,
      `         resolvable in principle — reporting the subtree as opaque here would hide however`,
      `         many key paths it states behind a clean line.`,
    ]);
  }
  if (maps.length > 1) {
    CTX.die2([
      `FAIL(2): \`${name}\` in ${searched} returns a map literal from ${maps.length} different clauses and`,
      `         \`${self}\` could take any of them. This census will not pick one and call it the shape.`,
    ]);
  }
  return maps.length ? maps[0] : null;
}

// ── THE DOTTED LEG: RESOLVE THROUGH THE MAP, OR REFUSE (cch-w44-bl) ─────────
//
// `bareLocalCalls` above excludes a dotted call BY CONSTRUCTION (the preceding
// `.` fails its boundary class) and, before this slice, nothing else looked at
// one: a dotted value fell straight through to `continue` and its whole subtree
// went uncompared behind a clean `ok` line. These three functions are the other
// half — the map, the signature check, and the refusal.

// The dotted calls a value makes AT PAREN DEPTH ZERO — the outermost calls,
// the ones that state the value's shape. A dotted call nested inside another
// call's parens is an ARGUMENT and is deliberately not collected: see the
// MODULE_SOURCES header for why `Accounts.onboarding_status` inside
// `onboarding_json(...)` states nothing about the /v1/me JSON.
export function topLevelDottedCalls(value) {
  const out = [];
  let depth = 0;
  for (let i = 0; i < value.length; i++) {
    const c = value[i];
    if (c === "(" || c === "{" || c === "[") { depth++; continue; }
    if (c === ")" || c === "}" || c === "]") { depth--; continue; }
    if (depth !== 0) continue;
    if (!/[A-Z]/.test(c)) continue;
    if (i > 0 && /[\w.]/.test(value[i - 1])) continue;
    const m = /^([A-Z][A-Za-z0-9_]*(?:\.[A-Z][A-Za-z0-9_]*)*)\.([a-z_][A-Za-z0-9_]*[?!]?)\s*\(/.exec(value.slice(i));
    if (!m) continue;
    out.push({ mod: m[1], fn: m[2] });
    // Resume one char BEFORE the `(` this match ends on, so the loop's own
    // `i++` lands on it and the depth counter still sees it open.
    i += m[0].length - 2;
  }
  return out;
}

// MODULE_ALLOWLIST is a list a person edits and MODULE_ALLOWLIST_EXPECTED is a
// literal beside it. Deriving the expectation from the list would let a blind
// reader make both sides agree with themselves at any length, which is the
// failure mode the allowlist exists to prevent; comparing a literal to a
// literal is the CAPS_ROWS_EXPECTED=28 shape and cannot.
function assertAllowlistPin() {
  if (MODULE_ALLOWLIST.length !== MODULE_ALLOWLIST_EXPECTED) {
    CTX.die2([
      `FAIL(2): MODULE_ALLOWLIST holds ${MODULE_ALLOWLIST.length} signed module(s) and`,
      `         MODULE_ALLOWLIST_EXPECTED is ${MODULE_ALLOWLIST_EXPECTED}.`,
      `         signed: ${MODULE_ALLOWLIST.length ? MODULE_ALLOWLIST.join(", ") : "(none)"}`,
      `         An allowlist that can grow without a person moving the literal beside it is not a`,
      `         signature, it is a default-allow arm with a comment on it.`,
    ]);
  }
}

// Blanked source per mapped module, read once.
const REMOTE_BLANKED = new Map();
function remoteBlanked(mod, file, self, fn) {
  if (!REMOTE_BLANKED.has(file)) {
    let src;
    try {
      src = fs.readFileSync(file, "utf8");
    } catch (e) {
      CTX.die2([
        `FAIL(2): \`${self}\` is built by \`${mod}.${fn}(...)\` and module \`${mod}\` maps to ${file},`,
        `         which is not readable — so this census cannot say whether that call states a map.`,
        `         ${e.message}`,
      ]);
    }
    REMOTE_BLANKED.set(file, blank(src));
  }
  return REMOTE_BLANKED.get(file);
}

// The region a top-level dotted call states, or null when every clause of it is
// provably scalar. Never "skip": an unmapped, unsigned module exits 2 NAMING
// the module and the function.
export function dottedShapingRegion(mod, fn, self) {
  assertAllowlistPin();
  if (MODULE_ALLOWLIST.includes(mod)) return null;
  const file = MODULE_SOURCES[mod];
  if (!file) {
    CTX.die2([
      `FAIL(2): \`${self}\` is built by the remote call \`${mod}.${fn}(...)\`, and \`${mod}\` is neither`,
      `         mapped in MODULE_SOURCES nor signed into MODULE_ALLOWLIST.`,
      `         unmapped module   : ${mod}`,
      `         unmapped call     : ${mod}.${fn}`,
      `         stated at key path: ${self}`,
      `         A module-qualified target whose module is absent from the map is a FAILURE, not a`,
      `         skip — otherwise naming an unmapped module would be the way to buy silence from`,
      `         this census (the rule __binding_census.mjs states for CONTEXT_SOURCES). Either map`,
      `         \`${mod}\` to its source file, or sign it into MODULE_ALLOWLIST and move`,
      `         MODULE_ALLOWLIST_EXPECTED in the same commit.`,
    ]);
  }
  const blanked = remoteBlanked(mod, file, self, fn);
  // scalarOrMapHelper reads CTX.router for nothing but its `searched` label, so
  // point the label at the file actually being searched; a refusal that named
  // router.ex while reading accounts.ex would send the reader to the wrong file.
  const saved = CTX.router;
  CTX.router = file;
  try {
    const region = scalarOrMapHelper(blanked, fn, `${self} (via ${mod}.${fn})`);
    return region ? { blanked, region } : null;
  } finally {
    CTX.router = saved;
  }
}

// Walk a map body into key paths. `blanked` drives the structure, `raw` is read
// for nothing but nicer failure messages.
export function walkMap(blanked, region, prefix, out, trail) {
  const body = blanked.slice(region.start, region.end);
  const segs = topLevelSplit(body);
  if (!segs.length) CTX.die2([`FAIL(2): the map at ${trail || CTX.subject} parsed to ZERO keys — the response map's shape moved.`]);
  for (const segment of segs) {
    const seg = segment.text;
    const m = seg.match(/^\s*([a-z_][A-Za-z0-9_]*):\s*([\s\S]*)$/);
    if (!m) {
      CTX.die2([
        `FAIL(2): a segment of the ${trail || CTX.subject} response map is not a \`key: value\` pair and this census`,
        `         cannot say what the server states there. The segment, verbatim:`,
        `             ${seg.trim().slice(0, 160)}`,
      ]);
    }
    const key = m[1];
    const value = m[2];
    const self = prefix + key;
    out.add(self);
    // A list of maps: `Enum.map(…, fn t -> %{…} end)`. The element shape is the
    // nested literal, and its paths are named `key[].field`.
    const isList = /\bEnum\.map\s*\(/.test(value);
    // Absolute offset of the first `%{` inside this value, if any.
    const rel = value.indexOf("%{");
    if (rel === -1) {
      // ── THE DOTTED LEG FIRST (cch-w44-bl) ───────────────────────────────
      // A top-level REMOTE call can hide a whole map too, and used to fall
      // straight through this branch's `continue` with no line spent on it.
      // `dottedShapingRegion` resolves it through MODULE_SOURCES or exits 2
      // naming the module and the function; it answers null only for a module
      // a person SIGNED, or for a callee whose every clause was SEEN and
      // returns no map literal. There is deliberately NO per-caller opt-out:
      // an "answer opaque here" switch is the same default-allow arm the
      // unmapped-module refusal exists to remove, one indirection further out.
      // Both censuses that use this walker run under the rule.
      const remoteShaping = [];
      for (const r of topLevelDottedCalls(value)) {
        const res = dottedShapingRegion(r.mod, r.fn, self);
        if (res) remoteShaping.push({ ...r, ...res });
      }
      if (remoteShaping.length > 1) {
        CTX.die2([
          `FAIL(2): \`${self}\` is built by ${remoteShaping.length} top-level remote calls that each return a map`,
          `         (${remoteShaping.map((r) => r.mod + "." + r.fn).join(", ")}) and this census cannot say which`,
          `         one states its shape.`,
        ]);
      }
      // No literal here — but a BARE local call can still hide a whole map
      // (`onboarding: team && onboarding_json(...)`). Resolve it in this file
      // rather than answering "opaque" to a question this census can answer.
      const local = bareLocalCalls(value);
      if (remoteShaping.length === 1) {
        const r = remoteShaping[0];
        if (local.length) {
          CTX.die2([
            `FAIL(2): \`${self}\` is shaped by the remote call \`${r.mod}.${r.fn}(...)\` AND carries the bare`,
            `         local call(s) ${local.join(", ")} at top level. This census will not pick one and call`,
            `         it the shape.`,
          ]);
        }
        const key = `${r.mod}.${r.fn}`;
        if (RESOLVING.has(key)) {
          CTX.die2([
            `FAIL(2): \`${key}\`, reached from \`${self}\`, resolves through itself — this census cannot`,
            `         state a shape for a recursive builder.`,
          ]);
        }
        RESOLVING.add(key);
        // The nested map lives in the REMOTE module's text, so the walk
        // continues against that file's blanked source: a bare local call
        // inside it is a local of THAT module, and resolving it against
        // router.ex would hunt a `defp` in the wrong file.
        walkMap(r.blanked, r.region, self + (isList ? "[]." : "."), out, self);
        RESOLVING.delete(key);
        continue;
      }
      if (!local.length) continue; // genuinely opaque: a remote call, a variable, a scalar
      if (local.length > 1) {
        // Several bare locals in one value. With the DEFAULT resolver that is a
        // refusal outright — /v1/me has no such value and a new one would be a
        // shape nobody has looked at. With a resolver that can prove a name
        // scalar, ask it: `console: Enum.map(d.console, &(&1 |> scrub_entry(…)
        // |> caption_entry(…)))` pipes an entry through two TRANSFORMERS, and
        // neither states a shape. Only a value where two names both return maps
        // is genuinely ambiguous, and that still refuses.
        if (!CTX.resolveBare) {
          CTX.die2([
            `FAIL(2): \`${self}\` is built by ${local.length} bare local calls (${local.join(", ")}) and this census`,
            `         cannot say which one states its shape.`,
          ]);
        }
        const shaping = local.filter((n) => !RESOLVING.has(n) && CTX.resolveBare(blanked, n, self));
        if (shaping.length > 1) {
          CTX.die2([
            `FAIL(2): \`${self}\` is built by ${shaping.length} bare local calls that each return a map`,
            `         (${shaping.join(", ")}) and this census cannot say which one states its shape.`,
          ]);
        }
        if (!shaping.length) continue; // every one of them is a proven scalar
        local.length = 0;
        local.push(shaping[0]);
      }
      const name = local[0];
      // CTX.resolveBare defaults to localHelperMap, whose contract is "resolve
      // or refuse". The generalized census supplies a resolver that may also
      // answer NULL — "every clause of this name is a scalar one-liner, so it
      // hides no map" — because the serializers it walks call scalar helpers
      // (`preview_url/2`, `content_bound_from_verdict/1`) that /v1/me does not,
      // and refusing on those would make the census unable to measure the very
      // endpoints it was widened to cover. NULL is only ever returned after the
      // resolver has SEEN every clause and found no `%{`; a name it cannot see
      // still refuses.
      const nested = (CTX.resolveBare || localHelperMap)(blanked, name, self);
      if (!nested) continue;
      RESOLVING.add(name);
      walkMap(blanked, nested, self + (isList ? "[]." : "."), out, self);
      RESOLVING.delete(name);
      continue;
    }
    const absValueStart = region.start + segment.at + (seg.length - value.length);
    const nested = balanced(blanked, absValueStart + rel + 1);
    if (!nested) CTX.die2([`FAIL(2): the nested map under \`${self}\` is unbalanced — refusing to guess its keys.`]);
    walkMap(blanked, nested, self + (isList ? "[]." : "."), out, self);
  }
}

function serverKeyPaths() {
  let src;
  try {
    src = fs.readFileSync(ROUTER, "utf8");
  } catch (e) {
    die2([`FAIL(2): router.ex not readable at ${ROUTER} — the server side of this diff cannot be derived.`, `         ${e.message}`]);
  }
  const blanked = blank(src);
  // The clause header is located in the RAW text (blanking eats the path
  // literal), then confirmed against the blanked text at the same index —
  // blanking preserves length, so a hit whose first char survived blanking is
  // real code and a hit inside a comment is not.
  let clause = -1;
  for (let at = src.indexOf('get "/v1/me" do'); at !== -1; at = src.indexOf('get "/v1/me" do', at + 1)) {
    if (blanked[at] === "g") { clause = at; break; }
  }
  if (clause === -1) {
    die2([
      `FAIL(2): no \`get "/v1/me" do\` clause in ${ROUTER}.`,
      `         The route this census exists to mirror is gone or renamed. An EMPTY server-side`,
      `         set would green every corpus, so nothing is reported.`,
    ]);
  }
  const j = blanked.indexOf("json(conn, 200, %{", clause);
  if (j === -1) {
    die2([
      `FAIL(2): the \`get "/v1/me"\` clause has no \`json(conn, 200, %{\` response map.`,
      `         Its 200 body is built some other way now and this census cannot read it.`,
    ]);
  }
  const region = balanced(blanked, blanked.indexOf("{", j));
  if (!region) die2([`FAIL(2): the /v1/me response map is unbalanced — refusing to measure.`]);
  const out = new Set();
  walkMap(blanked, region, "", out, "");
  if (!out.size) die2([`FAIL(2): the /v1/me response map derived ZERO key paths.`]);
  return out;
}

// ── the corpus side ─────────────────────────────────────────────────────────
// Every key path a value carries. Arrays contribute `key[].field`, so a
// per-element shape is compared against the server's per-element shape.
export function valuePaths(value, prefix, out) {
  if (Array.isArray(value)) {
    for (const el of value) valuePaths(el, prefix + "[]", out);
    return;
  }
  if (value === null || typeof value !== "object") return;
  for (const k of Object.keys(value)) {
    const self = prefix ? prefix + "." + k : k;
    out.add(self);
    valuePaths(value[k], self, out);
  }
}

function corpusKeyPaths() {
  const served = new Set();
  const byPath = new Map(); // key path → scenarios serving it (first few, for the report)
  let answered = 0;
  for (const name of SCENARIO_NAMES) {
    let res;
    try {
      res = route(name, "GET", "/v1/me", {});
    } catch (e) {
      die2([`FAIL(2): route("${name}", "GET", "/v1/me") threw — the corpus cannot be censused.`, `         ${e.message}`]);
    }
    // Only a 200 is an envelope. A logged-out scenario 401s and a meFault
    // scenario serves its fault on purpose; neither is a claim about shape.
    if (!res || res.status !== 200 || !res.body || typeof res.body !== "object") continue;
    answered++;
    const mine = new Set();
    valuePaths(res.body, "", mine);
    for (const p of mine) {
      served.add(p);
      if (!byPath.has(p)) byPath.set(p, []);
      byPath.get(p).push(name);
    }
  }
  if (!answered) {
    die2([
      `FAIL(2): NOT ONE of the ${SCENARIO_NAMES.length} scenarios answered GET /v1/me with a 200.`,
      `         An empty corpus side would report every server key as missing and every`,
      `         corpus key as absent — a result, not a measurement.`,
    ]);
  }
  return { served, byPath, answered };
}

// ── the diff ────────────────────────────────────────────────────────────────
// Server nodes with children are the only ones whose subtree is compared; an
// opaque node (a call, a scalar) makes no claim about what hangs beneath it,
// so neither does this census.
export function isOpaque(serverPaths, p) {
  const stem = p + ".";
  const listStem = p + "[].";
  for (const s of serverPaths) if (s.startsWith(stem) || s.startsWith(listStem)) return false;
  return true;
}
export function underOpaque(serverPaths, p) {
  const parts = p.split(".");
  for (let i = 1; i < parts.length; i++) {
    const ancestor = parts.slice(0, i).join(".").replace(/\[\]$/, "");
    if (serverPaths.has(ancestor) && isOpaque(serverPaths, ancestor)) return true;
  }
  return false;
}

// ── THE /v1/me CENSUS ITSELF (runs ONLY as a script) ─────────────────────────
//
// Guarded so __envelope_census.mjs can import the walkers above without this
// block measuring, printing or exiting. Run as a script, everything below is
// byte-identical to what it was before the library split.
if (IS_MAIN) {
  const server = serverKeyPaths();
  const { served, byPath, answered } = corpusKeyPaths();

  // The corpus emits `teams[].id`-shaped paths for arrays; normalise the server's
  // `teams[].id` the same way (walkMap already does). Both sides speak one dialect.
  const missing = [...server].filter((p) => !served.has(p)).sort();
  const invented = [...served].filter((p) => !server.has(p) && !underOpaque(server, p)).sort();

  const pad = (s, n) => (s + " ".repeat(n)).slice(0, Math.max(n, s.length));

  console.log("── /v1/me ENVELOPE CENSUS ───────────────────────────────────────────────────");
  console.log(`   server  ${path.relative(process.cwd(), ROUTER)} — get "/v1/me" response map`);
  console.log(`   corpus  __preview__/scenarios.mjs — route(name, "GET", "/v1/me") over ${SCENARIO_NAMES.length} scenarios, ${answered} answering 200`);
  console.log("");
  console.log(`   key paths STATED by the server : ${server.size}`);
  console.log(`   key paths SERVED by the corpus : ${served.size} (union; a path counts if ANY scenario serves it)`);
  console.log("");
  for (const p of [...server].sort()) {
    const who = byPath.get(p) || [];
    const mark = who.length ? "ok  " : "MISS";
    const detail = who.length === answered
      ? "every answering scenario"
      : who.length
        ? `${who.length}/${answered} scenarios (e.g. ${who.slice(0, 3).join(", ")})`
        : "NO SCENARIO SERVES THIS";
    const tag = isOpaque(server, p) ? "" : "  ·";
    console.log(`   ${mark}  ${pad(p, 34)}${detail}${tag}`);
  }
  console.log("");

  if (!missing.length && !invented.length) {
    console.log(`PASS: the preview corpus mints the account /v1/me mints — ${server.size} key paths, no MISSING, no INVENTED.`);
    process.exit(0);
  }

  if (missing.length) {
    console.log(`MISSING — /v1/me states these and NO scenario serves them (${missing.length}):`);
    for (const p of missing) console.log(`   ${p}`);
    console.log("");
    console.log("   Every console read of these key paths is currently certified by a gate that");
    console.log("   has never rendered them. Widen me() in __preview__/scenarios.mjs (ONE producer,");
    console.log("   every logged-in scenario) — not the individual scenarios.");
    console.log("");
  }
  if (invented.length) {
    console.log(`INVENTED — the corpus serves these and /v1/me does not state them (${invented.length}):`);
    for (const p of invented) console.log(`   ${p}  ← served by ${(byPath.get(p) || []).slice(0, 3).join(", ")}`);
    console.log("");
    console.log("   The corpus renders an account the control plane will never send, so anything");
    console.log("   asserted downstream of these is fiction. Either the fixture is wrong or the");
    console.log("   route stopped sending them and a console read is now dead.");
    console.log("");
  }
  console.log("FAIL(1): the corpus and the route disagree about what an account looks like.");
  process.exit(1);
}
