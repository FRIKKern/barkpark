// TESTS FOR THE SEAL PREDICATE.
//
// Until wave 6 this instrument had ZERO tests anywhere in the repo — every claim
// about its behaviour was contract-read, which is how it shipped able to print
// `VERDICT: SEAL` over "0 forwarded by name / to null". Wave 6 pinned four measured
// defects. Wave 7 retargeted the predicate at THIS epic, and the retarget itself was
// measured to pass the wave-6 suite 11/11 with ZERO test edits — i.e. that suite was
// blind to WHICH epic it certified, to the self-successor false green, to `considering`
// rows and to the measurement ladder. Those are the tests below the wave-6 block.
//
// The predicate is exercised AS A PROCESS, never as an import: its contract is an
// EXIT CODE, and only a spawn can test an exit code. `SEAL_PREDICATE_PATH` points
// the whole file at a mutated copy, so "these tests red against the pre-fix
// behaviour" is itself a command anyone can rerun:
//
//   git show <pre-fix-sha>:cloud/priv/static/__preview__/seal-predicate.mjs > /tmp/pre.mjs
//   SEAL_PREDICATE_PATH=/tmp/pre.mjs node --test cloud/priv/static/__preview__/seal-predicate.test.mjs
//
// `--guard-cmd true` stands in for the committed guards so most tests measure clause
// (a) and the refusals, not two real guard suites. Tests that assert the LADDER omit
// it and run the guards for real. The whole file is HERMETIC: no test reaches the
// network (proven at wave 6 with a sentinel `curl` shim first on PATH — it never
// fired), and no test writes inside the repo.

import { testTempDir as tmp } from '../../../../scripts/test-temp-dir.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, readFileSync, readdirSync, realpathSync, rmSync, statSync, writeFileSync, writeSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
// EVERY source mutation in this file goes through these. A bare `.replace` with a
// string needle takes the first substring match anywhere and says nothing when the
// needle has drifted — which is how an arm below once rewrapped a step-level line
// hundreds of lines from its subject and still reported green. See anchored-replace.mjs.
import { replaceUnique, replaceWholeLine } from './anchored-replace.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const PREDICATE = process.env.SEAL_PREDICATE_PATH || join(HERE, 'seal-predicate.mjs');
const REPO = resolve(HERE, '../../../..');
const FIX = (name) => join(HERE, 'fixtures', 'seal-predicate', name);
const CLOUD_WF = join(REPO, '.github', 'workflows', 'cloud.yml');
const REQUIRED_CHECKS = join(REPO, '.github', 'required-checks.json');
const AGG = 'Cloud gate';

const SEAL = 0, NO_SEAL = 1, INFRA = 2, REFUSED = 3; // REFUSED (exit 3): nothing measured — a Refusal, never a verdict
const EPIC = 'cloud-console-hardening-epic';

// ── THE OBJECT DATABASE IS A PRECONDITION, NOT AN ASSUMPTION ────────────────
//
// FIFTH SIGHTING of the trap scripts/required-checks.test.sh was given an exit-3
// refusal for (its own "the object database is a PRECONDITION" block, and charter
// D423 / D547). The shape repeats because both suites reach past their own bytes:
// this file drives the predicate with `--repo <root>` and the live / --ladder-only
// tests read REAL history through it.
//
// MEASURED AT 3cb5f7f18, the same tree twice:
//
//   a real worktree                         101 passed,  0 failed, exit 0
//   `git archive HEAD | tar -x` of it        65 passed, 36 failed, exit 1
//
// The 36 fail CLOSED — the predicate's own root guard answers
// `code=REPO-NOT-A-GIT-WORK-TREE` at exit 2 and every live-path assertion reds by
// name. They are not the finding. The finding is the OTHER 65: every one of them
// is fixture-driven (`--ledger <fixture> --guard-cmd true`) or drives a synthetic
// non-git root on purpose, so all 65 print `ok` in a tree git cannot see — and a
// reader who runs this suite in an extract gets `65 passing` over a corpus whose
// git half was never consulted. Nothing in the output says which half ran. A
// degraded run is worse than no run, so refuse BEFORE the first test: name the
// cause, name the fix, exit 3 — the sibling's code, and distinct from the 0 and 1
// node's runner uses for "every test passed" / "a test failed".
//
// BOTH PROBES MATTER, and they are asked in this order:
//
//   1. `rev-parse --show-toplevel` must resolve and BE this root. It is the same
//      question seal-predicate.mjs's own root guard asks, which is what makes the
//      refusal honest — if the predicate would refuse the live path for the whole
//      run, this suite has nothing to measure. It also reads a LINKED WORKTREE,
//      where `.git` is a FILE (a `statSync('.git').isDirectory()` probe would
//      refuse every worktree this epic works from — see the wave-27 test below).
//   2. HEAD must resolve to a COMMIT. Probe 1 passes in a fresh `git init` with no
//      commits — a real object database holding nothing — where the live tests
//      would again score green over an empty history. Probe 1 catches the extract;
//      probe 2 catches the empty database.
//
// WHAT IS DELIBERATELY *NOT* PROBED: depth. `actions/checkout@v4` is depth-1 by
// default and that is what the Console gate runs, where wave 29 already teaches the
// ladder to answer HISTORY-UNAVAILABLE instead of inventing ancestry. Refusing a
// shallow clone here would red the required Console gate on every PR. Shallow is a
// handled condition; ABSENT is not — and that is measured, not assumed: a
// `git clone --depth 1` of this branch (1 commit, `.git/shallow` present, no
// origin/main) runs 106 passed, 0 failed, exit 0.
//
// UNDER `node --test` THE RUNNER RE-CODES THIS. `node --test <file>` reports the
// file as one failed test and exits 1, carrying `exitCode: 3` in its TAP diagnostic
// and NOT ONE line of predicate output. Run the file directly —
// `node cloud/priv/static/__preview__/seal-predicate.test.mjs` — and the 3 is the
// process's own. Both are refusals; only the second can be read off `$?`.
// ── THE EXTRACT AUDIT: WHICH OF THE LOST PREDICATES FAILED OPEN ─────────────
//
// s8's section 13 was the finding in required-checks.test.sh: a predicate printing
// `ok` over a corpus of ZERO files. The same question, asked here and answered by
// measurement instead of by analogy:
//
//   OF THE 36 PREDICATES AN EXTRACT LOSES, ALL 36 FAIL CLOSED. ZERO FAIL OPEN.
//
// and the reason is nameable rather than lucky: wave 27 gave seal-predicate.mjs a
// ROOT GUARD (`code=REPO-NOT-A-GIT-WORK-TREE`, exit 2, before any clause is
// evaluated), so a run over a tree git cannot read hands every test a refusal to
// assert against rather than an empty corpus to score. required-checks.test.sh §13
// had no such guard, which is exactly why IT failed open. The disease is shared;
// this half of the symptom is not, and saying so is the finding.
//
// DERIVED TWICE, BY TWO INSTRUMENTS THAT COULD HAVE DISAGREED:
//
//   1. OUTPUT DIFF. Every spawn of the predicate recorded in both trees, keyed by
//      test, compared after normalising the two roots, the temp dirs, the shas and
//      the ISO timestamps. All 65 extract-passing tests produce BYTE-IDENTICAL
//      predicate output in a real worktree and in the extract — they are
//      fixture-driven (`--ledger <fixture> --guard-cmd true`) or drive a synthetic
//      non-git root on purpose. A test handed identical evidence cannot have lost
//      any. (Before the timestamps were normalised this same detector called 61 of
//      the 65 "differing"; the difference was the clock. A detector that fires on
//      everything measures nothing — which is why it is not the only one here.)
//   2. SABOTAGED GIT. The full checkout re-run with a `git` first on PATH that
//      exits 128 for every call: 61 passed, 40 failed. It catches everything the
//      extract catches PLUS four wave-29 PROBE tests — those `git init` their OWN
//      repositories under a temp dir, so they pass HONESTLY in an extract (the
//      binary is there; only THIS tree's database is gone). Nothing goes the other
//      way: not one extract-failing test passes under the shim.
//
// SO WHAT THE REFUSAL BUYS IS NOT A FALSE GREEN — IT IS A FALSE ACCUSATION. An
// extract run exits 1, and in this tree's vocabulary (__preview__/exit-vocabulary.mjs)
// exit 1 means "I MEASURED the subject and found the defect I NAME". Thirty-six reds
// saying `fatal: not a git repository` send a reader to hunt a defect in a predicate
// nothing ever read, six minutes at a time. Exit 3 says the opposite, by name, first.
const NO_OBJECT_DATABASE = 3;

// Returns the refusal message, or null when the root is readable. A pure function
// of a directory, so the controls below can drive it at BOTH polarities instead of
// asserting that the file "would have" refused.
export function objectDatabaseRefusal(root, originMain = 'origin/main') {
  const how = 'run it from a real checkout or worktree: `git worktree add <dir> <rev> && cd <dir> && node --test cloud/priv/static/__preview__/seal-predicate.test.mjs`';
  const top = spawnSync('git', ['-C', root, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' });
  if (top.status !== 0 || !top.stdout.trim())
    return `seal-predicate.test.mjs: no git object database at ${root} (a \`git archive\` extract or a copied tree?); this suite spawns the predicate with \`--repo ${root}\` and its live / --ladder-only tests read real history through it, so without one this suite degrades instead of refusing (measured at 3cb5f7f18 over an extract of the same tree: 36 tests red with \`not a git repository\`, the other 65 printed ok having read nothing); ${how}`;
  let real = root;
  try { real = realpathSync(root); } catch { /* a root that cannot be realpath'd is caught by the compare below */ }
  if (realpathSync(top.stdout.trim()) !== real)
    return `seal-predicate.test.mjs: ${root} is INSIDE a git work tree but is not its top level (git says ${top.stdout.trim()}); the predicate's own root guard refuses this shape with code=REPO-NOT-A-GIT-WORK-TREE, so every live-path test here would measure the refusal instead of the subject; ${how}`;
  const head = spawnSync('git', ['-C', root, 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}'], { encoding: 'utf8' });
  if (head.status !== 0 || !/^[0-9a-f]{40}$/.test(head.stdout.trim()))
    return `seal-predicate.test.mjs: the git object database at ${root} holds no commit at HEAD (rev-parse rc ${head.status}) — an initialised repository with an EMPTY history reads as a checkout to every probe but answers nothing about ancestry; ${how}`;
  // FOURTH CASE (task-d81214d47470141d). The three probes above ask whether the
  // tree is a checkout. This one asks whether it is a checkout the SUBJECT will
  // agree to measure. `seal-predicate.mjs`'s own `assertRepoNotBehindOriginMain()`
  // THROWS `Infra` when `git rev-list --count HEAD..origin/main` is non-zero, for
  // a reason it states at length: clause (b) reads guard files off THIS tree while
  // the ancestry leg reads origin/main, so a stale tree scores today's register
  // against an older tree. That refusal is correct. What was missing is that the
  // SUITE did not share it: every live-path test spawned the predicate, the
  // predicate refused, and the refusal surfaced as N assertion failures that read
  // like product defects instead of one precondition refusal.
  //
  // MEASURED, same bytes, two trees, on 2026-09-22: a worktree 1 commit behind
  // origin/main ran 131/131 and failed 39; a worktree at origin/main ran 131/131
  // and failed 5. The roster was intact in both — `# tests 131` either way — so
  // nothing here is about the suite's SIZE. And because main moves while a 132 s
  // run is in flight and the predicate re-probes per spawn, the count also moves
  // WITHIN one run, which is what made the spread (0, 26, 37, 38 across five runs)
  // look like a load flake and correlate with wall time. Longer run, more chance
  // main moved; the wall time is a CONFOUND, not the cause.
  //
  // FAIL-OPEN on an unreadable probe, deliberately, and the same way the predicate
  // does: a tree with no `origin/main` ref (a fresh clone of a fork, an offline
  // box) must still be able to run this suite. Only a SUCCESSFUL count greater
  // than zero refuses.
  //
  // `originMain` is the rev to compare against: the live ref by default, and the sha this
  // suite RESOLVED ONCE at load when it has one (see ORIGIN_MAIN_AT_LOAD below), so the
  // precondition and every spawn after it read the same commit.
  const behind = spawnSync('git', ['-C', root, 'rev-list', '--count', `HEAD..${originMain}`], { encoding: 'utf8' });
  const behindN = behind.status === 0 && /^[0-9]+$/.test(behind.stdout.trim()) ? Number(behind.stdout.trim()) : 0;
  if (behindN > 0)
    return `seal-predicate.test.mjs: ${root} is ${behindN} commit(s) BEHIND origin/main (\`git rev-list --count HEAD..origin/main\` = ${behindN}); seal-predicate.mjs refuses this tree with Infra \`--repo … is ${behindN} commit(s) BEHIND origin/main\`, so every live-path test here would measure THAT refusal instead of the subject and report it as an assertion failure (measured 2026-09-22: 1 behind -> 39 reds, at origin/main -> 5, roster intact at 131 both ways); bring the tree to origin/main (\`git fetch origin main && git merge --ff-only origin/main\`) and re-run; ${how}`;
  return null;
}

// THE REFUSAL ITSELF, before the first test is even REGISTERED — and with
// NO env-var escape hatch, because a precondition anyone can switch off is not one.
// The controls below drive `objectDatabaseRefusal()` directly instead.
//
// `writeSync(2, …)` and not `process.stderr.write(…, cb)`: on a pipe — which is what
// CI always gives you — stderr is asynchronous, so a callback-drained exit would let
// the hundred-odd registrations below run first, and a plain `write(); exit()` can
// terminate with the refusal still in the buffer, refusing SILENTLY. `writeSync`
// returns only once the bytes are out, which is the one shape that is both drained
// and immediate. Same reasoning __preview__/exit-vocabulary.mjs gives for draining.
//
// WHY THIS EXIT IS MARKED AND NOT REWRITTEN AS process.exitCode. Arm B of
// scripts/workflow-run-shell-check.sh refuses an unmarked process.exit() in any
// script a workflow PIPES, and console-harness.yml pipes this file into `tee`.
// The defect that arm guards is a TRUNCATED PAYLOAD: node does not flush a
// pending asynchronous stdout write before exit. Neither half of that applies
// here. (1) There is no pending stdout write to lose — this runs before the
// first `test()` registration, so not one byte of TAP has been produced, and
// the end-to-end control below asserts exactly that (`not one predicate ran`,
// `and no tally was printed`). (2) The refusal itself goes out via `writeSync`,
// which returns only once the bytes are gone, for the reason the paragraph
// above gives. Setting `process.exitCode` instead would not abort module
// evaluation: the hundred-odd registrations below would run anyway against the
// broken tree and print the 36 false reds this block exists to prevent. The
// exit CODE is the payload here, not the stdout — `NO_OBJECT_DATABASE` is a
// contract the suite's own control asserts by spawning this file (search this
// file for `the suite must refuse, not run`).
// ONE WORLD PER RUN (task-76866f421d2b91c9). The block above refuses a tree that STARTS
// behind. It could not stop a tree FALLING behind: this suite runs 100-600 s, another
// lane's merge moves `refs/remotes/origin/main` inside that window, and the predicate
// re-read the live ref on every spawn, so each later live-path arm refused with
// `Infra: --repo … is 1 commit(s) BEHIND origin/main` and reported it as an ASSERTION
// FAILURE. MEASURED 2026-09-25 in a private clone (its ref moved 25 s in, never the real
// origin): behind 0 -> 1, # tests 152, # fail 46, the behind-refusal quoted 12 times.
// The same clone with the ref held still, and the same move with this block in place,
// are recorded in the PR that added it.
//
// SO origin/main IS RESOLVED ONCE, HERE, AND HELD. The sha is used for the behind
// precondition just below and exported as SEAL_ORIGIN_MAIN_PIN (scoped by
// SEAL_ORIGIN_MAIN_PIN_REPO to THIS root) to every predicate spawn, each of which reads
// the pin instead of the live ref — see ORIGIN_MAIN in seal-predicate.mjs. A move after
// this line changes nothing the run measures, which is what makes it reproducible.
// Chosen over "classify a mid-run move as a refusal" because that would still END the
// run on someone else's merge; holding the sha lets it finish, against the world it began in.
//
// Unresolvable (no origin/main at all — actions/checkout@v4's depth-1 pull_request shape)
// leaves both variables UNSET and the predicate on its own live read, exactly as before:
// there is no ref there to move.
const ORIGIN_MAIN_AT_LOAD = (() => {
  const r = spawnSync('git', ['-C', REPO, 'rev-parse', '--verify', '--quiet', 'refs/remotes/origin/main^{commit}'], { encoding: 'utf8' });
  const sha = (r.stdout || '').trim();
  return r.status === 0 && /^[0-9a-f]{40}$/.test(sha) ? sha : null;
})();
const OBJECT_DB_REFUSAL = objectDatabaseRefusal(REPO, ORIGIN_MAIN_AT_LOAD || 'origin/main');
if (!OBJECT_DB_REFUSAL && ORIGIN_MAIN_AT_LOAD) {
  process.env.SEAL_ORIGIN_MAIN_PIN = ORIGIN_MAIN_AT_LOAD;
  process.env.SEAL_ORIGIN_MAIN_PIN_REPO = REPO;
}
if (OBJECT_DB_REFUSAL) {
  writeSync(2, `${OBJECT_DB_REFUSAL}\n`);
  process.exit(NO_OBJECT_DATABASE); // pipe-exit-ok: aborts before any test registers, so no stdout payload exists to truncate; writeSync has already drained the refusal, and the exit CODE is the contract a control below asserts
}

// ── THE CONTROLS FOR THE BLOCK ABOVE ────────────────────────────────────────
//
// A precondition that cannot lose is decoration. `objectDatabaseRefusal` is driven
// at BOTH polarities here: it must return null for a root that really has a
// database (and the positive control proves the probe SAW one, rather than merely
// failing to object), and a NAMED message for each of the three ways the database
// can be missing. The end-to-end case spawns a copy of this very file from a
// `.git`-less tree, which is the extract shape itself.
//
// This whole family is registered like any other test, so it is inside the 101-test
// floor the Console gate holds (.github/workflows/console-harness.yml).

test('PRECONDITION positive control: the probe SEES this checkout\'s object database', () => {
  assert.equal(objectDatabaseRefusal(REPO), null, 'this run is from a real checkout or worktree');
  // Not "it did not object" — what it READ. A probe that returned null because both
  // spawns silently failed would pass the line above and nothing else here.
  const top = spawnSync('git', ['-C', REPO, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' });
  assert.equal(top.status, 0, 'git answered');
  assert.equal(realpathSync(top.stdout.trim()), realpathSync(REPO), 'and named THIS root as the top level');
  const head = spawnSync('git', ['-C', REPO, 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}'], { encoding: 'utf8' });
  assert.match(head.stdout.trim(), /^[0-9a-f]{40}$/, 'and the database holds a commit at HEAD');
  // The discrimination itself: the SAME function, one directory apart, answers differently.
  assert.notEqual(objectDatabaseRefusal(tmp('seal-pred-nodb-')), null,
    'a probe that answers null everywhere measures nothing');
});

test('PRECONDITION: a `git archive` extract is named as one, with the cause and the fix', () => {
  const msg = objectDatabaseRefusal(tmp('seal-pred-extract-'));
  assert.match(msg, /^seal-predicate\.test\.mjs: no git object database at /, 'the file names itself and the cause');
  assert.match(msg, /git archive/, 'and names the shape that produces it');
  assert.match(msg, /36 tests red with .not a git repository., the other 65 printed ok having read nothing/,
    'and says what a degraded run DID print, measured — the reason to refuse');
  assert.match(msg, /git worktree add <dir> <rev>/, 'and names the FIX, not just the fault');
});

test('PRECONDITION: an initialised repository with an EMPTY history is refused too', () => {
  const empty = tmp('seal-pred-nohead-');
  const init = spawnSync('git', ['-C', empty, 'init', '--quiet'], { encoding: 'utf8' });
  assert.equal(init.status, 0, `git init failed, so this control measured nothing: ${init.stderr}`);
  // The precondition of the control: probe 1 PASSES here. Without this line a broken
  // `git init` would make the assertion below pass for probe 1's reason instead.
  const top = spawnSync('git', ['-C', empty, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' });
  assert.equal(top.status, 0, 'this IS a git work tree — which is exactly why probe 1 cannot catch it');
  assert.match(objectDatabaseRefusal(empty), /holds no commit at HEAD \(rev-parse rc \d+\)/);
});

test('PRECONDITION: a tree BEHIND origin/main is refused, with the count named (task-d81214d47470141d)', () => {
  // Probes 1-3 all PASS on this fixture — it is a real work tree, at its top level,
  // with a commit at HEAD — which is exactly why none of them could catch the shape
  // that produced the "load flake". Built offline: two commits, an `origin/main` ref
  // at the second, HEAD at the first.
  const behind = tmp('seal-pred-behind-');
  assert.equal(spawnSync('git', ['-C', behind, 'init', '-q', '-b', 'main']).status, 0, 'git init failed, so this control measured nothing');
  for (const [name, body] of [['a.txt', 'one'], ['b.txt', 'two']]) {
    writeFileSync(join(behind, name), body);
    assert.equal(spawnSync('git', ['-C', behind, 'add', name]).status, 0);
    assert.equal(spawnSync('git', ['-C', behind, '-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-q', '-m', name]).status, 0);
  }
  const tip = spawnSync('git', ['-C', behind, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).stdout.trim();
  assert.equal(spawnSync('git', ['-C', behind, 'update-ref', 'refs/remotes/origin/main', tip]).status, 0);
  assert.equal(spawnSync('git', ['-C', behind, 'checkout', '-q', 'HEAD~1']).status, 0);

  // THE CONTROL'S OWN PRECONDITIONS, asserted rather than assumed: the other three
  // probes must be silent here, or this arm would pass for one of their reasons.
  const top = spawnSync('git', ['-C', behind, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' });
  assert.equal(top.status, 0, 'it IS a work tree — probe 1 cannot catch it');
  const head = spawnSync('git', ['-C', behind, 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}'], { encoding: 'utf8' });
  assert.match(head.stdout.trim(), /^[0-9a-f]{40}$/, 'it HAS a commit at HEAD — probe 3 cannot catch it');
  const n = spawnSync('git', ['-C', behind, 'rev-list', '--count', 'HEAD..origin/main'], { encoding: 'utf8' });
  assert.equal(n.stdout.trim(), '1', 'the fixture really is exactly 1 behind, or the message below proves nothing');

  const msg = objectDatabaseRefusal(behind);
  assert.notEqual(msg, null, 'a tree behind origin/main must be REFUSED, not run: the predicate throws Infra on it, so every live-path test would measure that refusal as an assertion failure');
  assert.match(msg, /is 1 commit\(s\) BEHIND origin\/main/, 'the refusal names the COUNT, so a reader can act on it');

  // THE OTHER POLARITY, on the same fixture: fast-forward onto origin/main and the
  // refusal must go away. Without this the arm would pass for a tree that is simply
  // unreadable, and the probe would be a one-way ratchet rather than a measurement.
  assert.equal(spawnSync('git', ['-C', behind, 'merge', '--ff-only', '-q', 'origin/main']).status, 0);
  assert.equal(objectDatabaseRefusal(behind), null, 'at origin/main the same tree passes — the probe reads the DISTANCE, not the directory');
});

test('PRECONDITION: a directory INSIDE the work tree but below its top is refused by name', () => {
  const msg = objectDatabaseRefusal(HERE);
  assert.match(msg, /is INSIDE a git work tree but is not its top level/);
  assert.match(msg, /code=REPO-NOT-A-GIT-WORK-TREE/, 'named with the predicate\'s own refusal code');
});

test('PRECONDITION END-TO-END: this file, run from a `.git`-less tree, exits 3 before any test', () => {
  // THE RECURSION FUSE, AND IT IS NOT PARANOIA — IT IS A MEASURED FORK BOMB. This
  // case spawns a COPY of this file, and the copy contains this case. It terminates
  // only because the copy refuses at load. Anyone disarming the refusal to prove it
  // can lose — which is the first thing a reviewer should do — makes the copy run the
  // whole suite, including this test, which copies itself again: 484 node processes
  // in under two minutes, measured. So the child is told it is a child and declines,
  // and the fuse lives HERE rather than in the precondition, which has no escape
  // hatch by design.
  if (process.env.SEAL_TEST_E2E_CHILD === '1') return;
  // REPO is `resolve(HERE, '../../../..')`, so four levels of directory reproduce the
  // real layout; no fixture, predicate or workflow is copied, because the refusal must
  // fire before the first read of any of them.
  //
  // THE SIBLING MODULES COME TOO, and the list is DERIVED rather than typed. An ES
  // import is resolved BEFORE the module body runs, so a sibling this file imports and
  // the copy lacks makes node exit 1 with ERR_MODULE_NOT_FOUND — upstream of the
  // refusal, which then never fires. The assertion below would read that 1 as "the
  // refusal did not happen", which is true, for entirely the wrong reason. Measured
  // the day this file grew its first relative import. So: walk the relative specifiers
  // transitively and copy what they name. A hand-kept list cannot notice an import
  // that ARRIVES.
  const root = tmp('seal-pred-e2e-');
  const dir = join(root, 'cloud', 'priv', 'static', '__preview__');
  mkdirSync(dir, { recursive: true });
  const copySibling = (name, seen = new Set()) => {
    if (seen.has(name)) return seen;
    seen.add(name);
    const text = readFileSync(join(HERE, name), 'utf8');
    writeFileSync(join(dir, name), text);
    for (const m of text.matchAll(/(?:^|\n)\s*(?:import|export)[^;\n]*?from\s+'\.\/([^'\/]+)'/g)) {
      copySibling(m[1], seen);
    }
    return seen;
  };
  // The shared fixture helper is outside the sibling walk.
  mkdirSync(join(root, 'scripts'));
  writeFileSync(join(root, 'scripts/test-temp-dir.mjs'), readFileSync(join(REPO, 'scripts/test-temp-dir.mjs')));
  const copied = copySibling('seal-predicate.test.mjs');
  // The walk must have SEEN something beyond the file itself, or it has gone blind and
  // the next sibling to arrive reproduces the defect above in silence.
  assert.ok(copied.size > 1,
    `the sibling walk found no relative import in this file — it can no longer notice one: ${[...copied]}`);
  const copy = join(dir, 'seal-predicate.test.mjs');

  const child = { ...process.env, SEAL_TEST_E2E_CHILD: '1' };
  const direct = spawnSync('node', [copy], { encoding: 'utf8', timeout: 120000, env: child });
  assert.equal(direct.status, NO_OBJECT_DATABASE, `the suite must refuse, not run: ${direct.stdout}${direct.stderr}`);
  assert.match(direct.stderr, /^seal-predicate\.test\.mjs: no git object database at /);
  assert.doesNotMatch(`${direct.stdout}${direct.stderr}`, /^ok \d+ - /m, 'not one predicate ran');
  assert.doesNotMatch(`${direct.stdout}${direct.stderr}`, /# pass \d+/, 'and no tally was printed');

  // AND UNDER THE RUNNER, which re-codes it. `node --test` reports the file as one
  // failed test at exit 1 and carries the 3 in its diagnostic — asserted so that a
  // future node changing this is a red here rather than a surprise in CI.
  // THE ENV IS SCRUBBED, AND THAT IS NOT COSMETIC. `node --test` exports
  // NODE_TEST_CONTEXT to its children; a `node --test` spawned with it inherited
  // believes it IS a child reporter, prints nothing and exits 0 — measured here as a
  // green that proved nothing. A nested runner must be spawned clean or not at all.
  const clean = { ...child };
  for (const k of Object.keys(clean)) if (k.startsWith('NODE_TEST') || k === 'NODE_OPTIONS') delete clean[k];
  const runner = spawnSync('node', ['--test', copy], { encoding: 'utf8', timeout: 120000, env: clean });
  assert.equal(runner.status, 1, 'the runner re-codes a refusing file as a failed file');
  assert.match(runner.stdout, /exitCode: 3/, 'and the 3 survives into the TAP diagnostic');
  assert.match(`${runner.stdout}${runner.stderr}`, /no git object database at /, 'the cause is still printed');
  assert.equal(runner.stdout.split('\n').filter((l) => /^ok \d+ - /.test(l)).length, 0,
    'and not one predicate was scored');
});

function run(args) {
  const r = spawnSync('node', [PREDICATE, ...args], { encoding: 'utf8', timeout: 120000 });
  assert.equal(r.error, undefined, `the predicate never ran: ${r.error && r.error.message}`);
  assert.notEqual(r.status, null, `the predicate produced no exit status (signal ${r.signal})`);
  return { status: r.status, out: `${r.stdout}${r.stderr}` };
}

// ── WHY EVERY FIXTURE NOW CARRIES `requiredContexts` ────────────────────────
// Wave 9 made rung 2 depend on BRANCH PROTECTION: a measurement counts only if a
// required status check goes red when its job does. `Cloud gate` is not registered
// yet — that is `cch-w9-register-console-and-cloud-gates` — so on the REAL branch
// every rung-2 entry is honestly rung 3 and clause (b) FAILS. Without an override,
// every clause-(a) fixture below would red for a clause-(b) reason and stop
// measuring the thing it was written to measure.
//
// So the ledger fixture stands in for branch protection exactly as `landed` stands
// in for ancestry and `diffs` for the patch — fixture-only, and printed as such in
// the MEASURED-ELSEWHERE line. `liveRun` below keeps the unoverridden truth pinned,
// and the leg tests drive the FILE, not the override.
const withRequired = (name, contexts = [AGG]) => {
  const fx = JSON.parse(readFileSync(FIX(name), 'utf8'));
  fx.requiredContexts = contexts;
  const p = join(tmp('seal-pred-fx-'), name);
  writeFileSync(p, JSON.stringify(fx));
  return p;
};

const fixtureRun = (name, extra = []) =>
  run(['--ledger', withRequired(name), '--repo', REPO, '--guard-cmd', 'true', ...extra]);

// Write a mutated copy of the predicate to a temp dir and run it. The mutation must
// actually apply — a regex that silently matched nothing would make every mutation
// proof below vacuous.
function mutatedRun(mutate, args, env) {
  const src = readFileSync(PREDICATE, 'utf8');
  const out = mutate(src);
  assert.notEqual(out, src, 'the mutation must actually apply');
  const path = join(tmp('seal-pred-mut-'), 'mutated.mjs');
  writeFileSync(path, out);
  const r = spawnSync('node', [path, ...args],
    { encoding: 'utf8', timeout: 120000, ...(env ? { env } : {}) });
  return { status: r.status, out: `${r.stdout}${r.stderr}` };
}

const token = (out) => out.split('\n').find((l) => l.startsWith('VERDICT-TOKEN:')) || '(no token)';

// ── DEFECT 1 — NULL SUCCESSOR SILENT SEAL ───────────────────────────────────
// Pre-fix: with >=1 live row a null successor orphaned it and redded, but with ZERO
// live rows `forwarded` was never consulted, ok stayed true, and the run exited 0
// while the SCOPE paragraph said "0 forwarded by name / to null". The defect fired
// exactly at the moment of success — the one run anybody would ever quote.
test('defect 1: zero live rows + a null successor REFUSES instead of sealing', () => {
  const { status, out } = fixtureRun('zero-live-null-successor.json');
  assert.equal(status, REFUSED, 'a null successor must not exit 0');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=NO-SUCCESSOR/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
  assert.doesNotMatch(out, /to null/, 'the "to null" forwarding sentence must be unreachable');
});

// ── DEFECT 2 — THE THIRD RENDERING ──────────────────────────────────────────
test('defect 2: a fixture omitting the successor key never renders "to undefined"', () => {
  const { status, out } = fixtureRun('no-successor-key.json');
  assert.equal(status, REFUSED);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=NO-SUCCESSOR/);
  assert.doesNotMatch(out, /undefined/, 'no rendering of the successor may say "undefined"');
});

// ── DEFECT 3 — BOGUS SUCCESSOR ACCEPTED VERBATIM ────────────────────────────
// Pre-fix: `--successor task-DOES-NOT-EXIST-9999` exited 0 and the id was PRINTED
// as the forwarding address. Nothing resolved it.
test('defect 3: an unresolvable successor is refused and never printed as a forwarding address', () => {
  const BOGUS = 'task-DOES-NOT-EXIST-9999';
  const { status, out } = fixtureRun('sealable.json', ['--successor', BOGUS]);
  assert.equal(status, REFUSED, 'an id that resolves to nothing must not seal');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=UNRESOLVABLE-SUCCESSOR/);
  assert.match(out, new RegExp(`Rejected id: ${BOGUS}`), 'the rejected id is named AS rejected');
  // It may appear as the id that was refused; it may never appear as an address.
  assert.doesNotMatch(out, new RegExp(`successor: ${BOGUS}`));
  assert.doesNotMatch(out, new RegExp(`to ${BOGUS}`));
  assert.doesNotMatch(out, /forwarded by name/);
});

test('defect 3b: a successor that exists but is UNPUBLISHED does not resolve', () => {
  const fx = JSON.parse(readFileSync(FIX('sealable.json'), 'utf8'));
  fx.tasks['cch-fixture-successor-epic'].status = 'draft';
  fx.requiredContexts = [AGG];
  const path = join(tmp('seal-pred-'), 'draft-successor.json');
  writeFileSync(path, JSON.stringify(fx));
  const { status, out } = run(['--ledger', path, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, REFUSED);
  assert.match(out, /reason=UNRESOLVABLE-SUCCESSOR/);
  assert.match(out, /status=draft/);
});

// ── DEFECT 4 — EMPTY DEFECT REGISTER FAILS OPEN ─────────────────────────────
// Pre-fix: a copy with KNOWN_DEFECTS = [] sealed at exit 0 having spawned NO guard.
//
// DE-VACUUMED (charter D90): the wave-6 form asserted the emptiness sentinel as the
// literal `/GR108-tablet-topbar-overflow/`, which the wave-7 retarget made VACUOUSLY
// TRUE — the register no longer holds that id, so the assertion passed without the
// mutation doing anything. The sentinel is now DERIVED from the source's own first
// register entry, so it tracks whatever the register actually contains.
test('defect 4: an empty KNOWN_DEFECTS register cannot seal (sentinel derived, not hardcoded)', () => {
  const src = readFileSync(PREDICATE, 'utf8');
  const firstId = (src.match(/const CCH_KNOWN_DEFECTS = \[\s*\{\s*\n\s*id: '([^']+)'/) || [])[1];
  assert.ok(firstId, 'the emptiness sentinel must be derivable from CCH_KNOWN_DEFECTS[0].id');
  assert.match(src, new RegExp(firstId), 'sanity: the derived sentinel is present BEFORE the mutation');

  const mutated = src.replace(/const CCH_KNOWN_DEFECTS = \[[\s\S]*?\n\];/, 'const CCH_KNOWN_DEFECTS = [];');
  assert.notEqual(mutated, src, 'the CCH_KNOWN_DEFECTS mutation must actually apply');
  assert.doesNotMatch(mutated, new RegExp(firstId), 'the register must really be empty');
  const path = join(tmp('seal-pred-'), 'empty-register.mjs');
  writeFileSync(path, mutated);
  const r = spawnSync('node', [path, '--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'true'], { encoding: 'utf8' });
  const out = `${r.stdout}${r.stderr}`;
  assert.equal(r.status, REFUSED, 'a register of zero defects must not exit 0');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=EMPTY-DEFECT-REGISTER/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
});

// ── THE CONTROL: the refusals were added BEFORE the clauses, not INSTEAD ─────
test('a resolvable successor over a clean fixture still SEALS at exit 0', () => {
  const { status, out } = fixtureRun('sealable.json');
  assert.equal(status, SEAL, 'the happy path must remain reachable');
  assert.match(out, /^VERDICT: SEAL$/m);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE SEAL a=PASS b=PASS c=PASS orphans=0 considering=0 successor=cch-fixture-successor-epic/);
  assert.match(out, /to cch-fixture-successor-epic/);
  // A fixture green says so, in the same breath, and in the machine-readable line.
  assert.match(out, /FIXTURE-ONLY GREEN: 2 guard\(s\) STUBBED/);
  // `waived=0` since wave 8: sealable.json still CARRIES an `unmeasuredWaivers` entry
  // for CCH-D5, but a waiver is only consulted for a rung-3 entry and CCH-D5 is now
  // MEASURED, so nothing is waived. The waiver branch is therefore no longer reachable
  // by any unmutated fixture — the test directly below keeps it measured rather than
  // leaving live code with no test, which is this epic's own disease.
  assert.match(out, /mode=fixture stubbed=2 waived=0/);
});

// The waiver branch (`seal-predicate.mjs`, `waivers.has(d.id)`) exists so a clause-(a)
// fixture can reach a SEAL while a rung-3 entry stands unmeasured in the register. Wave
// 8 paid CCH-D5 off, which emptied the register of rung-3 entries and left that branch
// live but unexercised. It is kept measured by MUTATION: put a rung-3 entry back and the
// waiver in the ledger must consume it — named, printed, and counted in the token.
test('the ledger waiver still consumes a rung-3 entry, and says so in the same breath', () => {
  const waived = mutatedRun(
    (src) => src.replace(
      /    measured_by: \['cloud\/test\/barkpark_cloud\/web\/router_signin_rate_bucket_test\.exs'\],\n    measured_in_ci: \{ workflow: '\.github\/workflows\/cloud\.yml', job: 'test' \},\n/,
      "    unmeasured: 'nothing measures the bucket separation',\n",
    ),
    ['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(waived.status, SEAL, `a waived rung-3 entry must still seal: ${token(waived.out)}`);
  assert.match(waived.out, /UNMEASURED — WAIVED BY LEDGER FIXTURE/);
  assert.match(waived.out, /1 unmeasured entr\(ies\) WAIVED by the ledger fixture/);
  assert.match(token(waived.out), /waived=1/);
  // A waiver is fixture-only and must never be a silent one: the green says so.
  assert.match(waived.out, /FIXTURE-ONLY GREEN/);

  // AND the waiver is not a blanket forgiveness — it clears only the id it names.
  // Rename that id and the SAME rung-3 entry reds by name.
  const unwaived = mutatedRun(
    (src) => replaceUnique(
      src.replace(
        /    measured_by: \['cloud\/test\/barkpark_cloud\/web\/router_signin_rate_bucket_test\.exs'\],\n    measured_in_ci: \{ workflow: '\.github\/workflows\/cloud\.yml', job: 'test' \},\n/,
        "    unmeasured: 'nothing measures the bucket separation',\n",
      ),
      "id: 'CCH-D5-rate-limiter-sees-every-user-as-one',",
      "id: 'CCH-D5-rate-limiter-sees-every-user-as-one-NOT-THE-WAIVED-ID',"),
    ['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(unwaived.status, NO_SEAL, 'a waiver must not forgive an id it does not name');
  assert.match(unwaived.out, /NO MEASUREMENT \(rung 3\): nothing measures the bucket separation/);
  assert.match(token(unwaived.out), /b=FAIL waived=0|waived=0/);
});

test('clause (a) still reds: a resolvable successor does not forgive unnamed residue', () => {
  const { status, out } = fixtureRun('orphan-residue.json');
  assert.equal(status, NO_SEAL);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE NO-SEAL a=FAIL b=PASS c=PASS orphans=1/);
  assert.match(out, /✗ gr-fixture-orphan-1/);
});

// ── THE GUARD ARM, exercised WITHOUT --guard-cmd ────────────────────────────
// A committed guard that is not there makes the clause fail CLOSED, because unmeasured
// is never cleared.
//
// WAVE 27 REPLACED THE MECHANISM AND KEPT THE INTENT, AND SAYING WHY IS THE POINT.
// Until this edit the case pointed `--repo` at an EMPTY DIRECTORY — which is now an
// INFRA FAULT by construction, because an unreadable root cannot tell "this guard was
// never committed" from "you handed me the wrong tree", and for eight waves it printed
// the first sentence for the second condition. The property under test is unchanged and
// its two assertion targets are byte-identical; only the fixture moved, from a root the
// program cannot read to one it CAN read and which simply does not carry the guards.
// `synthRepo()` supplies the workflow and the required-checks record, so rung 2 resolves
// and the ONLY thing missing is the pair of rung-1 guard files.
test('without --guard-cmd, an uncommitted guard fails closed rather than passing', () => {
  const { status, out } = run(['--ledger', FIX('sealable.json'), '--repo', synthRepo({})]);
  assert.equal(status, NO_SEAL);
  assert.match(out, /is NOT COMMITTED — the fix is unmeasured/);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE NO-SEAL a=PASS b=FAIL/);
});

// ── THE THIRD EXIT CODE, ported from tooling/grip/seal.mjs ───────────────────
test('an unreadable ledger is INFRA FAULT (exit 2), never NO SEAL (exit 1)', () => {
  const { status, out } = run(['--ledger', join(tmpdir(), 'seal-predicate-no-such-fixture.json'), '--repo', REPO]);
  assert.equal(status, INFRA, 'infra must not be reported through the verdict code');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN/);
  assert.doesNotMatch(out, /VERDICT: NO SEAL/);
});

// ── R0 — THE OVERRIDE CANNOT REACH A LIVE RUN ────────────────────────────────
test('R0: --guard-cmd without --ledger is REFUSED before any clause runs', () => {
  const { status, out } = run(['--repo', REPO, '--guard-cmd', 'true', '--successor', 'whatever']);
  assert.equal(status, REFUSED, 'a live run with a stubbed guard must never seal');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=GUARD-OVERRIDE-WITHOUT-FIXTURE/);
  assert.match(out, /a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
  // It refuses BEFORE the network, so an unreachable ledger server cannot turn
  // this into an infra fault that reads as "inconclusive".
  assert.doesNotMatch(out, /INFRA FAULT/);
});

test('every run emits exactly one machine-readable VERDICT-TOKEN line', () => {
  for (const args of [
    ['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'true'],
    ['--ledger', FIX('orphan-residue.json'), '--repo', REPO, '--guard-cmd', 'true'],
    ['--ledger', FIX('no-successor-key.json'), '--repo', REPO, '--guard-cmd', 'true'],
    ['--ledger', FIX('terminal-clean.json'), '--repo', REPO, '--guard-cmd', 'true'],
    ['--ledger', withRequired('self-successor.json'), '--repo', REPO, '--guard-cmd', 'true'],
    ['--ledger', join(tmpdir(), 'seal-predicate-no-such-fixture.json'), '--repo', REPO],
  ]) {
    const { out } = run(args);
    const lines = out.split('\n').filter((l) => l.startsWith('VERDICT-TOKEN:'));
    assert.equal(lines.length, 1, `expected one VERDICT-TOKEN line, got ${lines.length} for ${args.join(' ')}`);
  }
});

// ═══ WAVE 7 ═════════════════════════════════════════════════════════════════
// Everything above passed 11/11 against a FULLY RETARGETED predicate with zero
// edits. That is the measurement that made the tests below mandatory.

// ── THE SUBJECT OF THE VERDICT ──────────────────────────────────────────────
test('wave 7: the predicate names the epic it is judging, in the header and the token', () => {
  const { out } = fixtureRun('sealable.json');
  assert.match(out, new RegExp(`^=== SEAL PREDICATE — epic ${EPIC} ===$`, 'm'),
    'the header must name the epic under judgement, not a predecessor');
  assert.match(out, new RegExp(`epic=${EPIC}`), 'the machine-readable token carries the epic');
  assert.doesNotMatch(out, /Cloud GUI Remake/, 'no run may print the predecessor epic\'s name');
  // And the SCOPE paragraph may not assert numbers the program does not compute.
  assert.doesNotMatch(out, /21 clean-CAS|0 of 39|upper 95%|crown is DARK/,
    'the predecessor\'s hardcoded SCOPE arithmetic must be gone, not restated');
});

test('wave 7: --epic retargets the subject of every clause, including the refusal path', () => {
  const OTHER = 'some-other-epic-entirely';
  // RETARGETED AT WAVE 25, and the retarget IS the finding. What wave 7 pinned here is
  // that the epic under judgement is named in the HEADER and in the MACHINE TOKEN, on
  // the verdict path and on the refusal path alike — every line below still asserts
  // exactly that. What is GONE is this invocation reaching `VERDICT: SEAL`: an epic
  // with no entry in EPIC_REGISTERS is now REFUSED before R0/R1, because clause (b)
  // and bucket (c) are scored ENTIRELY off the epic-keyed registers and this program
  // holds none for OTHER. Before that fence, this same call sealed `some-other-epic-
  // entirely` over Cloud Console's six CCH-D* defects and three human gates.
  const { status, out } = fixtureRun('sealable.json', ['--epic', OTHER]);
  assert.equal(status, REFUSED, 'an unregistered epic gets no verdict at all');
  assert.match(out, new RegExp(`^=== SEAL PREDICATE — epic ${OTHER} ===$`, 'm'));
  assert.match(out, new RegExp(`epic=${OTHER}`));
  assert.match(out, new RegExp(`REFUSED reason=UNREGISTERED-EPIC .*epic=${OTHER}`));
  // A refusal must carry the epic too — a verdict about an unnamed epic is unreadable.
  const refused = fixtureRun('zero-live-null-successor.json', ['--epic', OTHER]);
  assert.match(refused.out, new RegExp(`^=== SEAL PREDICATE — epic ${OTHER} ===$`, 'm'));
  assert.match(refused.out, new RegExp(`REFUSED reason=UNREGISTERED-EPIC .*epic=${OTHER}`));
  // …and the REGISTERED epic still reaches its verdict on the same fixture, so the two
  // lines above are a fence and not a blanket refusal that would pass for any reason.
  const registered = fixtureRun('sealable.json');
  assert.equal(registered.status, SEAL, 'control: the fixture itself still seals for the epic that HAS a register');
  assert.match(registered.out, new RegExp(`^=== SEAL PREDICATE — epic ${EPIC} ===$`, 'm'));
});

// ── R4 — FORWARDING TO YOURSELF IS NOT FORWARDING ───────────────────────────
// Measured live before R4 existed: `--successor cloud-console-hardening-epic` over 83
// live rows returned `forwarded: 79`, `orphans: 0`, `a=PASS` — because `forwarded` is
// fetchRoster(SUCCESSOR), which for the epic's own id is the epic's own roster. The
// fixture reproduces that shape (every live row present in `forwarded`), and the
// mutation runs the SAME invocation against an R4-less copy.
test('R4: a successor equal to the epic is REFUSED before any clause is evaluated', () => {
  const { status, out } = fixtureRun('self-successor.json');
  assert.equal(status, REFUSED);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=SELF-SUCCESSOR/);
  assert.match(out, /Forwarding to yourself is not forwarding/);
  assert.match(out, /a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
});

// R9 (SUCCESSOR-OVERLAPS-EPIC, task-5f6267283fe7a277) is a SECOND fence behind R4: the
// epic's own subtree overlaps itself. So the proof that R4's hole was a false PASS removes
// BOTH, and a separate run pins that R9 alone still refuses when only R4 is gone.
const DROP_R9 = (src) => replaceUnique(src, "  if (overlap.length)\n    throw new Refusal('SUCCESSOR-OVERLAPS-EPIC',",
  "  if (false)\n    throw new Refusal('SUCCESSOR-OVERLAPS-EPIC',");
test('R4 MUTATION PROOF: with R4 removed, the identical run seals at a=PASS', () => {
  const dropR4 = (src) => {
    const out = src.replace(/  if \(SUCCESSOR === EPIC\)\n    throw new Refusal\('SELF-SUCCESSOR',[\s\S]*?\);\n/, '');
    assert.notEqual(out, src, 'the R4 mutation must apply');
    return out;
  };
  const backstop = mutatedRun(dropR4, ['--ledger', withRequired('self-successor.json'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(backstop.status, REFUSED, `with only R4 gone, R9 still refuses: ${token(backstop.out)}`);
  assert.match(token(backstop.out), /REFUSED reason=SUCCESSOR-OVERLAPS-EPIC/);
  const { status, out } = mutatedRun(
    (src) => DROP_R9(dropR4(src)),
    ['--ledger', withRequired('self-successor.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(status, SEAL, `without R4 the self-successor run seals: ${token(out)}`);
  assert.match(out, /a=PASS/, 'clause (a) is structurally unfailable when the successor is the epic');
  assert.match(out, /orphans=0/);
  // Both verdict tokens, side by side, are the proof R4 is load-bearing.
  assert.match(token(out), /SEAL-PREDICATE SEAL a=PASS/);
  assert.match(token(fixtureRun('self-successor.json').out), /REFUSED reason=SELF-SUCCESSOR/);
});

// ── R5 / R6 — THE DEAD LETTERBOX (wave 12) ──────────────────────────────────
// Measured LIVE at 2026-07-31T05:47Z, on the origin/main copy of the predicate:
//   node seal-predicate.mjs --successor gr-p5r5-successor-seal
//   -> `epic cloud-console-hardening-epic   successor: gr-p5r5-successor-seal`
// It RESOLVED, and was printed as the forwarding address, over a row that is
// `lifecycle_status: done`, `status: published`, `parent_id:
// cloud-console-hardening-epic` — a corpse, AND a child of the epic it forwards out
// of, closed for PROMISING to file a successor. resolveTask read existence, `_type`
// and `status` and NEVER `lifecycle_status`; R4 refuses only SUCCESSOR === EPIC, so
// one hop below the epic was wide open. Two fences, two refusal codes, because "this
// id is a corpse" and "this id is inside the epic" are different ledger facts.
//
// `sealable.json` is the control on purpose: it is the ONLY non-terminal fixture that
// may exit 0, so each mutation below turns a REFUSAL back into a SEAL and the two
// tokens side by side are the proof the fence carries weight.
const successorFixture = (mutate, name) => {
  const fx = JSON.parse(readFileSync(FIX('sealable.json'), 'utf8'));
  mutate(fx.tasks['cch-fixture-successor-epic']);
  fx.requiredContexts = [AGG];
  const p = join(tmp('seal-pred-succ-'), name);
  writeFileSync(p, JSON.stringify(fx));
  return p;
};
const DEAD = (name) => successorFixture((t) => { t.lifecycle_status = name; }, `dead-${name}.json`);
const INSIDE = (parent) => successorFixture((t) => { t.parent_id = parent; }, 'successor-inside-epic.json');

// The mutations, hoisted so the fence tests and the mutation proofs cannot drift apart.
const DROP_R5 = (src) => src.replace(
  /  const lifecycle = doc\.lifecycle_status;\n  if \(!SUCCESSOR_LIVE_STATUSES\.includes\(lifecycle\)\)\n    return \{\n[\s\S]*?\n    \};\n/, '');
const DROP_R6 = (src) => src.replace(/  const epic = opts\.epic;\n  if \(epic\) \{\n[\s\S]*?\n  \}\n/, '');

test('R5: a successor that is a DONE row is REFUSED — a corpse is a dead letterbox', () => {
  const { status, out } = run(['--ledger', DEAD('done'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, REFUSED, 'a done successor must not seal');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=DEAD-SUCCESSOR/);
  assert.match(out, /lifecycle_status=done/);
  assert.match(out, /dead letterbox/);
  assert.match(out, /Rejected id: cch-fixture-successor-epic/, 'the id is named AS rejected');
  // It may be named as refused; it may never be rendered as an address.
  assert.doesNotMatch(out, /successor: cch-fixture-successor-epic/);
  assert.doesNotMatch(out, /forwarded by name/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
});

test('R5: cancelled and a MISSING lifecycle_status are refused by the same fence', () => {
  const cancelled = run(['--ledger', DEAD('cancelled'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(cancelled.status, REFUSED);
  assert.match(token(cancelled.out), /REFUSED reason=DEAD-SUCCESSOR/);
  assert.match(cancelled.out, /lifecycle_status=cancelled/);

  // Absent is not live either: a row with no lifecycle at all is unworkable, and the
  // refusal says `(absent)` rather than rendering `undefined` at a reader.
  const absent = run(['--ledger', successorFixture((t) => { delete t.lifecycle_status; }, 'no-lifecycle.json'),
    '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(absent.status, REFUSED);
  assert.match(token(absent.out), /REFUSED reason=DEAD-SUCCESSOR/);
  assert.match(absent.out, /lifecycle_status=\(absent\)/);
  assert.doesNotMatch(absent.out, /undefined/);
});

test('R5: an in_progress successor still resolves — the fence refuses corpses, not work', () => {
  const { status, out } = run(['--ledger', DEAD('in_progress'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, SEAL, `in_progress is a LIVE successor: ${token(out)}`);
  assert.match(token(out), /SEAL-PREDICATE SEAL a=PASS/);
});

test('R5 MUTATION PROOF: with the lifecycle fence removed, the DONE successor resolves again', () => {
  const path = DEAD('done');
  const { status, out } = mutatedRun(DROP_R5, ['--ledger', path, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, SEAL, `without R5 a corpse is accepted as the forwarding address: ${token(out)}`);
  assert.match(out, /successor: cch-fixture-successor-epic/, 'the pre-fix shape printed the corpse AS the address');
  assert.match(token(out), /SEAL-PREDICATE SEAL a=PASS/);
  // Both tokens, side by side.
  assert.match(token(run(['--ledger', path, '--repo', REPO, '--guard-cmd', 'true']).out),
    /REFUSED reason=DEAD-SUCCESSOR/);
});

test('R6: a successor that is a CHILD of the epic is REFUSED — R4 only caught the epic itself', () => {
  const { status, out } = run(['--ledger', INSIDE(EPIC), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, REFUSED, 'a child of the epic is not OUT of the epic');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=SUCCESSOR-INSIDE-EPIC/);
  assert.match(out, /after 1 hop\(s\): cch-fixture-successor-epic -> cloud-console-hardening-epic/);
  assert.doesNotMatch(out, /successor: cch-fixture-successor-epic/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
  // The distinction from R4 is the whole point: same defect, one hop down, own code.
  assert.doesNotMatch(token(out), /SELF-SUCCESSOR/);
});

test('R6: a GRANDCHILD of the epic is refused too, and the trail is printed hop by hop', () => {
  const fx = JSON.parse(readFileSync(FIX('sealable.json'), 'utf8'));
  fx.tasks['cch-fixture-successor-epic'].parent_id = 'cch-fixture-middle';
  fx.tasks['cch-fixture-middle'] = {
    _id: 'cch-fixture-middle', _type: 'task', status: 'published',
    lifecycle_status: 'open', parent_id: EPIC,
  };
  fx.requiredContexts = [AGG];
  const p = join(tmp('seal-pred-succ-'), 'grandchild.json');
  writeFileSync(p, JSON.stringify(fx));
  const { status, out } = run(['--ledger', p, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, REFUSED);
  assert.match(token(out), /REFUSED reason=SUCCESSOR-INSIDE-EPIC/);
  assert.match(out, /after 2 hop\(s\): cch-fixture-successor-epic -> cch-fixture-middle -> cloud-console-hardening-epic/);
});

test('R6: a successor OUTSIDE the epic still resolves, and a parent cycle terminates', () => {
  // The committed happy path parents the successor at `cloud-console-goal` — outside.
  assert.equal(fixtureRun('sealable.json').status, SEAL);

  // A ledger cycle is a data fault, not a successor: the walk must stop rather than
  // spin, and it must not manufacture a refusal out of a chain that never hits the epic.
  const fx = JSON.parse(readFileSync(FIX('sealable.json'), 'utf8'));
  fx.tasks['cch-fixture-successor-epic'].parent_id = 'cch-fixture-loop';
  fx.tasks['cch-fixture-loop'] = {
    _id: 'cch-fixture-loop', _type: 'task', status: 'published',
    lifecycle_status: 'open', parent_id: 'cch-fixture-successor-epic',
  };
  fx.requiredContexts = [AGG];
  const p = join(tmp('seal-pred-succ-'), 'cycle.json');
  writeFileSync(p, JSON.stringify(fx));
  const { status } = run(['--ledger', p, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, SEAL, 'a cycle that never reaches the epic is not an inside-epic refusal');
});

test('R6 MUTATION PROOF: with the ancestry fence removed, a child of the epic resolves again', () => {
  const path = INSIDE(EPIC);
  const { status, out } = mutatedRun(DROP_R6, ['--ledger', path, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, SEAL, `without R6 a row inside the epic is accepted: ${token(out)}`);
  assert.match(out, /successor: cch-fixture-successor-epic/);
  assert.match(token(out), /SEAL-PREDICATE SEAL a=PASS/);
  assert.match(token(run(['--ledger', path, '--repo', REPO, '--guard-cmd', 'true']).out),
    /REFUSED reason=SUCCESSOR-INSIDE-EPIC/);
});

test('R5 and R6 are INDEPENDENT fences: dropping one leaves the other firing', () => {
  // gr-p5r5-successor-seal was BOTH a corpse and a child of the epic. One fence must
  // not be able to stand in for the other — a reader told "DEAD" learns nothing about
  // where the row sits, and vice versa.
  const both = successorFixture((t) => { t.lifecycle_status = 'done'; t.parent_id = EPIC; }, 'corpse-inside-epic.json');
  assert.match(token(run(['--ledger', both, '--repo', REPO, '--guard-cmd', 'true']).out),
    /REFUSED reason=DEAD-SUCCESSOR/, 'the lifecycle fence is read first');
  assert.match(token(mutatedRun(DROP_R5, ['--ledger', both, '--repo', REPO, '--guard-cmd', 'true']).out),
    /REFUSED reason=SUCCESSOR-INSIDE-EPIC/, 'with R5 gone, R6 catches the same row for its own reason');
  assert.equal(mutatedRun((src) => DROP_R6(DROP_R5(src)),
    ['--ledger', both, '--repo', REPO, '--guard-cmd', 'true']).status,
  SEAL, 'with BOTH gone, the live-ledger corpse is accepted — the pre-wave-12 shape');
});

test('the three successor-resolution refusals carry three DISTINCT reason codes', () => {
  // A single UNRESOLVABLE-SUCCESSOR for all of them would tell a reader that the id was
  // unknown when in fact it was known, published, and disqualified for a stated reason.
  const codes = new Set();
  for (const args of [
    ['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'true', '--successor', 'task-DOES-NOT-EXIST-9999'],
    ['--ledger', DEAD('done'), '--repo', REPO, '--guard-cmd', 'true'],
    ['--ledger', INSIDE(EPIC), '--repo', REPO, '--guard-cmd', 'true'],
  ]) {
    const m = token(run(args).out).match(/reason=([A-Z-]+)/);
    assert.ok(m, 'every refusal names a reason in its token');
    codes.add(m[1]);
  }
  assert.deepEqual([...codes].sort(),
    ['DEAD-SUCCESSOR', 'SUCCESSOR-INSIDE-EPIC', 'UNRESOLVABLE-SUCCESSOR']);
});

// ── THE FOURTH CLAUSE-(a) SHAPE: TERMINAL ───────────────────────────────────
// Without it, R2 (no successor) + R3 (no placeholder resolves) make "zero residue,
// terminal epic" UNREACHABLE — the epic is required to spawn a child forever.
test('TERMINAL seals ONLY on a roster read of live==0 AND considering==0', () => {
  const { status, out } = fixtureRun('terminal-clean.json');
  assert.equal(status, SEAL);
  assert.match(out, /^VERDICT: SEAL$/m);
  assert.match(out, /post-condition roster read: live=0 considering=0/);
  assert.match(out, /TERMINAL, on a roster read of live=0 and considering=0/);
  assert.match(token(out), /SEAL-PREDICATE SEAL a=PASS .*successor=TERMINAL/);
});

test('TERMINAL is REFUTED by one live row — the flag is not the claim', () => {
  const { status, out } = fixtureRun('terminal-one-live-row.json');
  assert.equal(status, REFUSED);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=TERMINAL-CLAIM-REFUTED/);
  assert.match(out, /gr-fixture-still-open-1/, 'the row that refutes the claim is NAMED');
  assert.match(out, /after the post-condition roster read/,
    'the refusal must say it was reached AFTER reading the roster, not before');
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
});

test('TERMINAL is REFUTED by one CONSIDERING row', () => {
  const { status, out } = fixtureRun('terminal-one-considering-row.json');
  assert.equal(status, REFUSED);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=TERMINAL-CLAIM-REFUTED/);
  assert.match(out, /gr-fixture-considering-1/, 'the considering row is NAMED');
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
});

// ── `considering` IS COUNTED, NEVER SILENTLY EXEMPT ─────────────────────────
test('a considering row is residue: counted into clause (a) and disclosed by name', () => {
  const { status, out } = fixtureRun('considering-residue.json');
  assert.equal(status, NO_SEAL, 'unfinished work with no forwarding address must not seal');
  assert.match(out, /considering \(disclosed\)   : 1  \[gr-fixture-considering-1\]/);
  assert.match(token(out), /a=FAIL .*considering=1/);
});

// ── A ROW CANNOT BE BOTH DISCLOSED AND UNNAMED ──────────────────────────────
// Wave 28's re-derivation of clause (a) from a clean checkout (charter D334) found the
// SAME row on two lines whose labels contradict each other: `considering (disclosed) :
// 1 [<id>]`, and two lines under it `UNNAMED RESIDUE (orphans) : 1  ✗ <id>`. Live that
// day: 59 open rows minus the 3 hardcoded permanent human gates = 56 genuinely unnamed
// rows, and the token said `orphans=57` — the 57th being `cloud-console-operator-audit-
// log`, printed by name immediately above. The count, not just the label, was wrong.
//
// THIS TEST ASSERTS THE COUNT, NOT MERELY THE LINE — a fix that only re-worded the
// label would leave `orphans=` inflated and every reader of the token misled.
test('the disclosed considering row is counted ONCE, and never as UNNAMED residue', () => {
  const { status, out } = fixtureRun('considering-residue.json');
  const clauseA = out.split('BUCKET (c)')[0];

  // 1. THE COUNT. Zero rows are unnamed: the only residue row is named two lines up.
  assert.match(out, /UNNAMED RESIDUE \(orphans\) : 0/);
  assert.match(token(out), /\borphans=0 considering=1\b/, 'the token carries the corrected count');
  assert.doesNotMatch(clauseA, /✗ gr-fixture-considering-1/, 'a row printed by name is not UNNAMED');

  // 2. THE ARITHMETIC. The four buckets partition residue exactly — the sum the wave-28
  //    reader had to do by hand off the live ledger, printed by the instrument itself.
  assert.match(out, /── buckets partition residue: 0 \+ 0 \+ 1 \+ 0 = 1/);

  // 3. THE ROW IS NAMED EXACTLY ONCE inside clause (a). Two mentions is the defect.
  assert.equal(clauseA.split('gr-fixture-considering-1').length - 1, 1,
    `the considering row must appear exactly once in the clause (a) block:\n${clauseA}`);

  // 4. NOT AN EXEMPTION. Re-labelling must not lower the bar: the header's clause (a)
  //    is "zero children open/in_progress/CONSIDERING without … a named forwarding
  //    address", so this run still fails, still at a=FAIL, and says why by name.
  assert.equal(status, NO_SEAL, 'a disclosed considering row still has no forwarding address');
  assert.match(token(out), /\ba=FAIL\b/);
  assert.match(out, /1 considering row\(s\) are disclosed by name and STILL carry no forwarding address \(clause a\): gr-fixture-considering-1/);
});

// MUTATION PROOF, DIRECTION 1 — re-merge the buckets (this is main's byte-for-byte
// behaviour before the fix) and the printed orphan count MOVES, 0 -> 1, with the row
// carrying the ✗ it was disclosed by name two lines above.
test('MUTATION PROOF: re-merging the buckets puts the disclosed row back under UNNAMED', () => {
  const { status, out } = mutatedRun(
    (src) => replaceUnique(src, '    else if (PENDING_STATUSES.includes(c.lifecycle_status)) consideringResidue.push(c._id);\n', ''),
    ['--ledger', withRequired('considering-residue.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(status, NO_SEAL, `the merged shape still reds, but for the wrong reason: ${token(out)}`);
  assert.match(token(out), /\borphans=1 considering=1\b/, 'the pre-fix count double-counts the disclosed row');
  assert.match(out, /✗ gr-fixture-considering-1/, 'and prints it as UNNAMED under its own disclosed name');
});

// MUTATION PROOF, DIRECTION 2 — the opposite failure, and the one a careless fix would
// have shipped: drop the new bucket out of clause (a)'s pass predicate and the SAME
// fixture SEALS over an unfinished row. The bucket is a re-labelling, never an exemption.
test('MUTATION PROOF: dropping the considering bucket from clause (a) seals an unfinished row', () => {
  const { status, out } = mutatedRun(
    (src) => replaceUnique(src, 'const aPass = orphans.length === 0 && consideringResidue.length === 0;',
      'const aPass = orphans.length === 0;'),
    ['--ledger', withRequired('considering-residue.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(status, SEAL, `the exempting shape seals: ${token(out)}`);
  assert.match(token(out), /SEAL a=PASS/);
});

// AND THE OTHER SIDE OF THE SPLIT: a considering row that HAS a forwarding address is
// what clause (a) asks for, so it seals — and its name is STILL printed, because D90's
// "printed by name" is unconditional and does not depend on which bucket the row landed in.
//
// RE-CUT LEGALLY by task-8532dae7b075f4b3, and what that changed is the finding, stated.
// Until then this fixture listed the row in BOTH the epic's `children` and the
// successor's `forwarded` — two parents, which `parent_id` cannot produce — and this arm
// asserted `considering=1` in the token, the `(+1 considering row(s) counted on a line
// above …)` re-disclosure line and a `1 + 0 + 0 + 0 = 1` partition. Run over the LEGAL
// shape with those assertions unchanged, the arm RED on the first of them (the token read
// `considering=0 … re-homed=1`). Those three letters describe the in-roster `forwarded`
// bucket, which R4/R6/R9 make EMPTY on every legal invocation: a considering row that has a
// forwarding address has LEFT the epic's roster, so it is no longer residue, no longer in
// the token's `considering=` count, and never reaches the re-disclosure line. It is named
// instead where a legal forwarding is named — on the forwarding line and under RE-HOMED,
// with the status it carried (`was=considering`). The split itself is still pinned: the
// unforwarded half is `considering-residue.json` (a=FAIL, named); this is the forwarded half.
test('a FORWARDED considering row seals — and is still disclosed by name', () => {
  // THE PRECONDITION, off the JSON, exactly as the wave-36 arm asserts its own: the row
  // is under the successor ONLY, and the census remembers it as `considering`.
  const fx = JSON.parse(readFileSync(FIX('considering-forwarded.json'), 'utf8'));
  const ROW = 'gr-fixture-considering-1';
  assert.ok(!fx.children.some((c) => c._id === ROW), 'the precondition: a forwarded row is NOT in the epic\'s `children`');
  assert.ok(fx.forwarded.includes(ROW), 'the precondition: and it IS on the successor\'s roster');
  assert.equal(fx.priorCensus[ROW], 'considering', 'the precondition: the census remembers the epic owed it, AS considering');

  const { status, out } = fixtureRun('considering-forwarded.json');
  assert.equal(status, SEAL, `a considering row with a named forwarding address must not red: ${token(out)}`);
  assert.match(token(out), /SEAL a=PASS .*\borphans=0 considering=0\b.*\bfiling-events=0 re-homed=1\b/);
  assert.match(out, /^ {2}forwarded under successor : 1 {2}\(0 still in the epic's roster, 1 RE-HOMED out of it: gr-fixture-considering-1\)$/m);
  assert.match(out, /considering \(disclosed\)   : 0/);
  // D90: printed BY NAME, with the status that makes it a considering row.
  assert.match(out, /^ {6}→ gr-fixture-considering-1 {2}was=considering now=considering$/m,
    'no considering row is ever disclosed by count alone');
  assert.doesNotMatch(out, /✗ gr-fixture-considering-1/, 'a forwarded row is never charged as a disappearance');

  // THE SEAL IS BOUGHT BY THE FORWARDING ADDRESS, NOT BY THE ROW BEING IGNORED: drop the
  // re-home arm and the same fixture reds, naming the row as a filing event.
  const noAddress = mutatedRun(
    (src) => replaceUnique(src,
      "      if (forwarded.has(id)) { reHomed.push({ id, was, now: now || 'UNREADABLE' }); continue; }\n", ''),
    ['--ledger', withRequired('considering-forwarded.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(noAddress.status, NO_SEAL, `without the re-home arm the row has no address: ${token(noAddress.out)}`);
  assert.match(noAddress.out, /^ {6}✗ gr-fixture-considering-1 {2}was=considering now=considering$/m);
});

// ── THE RE-DISCLOSURE LINE, AND THE ONLY PATH LEFT INTO IT (task-5f6267283fe7a277) ──
//
// The line under `considering (disclosed)` used to read "counted on a line above —
// forwarded or gate-labelled". Every path into it, derived from the classify loop: a
// `considering` row of the epic's roster lands outside its own bucket only through the
// GATE branch (`PERMANENT_HUMAN_GATES[_id]`) or the FORWARDED branch (`forwarded.has(_id)`).
//   * GATE — reachable legally: a permanent human gate whose status is `considering`.
//     Pinned by considering-gate-labelled.json below.
//   * FORWARDED, successor OUTSIDE the epic's ancestry — unreachable: `parent_id` is one
//     field, so the successor's subtree and the epic's are disjoint, and a forwarded row
//     has left the roster (it is named under RE-HOMED; see the arm above).
//   * FORWARDED, successor IS the epic or INSIDE it — refused first by R4 / R6.
//   * FORWARDED, successor ABOVE the epic — REACHABLE, legally, and it was a false PASS:
//     every residue row read as forwarded. R9 now refuses it (successor-contains-epic.json),
//     so the forwarded half is dead on every scored invocation and the line says gate only.
const parentsOf = (fx, epic, successor) => {
  const m = new Map();
  const add = (r, p) => { const id = typeof r === 'string' ? r : r._id; m.set(id, new Set([...(m.get(id) || []), p])); };
  (fx.children || []).forEach((r) => add(r, epic));
  (fx.forwarded || []).forEach((r) => add(r, successor));
  for (const [p, rows] of Object.entries(fx.subtrees || {})) rows.forEach((r) => add(r, p));
  return m;
};

test('R9: a successor ABOVE the epic is REFUSED — its subtree holds the whole roster, and it sealed', () => {
  // THE PRECONDITION, off the JSON: a LEGAL world (one parent per _id), the epic placed
  // UNDER the successor, and no residue row on the successor's own direct roster.
  const fx = JSON.parse(readFileSync(FIX('successor-contains-epic.json'), 'utf8'));
  for (const [id, ps] of parentsOf(fx, EPIC, fx.successor))
    assert.equal(ps.size, 1, `the precondition: ${id} has exactly one parent, got {${[...ps]}}`);
  assert.ok(fx.subtrees[fx.successor].some((r) => r._id === EPIC), 'the precondition: the epic sits under the successor');
  assert.deepEqual(fx.forwarded, [], 'the precondition: nothing was re-parented onto the successor');
  assert.ok(fx.children.some((c) => c.lifecycle_status === 'considering'), 'the precondition: a considering row is in the roster');
  assert.ok(fx.children.some((c) => c.lifecycle_status === 'open'), 'the precondition: an open row is in the roster');

  const { status, out } = fixtureRun('successor-contains-epic.json');
  assert.equal(status, REFUSED, `a successor above the epic forwards nothing: ${token(out)}`);
  assert.match(token(out), /REFUSED reason=SUCCESSOR-OVERLAPS-EPIC a=UNEVALUATED/);
  assert.match(out, /CONTAINS cloud-console-hardening-epic itself — the successor sits ABOVE the epic/);
  assert.doesNotMatch(out, /^VERDICT: SEAL$/m);

  // MUTATION: without R9 the same legal fixture SEALS, every residue row read as forwarded
  // — the open row included — and the considering row reached the old forwarded half.
  const hole = mutatedRun(
    (src) => replaceUnique(src, "  if (overlap.length)\n    throw new Refusal('SUCCESSOR-OVERLAPS-EPIC',",
      "  if (false)\n    throw new Refusal('SUCCESSOR-OVERLAPS-EPIC',"),
    ['--ledger', withRequired('successor-contains-epic.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(hole.status, SEAL, `without R9 the ancestor successor is a false PASS: ${token(hole.out)}`);
  assert.match(token(hole.out), /SEAL a=PASS .*\borphans=0 considering=1\b/);
  assert.match(hole.out, /^ {2}forwarded under successor : 2$/m);
});

test('a GATE-LABELLED considering row is named again, with its status, on the re-disclosure line', () => {
  // THE PRECONDITION, off the JSON: the row is a registered permanent human gate, it is in
  // the epic's roster with status considering, and it has one parent.
  const fx = JSON.parse(readFileSync(FIX('considering-gate-labelled.json'), 'utf8'));
  const ROW = 'gr-ops-platform-admin-emails';
  const row = fx.children.find((c) => c._id === ROW);
  assert.ok(row, 'the precondition: the gate row is in the epic\'s children');
  assert.equal(row.lifecycle_status, 'considering', 'the precondition: and its status is considering');
  assert.equal(fx.gates[ROW].lifecycle_status, 'considering', 'the precondition: the gate document agrees');
  for (const [id, ps] of parentsOf(fx, EPIC, fx.successor))
    assert.equal(ps.size, 1, `the precondition: ${id} has exactly one parent`);

  const { status, out } = fixtureRun('considering-gate-labelled.json');
  assert.equal(status, SEAL, `a gate does not block clause (a): ${token(out)}`);
  assert.match(token(out), /SEAL a=PASS .*\borphans=0 considering=1\b/);
  assert.match(out, /^ {2}permanent human gate {6}: 1 {2}\[gr-ops-platform-admin-emails\]$/m);
  assert.match(out, /considering \(disclosed\) {3}: 0/);
  assert.match(out, /^ {6}\(\+1 considering row\(s\) counted on the permanent human gate line above, named here with their status so no considering row is disclosed as a gate alone: gr-ops-platform-admin-emails\)$/m);
  assert.doesNotMatch(out, /forwarded or gate-labelled/, 'the forwarded half is gone from the prose');

  // MUTATION: delete the line's arm and the row is labelled only as a gate — its
  // considering status is said nowhere in clause (a).
  const noLine = mutatedRun(
    (src) => replaceUnique(src, '  if (consideringElsewhere.length)\n    L.push(', '  if (false)\n    L.push('),
    ['--ledger', withRequired('considering-gate-labelled.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(noLine.status, SEAL);
  assert.doesNotMatch(noLine.out, /considering row\(s\) counted on/);
});

test('MUTATION PROOF: with `considering` dropped from the residue set, the same fixture seals', () => {
  const { status, out } = mutatedRun(
    (src) => replaceUnique(src, "const PENDING_STATUSES = ['considering'];", 'const PENDING_STATUSES = [];'),
    ['--ledger', withRequired('considering-residue.json'), '--repo', REPO, '--guard-cmd', 'true'],
  );
  assert.equal(status, SEAL, `the pre-fix filter seals over an unfinished row: ${token(out)}`);
  assert.match(token(out), /SEAL a=PASS/);
  // …and the row is disclosed NOWHERE in that green. That is the defect.
  assert.doesNotMatch(out.split('VERDICT: SEAL')[0], /gr-fixture-considering-1/);
});

// ── CLAUSE (b): THE MEASUREMENT LADDER ──────────────────────────────────────
// Run WITHOUT --guard-cmd, so the two committed guards actually execute.
//
// WAVE 8 REWROTE THIS TEST, AND SAYING WHY IS THE POINT. Through waves 7 and 8's
// Decide, CCH-D5 sat at rung 3 and clause (b) failed on it BY NAME, and this test
// asserted exactly that. Wave 8 paid the gap — `router_signin_rate_bucket_test.exs`
// measures the bucket separation through a real `Router.call/2` — so CCH-D5 is rung 2
// and clause (b) passes on its own merits for the first time. The four assertions that
// named rung 3 as "the reason for the red" INVERTED with the measurement; keeping them
// would have made a green suite that certified a stale sentence.
//
// The property under test did not change: rung 3 is still a LOUD, by-name failure. It
// is now proven by MUTATION (stripping CCH-D5's measurement back to `unmeasured:`)
// rather than by the register happening to contain a rung-3 entry — which is the
// stronger form, because it survives the register being paid off again.
test('clause (b): every registered defect is measured, and rung 3 would still red by name', () => {
  const { status, out } = run(['--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO]);
  assert.equal(status, SEAL, `no rung-3 entry remains, so clause (b) passes: ${token(out)}`);

  // rung 1 — measured HERE, and the guard's own output had to name the measurement.
  assert.match(out, /MEASURED HERE by cloud\/priv\/static\/__app\.test\.mjs/);
  assert.match(out, /which printed "cch-w1: seven fleet ticks after one boot cost 12 requests, not 40"/);
  assert.match(out, /MEASURED HERE by design\/emit-fence\.test\.mjs/);

  // rung 2 — passes, but says in the same breath that it did not run.
  //
  // WAVE 9 REWROTE THIS ASSERTION, and the rewrite is the whole point of the slice.
  // It used to read `… job \`test\` on cloud/**`, because the resolver's third leg was
  // `src.includes('cloud/**')` against the workflow's raw text — satisfiable by a
  // COMMENT, and in any case an answer to the wrong question. The sentence now names
  // the REQUIRED CONTEXT that goes red when that job goes red, because that is what
  // makes a measurement able to stop something.
  assert.match(out, /rung 2 — MEASURED-ELSEWHERE/);
  assert.match(out, /MEASURED-ELSEWHERE by cloud\/test\/barkpark_cloud\/web\/router_test\.exs, run by \.github\/workflows\/cloud\.yml job `test`, whose failure is enforced through the REQUIRED status check "Cloud gate"/);
  assert.doesNotMatch(out, /on cloud\/\*\*/, 'the path-glob sentence is gone, not reworded');
  assert.match(out, /THIS RUN DID NOT EXECUTE IT/);
  // A fixture-supplied required set says so, in the same breath.
  assert.match(out, /REQUIRED-CONTEXT SET SUPPLIED BY LEDGER FIXTURE/);

  // CCH-D5 specifically: at rung 2, named with the file that measures it, and no
  // longer anywhere in the failure list.
  assert.match(out, /◐ CCH-D5-rate-limiter-sees-every-user-as-one  \(rung 2 — MEASURED-ELSEWHERE\)/);
  assert.match(out, /MEASURED-ELSEWHERE by cloud\/test\/barkpark_cloud\/web\/router_signin_rate_bucket_test\.exs/);
  assert.doesNotMatch(out, /rung 3/, 'no register entry is unmeasured any more');
  assert.match(token(out), /b=PASS/);

  // MUTATION: put the gap back — CCH-D5 loses its measurement and regains the rung-3
  // `unmeasured:` sentence — and the identical run reds by name. Rung 3 is still loud.
  const regressed = mutatedRun(
    (src) => src.replace(
      /    measured_by: \['cloud\/test\/barkpark_cloud\/web\/router_signin_rate_bucket_test\.exs'\],\n    measured_in_ci: \{ workflow: '\.github\/workflows\/cloud\.yml', job: 'test' \},\n/,
      "    unmeasured: 'no test anywhere asserts that two clients behind the front door get SEPARATE rate buckets.',\n",
    ),
    ['--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO],
  );
  assert.equal(regressed.status, NO_SEAL, 'a rung-3 entry must make clause (b) fail');
  assert.match(regressed.out, /✗ CCH-D5-rate-limiter-sees-every-user-as-one  \(rung 3\)/);
  assert.match(regressed.out, /NO MEASUREMENT \(rung 3\): no test anywhere asserts that two clients/);
  assert.match(regressed.out, /unlanded, unverifiable or UNMEASURED \(clause b\): CCH-D5-rate-limiter-sees-every-user-as-one/);
  assert.match(token(regressed.out), /b=FAIL/);

  // AND the rung-2 claim is not satisfied by merely ASSERTING a file. CCH-D5 carries
  // exactly ONE measured_by path on purpose — the classifier raises only when EVERY
  // named path is missing, so a second path would let the entry survive the deletion of
  // the file that actually measures it. Rename that one path and the entry fails closed.
  const absent = mutatedRun(
    (src) => replaceUnique(src, "'cloud/test/barkpark_cloud/web/router_signin_rate_bucket_test.exs'],",
      "'cloud/test/barkpark_cloud/web/router_signin_rate_bucket_test_DELETED.exs'],"),
    ['--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO],
  );
  assert.equal(absent.status, NO_SEAL, 'a measurement that is asserted but absent must not seal');
  assert.match(absent.out, /and NONE of them exist — the measurement is asserted, not present/);
  assert.match(absent.out, /✗ CCH-D5-rate-limiter-sees-every-user-as-one/);
  assert.match(token(absent.out), /b=FAIL/);
});

test('a rung-1 guard that exits 0 without naming its measurement does NOT count as measured', () => {
  const { status, out } = mutatedRun(
    (src) => replaceUnique(src, "guardExpect: 'cch-w1: seven fleet ticks after one boot cost 12 requests, not 40',",
      "guardExpect: 'a sentence this guard never prints',"),
    ['--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO],
  );
  assert.equal(status, NO_SEAL);
  assert.match(out, /guard exited 0 but its output never named the measurement/);
  assert.match(out, /an exit code is not a post-condition read/);
});

// A guard's verdict must not depend on WHO SPAWNED IT. Measured while building this
// suite, and it is exactly the day's law turned on the instrument itself: `node --test`
// exports NODE_TEST_CONTEXT, a node:test guard inherits it and switches to the
// V8-serialised reporter, whose stream is 1.16MB — over spawnSync's default 1MB buffer.
// The guard PASSED; the predicate read ENOBUFS and reported "NEVER RAN", i.e. it made a
// claim about a defect from a read that failed. Two repairs: the guard env is sanitised,
// and the guard spawn carries a buffer large enough to hold a chatty guard.
test('a passing guard is never misread as unrun because of who spawned it', () => {
  const r = spawnSync('node', [PREDICATE, '--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO],
    { encoding: 'utf8', timeout: 120000, env: { ...process.env, NODE_TEST_CONTEXT: 'child-v8' } });
  const out = `${r.stdout}${r.stderr}`;
  assert.match(out, /MEASURED HERE by cloud\/priv\/static\/__app\.test\.mjs/,
    'an inherited NODE_TEST_CONTEXT must not change what the guard is read to have said');

  // MUTATION: put both leaks back, and the SAME passing guard is reported as unrun.
  //
  // THE CLAIM THIS MUTATION MAKES, NARROWED (charter wave 8). The mutant pins the
  // buffer at 64 KiB rather than deleting the options wholesale, because the deleting
  // form asserted something no code in this repo controls: that the guard's serialised
  // stream exceeds spawnSync's 1 MiB DEFAULT. That byte count is driven by the ABSOLUTE
  // PATH LENGTH of the checkout — measured at one commit: macOS deep path 1,173,861
  // (over, green), macOS short path 978,921 (under, red), linux CI 896,566 (under, red)
  // — so main failed here on four consecutive runs while a deep builder worktree passed.
  // What is proven now is the honest, path-independent half: the pre-fix code misreads
  // ANY overflow of the guard's stream as NEVER RAN, i.e. it makes a defect claim from a
  // read that failed. It is NOT proven that the real 16 MiB buffer is load-bearing for
  // this particular guard on any particular host — that depends on the checkout path.
  const leaky = mutatedRun(
    (src) => replaceUnique(
      src.replace(/for \(const k of \['NODE_TEST_CONTEXT'[^\n]*\n/, ''),
      ', env: GUARD_ENV, maxBuffer: 16 * 1024 * 1024 });',
      ', maxBuffer: 64 * 1024 });'),
    ['--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO],
  );
  assert.match(leaky.out, /guard cloud\/priv\/static\/__app\.test\.mjs NEVER RAN \(ENOBUFS\)/,
    'pre-fix, a guard whose output overflowed the spawn buffer was reported as never having run');
  assert.match(leaky.out, /✗ CCH-D1-overview-refetch-storm/);
});

// ── THE COMMIT IS VERIFIED BY ITS DIFF, NEVER BY ITS SUBJECT ────────────────
// `481d6f231`'s subject is a sign-out cleanup; its squash body carries the coalescing
// fix. The fixture supplies that subject line AS the patch body.
test('a commit whose diff is only its subject line FAILS clause (b)', () => {
  const { status, out } = fixtureRun('diff-is-only-the-subject.json');
  assert.equal(status, NO_SEAL);
  assert.match(out, /diff never matches .* — verified by DIFF, never by subject line/);
  assert.match(out, /✗ CCH-D1-overview-refetch-storm/);
  assert.match(token(out), /b=FAIL/);
});

test('the live commit fetch never reads the commit message at all', () => {
  const src = readFileSync(PREDICATE, 'utf8');
  assert.match(src, /'show', '--format=', sha/,
    'git show must be invoked with an EMPTY --format, so the subject is never in the process');
  assert.doesNotMatch(src, /--format=%s|--pretty/, 'no subject-line format may be used anywhere');
});

// ── A GUARD'S EXIT 2 IS A REFUSAL, NOT A DEFECT CLAIM ───────────────────────
// `overflow-guard.mjs` exits 2 for an unknown --defect. The predecessor laundered that
// into "the defect is still measurable at origin/main" — a defect claim over a
// measurement that never happened. The GUARD-side fix belongs to the open row
// `hg-overflow-guard-refusal-exits-1`; this file only reads the code honestly.
test('a guard exiting 2 is INFRA FAULT (exit 2), never a NO SEAL defect claim', () => {
  const { status, out } = run(['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'exit 2']);
  assert.equal(status, INFRA, 'a refusal to measure must not be reported as a verdict');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /that is a REFUSAL to measure/);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE INFRA-FAULT/);
  assert.doesNotMatch(out, /still measurable at origin\/main/,
    'exit 2 must never be laundered into a defect claim');
  assert.doesNotMatch(out, /VERDICT: NO SEAL/);
});

test('a guard exiting 1 IS a defect claim — exit 2 is not merely "any non-zero"', () => {
  const { status, out } = run(['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'exit 1']);
  assert.equal(status, NO_SEAL);
  assert.match(out, /guard exited 1 — the defect is still measurable at origin\/main/);
  assert.match(token(out), /NO-SEAL .*b=FAIL/);
});

test('the guard-side exit-2 fix is NAMED, not duplicated into this file', () => {
  const src = readFileSync(PREDICATE, 'utf8');
  assert.match(src, /hg-overflow-guard-refusal-exits-1/,
    'the row that owns the guard-side fix must be named by id');
});

// ── BUCKET (c) IS THE THREE OF CHARTER D89 ──────────────────────────────────
test('the permanent human gate bucket is exactly three, and billing is gone', () => {
  const { out } = fixtureRun('sealable.json');
  for (const id of ['gr-ops-platform-admin-emails', 'gr-backlog-qr-live-scan-proof', 'cch-hg-compose-network-recreation'])
    assert.match(out, new RegExp(`✓ ${id}  status=`), `${id} must be disclosed by hardcoded name`);
  assert.doesNotMatch(out, /cloud-console-billing-live-gate/,
    'billing hangs under cloud-console-goal, which is lifecycle=done — a tombstoned address');
  const rows = out.split('\n').filter((l) => /^  [✓✗] \S+  status=/.test(l));
  assert.equal(rows.length, 3, `the bucket is three rows, got ${rows.length}`);
});

test('bucket (c) still reds when a hardcoded gate stops resolving', () => {
  const fx = JSON.parse(readFileSync(FIX('sealable.json'), 'utf8'));
  delete fx.gates['cch-hg-compose-network-recreation'];
  fx.requiredContexts = [AGG];
  const path = join(tmp('seal-pred-'), 'gate-vanished.json');
  writeFileSync(path, JSON.stringify(fx));
  const { status, out } = run(['--ledger', path, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, NO_SEAL, 'a gate that silently vanished is NO SEAL, not a clean sheet');
  assert.match(out, /✗ cch-hg-compose-network-recreation/);
  assert.match(token(out), /c=FAIL/);
});

// ═══ WAVE 9 — RUNG 2 IS A THREE-LEG STRUCTURAL READ ═════════════════════════
//
// The pre-wave-9 resolver asked `src.includes('cloud/**')` of cloud.yml's raw text.
// Two facts about it, both measured:
//
//   * the four rung-2 register entries were 100% UNTESTED. Deleting BOTH of that
//     branch's problem-pushes left this suite 31/31 green.
//   * the check was satisfiable by a COMMENT. Delete the real `paths:` key, add
//     `# cloud/**` anywhere in the file, and clause (b) went back to PASS.
//
// Every leg below is therefore proven by MUTATION against a SYNTHETIC REPO: the
// legs read `.github/workflows/cloud.yml` and `.github/required-checks.json` from
// `--repo`, so pointing `--repo` at a tree carrying deliberately-broken copies of
// those two files drives each leg to both polarities. Nothing here writes inside
// the real repo.

// A minimal repo the rung-2 legs can read: the two structural files (copied from
// the real ones, optionally mutated) plus an empty stand-in for every measured_by
// path the register names. `--guard-cmd true` covers the rung-1 guards, and fixture
// mode covers ancestry, so those two files are the ONLY inputs the legs consume.
function synthRepo({ workflow, requiredChecks } = {}) {
  const root = tmp('seal-pred-synth-');
  const wfDir = join(root, '.github', 'workflows');
  mkdirSync(wfDir, { recursive: true });
  const wfSrc = readFileSync(CLOUD_WF, 'utf8');
  writeFileSync(join(wfDir, 'cloud.yml'), workflow ? workflow(wfSrc) : wfSrc);
  const rc = JSON.parse(readFileSync(REQUIRED_CHECKS, 'utf8'));
  // The real file does NOT list `Cloud gate` yet — that is the honest interim state
  // pinned by the live test at the bottom. The synthetic default DOES, so each leg
  // below varies exactly one thing away from a working configuration.
  rc.protection.required_status_checks.checks.push({ context: AGG, app_id: 15368 });
  writeFileSync(join(root, '.github', 'required-checks.json'),
    JSON.stringify(requiredChecks ? requiredChecks(rc) : rc, null, 2));
  for (const q of new Set(readFileSync(PREDICATE, 'utf8').match(/'cloud\/test\/[^']+'/g) || [])) {
    const rel = q.slice(1, -1);
    mkdirSync(join(root, dirname(rel)), { recursive: true });
    writeFileSync(join(root, rel), '');
  }
  return root;
}

const synthRun = (opts) =>
  run(['--ledger', FIX('ladder-no-waiver.json'), '--repo', synthRepo(opts), '--guard-cmd', 'true']);

// ── THE CONTROL. Every leg satisfied -> rung 2, and clause (b) passes. ───────
// Without this, each red below could be a broken rig rather than a working leg.
test('wave 9 CONTROL: workflow intact + aggregator registered -> rung 2, clause (b) passes', () => {
  const { status, out } = synthRun({});
  assert.equal(status, SEAL, `all three legs satisfied must reach a SEAL: ${token(out)}`);
  assert.match(out, /◐ CCH-D2-session-peer-ip-is-the-docker-bridge  \(rung 2 — MEASURED-ELSEWHERE\)/);
  assert.match(out, /whose failure is enforced through the REQUIRED status check "Cloud gate" on main/);
  assert.doesNotMatch(out, /REQUIRED-CONTEXT SET SUPPLIED BY LEDGER FIXTURE/,
    'this run read the FILE, not a fixture override — otherwise the legs below prove nothing');
  assert.match(token(out), /b=PASS/);
});

// ── LEG A — enforced:false is an INFRA FAULT, never a claim ─────────────────
// Until 2026-07-28 this repo had NO branch protection, and this epic's own charter
// asserted so as a standing fact. Under that condition every required context is
// decorative: "measured in CI" would certify a job nobody has to pass. The honest
// answer is not NO SEAL (that is a verdict about the product) — it is exit 2:
// nothing was measured, so nothing is claimed.
test('wave 9 LEG A: enforced:false REFUSES with an INFRA FAULT rather than claiming rung 2', () => {
  const { status, out } = synthRun({ requiredChecks: (rc) => ({ ...rc, enforced: false }) });
  assert.equal(status, INFRA, 'an unenforced boundary must not be reported through the verdict code');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /says enforced=false — branch protection is NOT applied to main/);
  assert.match(out, /REFUSING to evaluate rung 2 rather than claiming it/);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN/);
  assert.doesNotMatch(out, /VERDICT: SEAL$/m);
  assert.doesNotMatch(out, /MEASURED-ELSEWHERE/, 'nothing may be reported measured off an unenforced branch');
});

test('wave 9 LEG A: a missing required-checks.json is INFRA FAULT, not a silent rung 2', () => {
  const root = synthRepo({});
  rmSync(join(root, '.github', 'required-checks.json'));
  const { status, out } = run(['--ledger', FIX('ladder-no-waiver.json'), '--repo', root, '--guard-cmd', 'true']);
  assert.equal(status, INFRA);
  assert.match(out, /required-checks\.json does not exist/);
  assert.match(out, /Nothing is asserted about clause \(b\)/);
});

// ── LEG B — no always()-aggregator over the job -> rung 3, BY NAME ───────────
test('wave 9 LEG B: deleting the Cloud gate job drops all four entries to rung 3 by name', () => {
  const { status, out } = synthRun({ workflow: (src) => {
    const cut = src.replace(/\n {2}cloud-gate:\n[\s\S]*$/, '\n');
    assert.notEqual(cut, src, 'the cloud-gate job must actually be removed');
    assert.doesNotMatch(cut, /^ {2}cloud-gate:/m);
    return cut;
  } });
  assert.equal(status, NO_SEAL);
  assert.match(out, /NO job both `needs:` `test` and carries `if: always\(\)`/);
  assert.match(out, /This measurement cannot stop a merge: rung 3/);
  for (const id of ['CCH-D2-session-peer-ip-is-the-docker-bridge', 'CCH-D3-bearer-token-in-the-access-log',
    'CCH-D4-head-prober-gets-a-session-token', 'CCH-D5-rate-limiter-sees-every-user-as-one'])
    assert.match(out, new RegExp(`✗ ${id}  \\(rung 3\\)`), `${id} must drop to rung 3`);
  assert.match(token(out), /b=FAIL/);
});

// ── LEG B — a MATRIXED aggregator is refused, and refused by name ────────────
// This is why the aggregator had to be a NEW job and never a rename of `test`: a
// matrixed job's published check-run name is not its `name:`, so it can never be a
// required context (honest-gates D20). Silently accepting one would certify a name
// that branch protection can never match.
test('wave 9 LEG B: a matrixed aggregator cannot render a requirable context', () => {
  const { status, out } = synthRun({ workflow: (src) => {
    const mutated = src.replace(/^ {4}name: Cloud gate$/m,
      '    name: Cloud gate\n    strategy:\n      matrix:\n        otp: ["27.0"]');
    assert.notEqual(mutated, src, 'the matrix must actually be added');
    return mutated;
  } });
  assert.equal(status, NO_SEAL);
  assert.match(out, /carry a `strategy\.matrix`, so their published check-run name is not their `name:`/);
  assert.match(out, /A matrixed job cannot be a required context \(D20\)/);
  assert.match(token(out), /b=FAIL/);
});

// ── LEG C — the aggregator exists but nobody has to pass it -> rung 3 ────────
// THE DEFECT THIS SLICE REMOVES, stated as a test. An aggregator that exists,
// runs, and reds while the PR merges green is not a measurement; it is a display.
test('wave 9 LEG C: an UNREGISTERED aggregator is rung 3, named, with the fix named too', () => {
  // The survivor list is DERIVED from the spec this case builds, never quoted.
  // A literal "Elixir gate, PR references an active task" was correct until the
  // wave-11 flip added two contexts, and then it failed on the MERGED tree
  // while every per-slice gate stayed green — the exact shape this epic exists
  // to kill. Derive from the foreign surface; pin only what this case owns.
  let survivors = [];
  const { status, out } = synthRun({ requiredChecks: (rc) => {
    rc.protection.required_status_checks.checks =
      rc.protection.required_status_checks.checks.filter((c) => c.context !== AGG);
    survivors = rc.protection.required_status_checks.checks.map((c) => c.context);
    return rc;
  } });
  assert.ok(survivors.length > 0 && !survivors.includes(AGG),
    'the specimen must strip the aggregator and leave a non-empty required set, else the assertions below are vacuous');
  assert.equal(status, NO_SEAL, 'an unenforced aggregator must not be certified as a measurement');
  assert.match(out, /is aggregated by "Cloud gate", and "Cloud gate" is NOT a required status check on main/);
  assert.ok(out.includes(`required today: ${survivors.join(', ')}`),
    `the required set that DOES exist is printed, so the gap is readable — expected "required today: ${survivors.join(', ')}"`);
  assert.match(out, /The job can go red and the PR still merges/);
  assert.match(out, /cch-w9-register-console-and-cloud-gates/, 'the row that pays this is named');
  assert.match(out, /✗ CCH-D2-session-peer-ip-is-the-docker-bridge  \(rung 3\)/);
  assert.match(token(out), /b=FAIL/);
});

// ── THE COMMENT CAN SATISFY NOTHING ─────────────────────────────────────────
// The measured cheap escape: with the real `paths:` key deleted, a bare YAML
// comment containing `cloud/**` restored the pre-wave-9 check to PASS. Here the
// same comment is added to a workflow whose aggregator has been removed — if any
// leg were textual, this would go green.
test('wave 9: a YAML comment naming cloud/** satisfies NO leg', () => {
  const commented = synthRun({ workflow: (src) => {
    const cut = src.replace(/\n {2}cloud-gate:\n[\s\S]*$/, '\n');
    return `${cut}\n# paths: cloud/**\n# - "cloud/**"\n# name: Cloud gate\n# needs: [test]\n# if: always()\n`;
  } });
  assert.equal(commented.status, NO_SEAL, 'prose must never satisfy a structural read');
  assert.match(commented.out, /NO job both `needs:` `test` and carries `if: always\(\)`/);
  assert.match(token(commented.out), /b=FAIL/);

  // …and the SAME comment block on an INTACT workflow changes nothing either way:
  // the entries resolve on structure alone, so the comment is inert in both
  // directions rather than merely "not enough".
  const intact = synthRun({ workflow: (src) => `${src}\n# paths: cloud/**\n` });
  assert.equal(intact.status, SEAL, `an inert comment must not disturb a real resolution: ${token(intact.out)}`);
  assert.match(token(intact.out), /b=PASS/);
});

test('wave 9: the resolver never greps the workflow text for the registered path glob', () => {
  const raw = readFileSync(PREDICATE, 'utf8');
  // CODE only. The file's own header narrates the removed `src.includes(...)` call by
  // name — that prose is the record of why the legs exist and must not make this
  // assertion unsatisfiable. Stripping `//` lines is what makes the check about
  // behaviour rather than about vocabulary.
  const code = raw.split('\n').filter((l) => !/^\s*\/\//.test(l)).join('\n');
  assert.match(raw, /src\.includes\(/, 'sanity: the header still explains what was removed');
  assert.doesNotMatch(code, /src\.includes\(/,
    'no leg may be a substring test against the workflow source');
  assert.doesNotMatch(code, /measured_in_ci\.paths/,
    'the `paths` field is gone from the register, not merely unread');
  assert.doesNotMatch(code, /paths: 'cloud/,
    'no register entry may still carry a path glob for something to grep');
});

// ── BOTH `needs:` SPELLINGS ─────────────────────────────────────────────────
// cloud.yml writes the inline flow sequence, but a block sequence is equally legal
// YAML and a resolver that assumed one style would silently find no aggregator —
// i.e. red a correct configuration.
test('wave 9: the aggregator is found through EITHER YAML needs: spelling', () => {
  const asBlock = synthRun({ workflow: (src) => {
    // DERIVED, never a pinned member list. This case used to `.replace()` the
    // literal `needs: [changes, compile, test, path-escape]`; the day cloud.yml
    // gained the `census` job the literal stopped existing, the replace became a
    // no-op, and the `notEqual` below reported it as a FAILURE OF THIS FILE
    // rather than of the thing under test. The members are cloud.yml's business
    // — what this case asks is only whether the resolver reads BOTH spellings.
    // Bounded to the cloud-gate job itself: `report-main-failure` below it also
    // carries an inline `needs:`, and an unbounded slice would let this case
    // resolve through THAT line.
    // BOUNDED IN BOTH HALVES. Finding the target inside cloud-gate's body and then
    // handing the matched TEXT to a bare `.replace` over the whole file throws the
    // bounding away — `replace` takes the first substring match anywhere, and a job key
    // at 4 spaces is a substring of a step key at 8. `replaceWholeLine` is given the
    // same span the search used, requires the needle to BE a line, and refuses when it
    // matches zero or more than one of them.
    const span = cloudGateSpan(src);
    const inline = src.slice(span.from, span.to).match(/^ {4}needs: \[([^\]]*)\]$/m);
    assert.ok(inline, 'sanity: cloud-gate must declare an inline flow-sequence needs: for this case to rewrite');
    const members = inline[1].split(',').map((m) => m.trim()).filter(Boolean);
    assert.ok(members.length > 1, `sanity: the aggregator must need more than one job, read ${members.length}`);
    const block = ['    needs:', ...members.map((m) => `      - ${m}`)].join('\n');
    const mutated = replaceWholeLine(src, inline[0], block, { span, what: "cloud-gate's inline needs:" });
    assert.notEqual(mutated, src, 'the needs: rewrite must actually apply');
    assert.ok(!/^ {4}needs: \[/m.test(cloudGateBody(mutated)),
      'the inline spelling must be GONE, else this resolves through the old form and proves nothing');
    return mutated;
  } });
  assert.equal(asBlock.status, SEAL, `a block-sequence needs: must resolve identically: ${token(asBlock.out)}`);
  assert.match(asBlock.out, /enforced through the REQUIRED status check "Cloud gate"/);
});

// ── TWO AGGREGATORS OVER THE SAME JOB — THE REGISTERED ONE WINS ─────────────
// Several always()-aggregators over one job is legal YAML. The question rung 2 asks
// is "can ANY required context go red when this job does", so resolving to whichever
// candidate the parser happened to see first would report rung 3 over a job that IS
// enforced — a false NO SEAL decided by job ORDER in a file. The decoy below is
// declared BEFORE `cloud-gate`, so a first-wins resolver reds this test.
test('wave 9 LEG C: with a decoy aggregator declared first, the REGISTERED name still resolves', () => {
  const { status, out } = synthRun({ workflow: (src) => {
    const decoy = [
      '  cloud-gate-decoy:',
      '    name: Cloud gate decoy',
      '    if: always()',
      '    needs: [changes, compile, test, path-escape]',
      '    runs-on: ubuntu-latest',
      '    steps:',
      '      - run: "true"',
      '',
    ].join('\n');
    const mutated = src.replace(/^ {2}cloud-gate:$/m, `${decoy}  cloud-gate:`);
    assert.notEqual(mutated, src, 'the decoy aggregator must actually be inserted');
    assert.ok(mutated.indexOf('cloud-gate-decoy:') < mutated.indexOf('\n  cloud-gate:'),
      'the decoy must come FIRST, else this proves nothing about ordering');
    return mutated;
  } });
  assert.equal(status, SEAL, `an enforced aggregator must resolve regardless of file order: ${token(out)}`);
  assert.match(out, /enforced through the REQUIRED status check "Cloud gate" on main/);
  assert.doesNotMatch(out, /"Cloud gate decoy"/, 'the unregistered decoy must not be reported as the enforcer');
  assert.match(token(out), /b=PASS/);
});

// …and when NEITHER candidate is registered, the failure names BOTH, so the reader
// is not sent to register a name that was chosen arbitrarily.
test('wave 9 LEG C: with two unregistered aggregators, the refusal names both', () => {
  const { status, out } = synthRun({
    workflow: (src) => src.replace(/^ {2}cloud-gate:$/m,
      '  cloud-gate-decoy:\n    name: Cloud gate decoy\n    if: always()\n    needs: [changes, compile, test, path-escape]\n    runs-on: ubuntu-latest\n    steps:\n      - run: "true"\n\n  cloud-gate:'),
    requiredChecks: (rc) => {
      rc.protection.required_status_checks.checks =
        rc.protection.required_status_checks.checks.filter((c) => c.context !== AGG);
      return rc;
    },
  });
  assert.equal(status, NO_SEAL);
  assert.match(out, /is aggregated by "Cloud gate decoy", "Cloud gate", and NONE of those names is a required status check on main/);
  assert.match(token(out), /b=FAIL/);
});

// ── THE LIVE STATE, PINNED HONESTLY ─────────────────────────────────────────
// No fixture override, no synthetic repo: the real cloud.yml and the real
// required-checks.json.
//
// REWRITTEN IN WAVE 11 REVIEW, and the rewrite is the point. This case used to
// hard-assert the PRE-flip answer ("Cloud gate is NOT required, therefore clause
// (b) FAILS") with a comment telling a future human to flip it by hand once
// registration landed. Registration landed in the same wave as this file's other
// change, on a DIFFERENT branch — so every per-slice gate was green and the
// MERGED tree failed. A case that must be hand-flipped on someone else's merge
// is a case that reds the integration nobody ran.
//
// So it now asserts the INVARIANT instead of one side of it: the predicate's
// clause-(b) reading must AGREE with the committed spec, whichever side of the
// flip the branch is on. Both arms carry real assertions, and the arm that runs
// is reported, so a reader can see which state the tree is in.
test('LIVE: the clause-(b) reading agrees with the committed spec, on either side of the flip', () => {
  const rc = JSON.parse(readFileSync(REQUIRED_CHECKS, 'utf8'));
  assert.equal(rc.enforced, true, 'branch protection IS live — that is what makes this readable at all');
  const registered = rc.protection.required_status_checks.checks.some((c) => c.context === AGG);
  const { status, out } = run(['--ledger', FIX('ladder-no-waiver.json'), '--repo', REPO, '--guard-cmd', 'true']);

  if (registered) {
    // POST-FLIP. `Cloud gate` carries the cloud.yml `test` job, so every entry
    // measured there climbs from rung 3 to rung 2 and clause (b) stops failing
    // for THIS reason. Nothing here claims a seal: clause (a) is fixtured.
    assert.doesNotMatch(out, /"Cloud gate" is NOT a required status check on main/,
      'Cloud gate is registered in the committed spec, so the predicate must stop reporting it as unregistered');
    assert.match(out, /CCH-D2-session-peer-ip-is-the-docker-bridge/);
    assert.doesNotMatch(token(out), /b=FAIL/,
      'with the aggregator required, clause (b) must no longer fail on the unenforced-measurement leg');
    assert.match(out, /rung 2 — MEASURED-ELSEWHERE/,
      'the registered aggregator must move the cloud.yml-measured entries to rung 2');
  } else {
    // PRE-FLIP. The honest interim answer, unchanged.
    assert.equal(status, NO_SEAL, 'the interim state is NO SEAL, and that is the honest answer');
    assert.match(out, /"Cloud gate" is NOT a required status check on main/);
    assert.match(token(out), /b=FAIL/);
  }
});

// ═══ WAVE 11 — `--ladder-only` READS THE LADDER AND CLAIMS NOTHING ═══════════
//
// Weight 3 of this epic ("where does the seal actually stand?") was unanswerable for
// four waves because the instrument CONFLATED reading the clause-(b) ladder with
// claiming a verdict: every legal live invocation refuses UPSTREAM of the ladder
// (`--successor TERMINAL` -> TERMINAL-CLAIM-REFUTED, `--successor <name>` ->
// UNRESOLVABLE-SUCCESSOR) and the catch prints a=b=c=UNEVALUATED. `--ladder-only`
// separates the two acts: it reads, and it claims nothing.
//
// These tests FAIL IF THE FLAG LIES, in the two ways it could:
//   1. by emitting a verdict anyway — then it is the seal under a new name, and the
//      first CI job to wire it in re-creates the conflation; and
//   2. by SWALLOWING an INFRA FAULT into a clean read — the regression that reads
//      like PROGRESS, because a Leg-A refusal degrading to "read fine" turns an
//      unenforced branch into a green ladder at exit 0.

const ladderOnlyRun = (extra = []) => run(['--ladder-only', '--repo', REPO, ...extra]);

test('wave 11: --ladder-only NEVER emits a verdict — no VERDICT: line, no SEAL/NO-SEAL token', () => {
  const { status, out } = ladderOnlyRun();
  assert.equal(status, SEAL, `a clean read exits 0 even with rung-3 entries present: ${token(out)}`);
  // Every shape a verdict takes in this file, all absent.
  assert.doesNotMatch(out, /^VERDICT:/m, 'a reading must print no VERDICT: line at all');
  assert.doesNotMatch(out, /SEAL-PREDICATE (SEAL|NO-SEAL|REFUSED|INFRA-FAULT)\b/,
    'the token must carry no verdict word — LADDER-ONLY is not a verdict');
  assert.doesNotMatch(out, /\bNO[- ]SEAL\b/, 'nothing in a reading may read as NO SEAL');
  assert.doesNotMatch(out, /REFUSED at /);
  // ...and it says, in its own letters, which clauses it never read.
  assert.match(token(out), /^VERDICT-TOKEN: SEAL-PREDICATE LADDER-ONLY b-rungs=rung1:\d+,rung2:\d+,rung3:\d+ /);
  assert.match(token(out), /a=NOT-READ c=NOT-READ/,
    'the token string itself is what makes a --ladder-only run unquotable as "the seal"');
  assert.match(out, /Clause \(a\) and bucket \(c\) were NOT READ/);
  assert.match(out, /D83 forbids MANUFACTURING A SUCCESSOR TO FORCE A VERDICT; it does not/);
  assert.match(out, /CLAUSE \(b\) known user-facing defects — 6 registered/);
});

test('wave 11: --ladder-only does NOT swallow an INFRA FAULT into a clean read', () => {
  // Leg A throws on `enforced !== true`. If --ladder-only caught that and printed a
  // ladder anyway, clause (b) would silently degrade from FAIL to UNEVALUATED behind
  // an exit 0. exit 2, or nothing.
  const root = synthRepo({ requiredChecks: (rc) => ({ ...rc, enforced: false }) });
  const { status, out } = run(['--ladder-only', '--repo', root, '--guard-cmd', 'true',
    '--ledger', FIX('ladder-no-waiver.json')]);
  assert.equal(status, INFRA, 'an unenforced boundary must not be laundered into a 0-exit reading');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /says enforced=false — branch protection is NOT applied to main/);
  assert.doesNotMatch(out, /LADDER-ONLY/, 'no reading may be printed off a read that never happened');
  assert.doesNotMatch(out, /MEASURED-ELSEWHERE/);
});

// ── THE LIVE ROSTER, STUBBED IN SOURCE ──────────────────────────────────────
// Until wave 30 the control below was the ONE test in this whole file that reached
// the NETWORK: `run(['--repo', REPO, '--successor', 'TERMINAL'])` fetched the live
// roster of this epic from ${BP_SERVER:-https://guerrilla.barkpark.cloud}, and
// ANONYMOUSLY — `Authorization: Bearer undefined`, since BP_TOKEN is unset in CI. So
// the REQUIRED `Console gate` context, which aggregates this suite, was green only
// while a host this repo does not own was up AND served this epic's roster to an
// unauthenticated caller. With the network dead the suite read `pass 73 / fail 1` and
// the sole red was `not ok 56` saying `2 !== 1` — an exit-code mismatch naming
// neither guerrilla, nor the network, nor the ledger.
//
// AND IT WAS SELF-TERMINATING INDEPENDENT OF AVAILABILITY: this test passes only while
// the foreign roster still HOLDS residue. The day this epic seals, the TERMINAL claim
// stops being refuted, the run walks on to bucket (c)'s gate fetches and exits 2 — a
// red on a healthy network with a healthy predicate.
//
// `--ledger` IS NOT THE FIX. `mode=${fixture ? 'fixture' : 'live'}` rides only the
// LADDER-ONLY and SEAL/NO-SEAL tokens; the REFUSED token carries no `mode=` field at
// all, so a fixture-backed run here would be BYTE-INDISTINGUISHABLE from a live one
// while taking the other branch — and this test's entire stated point is a claim ABOUT
// the live path. The roster is therefore stubbed IN SOURCE with `fixture` still null,
// exactly as `emptyLiveRoster` above does. One open row plus one done row is the
// smallest population that refutes a TERMINAL claim on the live branch: the open row
// is the residue, the done row proves the refusal counted a population rather than a
// constant.
//
// HERMETIC HERE SCOPES TO THE NETWORK AND NOTHING WIDER. This run still reads real git
// history through `--repo REPO` (filed as cch-w28-followup-seal-suite-depth1-coupling).
const stubbedLiveRoster = (src) => {
  const from = 'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : fetchRoster;';
  // ASSERTED PRESENT BEFORE IT IS REPLACED. `String.prototype.replace` on an anchor that
  // has drifted is a SILENT no-op, and `mutatedRun`'s own `assert.notEqual(out, src)`
  // only proves SOMETHING changed — which the day this line is reworded would leave the
  // test back on the network with nothing saying so.
  assert.ok(src.includes(from), `mutation anchor has drifted out of the predicate: ${from}`);
  // The canned rows are LEAVES: the walk is transitive since wave 26, so the stand-in
  // must answer for the epic AND for every row under it, or the walk leaves the fixture
  // and goes back on the network for their children.
  return replaceUnique(src, from, 'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : ((id) => (id === EPIC ? [{ _id: "stub-open-row", lifecycle_status: "open", parent_id: EPIC }, { _id: "stub-done-row", lifecycle_status: "done", parent_id: EPIC }] : []));');
};

test('wave 11: --ladder-only reaches the ladder the live refusals never can', () => {
  // The control. The SAME tree, minus the flag, refuses upstream of the ladder and
  // reports every clause UNEVALUATED. That contrast IS this slice. The roster is
  // stubbed in source (see above) so the refusal is driven on the LIVE branch without
  // a network call.
  const refused = mutatedRun(stubbedLiveRoster, ['--repo', REPO, '--successor', 'TERMINAL']);
  assert.equal(refused.status, REFUSED);
  assert.match(refused.out, /1 live row\(s\) \[stub-open-row\]/,
    'the refusal must have counted the STUBBED live roster — that is what proves the live branch ran');
  assert.match(token(refused.out),
    /REFUSED reason=TERMINAL-CLAIM-REFUTED a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED/);
  assert.doesNotMatch(refused.out, /CLAUSE \(b\)/,
    'the refusal never reaches the ladder — that is the problem being solved');

  const read = ladderOnlyRun();
  assert.equal(read.status, SEAL);
  assert.match(token(read.out), /rung1:2/, 'both committed guards actually SPAWNED and named their measurement');
  assert.match(read.out, /MEASURED HERE by cloud\/priv\/static\/__app\.test\.mjs/);
  assert.match(read.out, /MEASURED HERE by design\/emit-fence\.test\.mjs/);
});

test('wave 11: --ladder-only names the drift the committed record cannot see', () => {
  // Rung 2 is a read of the COMMITTED record. A 4-context spec that merges while the
  // PUT never lands — or is reverted — still prints rung 2 with nothing enforcing it.
  // The reading discloses that itself rather than letting a reader infer live
  // protection from it.
  const { out } = ladderOnlyRun();
  assert.match(out, /COMMITTED RECORD ONLY/);
  assert.match(out, /This program makes no network call BY DESIGN/);
  assert.match(out, /required-checks-verify\.sh` is the only instrument that catches/);
});

test('wave 11: --ladder-only refuses to let anyone credit the Console gate for clause (b)', () => {
  // All four rung-2 entries name cloud.yml job `test`; NO register entry references
  // console-harness.yml. A Cloud-gate-only spec therefore reads IDENTICALLY to one
  // that also registers the Console gate — measured here, not asserted.
  const args = (root) => ['--ladder-only', '--repo', root, '--guard-cmd', 'true',
    '--ledger', FIX('ladder-no-waiver.json')];
  const cloudOnly = run(args(synthRepo({})));
  const bothGates = run(args(synthRepo({ requiredChecks: (rc) => {
    rc.protection.required_status_checks.checks.push({ context: 'Console harness gate', app_id: 15368 });
    return rc;
  } })));
  assert.equal(cloudOnly.status, SEAL);
  assert.equal(bothGates.status, SEAL);
  assert.match(token(cloudOnly.out), /b-rungs=rung1:2,rung2:4,rung3:0/);
  assert.match(token(bothGates.out), /b-rungs=rung1:2,rung2:4,rung3:0/,
    'registering the Console gate moves NOT ONE line of clause (b)');
  assert.match(cloudOnly.out, /Registering the Console gate moves no line above/);
});

test('wave 11: --ladder-only is still bound by R0 and R1 — no stub, no empty register', () => {
  // The four SUCCESSOR refusals are skipped by design: they protect a VERDICT, and a
  // reading claims none. The two that protect clause (b) ITSELF are not skipped — a
  // live --guard-cmd would read a stub as a measurement, and an empty register would
  // read zero defects as a clean ladder.
  const stub = run(['--ladder-only', '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(stub.status, REFUSED, 'R0 still refuses a live stub — a reading of a stub is not a reading');
  assert.match(token(stub.out), /REFUSED reason=GUARD-OVERRIDE-WITHOUT-FIXTURE/);

  const emptied = mutatedRun(
    (s) => s.replace(/^const CCH_KNOWN_DEFECTS = \[[\s\S]*?^\];$/m, 'const CCH_KNOWN_DEFECTS = [];'),
    ['--ladder-only', '--repo', REPO]);
  assert.equal(emptied.status, REFUSED, 'R1 still refuses an empty register on the reading path too');
  assert.match(token(emptied.out), /REFUSED reason=EMPTY-DEFECT-REGISTER/);
});

// ═══ WAVE 27 — A POPULATION IT COULD NOT READ IS NOT ONE IT READ AND FOUND CLEAN ═══
//
// Two defects, one discipline. Both were live on origin/main, both were measured before
// the fix, and both had already corrupted a wave's primary finding:
//
//   1. FALSE FINDINGS ON AN UNREADABLE ROOT. Five clause-(b) legs resolve under --repo
//      and each reports its own miss as a DEFECT sentence, so a root that is merely the
//      WRONG DIRECTORY produced six verbatim "commit … is not an ancestor of
//      origin/main" lines at exit 0.
//   2. FAIL-OPEN ON AN EMPTY ROSTER, which is worse in kind. Clause (a) had no
//      cardinality floor, so an epic id that resolved to NOTHING sealed at exit 0.
//
// Every case below drives the SAME run to both polarities by mutation, so none of them
// is green by construction: the fixed arm refuses, and the arm with the refusal removed
// reproduces the exact pre-fix output.

// A root shaped like a `git archive` extraction: the committed structural files are
// there and readable, and there is no `.git` anywhere. `synthRepo()` already builds
// exactly that, which is also why the twelve rung-2 leg cases above had to stay on the
// fixture path — they drive this same non-git shape on purpose.
const archiveShapedRoot = () => synthRepo({});

test('wave 27: an EMPTY --repo is INFRA FAULT with a named code, never an unmeasured defect', () => {
  const empty = tmp('seal-pred-norepo-');
  const { status, out } = run(['--ledger', FIX('sealable.json'), '--repo', empty]);
  assert.equal(status, INFRA, 'a wrong root must not be reported through the verdict code');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /carries no .github\/workflows\/cloud\.yml, so it is not a checkout of this repository/);
  assert.match(token(out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=UNREADABLE-REPO-ROOT/,
    'the code is APPENDED AFTER epic=, so the clause letters keep their existing run');
  assert.ok(token(out).includes(`repo=${empty}`), 'the token names the root it refused to read');
  // The whole point: not one defect-shaped ROW is rendered for a wrong-root condition.
  // Asserted against the ladder's own rendering, never against vocabulary — the refusal
  // deliberately QUOTES the three sentences it prevents, and banning the words would
  // force that explanation out of the one message that has to carry it.
  assert.doesNotMatch(out, /^ {2}[✗◐✓·] CCH-D/m, 'no register entry may be rendered at all');
  assert.doesNotMatch(out, /^CLAUSE \(b\)/m, 'the clause-(b) section is not reached, let alone reported');
  assert.doesNotMatch(out, /VERDICT: NO SEAL/, 'an infra fault is never a verdict');
});

test('wave 27: a git-archive root on the LIVE path refuses instead of inventing six findings', () => {
  const root = archiveShapedRoot();
  // `--ladder-only` is a LIVE path (no --ledger) and makes no network call, so this is
  // the honest hermetic reproduction of the run that corrupted two waves.
  const { status, out } = run(['--ladder-only', '--repo', root]);
  assert.equal(status, INFRA);
  assert.match(out, /is not the top level of a git work tree/);
  assert.match(token(out), /code=REPO-NOT-A-GIT-WORK-TREE/);
  // Counted over RENDERED ladder rows, not over vocabulary: the refusal quotes the
  // sentence it prevents, and that explanation must stay in the message.
  assert.equal(out.split('\n').filter((l) => / is not an ancestor of origin\/main$/.test(l)).length, 0,
    'an ancestry claim is about the PRODUCT and may not be derived from a fact about the DIRECTORY');
  assert.doesNotMatch(out, /^ {2}[✗◐✓·] CCH-D/m, 'no register entry may be rendered at all');
  assert.doesNotMatch(out, /LADDER-ONLY/, 'no reading may be printed off a read that never happened');

  // MUTATION CONTROL — remove ONLY the root git leg and the identical run reaches the
  // ladder over a directory with no `.git` at all.
  //
  // REWRITTEN IN WAVE 29, AND THE COUNT IS NOT RELAXED. Through wave 28 this control
  // asserted SIX verbatim `is not an ancestor of origin/main` lines, because that is
  // exactly what the undiscriminated ancestry leg printed for a directory git could not
  // read. Wave 29 taught the leg to tell rc 1 (an answer about the PRODUCT) from rc 128 /
  // missing ref / missing object / truncated walk (an answer about the ENVIRONMENT), so
  // the same run now answers rc 128 at the REF probe and prints six HISTORY-UNAVAILABLE
  // sentences instead. The assertion therefore moves to the NEW sentence AT THE SAME
  // CARDINALITY. Relaxing it to `>= 0`, dropping it, or deleting this test would silently
  // restore the defect the whole slice exists to remove: today NONE of the five
  // `ladderOnlyRun` assertions read `b-clean` or counted anything, which is why
  // origin/main scored 65/65 in a pristine depth-1 clone while printing six false
  // ancestry sentences. A selector that cannot reach the defect is green by construction
  // even with a cruel fixture.
  const unguarded = mutatedRun(
    (src) => replaceUnique(src, 'if (!top || realpathSync(top) !== realpathSync(REPO))', 'if (false)'),
    ['--ladder-only', '--repo', root]);
  assert.equal(unguarded.status, SEAL, 'the READ path exits 0 even with an unreadable history — charter D335');
  const invented = unguarded.out.split('\n').filter((l) => / is not an ancestor of origin\/main$/.test(l));
  assert.equal(invented.length, 0,
    `not one ancestry claim may be derived from a directory git cannot read, got ${invented.length}`);
  const unreadable = unguarded.out.split('\n').filter((l) => /^ {8}HISTORY-UNAVAILABLE: commit \S+ — /.test(l));
  assert.equal(unreadable.length, 6,
    `every registered defect must be reported UNREADABLE — not unlanded — when the DIRECTORY has no .git, got ${unreadable.length}`);
  for (const l of unreadable)
    assert.match(l, /MISSING-REF\b.*\[ref: origin\/main DOES NOT RESOLVE \(rev-parse --verify rc \d+\) \| object: ABSENT \(cat-file -e rc \d+\) \| walk: unknown \(.*\) \| ancestry: NOT RUN/,
      `each sentence names all four probes and which one answered: ${l}`);
  assert.match(token(unguarded.out), /LADDER-ONLY/);
  assert.match(token(unguarded.out), / b-clean=0\/6 b-unavailable=6\/6 /,
    'and the token carries the condition in LETTERS — the count is machine-readable, not buried in prose');
});

test('wave 27: the root guard reads a LINKED WORKTREE, where `.git` is a FILE, not a directory', () => {
  const dotGit = statSync(join(REPO, '.git'));
  const { status, out } = ladderOnlyRun();
  assert.equal(status, SEAL, `the live path must resolve a real checkout, worktree or not: ${token(out)}`);
  assert.match(token(out), /head=[0-9a-f]{7,}/, 'leg 2 resolved a HEAD, so the work-tree read succeeded');
  assert.doesNotMatch(out, /is not the top level of a git work tree/);

  // THE TRAP, PINNED IN CODE RATHER THAN IN A SENTENCE. The obvious root check is
  // `statSync('.git').isDirectory()`; in a LINKED WORKTREE `.git` is a ~75-byte FILE
  // pointing at the real gitdir, so that shape refuses every worktree — and this epic
  // runs nearly all of its proofs from worktrees, which would have made the fix the
  // next instrument manufacturing false findings. The guard must ask GIT, never the
  // filesystem, and this file may not contain the refuted shape.
  const code = readFileSync(PREDICATE, 'utf8').split('\n').filter((l) => !/^\s*\/\//.test(l)).join('\n');
  assert.doesNotMatch(code, /isDirectory\(\)/,
    'no root check may stat `.git` — `.git` is a FILE in every linked worktree');
  assert.match(code, /'rev-parse', '--show-toplevel'/,
    'the work-tree read goes through git itself, which is what makes a worktree readable');
  if (dotGit.isFile())
    assert.ok(dotGit.size > 0,
      `this run IS from a linked worktree (.git is a ${dotGit.size}-byte file) and the guard read it fine`);
});

// ── CLAUSE (a) FAILS OPEN OVER AN EMPTY ROSTER ──────────────────────────────
// The live shape, measured before the fix: `--epic cloud-console-hardening-epicc` (one
// doubled letter) exited 0 with `VERDICT: SEAL a=PASS b=PASS c=PASS orphans=0
// … mode=live`, no stub and no waiver, and printed "Sealed 0 children of
// cloud-console-hardening-epicc". Reproduced here WITHOUT the network by standing an
// empty array in for the live roster fetch — the same population that typo produced.
const emptyLiveRoster = (src) => {
  const out = replaceUnique(src, 'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : fetchRoster;', 'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : ((id) => (id === EPIC ? [] : []));');
  assert.notEqual(out, src, 'the empty-live-roster mutation must actually apply');
  return out;
};

test('wave 27: a LIVE run over an EMPTY roster REFUSES instead of sealing over nobody', () => {
  const refused = mutatedRun(emptyLiveRoster, ['--repo', REPO, '--successor', 'TERMINAL']);
  assert.equal(refused.status, REFUSED, 'a roster of nobody must not exit 0');
  assert.match(token(refused.out), /REFUSED reason=EMPTY-ROSTER a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED/);
  assert.match(refused.out, /the live roster of \S+ is EMPTY/);
  assert.match(refused.out, /orphans=0 is arithmetic, not evidence/);
  assert.match(refused.out, /after the roster read, before any clause was evaluated/,
    'the refusal must say it was reached AFTER reading the roster — it is a post-condition read, not a flag');
  assert.doesNotMatch(refused.out, /VERDICT: SEAL$/m);
  assert.doesNotMatch(refused.out, /Sealed 0 children of/, 'the fabrication sentence must be unreachable');

  // MUTATION CONTROL — remove ONLY the floor and the identical run seals over zero
  // children, prints its own fabrication, and reports a=PASS. (The gate fetch is stubbed
  // so the control stays hermetic; if any of the three mutations failed to apply the
  // assertions below red rather than passing vacuously.)
  // `String.prototype.replace` on an anchor that no longer exists is a SILENT no-op, and
  // `mutatedRun`'s own guard only proves that SOMETHING changed — the roster mutation
  // alone would satisfy it. Each anchor is therefore asserted present before it is used.
  const mustReplace = (src, from, to) => {
    assert.ok(src.includes(from), `mutation anchor has drifted out of the predicate: ${from}`);
    return replaceUnique(src, from, to);
  };
  const sealed = mutatedRun(
    (src) => mustReplace(
      mustReplace(emptyLiveRoster(src),
        'if (!fixture && direct.length === 0)', 'if (false && direct.length === 0)'),
      'const fetchById = (id) => {',
      'const fetchById = (id) => ({ _id: id, lifecycle_status: \'open\', parent_id: \'stub\' });\nconst _unused_real_fetchById = (id) => {'),
    ['--repo', REPO, '--successor', 'TERMINAL']);

  // THIS CONTROL ASSERTS CLAUSE (a) ONLY — NEVER THE OVERALL EXIT CODE. The exit code
  // is the CONJUNCTION of (a), (b) and (c), and clause (b) reads git three ways per
  // registered defect (`merge-base --is-ancestor`, `git show --name-only`, `git show`).
  // `console-harness.yml:239-248` says in its own words that a shallow checkout would
  // make the predicate "manufacture a false NO SEAL out of a shallow clone" and that
  // "the test file is hermetic instead" — so binding a clause-(a) control to the exit
  // code made it hostage to a clause it does not test, and it red in CI (`NO-SEAL
  // a=PASS b=FAIL c=PASS`) for an environment fact, not a defect. The floor this test
  // exists to pin is clause (a)'s, so the token's clause-(a) letters are what we read.
  // The fabrication sentences (`VERDICT: SEAL`, `Sealed 0 children of`) are pushed
  // INSIDE `if (ok)` in seal-predicate.mjs (grep -n "L.push('VERDICT: SEAL')"
  // seal-predicate.mjs) — structurally unreachable in ANY
  // environment where clause (b) fails — so they moved to the fixture-mode sibling
  // below rather than being deleted.
  const sealedToken = token(sealed.out);
  assert.match(sealedToken, /\ba=PASS\b/,
    `removing the floor makes clause (a) pass over a roster of nobody: ${sealedToken}`);
  assert.match(sealedToken, /\borphans=0\b/, 'and the arithmetic reads clean over zero rows');
  assert.match(sealedToken, /\bmode=live\b/, 'this is the LIVE path, not a ledger fixture');
  assert.match(sealedToken, /\broster=0\b/, 'over a population of nobody');
  assert.doesNotMatch(sealedToken, /REFUSED reason=EMPTY-ROSTER/,
    'the floor mutation must actually remove the floor — otherwise this control passes vacuously');
  assert.doesNotMatch(sealed.out, /the live roster of \S+ is EMPTY/,
    'the refusal sentence must be gone with the floor it belongs to');

  // …and bucket (c) demonstrably cannot stop it: the three gates resolve for an epic
  // whose roster is empty, and the run says so in its own letters. Bucket (c) is pushed
  // in seal-predicate.mjs's bucket-(c) report loop (grep -n 'in-epic-roster='
  // seal-predicate.mjs), BEFORE `ok` is computed (grep -n 'const ok = aPass'
  // seal-predicate.mjs), so this line is
  // printed on the NO-SEAL branch too and needs no git history to be reachable.
  assert.match(sealed.out, /in-epic-roster=false/,
    'the gates are fetched by hardcoded id INDEPENDENTLY of --epic, which is why clause (c) is no backstop');

  // AFTER-NOTE FOR cch-w28-s2 (clause-(b) HISTORY-UNAVAILABLE discrimination): when the
  // predicate learns to tell "this commit is not an ancestor" from "this checkout has no
  // history to ask", that condition MUST surface as a LETTER in the verdict token at
  // exit 1 (e.g. `b=HISTORY-UNAVAILABLE`) and NEVER as a process-level exit-2
  // INFRA-FAULT — an INFRA-FAULT prints `a=UNKNOWN b=UNKNOWN c=UNKNOWN` and would red
  // every clause-(a) assertion installed above.
});

// THE FABRICATION SENTENCES, RELOCATED — reachable WITHOUT git history.
// `Sealed 0 children of …` is the sentence the empty-roster floor exists to prevent, so
// it must stay pinned somewhere a depth-1 CI clone can reach. The floor is live-only
// (`if (!fixture && direct.length === 0)` — the floor is on the DIRECT level, so an
// epic whose direct roster is empty is refused whatever hangs below), so a fixture with an EMPTY
// `children` array walks straight into it — and the fixture path stands `landed` in for
// ancestry, so clause (b) never touches git at all. The one thing this demonstration
// does NOT carry, relative to the live control above, is `mode=live`: it proves the
// sentence exists and what it says, not that a live run can print it. The live control
// above is what pins the live path.
test('wave 28: the fabrication sentence is reachable over an empty FIXTURE roster', () => {
  const { status, out } = fixtureRun('terminal-empty-roster.json');
  assert.equal(status, SEAL, `an empty fixture roster is not stopped by the live-only floor: ${token(out)}`);
  assert.match(out, /^VERDICT: SEAL$/m);
  assert.match(out, /Sealed 0 children of cloud-console-hardening-epic: 0 evidence-closed, 0 forwarded by name/,
    'this is the fabrication the empty-roster floor exists to prevent on the live path');
  // ANCHORED at the token's head. The predecessor of this assertion read
  // `/SEAL a=PASS .*orphans=0 .*mode=live/`, which matches the SUBSTRING inside
  // `NO-SEAL a=PASS` and therefore discriminated SEAL from NO-SEAL not at all.
  assert.match(token(out), /^VERDICT-TOKEN: SEAL-PREDICATE SEAL a=PASS b=PASS c=PASS orphans=0 /,
    'a NO-SEAL token can never satisfy this — the verdict word is pinned at a fixed offset');
  assert.match(token(out), /\broster=0\b.*\bmode=fixture\b|\bmode=fixture\b.*\broster=0\b/,
    'and the token names both the population it counted and the fact that it read a ledger fixture');
});

// ── EVERY VERDICT LINE NAMES ITS POPULATION ─────────────────────────────────
// `orphans=0` is a ratio with an unstated denominator: it reads identically over a
// 123-row roster with every row forwarded and over a roster of nobody. And this
// predicate is PROVEN checkout-sensitive — the same command printed b=FAIL from a stale
// primary checkout and b=PASS from a clean worktree — so a seal run that does not name
// its tree is unquotable.
test('wave 27: the verdict token names the roster it counted and the tree it read', () => {
  // The LIVE verdict path, reached hermetically through the control mutation above.
  // ASSERTED PRESENT BEFORE REPLACED. A bare `.replace` on a drifted anchor is a SILENT
  // no-op, and this chain's own `assert.notEqual(out, src)` is satisfied by the roster
  // mutation alone — measured at wave 26, when the floor's anchor moved from `children`
  // to `direct` and this test redded on a token it could not explain.
  const must26 = (src, from, to) => { assert.ok(src.includes(from), `anchor drifted: ${from}`); return replaceUnique(src, from, to); };
  const live = mutatedRun(
    (src) => must26(
      must26(emptyLiveRoster(src),
        'if (!fixture && direct.length === 0)', 'if (false && direct.length === 0)'),
      'const fetchById = (id) => {',
      'const fetchById = (id) => ({ _id: id, lifecycle_status: \'open\', parent_id: \'stub\' });\nconst _unused_real_fetchById = (id) => {'),
    ['--repo', REPO, '--successor', 'TERMINAL']);
  assert.match(token(live.out), /roster=0 repo=\S+ head=[0-9a-f]{7,}/,
    'a live verdict states its population AND the tree it was taken from');

  // The FIXTURE path states the population too, and is honest that it read no tree:
  // `head=NOT-READ`, because the fixture path stands `landed` in for ancestry and
  // therefore never resolves a work tree at all.
  const { out } = fixtureRun('sealable.json');
  assert.match(token(out), /mode=fixture stubbed=2 waived=0 roster=3 repo=\S+ head=NOT-READ/);

  // A --ladder-only reading names its tree as well — it always did name `repo=`, and
  // now names the sha too, so two readings from two checkouts are distinguishable.
  assert.match(token(ladderOnlyRun().out), /mode=live repo=\S+ head=[0-9a-f]{7,}/);
});

// ═══ WAVE 29 — "I COULD NOT LOOK" IS NOT "THE THING IS BROKEN" ══════════════
//
// Wave 27 fixed that conflation at the ROOT — a `git archive` extraction is refused
// before any clause runs — and left it standing at the OBJECT. A pristine
// `git clone --depth 1 --branch main` of this repository is a REAL checkout of a REAL
// repository: `.github/workflows/cloud.yml` is there, `rev-parse --show-toplevel`
// answers, and `origin/main` RESOLVES. Only the HISTORY is absent. origin/main scored
// 65/65 in exactly that clone while printing six verbatim `is not an ancestor of
// origin/main` sentences, because not one of the five `ladderOnlyRun` assertions above
// read `b-clean` or counted a single line: A SELECTOR THAT CANNOT REACH THE DEFECT IS
// GREEN BY CONSTRUCTION EVEN WITH A CRUEL FIXTURE.
//
// Every case below drives REAL GIT — `git init` in a temp dir, never a stub — because
// the four probes ARE git's exit codes and a stub would pin this file's idea of them.
// Nothing here reaches the network and nothing writes inside the repo.

// A synthetic tree that is BOTH a readable repo root (the wave-27 leg) and a real git
// work tree, so the clause-(b) history probes are the only thing under test.
//   originMain:false  — the `pull_request` shape: only refs/remotes/pull/N/merge was ever
//                       fetched, so `rev-parse --verify --quiet origin/main` answers rc 1,
//                       the SAME code as an honest "no".
// Returns { root, base, side } — `base` IS an ancestor of origin/main, `side` is present
// and genuinely is NOT.
function synthGitRepo({ originMain = true } = {}) {
  const root = synthRepo({});
  const g = (...args) => {
    const r = spawnSync('git', ['-C', root, ...args], { encoding: 'utf8' });
    assert.equal(r.status, 0, `git ${args[0]} failed in the synthetic repo: ${r.stderr}`);
    return (r.stdout || '').trim();
  };
  g('init', '-q');
  g('symbolic-ref', 'HEAD', 'refs/heads/main');
  g('config', 'user.email', 'seal-predicate@test.invalid');
  g('config', 'user.name', 'seal predicate test');
  g('config', 'commit.gpgsign', 'false');
  // The two rung-1 guards, stood in for the same way `synthRepo` stands in for the
  // measured_by paths — and DERIVED from the register rather than quoted, so a renamed
  // guard or a reworded guardExpect cannot leave this rig silently asserting the wrong
  // thing. Without them both rung-1 entries carry a real `guard … is NOT COMMITTED`
  // PROBLEM, b reads FAIL, and a test about UNREADABLE HISTORY would be measuring an
  // absent file instead.
  const src = readFileSync(PREDICATE, 'utf8');
  for (const m of src.matchAll(/guard: '([^']+)',\n\s*guardExpect: '([^']+)'/g)) {
    mkdirSync(join(root, dirname(m[1])), { recursive: true });
    writeFileSync(join(root, m[1]), `console.log(${JSON.stringify(m[2])});\n`);
  }
  g('add', '-A');
  g('commit', '-qm', 'base');
  const base = g('rev-parse', 'HEAD');
  if (originMain) g('update-ref', 'refs/remotes/origin/main', base);
  // A commit that EXISTS in this store and is NOT reachable from origin/main. It is made
  // on a detached head so `main` (and therefore origin/main) never moves onto it.
  g('checkout', '-q', '--detach', base);
  writeFileSync(join(root, 'side.txt'), 'off main\n');
  g('add', '-A');
  g('commit', '-qm', 'side');
  const side = g('rev-parse', 'HEAD');
  g('checkout', '-q', 'main');
  return { root, base, side };
}

const REGISTERED_SHAS = ['481d6f231', '8fd00b6afb1eca55d3c991f7921ed6ec2b7d77b4',
  'd157d098c78bc6604d00d84e22d038bdb176ef58', '26acc7a91be0f0352efdb3e89b2017accb786367',
  '58862f621'];
// Retarget register entries onto shas that exist in a SYNTHETIC repo. Every anchor is
// asserted present first, because a rewrite that silently matched nothing is exactly how
// a mutation control passes vacuously.
const retarget = (src, map) => {
  let out = src;
  for (const [from, to] of map) {
    assert.ok(out.includes(`commit: '${from}'`), `register anchor has drifted: ${from}`);
    out = out.split(`commit: '${from}'`).join(`commit: '${to}'`);
  }
  return out;
};
const unavailableLines = (out) =>
  out.split('\n').filter((l) => /^ {8}HISTORY-UNAVAILABLE: commit \S+ — /.test(l));
const ancestryLines = (out) =>
  out.split('\n').filter((l) => / is not an ancestor of origin\/main$/.test(l));

test('wave 29 SELECTOR: a ladder-only reading is CHECKED for unreadable history, not just for rungs', () => {
  // THE CLAUSE-5 DEFENCE, and it is why origin/main scored 65/65 in a depth-1 clone.
  // This assertion reaches `b-unavailable` AND counts the sentences behind it, so the
  // token and the prose cannot disagree. It is written to hold in EITHER shape — 0/6 in
  // a checkout with whole history, 6/6 in a depth-1 CI clone — because pinning a value
  // would red the whole suite in exactly the environment `console-unit` runs in.
  const { status, out } = ladderOnlyRun();
  assert.equal(status, SEAL, `the READ path exits 0 in every environment (charter D335): ${token(out)}`);
  const m = token(out).match(/ b-clean=(\d+)\/(\d+) b-unavailable=(\d+)\/(\d+) a=NOT-READ/);
  assert.ok(m, `the token must carry b-unavailable immediately after b-clean: ${token(out)}`);
  const [, clean, total, unread, total2] = m.map(Number);
  assert.equal(total2, total, 'both b-fields count the same register');
  assert.equal(total, 6, 'over the six registered defects');
  assert.equal(unavailableLines(out).length, unread,
    'the counted per-entry sentences must EQUAL the number in the token — prose and letters cannot disagree');
  assert.ok(clean + unread <= total, 'an entry read as unavailable is never also counted clean');
  // …and an unreadable entry is never rendered as an ancestry claim about the product.
  if (unread > 0) assert.equal(ancestryLines(out).length, 0);
});

test('wave 29 PROBE 2 (MISSING-OBJECT): a real git repo without the history says so, and exits 0 on the READ path', () => {
  // The `actions/checkout@v4` PUSH shape, reproduced with real git: origin/main RESOLVES
  // (wave 27's corollary was half wrong about this — only the OBJECTS are missing) and
  // every registered sha is absent from the store.
  const { root } = synthGitRepo({});
  const { status, out } = run(['--ladder-only', '--repo', root]);
  assert.equal(status, SEAL, `exit-1-on-read is REFUSED (charter D335): ${token(out)}`);
  assert.equal(ancestryLines(out).length, 0,
    'not one ancestry claim may be derived from a store that does not hold the commit');
  assert.equal(unavailableLines(out).length, 6);
  for (const l of unavailableLines(out))
    assert.match(l, /MISSING-OBJECT\b.*\[ref: origin\/main resolves to [0-9a-f]{7,} \| object: ABSENT \(cat-file -e rc \d+\)/,
      `the sentence names the ref as RESOLVING and the object as absent — the two are different probes: ${l}`);
  assert.match(token(out), / b-clean=0\/6 b-unavailable=6\/6 /);
  // Asserted on the TOKEN, never on vocabulary: the reading's own prose explains that its
  // only non-zero exit is an INFRA FAULT, and banning the words would force that
  // explanation out of the one place that has to carry it.
  assert.doesNotMatch(token(out), /INFRA-FAULT/, 'a per-defect condition is never a process-level fault');
});

test('wave 29 PROBE 1 (MISSING-REF): the pull_request shape has no origin/main, and rc 1 there is not an answer', () => {
  // `rev-parse --verify --quiet origin/main` answers rc 1 — the SAME code an honest "no"
  // uses everywhere else in git. Keying on the code alone is how this leg stayed broken.
  const { root } = synthGitRepo({ originMain: false });
  const { status, out } = run(['--ladder-only', '--repo', root]);
  assert.equal(status, SEAL);
  assert.equal(ancestryLines(out).length, 0);
  assert.equal(unavailableLines(out).length, 6);
  for (const l of unavailableLines(out))
    assert.match(l, /MISSING-REF\b.*\[ref: origin\/main DOES NOT RESOLVE \(rev-parse --verify rc \d+\)/, l);
  assert.match(token(out), / b-unavailable=6\/6 /);
});

test('wave 29 ANTI-VACUITY: a sha that is PRESENT and genuinely NOT an ancestor still gets ONE honest sentence', () => {
  // THE FIX MUST NOT SWALLOW THE TRUE ANSWER. Five entries are retargeted onto a commit
  // that IS an ancestor of origin/main and one onto a commit that is present and is NOT.
  // All four probes are clean for that one, so its rc 1 is a claim about the PRODUCT —
  // and it must still be made, exactly once, with zero HISTORY-UNAVAILABLE lines anywhere.
  const { root, base, side } = synthGitRepo({});
  const map = REGISTERED_SHAS.map((s) => [s, s === '58862f621' ? side : base]);
  const { status, out } = mutatedRun((src) => retarget(src, map), ['--ladder-only', '--repo', root]);
  assert.equal(status, SEAL, `the READ path still exits 0: ${token(out)}`);
  assert.equal(unavailableLines(out).length, 0,
    'a store that HOLDS the commit and CAN walk to origin/main has nothing unavailable about it');
  assert.equal(ancestryLines(out).length, 1,
    'exactly one honest product sentence, for the one entry whose commit really is off main');
  assert.match(out, new RegExp(`commit ${side} is not an ancestor of origin/main`));
  assert.match(token(out), / b-unavailable=0\/6 /);
});

test('wave 29 THE VERDICT PATH: HISTORY-UNAVAILABLE is a LETTER at exit 1, never an exit-2 INFRA-FAULT', () => {
  // CHARTER D335, and cch-w28-s1's clause-(a) tripwire is armed on it: an INFRA-FAULT
  // prints `a=UNKNOWN b=UNKNOWN c=UNKNOWN` at rc 2 and throws away two clause readings
  // that were perfectly available. The degrade is PER-DEFECT: b carries its own letter,
  // (a) and (c) are still evaluated and still printed, and the exit code is 1.
  const { root } = synthGitRepo({});
  const must = (s, from, to) => { assert.ok(s.includes(from), `anchor drifted: ${from}`); return replaceUnique(s, from, to); };
  const mut = (src) => must(
    must(src, 'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : fetchRoster;',
      'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : ((id) => (id === EPIC ? [{ _id: "x", lifecycle_status: "done" }] : []));'),
    'const fetchById = (id) => {',
    'const fetchById = (id) => ({ _id: id, lifecycle_status: \'open\', parent_id: \'stub\' });\nconst _unused_real_fetchById = (id) => {');
  const { status, out } = mutatedRun(mut, ['--repo', root, '--successor', 'TERMINAL']);
  assert.equal(status, NO_SEAL, `a per-defect unreadable history costs exit 1, not exit 2: ${token(out)}`);
  assert.match(token(out), /SEAL-PREDICATE NO-SEAL a=PASS b=HISTORY-UNAVAILABLE c=PASS /,
    'b carries its OWN letter while (a) and (c) carry REAL letters — the degrade is per-defect');
  assert.doesNotMatch(token(out), /INFRA-FAULT/);
  assert.doesNotMatch(token(out), /a=UNKNOWN/, 'exactly the shape cch-w28-s1 is armed to red');
  assert.match(token(out), / b-unavailable=6\/6$/,
    'the count is appended AFTER head=, so the clause letters keep their existing run');
  assert.match(out, /could NOT BE READ from this checkout \(clause b, HISTORY-UNAVAILABLE\)/);
  assert.match(out, /THIS IS NOT A DEFECT CLAIM/);
  assert.match(out, /git fetch --unshallow/, 'and the reader is told how to get an answer');
  assert.match(out, /^BUCKET \(c\) permanent human gates$/m, 'bucket (c) was still evaluated and printed');
});

test('wave 29: a checkout with WHOLE history is BYTE-IDENTICAL to the undiscriminated run', () => {
  // The discrimination must cost NOTHING where there is nothing to discriminate. Both
  // arms run the same live verdict path over the same tree; the only difference is the
  // ancestry leg. `b-unavailable=` is appended ONLY when non-zero for exactly this
  // reason — a new field on every green would make every previously-quoted token
  // unmatchable for a condition that did not occur.
  const roster = (src) => replaceUnique(src, 'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : fetchRoster;',
    'const rosterSource = fixture ? (id) => subtreeOf(fixture, id, EPIC, seedChildren) : ((id) => (id === EPIC ? [{ _id: "x", lifecycle_status: "done" }] : []));');
  const stubGate = (src) => replaceUnique(src, 'const fetchById = (id) => {',
    'const fetchById = (id) => ({ _id: id, lifecycle_status: \'open\', parent_id: \'stub\' });\nconst _unused_real_fetchById = (id) => {');
  const now = mutatedRun((s) => stubGate(roster(s)), ['--repo', REPO, '--successor', 'TERMINAL']);
  // The undiscriminated ancestry leg, restored verbatim on top of everything else.
  const before = mutatedRun((s) => {
    const patched = stubGate(roster(s));
    const restored = patched.replace(
      /  const probe = historyProbe\(commit\);\n[\s\S]*?if \(probe\.verdict === 'not-ancestor'\)[^\n]*\n/,
      "  try { execFileSync('git', ['-C', REPO, 'merge-base', '--is-ancestor', commit, 'origin/main'], { stdio: 'ignore' }); }\n"
      + "  catch { problems.push(`commit ${commit} is not an ancestor of origin/main`); return null; }\n");
    assert.notEqual(restored, patched, 'the un-discrimination must actually apply');
    return restored;
  }, ['--repo', REPO, '--successor', 'TERMINAL']);
  // In a checkout WITHOUT whole history the two arms are honest in different ways and the
  // comparison is meaningless — skip rather than pin CI to a shape it does not have.
  if (/b-unavailable=/.test(token(now.out))) return;
  assert.equal(now.status, before.status, 'same exit code');
  assert.equal(token(now.out), token(before.out),
    'over a whole history the discrimination changes not one byte of the verdict token');
  assert.match(token(now.out), /\bb=PASS\b/);
});

// ── THE THREE CLAUSE-(a)/(c) DEFECTS IN THE SAME FILE, WITHIN ~15 LINES ─────
// Same disease as the ancestry leg: a population this program could not read, reported as
// one it read and found clean.

// A canned PAGING ledger, so these stay hermetic. `q` is the single HTTP site, so
// standing pages in for it drives the whole roster walk. The real `q` body is left intact
// behind a dead name rather than deleted: a mutation that has to delete a whole function
// body is a mutation that drifts the day the body changes shape.
//
// It behaves like the endpoint MEASURED on 2026-08-09 (wave 64): `offset` moves the
// window, `count=true` adds `result.total`, `order=_createdAt:asc` is honoured. Every one
// of those is a switch, so a test can make the server misbehave in exactly ONE way at a
// time and watch which arm fires. `rows: Infinity` is a ledger that never runs out —
// the shape a walk must be able to give up on rather than loop over forever.
//
// `fetchById` reaches the same `q`, so the stub answers `filter[_id]` on its OWN branch
// rather than letting a by-id lookup fall through the roster generator and come back with
// `row-0` — a stub that answers a question it was not asked is the very defect these
// tests exist to pin. `byId` picks HOW it answers, and the default is `absent` (no such
// row), which is what the roster arms below want: these tests run `--successor TERMINAL`
// (which consults no successor) and read clause (a)'s OWN letters, never the exit code,
// exactly as the wave-29 control did.
//   absent      the id is not in the ledger — a real answer, and `null`
//   honest      one row, and it IS the row asked for
//   wrong-row   ONE row, and it is a stranger — the shape only the identity arm can catch
//   unfiltered  a FULL page of strangers, `total` the whole task table — a dropped
//               `filter[]` wrapper, measured live on 2026-08-22
const cannedLedger = (o) => 'function q(params) {\n'
  + '  const p = new Map(params);\n'
  + '  const BY_ID = ' + JSON.stringify(o.byId || 'absent') + ';\n'
  + '  if (p.has("filter[_id]")) {\n'
  + '    const want = p.get("filter[_id]"), n = Number(p.get("limit") || 0);\n'
  + '    const row = (i) => ({ _id: i, _type: "task", status: "published", lifecycle_status: "open", parent_id: null, _createdAt: "2026-01-01T00:00:00.000000000Z" });\n'
  + '    if (BY_ID === "honest") return { result: { documents: [row(want)], count: 1, offset: 0, limit: n, total: 1 } };\n'
  + '    if (BY_ID === "wrong-row") return { result: { documents: [row("cch-w39-s4-a-stranger")], count: 1, offset: 0, limit: n, total: 1 } };\n'
  + '    if (BY_ID === "unfiltered") {\n'
  + '      const d = []; for (let i = 0; i < Math.max(n, 1); i += 1) d.push(row("cch-w39-s4-a-stranger-" + i));\n'
  + '      return { result: { documents: d, count: d.length, offset: 0, limit: n, total: 6994 } };\n'
  + '    }\n'
  + '    return { result: { documents: [], count: 0, offset: 0, limit: n, total: 0 } };\n'
  + '  }\n'
  // THE CANNED LEDGER IS A TREE, AND IT HAS EXACTLY ONE PARENT. Wave 26 made clause (a)
  // TRANSITIVE, so `fetchRoster` is now called once per NODE, not once per run. A stub
  // that ignores `filter[parent_id]` and serves `row-0…row-N` to every question makes
  // `row-0` its own child's parent, and the walk answers `code=ROSTER-CYCLE` — measured,
  // 15 of these tests at once. The generator's rows already declare
  // `parent_id: "cloud-console-hardening-epic"`, so serving them under any OTHER parent
  // was always a stub answering a question it was not asked; it simply had no reader
  // until the walk could descend. Every canned row is therefore a LEAF.
  // `grand: { "<row id>": n }` gives that canned row n LEAF children of its own, so the
  // walk has a second level to prune into (task-0217190472c7aad7). Paged like the epic.
  + '  if (p.get("filter[parent_id]") !== "cloud-console-hardening-epic") {\n'
  + '    const G = ' + JSON.stringify(o.grand || {}) + ', par = p.get("filter[parent_id]"), gn = G[par] || 0;\n'
  + '    const goff = Number(p.get("offset") || 0), glim = Number(p.get("limit") || 0), gd = [];\n'
  + '    for (let i = goff; i < Math.min(goff + glim, gn); i += 1)\n'
  + '      gd.push({ _id: par + "-" + i, _createdAt: "2026-02-01T00:00:00." + String(i).padStart(9, "0") + "Z", lifecycle_status: "done", parent_id: par });\n'
  + '    return { result: { documents: gd, count: gd.length, offset: goff, limit: glim, total: gn } };\n'
  + '  }\n'
  + '  const ROWS = ' + (o.rows === Infinity ? 'Infinity' : String(o.rows))
  + ', TOTAL = ' + (o.total === undefined || o.total === null ? 'null' : String(o.total))
  + ', DESC = ' + Boolean(o.descending)
  + ', OFFSET_HONOURED = ' + (o.offsetHonoured !== false) + ';\n'
  + '  const off = OFFSET_HONOURED ? Number(p.get("offset") || 0) : 0;\n'
  + '  const lim = Number(p.get("limit") || 0);\n'
  + '  const stamp = (i) => "2026-01-01T00:00:00." + String(DESC ? 999999999 - i : i).padStart(9, "0") + "Z";\n'
  + '  const docs = [];\n'
  + '  for (let i = off; i < Math.min(off + lim, ROWS); i += 1)\n'
  + '    docs.push({ _id: "row-" + i, _createdAt: stamp(i), lifecycle_status: "done", parent_id: ' + JSON.stringify(o.rowParent || 'cloud-console-hardening-epic') + ' });\n'
  + '  const result = { documents: docs, count: docs.length, offset: off, limit: lim };\n'
  + '  if (TOTAL !== null) result.total = TOTAL;\n'
  + '  return { result };\n'
  + '}\n'
  + 'function _unused_real_q(params) {';

// THE CROSS-CHECK READ, CANNED — and canning it is not optional. `fetchRoster` now asks a
// SECOND endpoint (`/v1/tasks/:id`) for the ledger's own `child_count`, because
// `/v1/data/query` answers published-only and a draft child is unreachable through it.
// This file is HERMETIC by contract (see the header: a sentinel `curl` shim proved at
// wave 6 that no test reaches the network), so a stub for `q` alone would have let the
// new read escape to the live ledger — which is exactly what it did the first time this
// was written, reddening 8 tests that had nothing to do with drafts.
//
// The default `child_count` is the canned roster's OWN size, so every pre-existing test
// describes a parent with NO draft children and the new refusal stays silent in all of
// them. `childCount:` overrides it to open a gap on purpose.
const cannedTasks = (o) => {
  const rows = o.rows === Infinity ? 0 : Number(o.rows || 0);
  const served = o.total === undefined || o.total === null ? rows : Number(o.total);
  const n = o.childCount === undefined ? served : Number(o.childCount);
  // LEAVES HAVE NO CHILDREN HERE EITHER. The transitive walk cross-checks EVERY node it
  // visits, and a canned `child_count` of N for a leaf whose published roster is empty is
  // a gap — `ROSTER-DRAFT-BLIND` on a parent the test never meant to describe. The count
  // belongs to the one parent the canned roster actually serves.
  return 'function qTasks(id) {\n'
    // `grand` parents answer their own count; with no `grand` the line is byte-for-byte
    // the one the wave-66 arms anchor on.
    + '  const G = ' + JSON.stringify(o.grand || {}) + ';\n'
    + '  return { doc: { child_count: id === "cloud-console-hardening-epic" ? ' + n + ' : ' + (o.grand ? '(G[id] || 0)' : '0') + ' } };\n'
    + '}\n'
    + 'function _unused_real_qTasks(id) {';
};

// THE CHILD-COUNT LIST, CANNED (task-0217190472c7aad7). The pruned walk reads
// `/v1/tasks?parent_id=<id>&view=brief` once per parent it descends, and this file is
// hermetic, so that read is canned beside `q` and `qTasks` — `withLedger` stubs all three
// or the must() anchor reds. It answers the same tree the canned `q` serves: the epic's
// `row-N` rows, each with child_count `grand[id]` or 0, and each `grand` parent's own
// leaves. `list:` makes it misbehave in ONE way at a time:
//   honest      (default) the list the ledger would serve
//   unfiltered  every row names a stranger as its parent — a dropped `parent_id`
//   no-count    no row carries a child_count — nothing may be called a leaf
//   stuck       the answered window is not the one asked for
const cannedTaskList = (o) => 'function qTaskList(parentId, offset) {\n'
  + '  const G = ' + JSON.stringify(o.grand || {}) + ', MODE = ' + JSON.stringify(o.list || 'honest') + ';\n'
  + '  const N = ' + (o.rows === Infinity ? '0' : String(Number(o.rows || 0))) + ';\n'
  + '  const ids = [];\n'
  + '  if (parentId === "cloud-console-hardening-epic") for (let i = 0; i < N; i += 1) ids.push("row-" + i);\n'
  + '  else for (let i = 0; i < (G[parentId] || 0); i += 1) ids.push(parentId + "-" + i);\n'
  + '  const docs = ids.map((id) => {\n'
  + '    const d = { doc_id: id, parent_id: MODE === "unfiltered" ? "cch-a-stranger-parent" : parentId, lifecycle_status: "done" };\n'
  + '    if (MODE !== "no-count") d.child_count = G[id] || 0;\n'
  + '    return d;\n'
  + '  });\n'
  + '  return { ok: true, docs, page: { offset: MODE === "stuck" ? offset + 1 : offset, limit: 1000, has_more: false, next_offset: null, returned: docs.length } };\n'
  + '}\n'
  + 'function _unused_real_qTaskList(parentId, offset) {';
const must = (s, from, to) => { assert.ok(s.includes(from), `anchor drifted: ${from}`); return replaceUnique(s, from, to); };
const chain = (...fns) => (s) => fns.reduce((acc, f) => f(acc), s);
// A CANNED LEDGER HOLDS NO PRIOR CENSUS. The committed census for this epic
// (fixtures/seal-predicate/census/cloud-console-hardening-epic.json) describes 94 real
// rows; a stub that serves `row-0…row-N` never served one of them, so leaving the census
// armed would print 94 synthetic filing events and spend 94 by-id lookups per test on a
// comparison that means nothing. Stubbing the ledger stubs its census too.
const cannedCensusDefault = 'function censusDefaultPath() {\n  return null;\n}\n'
  + 'function _unused_real_censusDefaultPath() {';
const withLedger = (o) => (s) => must(
  must(
    must(
      must(s, 'function q(params) {', cannedLedger(o)),
      'function qTasks(id) {', cannedTasks(o)),
    'function qTaskList(parentId, offset) {', cannedTaskList(o)),
  'function censusDefaultPath() {', cannedCensusDefault);
const withPageLimit = (n) => (s) => must(s, 'const ROSTER_PAGE_LIMIT = 500;', `const ROSTER_PAGE_LIMIT = ${n};`);
const withMaxPages = (n) => (s) => must(s, 'const ROSTER_MAX_PAGES = 40;', `const ROSTER_MAX_PAGES = ${n};`);
// READ ON THE CLAUSE-(a) LETTERS, NEVER ON THE EXIT CODE, in every control below. The
// exit code is the CONJUNCTION of (a), (b) and (c), and clause (b) reads git per
// registered defect — so in a depth-1 checkout a control bound to `status === SEAL` reds
// with `b=HISTORY-UNAVAILABLE` for an ENVIRONMENT fact while passing on a full clone, and
// `console-unit` runs at depth-1 on every push to main. (`VERDICT: SEAL` lives inside
// `if (ok)` and is structurally unreachable wherever clause (b) is not clean, so it
// cannot be asserted here either.) The floor these tests pin is clause (a)'s.
const rosterRun = (mutate) => mutatedRun(mutate, ['--repo', REPO, '--successor', 'TERMINAL']);

test('wave 64 THE INSTRUMENT READS ITS OWN EPIC: the roster PAGINATES past the page limit', () => {
  // THE DEFECT THIS REPLACES. Waves 29–63 read ONE page and refused whenever it came back
  // full — correct, and by wave 64 no longer a read: this epic passed 500 children around
  // wave 40 and carries 850 today, so the predicate answered `INFRA-FAULT a=UNKNOWN
  // b=UNKNOWN c=UNKNOWN code=ROSTER-TRUNCATED` about the one epic it exists to certify,
  // and every Law-0 figure came from a raw `curl limit=1000` with no truncation guard of
  // its own. Seven rows over a page limit of three is the same crossing in miniature:
  // three pages (3 + 3 + 1), terminating on the SHORT page.
  const paged = rosterRun(chain(withLedger({ rows: 7, total: 7 }), withPageLimit(3)));
  assert.notEqual(paged.status, INFRA, `a roster it CAN page is not an infra fault: ${token(paged.out)}`);
  assert.doesNotMatch(token(paged.out), /code=ROSTER-/, 'no roster refusal may fire on a walk that completed');
  assert.match(token(paged.out), /\broster=7\b/, 'the POPULATION, not the page size');
  assert.doesNotMatch(token(paged.out), /\broster=3\b/, 'the pre-fix answer was the first page and nothing else');
  assert.match(token(paged.out), /\ba=PASS\b/, 'clause (a) is evaluated over the whole roster');

  // AND THE OLD ARM IS NOT MERELY DISARMED — it is re-aimed. A page that comes back FULL
  // is now the NORMAL case, so the sentence the old refusal printed must be gone from a
  // healthy walk rather than merely unreached.
  assert.doesNotMatch(paged.out, /came back FULL/);
});

test('wave 64 THE REFUSAL SURVIVES (ceiling): a walk that cannot finish REFUSES, and the refusal can lose', () => {
  // A ledger that never runs out. The walk must give up and SAY SO, never loop and never
  // count what it managed to read as if it were the population.
  const endless = chain(withLedger({ rows: Infinity }), withPageLimit(3), withMaxPages(4));

  const refused = rosterRun(endless);
  assert.equal(refused.status, INFRA, 'a roster this program could not read whole is an infra fault, never a verdict');
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=ROSTER-TRUNCATED/);
  assert.match(refused.out, /could not be paginated to the end — 4 pages of 3 were read \(12 rows\)/);
  assert.doesNotMatch(refused.out, /VERDICT: SEAL/);

  // THE CONTROL — MUTATION-PROOF THAT THE REFUSAL IS LOAD-BEARING. Soften the ceiling
  // from a refusal into a `break` (the "just warn and carry on" shape) and the identical
  // run reports clause (a) CLEAN over the 12 rows it happened to reach, out of a ledger
  // with no end. That is the false seal the arm exists to prevent, and it is what a
  // pagination fix that could no longer refuse would have shipped.
  const softened = rosterRun((s) => must(endless(s),
    'if (page > ROSTER_MAX_PAGES)', 'if (page > ROSTER_MAX_PAGES) break;\n    if (false)'));
  assert.notEqual(softened.status, INFRA, 'softened, the walk stops refusing');
  assert.doesNotMatch(token(softened.out), /code=ROSTER-TRUNCATED/,
    'the mutation must actually remove the refusal — otherwise this control passes vacuously');
  assert.match(token(softened.out), /\ba=PASS\b/, 'and clause (a) reads clean over a population it never finished reading');
  assert.match(token(softened.out), /\broster=12\b/, '12 rows of an endless ledger, printed as the population');
});

test('wave 64 THE REFUSAL SURVIVES (window): an `offset` the server IGNORES is a refusal, not a loop', () => {
  // The second shape of "pagination cannot terminate", and the one an endpoint can cause
  // without erroring: `offset` accepted and dropped. Every page comes back full and
  // IDENTICAL, so a walk that trusted its own parameter would read page one forever.
  // No `total` is served here — this arm must fire on the pages alone.
  const stuck = chain(withLedger({ rows: Infinity, offsetHonoured: false }), withPageLimit(3));

  const refused = rosterRun(stuck);
  assert.equal(refused.status, INFRA);
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=ROSTER-TRUNCATED/);
  assert.match(refused.out, /STOPPED ADVANCING at offset 3/);
  assert.match(refused.out, /first id \(row-0\) is the first id of the page before it/);

  // THE CONTROL — remove the non-advancing arm (and the order arm behind it, which sees
  // the same repeated page as a sequence going backwards) and the CEILING still catches
  // it, at page six instead of page two. Three independent refusals stacked over one
  // fault is what stops this from being one guard wearing three hats.
  const noWindow = chain(stuck, withMaxPages(6),
    (s) => must(s, 'if (docs.length >= ROSTER_PAGE_LIMIT && firstId !== null && firstId === prevFirstId)', 'if (false)'),
    (s) => must(s, 'if (at < highWater)', 'if (false)'));
  const ceilingCaught = rosterRun(noWindow);
  assert.equal(ceilingCaught.status, INFRA, 'with the window arm gone the ceiling still refuses');
  assert.match(token(ceilingCaught.out), /code=ROSTER-TRUNCATED/);
  assert.match(ceilingCaught.out, /could not be paginated to the end — 6 pages of 3/);
  assert.doesNotMatch(ceilingCaught.out, /STOPPED ADVANCING/,
    'the window mutation must actually apply — otherwise the arm under test never left');

  // AND WITH EVERY ARM SOFTENED, the pre-fix disease returns intact: 3 unique rows of an
  // endless ledger, clause (a) clean over them.
  const blind = rosterRun(chain(noWindow,
    (s) => must(s, 'if (page > ROSTER_MAX_PAGES)', 'if (page > ROSTER_MAX_PAGES) break;\n    if (false)')));
  assert.notEqual(blind.status, INFRA);
  assert.match(token(blind.out), /\ba=PASS\b/);
  assert.match(token(blind.out), /\broster=3\b/, 'one page, reported as the population — the wave-29 defect, exactly');
});

test('wave 64: a walk that comes back SHORT of the server\'s own total REFUSES (ROSTER-INCOMPLETE)', () => {
  // `count=true` makes the endpoint state a total, so the walk can check its own work.
  // A row unpublished or reparented mid-walk shifts the window left and takes a row with
  // it — silently, because a short page still looks like the end.
  const short = chain(withLedger({ rows: 5, total: 9 }), withPageLimit(3));

  const refused = rosterRun(short);
  assert.equal(refused.status, INFRA, 'a roster short of its own reported total is a read that missed rows');
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=ROSTER-INCOMPLETE/);
  assert.match(refused.out, /came back SHORT — 5 unique rows paginated against a server-reported total of 9 \(4 missing\)/);

  // THE CONTROL — without the arm, clause (a) certifies 5 rows of a population of 9.
  //
  // `childCount: 5` ISOLATES THIS ARM, and the reason is worth stating because it is a
  // real interaction and not a workaround. A ledger serving 5 rows while reporting a total
  // of 9 ALSO describes a parent whose `child_count` exceeds its published roster, so with
  // the default canned `child_count` (the reported total) the wave-66 draft arm fires here
  // too — correctly, on the same 4-row gap, but from the other end. This control exists to
  // prove that THIS refusal is load-bearing, so the draft arm is given nothing to catch:
  // `child_count` equal to the rows actually served. Both arms remain armed; only the
  // overlap is removed.
  const counted = rosterRun(chain(withLedger({ rows: 5, total: 9, childCount: 5 }), withPageLimit(3), (s) => must(s,
    'if (typeof total === \'number\' && rows.length < total)', 'if (false)')));
  assert.notEqual(counted.status, INFRA);
  assert.doesNotMatch(token(counted.out), /code=ROSTER-INCOMPLETE/, 'the mutation must actually remove the refusal');
  assert.match(token(counted.out), /\ba=PASS\b/);
  assert.match(token(counted.out), /\broster=5\b/, '5 of 9, reported as the population');

  // AND THE ARM MUST NOT FIRE ON GROWTH. Rows created after the count was taken sort to
  // the TAIL under `_createdAt:asc` and ARE read, so more rows than the total is not a
  // miss and refusing it would make the instrument unreadable during a live wave — which
  // is the failure mode this whole slice exists to end.
  const grew = rosterRun(chain(withLedger({ rows: 7, total: 5 }), withPageLimit(3)));
  assert.notEqual(grew.status, INFRA, 'a roster LONGER than the reported total missed nothing');
  assert.match(token(grew.out), /\broster=7\b/);
});

test('wave 64: an `order` the endpoint DROPS IN SILENCE is caught by reading the rows (ROSTER-UNORDERED)', () => {
  // MEASURED, and the reason the order is verified rather than trusted: `order=_id:asc`
  // came back in the default `_updatedAt:desc` with no error and no signal. `_updatedAt`
  // re-sorts on every pulse, stamp and close, so offset paging over it repeats one row
  // and drops another — a truncation with no full page to notice.
  const unordered = chain(withLedger({ rows: 7, total: 7, descending: true }), withPageLimit(3));

  const refused = rosterRun(unordered);
  assert.equal(refused.status, INFRA);
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=ROSTER-UNORDERED/);
  assert.match(refused.out, /came back OUT OF ORDER at offset 0/);

  // THE CONTROL — without the arm the walk pages happily over a sequence that is not the
  // one it asked for, and says nothing about it.
  const trusted = rosterRun(chain(unordered, (s) => must(s, 'if (at < highWater)', 'if (false)')));
  assert.notEqual(trusted.status, INFRA);
  assert.doesNotMatch(token(trusted.out), /code=ROSTER-UNORDERED/, 'the mutation must actually remove the refusal');
  assert.match(token(trusted.out), /\broster=7\b/);
});

test('wave 64: the roster request actually CARRIES offset, order and count — read off curl\'s own argv', () => {
  // NAMING THE AFFORDANCE IS NOT ENOUGH IF THE REQUEST DOES NOT USE IT. A shim `curl`
  // records the flags it was handed, so the paging parameters are asserted from the wire
  // rather than from the source that claims to send them.
  const shimDir = tmp('seal-pred-curl-args-');
  const argsFile = join(shimDir, 'argv.txt');
  writeFileSync(join(shimDir, 'curl'),
    `#!/bin/sh\nprintf '%s\\n' "$@" >> ${argsFile}\nprintf '{"result":{"documents":[],"count":0,"offset":0,"limit":500,"total":0}}\\n200\\n'\n`);
  spawnSync('chmod', ['+x', join(shimDir, 'curl')]);
  const r = spawnSync('node', [PREDICATE, '--repo', REPO, '--successor', 'TERMINAL'],
    { encoding: 'utf8', timeout: 120000, env: { ...process.env, PATH: `${shimDir}:${process.env.PATH}` } });
  // An empty roster is refused on its own floor (wave 27) — that is not what is under
  // test here; the request is.
  assert.notEqual(r.status, null, 'the predicate produced no exit status');
  const argv = readFileSync(argsFile, 'utf8');
  assert.match(argv, /^offset=0$/m, 'the walk must ASK for a window');
  assert.match(argv, /^order=_createdAt:asc$/m, 'and page by a key that does not move under a live wave');
  assert.match(argv, /^count=true$/m, 'and ask for the total it checks its own work against');
  assert.match(argv, /^limit=500$/m);
  assert.match(argv, /^filter\[parent_id\]=cloud-console-hardening-epic$/m,
    'never a bare parent_id — that returns 500 UNFILTERED rows');
});

test('wave 29: bucket (c) REFUSES an empty gate table instead of certifying c=PASS over zero gates', () => {
  const empty = (s) => {
    const out = s.replace(/^const CCH_PERMANENT_HUMAN_GATES = \{[\s\S]*?^\};$/m, 'const CCH_PERMANENT_HUMAN_GATES = {};');
    assert.notEqual(out, s, 'the gate-table mutation must actually apply');
    return out;
  };
  const emptied = mutatedRun(empty, ['--repo', REPO, '--successor', 'TERMINAL']);
  assert.equal(emptied.status, REFUSED);
  assert.match(token(emptied.out), /REFUSED reason=EMPTY-GATE-TABLE a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED/);
  assert.match(emptied.out, /would print no row at all and still certify c=PASS over zero gates/);
  assert.doesNotMatch(token(emptied.out), /\bc=PASS\b/, 'the letter this refusal exists to prevent may not be printed');

  // A reading claims nothing about bucket (c) — it prints c=NOT-READ in its own letters —
  // so the floor sits AFTER the --ladder-only divert and must not refuse a reading.
  const reading = mutatedRun(empty, ['--ladder-only', '--repo', REPO]);
  assert.equal(reading.status, SEAL);
  assert.match(token(reading.out), /LADDER-ONLY .* c=NOT-READ/);
});

test('wave 29: a curl failure NAMES the HTTP status and the request_id it had already parsed', () => {
  // `curl -sG` carries no --fail, so an error body parsed FINE and `.result.documents`
  // then threw a bare `TypeError: Cannot read properties of undefined (reading
  // 'documents')` at code=UNSPECIFIED. It failed closed — and told the reader nothing.
  const shimDir = tmp('seal-pred-curl-');
  writeFileSync(join(shimDir, 'curl'),
    '#!/bin/sh\nprintf \'{"error":{"code":"unauthorized","message":"token expired"},"request_id":"req_abc123"}\\n403\\n\'\n');
  spawnSync('chmod', ['+x', join(shimDir, 'curl')]);
  const r = spawnSync('node', [PREDICATE, '--repo', REPO, '--successor', 'TERMINAL'],
    { encoding: 'utf8', timeout: 120000, env: { ...process.env, PATH: `${shimDir}:${process.env.PATH}` } });
  const out = `${r.stdout}${r.stderr}`;
  assert.equal(r.status, INFRA, 'an unreadable ledger is an infra fault, never a verdict');
  assert.match(out, /the ledger answered HTTP 403/);
  assert.match(out, /error\.code=unauthorized/);
  assert.match(out, /request_id=req_abc123/);
  assert.match(token(out), /code=LEDGER-UNREADABLE/);
  assert.doesNotMatch(out, /unexpected TypeError/,
    'the pre-fix shape: a bare TypeError naming neither the status nor the request_id');
});

// ── task-0217190472c7aad7 — THE WALK PAYS FOR PARENTS, NOT FOR LEAVES ──────────────────
// MEASURED 2026-09-20: clause (a) read cloud-console-hardening-epic with one roster read
// and one draft cross-check PER NODE — ~950 nodes, 15-25 minutes, to find 7 rows below the
// first level. The walk now reads each descended parent's child-count list ONCE and does
// not read a child whose own count is exactly 0. These arms pin that the prune changes the
// COST and nothing else, that absence is never a leaf, and that the new read refuses the
// same shapes the old one did.
const cost = (out) => (out.match(/^cost: walk read (\d+) node\(s\), pruned (\d+) leaf row\(s\)  ledger requests (\d+)/m) || []).slice(1).map(Number);
const noPrune = (s) => must(s, '(rosterOf === fetchRoster ? ledgerLeavesOf : null)', 'null');

test('task-0217 THE PRUNE CHANGES THE COST AND NOTHING ELSE: a depth-2 tree reads its 3 parents, not its 12 nodes', () => {
  // 7 direct rows (page limit 3, so the epic itself pages 3+3+1), two of which carry
  // children: row-2 has 3, row-5 has 1. Depth 2, 11 rows — the live epic's shape in
  // miniature (948 leaves + 2 parents over 7 grandchildren).
  const tree = chain(withLedger({ rows: 7, total: 7, grand: { 'row-2': 3, 'row-5': 1 } }), withPageLimit(3));
  const pruned = rosterRun(tree);
  assert.notEqual(pruned.status, INFRA, `a readable tree is not an infra fault: ${token(pruned.out)}`);
  assert.match(token(pruned.out), /\broster=11\b.* direct=7 depth=2 subtree-unread=0\b/);
  assert.match(pruned.out, /^depth: 2 level\(s\) walked \(cap 8\)  direct 7 \+ below 4 = 11  subtree-unread 0$/m);
  assert.deepEqual(cost(pruned.out).slice(0, 2), [3, 9],
    'the epic, row-2 and row-5 are READ; the 5 leaf rows of the epic and all 4 grandchildren are PRUNED');

  // THE CONTROL — the unpruned walk (the pre-change behaviour, one read per node) over the
  // SAME canned ledger. The verdict token must be byte-identical: same population, same
  // depth, same letters. Only the cost line differs, and it differs in the direction the
  // row was filed about.
  const unpruned = rosterRun(chain(tree, noPrune));
  assert.equal(token(unpruned.out), token(pruned.out), 'the prune may not change one byte of the verdict');
  assert.deepEqual(cost(unpruned.out).slice(0, 2), [12, 0], 'unpruned, every one of the 11 rows is read, plus the epic');
});

test('task-0217 ABSENCE IS NEVER A LEAF: a list with no child_count prunes nothing, and a bad list REFUSES by name', () => {
  const base = { rows: 7, total: 7, grand: { 'row-2': 3, 'row-5': 1 } };
  const honest = rosterRun(chain(withLedger(base), withPageLimit(3)));

  // No row carries a count: nothing may be called a leaf, so every node is read — the
  // pre-change cost — and the verdict is still the same verdict.
  const blind = rosterRun(chain(withLedger({ ...base, list: 'no-count' }), withPageLimit(3)));
  assert.equal(token(blind.out), token(honest.out), 'an unreadable count costs reads, never rows');
  assert.deepEqual(cost(blind.out).slice(0, 2), [12, 0]);

  // A list whose rows name another parent is a DROPPED `parent_id`, and a leaf read off the
  // whole task table is a guess.
  const unfiltered = rosterRun(chain(withLedger({ ...base, list: 'unfiltered' }), withPageLimit(3)));
  assert.equal(unfiltered.status, INFRA);
  assert.match(token(unfiltered.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=SUBTREE-COUNTS-UNFILTERED/);
  assert.match(unfiltered.out, /a filter this endpoint DROPPED and answered unfiltered/);
  // THE CONTROL — without the identity arm the same list is trusted.
  const trusting = rosterRun(chain(withLedger({ ...base, list: 'unfiltered' }), withPageLimit(3),
    (s) => must(s, 'if (stripDrafts(d.parent_id) !== stripDrafts(parent))', 'if (false)')));
  assert.notEqual(trusting.status, INFRA, 'the mutation must actually remove the refusal');
  assert.doesNotMatch(token(trusting.out), /SUBTREE-COUNTS-UNFILTERED/);

  // An answered window that is not the one asked for.
  const stuck = rosterRun(chain(withLedger({ ...base, list: 'stuck' }), withPageLimit(3)));
  assert.equal(stuck.status, INFRA);
  assert.match(token(stuck.out), /code=SUBTREE-COUNTS-TRUNCATED/);
  assert.match(stuck.out, /was asked for offset 0 and answered offset 1/);
});

test('task-0217 a roster row under ANOTHER parent is a dropped filter[] and REFUSES (ROSTER-UNFILTERED)', () => {
  // The per-node walk caught an unfiltered roster only INCIDENTALLY, as ROSTER-CYCLE one
  // level down, because it read every row's own roster and met the table again. The pruned
  // walk does not read leaves, so the identity of every roster row is now checked by name.
  const dropped = chain(withLedger({ rows: 4, total: 4, rowParent: 'cch-a-stranger-parent' }), withPageLimit(3));
  const refused = rosterRun(dropped);
  assert.equal(refused.status, INFRA);
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=ROSTER-UNFILTERED/);
  assert.match(refused.out, /carries a row whose parent_id is "cch-a-stranger-parent" \(row-0\) at offset 0/);

  // THE CONTROL — without the arm, four rows of somebody else's roster are certified as
  // this epic's, clause (a) clean.
  const blind = rosterRun(chain(dropped, (s) => must(s, 'if (d && d.parent_id !== parentId)', 'if (false)')));
  assert.notEqual(blind.status, INFRA, 'the mutation must actually remove the refusal');
  assert.match(token(blind.out), /\ba=PASS\b.*\broster=4\b/);
});

test('task-0217 A RUN THAT SPANS A MOVE OF origin/main REFUSES BY NAME; one that does not carries head AND head-end', () => {
  // The heads are read through ONE function at the start and again at the end. A stub that
  // answers the real heads first and a moved origin/main second is a merge fetched while the
  // roster walk was descending — the 2026-09-20 shape, compressed from 19 minutes to one run.
  const moved = (field) => (s) => must(s, 'function repoHeads() {',
    'let _headReads = 0;\n'
    + 'function repoHeads() {\n'
    + '  _headReads += 1;\n'
    + '  const real = _unused_real_repoHeads();\n'
    + `  return _headReads === 1 ? real : { ...real, ${field}: "f".repeat(40) };\n`
    + '}\n'
    + 'function _unused_real_repoHeads() {');
  const ledger = chain(withLedger({ rows: 3, total: 3 }), withPageLimit(3));

  const still = rosterRun(ledger);
  assert.notEqual(still.status, INFRA, `an unmoved tree is not an infra fault: ${token(still.out)}`);
  const m = token(still.out).match(/ head=([0-9a-f]{7,}) head-end=([0-9a-f]{7,}) /);
  assert.ok(m, `the token carries BOTH ends of the window: ${token(still.out)}`);
  assert.equal(m[2], m[1], 'an unmoved run ends on the head it started on');

  for (const field of ['originMain', 'head']) {
    const outran = rosterRun(chain(ledger, moved(field)));
    assert.equal(outran.status, INFRA, `${field} moved mid-run: a verdict now would certify a head the run outran`);
    assert.match(token(outran.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=REPO-MOVED-DURING-RUN/);
    // UNREADABLE at the start is the depth-1 runner's shape (no origin/main ref at all);
    // a ref that APPEARS mid-run is a move too.
    assert.match(outran.out, new RegExp(`MOVED DURING THIS RUN: ${field === 'head' ? 'HEAD' : 'origin/main'} (?:[0-9a-f]{12}|UNREADABLE) -> f{12}`));
    assert.doesNotMatch(token(outran.out), /\ba=(PASS|FAIL)\b/, 'no clause letter over a tree that moved under the run');

    // THE CONTROL — RED WITHOUT. Disarm the end fence and the same moved run prints a
    // verdict carrying only the START head: the silent outrun this row was filed about.
    const silent = rosterRun(chain(ledger, moved(field),
      (s) => must(s, 'const HEAD_END = RUN_START ? assertRepoUnmovedSince(RUN_START) : null;', 'const HEAD_END = null;')));
    assert.notEqual(silent.status, INFRA, 'the mutation must actually remove the fence');
    assert.match(token(silent.out), /\ba=PASS\b/, 'without the fence, a verdict over a tree that moved');
    assert.doesNotMatch(token(silent.out), /head-end=/, 'and nothing in it says the head moved');
  }
});

test('wave 30: a ledger this program could not REACH is an INFRA FAULT that says so by name', () => {
  // THE OUTAGE RED, ASSERTED FOR THE FIRST TIME. Before this test `LEDGER-UNREACHABLE`
  // appeared nowhere in this file: the behaviour was exercised only as a side effect of
  // the wave-11 control's live spawn, and it surfaced as `not ok 56 … 2 !== 1` — a bare
  // exit-code mismatch naming neither the network nor the ledger, which is exactly the
  // shape of red a human cannot triage. Now that the control is hermetic, this is where
  // an unreachable ledger is measured, and it is measured on purpose.
  //
  // A `curl` that cannot connect exits non-zero WITHOUT a body, so there is no HTTP
  // status to name — that is what separates UNREACHABLE from the 403's UNREADABLE above.
  // Exit 7 is curl's own "failed to connect to host"; any non-zero reproduces the arm.
  const shimDir = tmp('seal-pred-curl-dead-');
  writeFileSync(join(shimDir, 'curl'), '#!/bin/sh\nexit 7\n');
  spawnSync('chmod', ['+x', join(shimDir, 'curl')]);
  const r = spawnSync('node', [PREDICATE, '--repo', REPO, '--successor', 'TERMINAL'],
    { encoding: 'utf8', timeout: 120000, env: { ...process.env, PATH: `${shimDir}:${process.env.PATH}` } });
  const out = `${r.stdout}${r.stderr}`;
  // THE CODE AND THE EXIT STATUS, NEVER THE DIAGNOSTIC SENTENCE. `curl failed: …` is
  // truncated at 90 chars and cuts off mid-flag, so its bytes are a moving target;
  // the token's `code=` field and the exit code are the contract.
  assert.equal(r.status, INFRA, 'an unreachable ledger is an infra fault, never a verdict');
  assert.match(token(out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ .*code=LEDGER-UNREACHABLE/);
  assert.match(out, /INFRA FAULT at /);
  assert.doesNotMatch(token(out), /code=LEDGER-UNREADABLE/,
    'a ledger that never answered must not be reported as one that answered unreadably');
  assert.doesNotMatch(out, /VERDICT: SEAL/, 'nothing may be sealed off a roster that was never fetched');
  assert.doesNotMatch(token(out), /\ba=(PASS|FAIL)\b/,
    'no clause letter may be asserted off a read that did not happen');
});

// ── THE OTHER HALF OF WAVE 64 — THE BY-ID READ ─────────────────────────────────────────
// Wave 64 taught the ROSTER read to page-or-refuse. The BY-ID read next to it kept the
// original disease in miniature: `q([['filter[_id]', id]]).result.documents[0] || null` —
// no `limit`, no `count`, and no check that the row that came back is the row that was
// asked for. Re-measured on the live ledger 2026-08-22: a lost `filter[]` wrapper
// (`?_id=<real id>&limit=3`) answers HTTP 200 with 3 UNFILTERED rows out of 6,994, and a
// filterless read with no `limit` answers a default window of 100. So one dropped wrapper
// makes `fetchById(anything)` return whatever sorted first, silently — and bucket (c),
// whose whole job is to catch a permanent human gate that VANISHED, resolves every gate ✓
// off that stranger and can no longer lose. Truncation and blindness are indistinguishable
// at the call site: that is the thing these four arms fix.

test('wave 65 THE BY-ID READ CAN LOSE (cardinality): a dropped `filter[_id]` REFUSES instead of resolving a stranger', () => {
  // A roster that pages cleanly and carries no residue, so the run reaches BUCKET (c) —
  // the clause that reads `fetchById` — instead of stopping at the TERMINAL refusal.
  const dropped = chain(withLedger({ rows: 4, total: 4, byId: 'unfiltered' }), withPageLimit(3));

  const refused = rosterRun(dropped);
  assert.equal(refused.status, INFRA, 'a lookup this program could not trust is an infra fault, never a verdict');
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=LOOKUP-UNFILTERED/);
  // THE INSTRUMENT REPORTS ITS OWN SAMPLE SIZE — how many rows it got AND how many the
  // server said matched. A refusal that only says "something was wrong" is the same
  // silence one layer up.
  assert.match(refused.out, /came back with 2 rows for ONE _id \(the server's own count says 6994 matched\)/);
  assert.doesNotMatch(refused.out, /VERDICT: SEAL/);

  // CONTROL 1 — the arms are INDEPENDENT and STACKED. Remove cardinality and the identity
  // arm still refuses, by its own name: two different facts about the same broken read.
  const noCardinality = chain(dropped, (s) => must(s, 'if (docs.length > 1)', 'if (false)'));
  const stillCaught = rosterRun(noCardinality);
  assert.equal(stillCaught.status, INFRA, 'with cardinality gone, identity still refuses');
  assert.match(token(stillCaught.out), /code=LOOKUP-WRONG-ROW/);
  assert.doesNotMatch(token(stillCaught.out), /code=LOOKUP-UNFILTERED/,
    'the cardinality mutation must actually apply — otherwise the arm under test never left');

  // CONTROL 2 — WITH BOTH ARMS GONE, THE PRE-FIX DISEASE RETURNS INTACT. Bucket (c)
  // resolves all three permanent human gates ✓ against rows nobody asked for, prints a
  // stranger's `parent=` as if it were the gate's, and reports c=PASS. That is a clause
  // that cannot fail on the one condition it exists to catch.
  const blind = rosterRun(chain(noCardinality, (s) => must(s, 'if (doc._id !== id)', 'if (false)')));
  assert.notEqual(blind.status, INFRA, 'disarmed, the lookup stops refusing');
  assert.doesNotMatch(token(blind.out), /code=LOOKUP-/, 'the mutations must actually remove both refusals');
  assert.match(token(blind.out), /\bc=PASS\b/, 'and bucket (c) certifies gates it never read');
  assert.match(blind.out, /✓ gr-ops-platform-admin-emails {2}status=open parent=null/,
    'the gate line is printed off the stranger row, ✓ and all');
});

test('wave 65 THE BY-ID READ CAN LOSE (identity): ONE row that is the WRONG row is refused by name', () => {
  // The shape cardinality is structurally BLIND to, and the reason both arms exist: a
  // single row comes back, so counting rows proves nothing. Only reading the `_id` off
  // the document — never off the parameter that was sent — can see it.
  const stranger = chain(withLedger({ rows: 4, total: 4, byId: 'wrong-row' }), withPageLimit(3));

  const refused = rosterRun(stranger);
  assert.equal(refused.status, INFRA);
  assert.match(token(refused.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=LOOKUP-WRONG-ROW/);
  assert.match(refused.out, /came back with cch-w39-s4-a-stranger instead \(the server's own count says 1 matched\)/);
  assert.doesNotMatch(token(refused.out), /code=LOOKUP-UNFILTERED/,
    'one row is one row: the cardinality arm CANNOT see this, which is why identity is not redundant');

  // THE CONTROL — remove identity alone and the run goes green over the stranger, with
  // cardinality still armed and unable to help.
  const trusted = rosterRun(chain(stranger, (s) => must(s, 'if (doc._id !== id)', 'if (false)')));
  assert.notEqual(trusted.status, INFRA);
  assert.doesNotMatch(token(trusted.out), /code=LOOKUP-/, 'the mutation must actually remove the refusal');
  assert.match(token(trusted.out), /\bc=PASS\b/);
  assert.match(trusted.out, /✓ cch-hg-compose-network-recreation {2}status=open parent=null/);
});

test('wave 65 THE PERMIT: an honest by-id read stays green, and the permit is BOUND to the guard', () => {
  // Direction two. A lookup that answers the question it was asked must cost nothing:
  // every gate resolves, no `LOOKUP-` code appears, bucket (c) passes.
  const honest = chain(withLedger({ rows: 4, total: 4, byId: 'honest' }), withPageLimit(3));
  const permitted = rosterRun(honest);
  assert.notEqual(permitted.status, INFRA, `an honest lookup is not an infra fault: ${token(permitted.out)}`);
  assert.doesNotMatch(token(permitted.out), /code=LOOKUP-/);
  assert.match(token(permitted.out), /\bc=PASS\b/);
  assert.match(permitted.out, /✓ gr-ops-platform-admin-emails {2}status=open/,
    'and the gate row printed is the gate row, not a stranger');

  // NON-VACUOUS, PROVED BY MUTATION. A permit assertion that no mutation can red is not
  // evidence — it is a sentence about a code path it never touched. Over-tighten the
  // cardinality arm by ONE character (`> 1` becomes `> 0`) and this exact run REDS: the
  // permit is reading the guard, not reading past it.
  const overEager = rosterRun(chain(honest, (s) => must(s, 'if (docs.length > 1)', 'if (docs.length > 0)')));
  assert.equal(overEager.status, INFRA, 'the permit is bound to the guard: over-tighten it and the healthy read reds');
  assert.match(token(overEager.out), /code=LOOKUP-UNFILTERED/);

  // AND THE GUARD COSTS NOTHING WHERE THERE IS NOTHING TO GUARD. With BOTH arms removed
  // the honest run's verdict token is BYTE-IDENTICAL — so disarming the guard reds only
  // the refusal tests above and moves not one byte of a healthy verdict.
  const disarmed = rosterRun(chain(honest,
    (s) => must(s, 'if (docs.length > 1)', 'if (false)'),
    (s) => must(s, 'if (doc._id !== id)', 'if (false)')));
  assert.equal(token(disarmed.out), token(permitted.out),
    'both arms gone, and an honest read produces the same verdict token byte for byte');
  assert.equal(disarmed.status, permitted.status, 'same exit code');
});

test('wave 65: the by-id request actually CARRIES limit and count — read off curl\'s own argv', () => {
  // NAMING THE AFFORDANCE IS NOT ENOUGH IF THE REQUEST DOES NOT USE IT — the wave-64
  // argv test's rule, pointed at the lookup. `limit=2` IS the cardinality arm: without a
  // window there is no second row to count, and the arm can never fire however well it is
  // written. Asserted from the wire, not from the source that claims to send it.
  const shimDir = tmp('seal-pred-curl-byid-');
  const argsFile = join(shimDir, 'argv.txt');
  writeFileSync(join(shimDir, 'curl'),
    `#!/bin/sh\nprintf '%s\\n' "$@" >> ${argsFile}\nprintf '{"result":{"documents":[],"count":0,"offset":0,"limit":500,"total":0}}\\n200\\n'\n`);
  spawnSync('chmod', ['+x', join(shimDir, 'curl')]);
  // `--successor` names an id, so the lookup runs before any roster floor can end the run.
  const r = spawnSync('node', [PREDICATE, '--repo', REPO, '--successor', 'some-successor-id'],
    { encoding: 'utf8', timeout: 120000, env: { ...process.env, PATH: `${shimDir}:${process.env.PATH}` } });
  assert.notEqual(r.status, null, 'the predicate produced no exit status');
  const argv = readFileSync(argsFile, 'utf8');
  assert.match(argv, /^filter\[_id\]=some-successor-id$/m, 'never a bare _id — measured live, the wrapper-less form returns the whole table');
  assert.match(argv, /^limit=2$/m, 'one row is the answer; the SECOND row is the proof the filter did not hold');
  assert.match(argv, /^count=true$/m, 'so the refusal can state how many rows actually matched');
});

// ─── THE PUBLISHED-ONLY ROSTER NAMES ITS OWN BLIND SPOT ──────────────────────────────
//
// `/v1/data/query` answers from the PUBLISHED perspective and there is no parameter that
// changes it. Measured against the live ledger on 2026-08-24, three requests differing in
// exactly one parameter returned byte-identical bodies:
//
//   …?filter[parent_id]=task-fb4fb869490b4213&limit=1&count=true
//                                     -> {total:348, perspective:"published"}
//   …&perspective=drafts              -> {total:348, perspective:"published"}
//   …&zzz_not_a_real_param=1          -> {total:348, perspective:"published"}
//
// An unknown perspective is DROPPED, not refused — the same silent drop this predicate
// already records for `filter[]` and for `order`. So the roster walk cannot be taught to
// see drafts; it can only be taught to notice that it did not. On the same parent the
// same day, `/v1/tasks/…` reported child_count 349 against this walk's 348, and the row
// in the gap was `drafts.dr-w34-bl-5658-blocks-its-own-routing-fix`, OPEN — a live row
// invisible to the instrument whose whole job is certifying that no live row remains.
test('wave 66: a DRAFT child the published roster cannot see is a REFUSAL, not a clean seal', () => {
  // Seven published rows, and a ledger that says there are eight children. The eighth is
  // a draft. Pre-fix this sealed: clause (a) counted orphans over the seven it could see.
  const blind = rosterRun(chain(withLedger({ rows: 7, total: 7, childCount: 8 }), withPageLimit(3)));
  assert.equal(blind.status, INFRA, 'a population this program could not read whole is an infra fault, never a verdict');
  assert.match(token(blind.out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=ROSTER-DRAFT-BLIND/);
  assert.match(blind.out, /this walk read 7 published rows/);
  assert.match(blind.out, /child_count 8/);
  assert.match(blind.out, /1 child is invisible/, 'the DELTA is named, singular');
  assert.doesNotMatch(blind.out, /VERDICT: SEAL/);

  // BOTH REMEDIES ARE NAMED, because they are opposite and one is destructive: a stale
  // `drafts.<id>` twin published over its parent overwrites the published criteria and can
  // un-stamp a met one. The refusal must not let a reader guess.
  assert.match(blind.out, /TWIN/);
  assert.match(blind.out, /published-wins/);

  // THE CONTROL — mutation-proof that the arm is load-bearing. Soften the refusal into a
  // warning and the identical run certifies clause (a) CLEAN over the seven rows it could
  // see, with an eighth live row it never read. That is the false seal this exists to stop.
  const softened = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 8 }),
    withPageLimit(3),
    (s) => must(s, 'if (ledgerCount > rows.length) {', 'if (false) {')));
  assert.notEqual(softened.status, INFRA, 'softened, the walk stops refusing');
  assert.doesNotMatch(token(softened.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(token(softened.out), /\ba=PASS\b/, 'and clause (a) passes over a population it knows is partial');
});

test('wave 66: NO gap is NO refusal — the arm must not fire on a parent with zero drafts', () => {
  // The false-positive floor. `child_count` equal to the published roster is the normal
  // case for the overwhelming majority of parents (measured 2026-08-24: cch-instruments-epic
  // 280==280, dr-backlog-never-started 334==334), and the new read must be silent there.
  const clean = rosterRun(chain(withLedger({ rows: 7, total: 7 }), withPageLimit(3)));
  assert.notEqual(clean.status, INFRA, `a roster with no draft gap is not an infra fault: ${token(clean.out)}`);
  assert.doesNotMatch(token(clean.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(token(clean.out), /\ba=PASS\b/);
});

test('wave 66: a cross-check that CANNOT BE READ refuses — an unverified population is not a verified one', () => {
  // The property that matters most, and the one a soft cross-check would have destroyed.
  // During this work the bp server dropped 26 consecutive reads; an instrument that treats
  // an unreadable cross-check as "no gap found" reports NO HUMAN GATES REMAIN during the
  // exact incident when someone needs the list. `child_count` absent stands for every way
  // the second read can fail to produce a number.
  const unreadable = rosterRun(chain(
    withLedger({ rows: 7, total: 7 }),
    withPageLimit(3),
    (s) => must(s, 'return { doc: { child_count: id === "cloud-console-hardening-epic" ? 7 : 0 } };',
      'return { doc: {} };')));
  assert.equal(unreadable.status, INFRA, 'a cross-check that produced no number certifies nothing');
  assert.match(token(unreadable.out), /code=DRAFT-CROSSCHECK-UNREADABLE/);
  assert.match(unreadable.out, /no numeric child_count/);
  assert.doesNotMatch(unreadable.out, /VERDICT: SEAL/);
});

// ─── WAVE 67 — THE REFUSAL THAT WAS HOLDING ITS OWN ANSWER ───────────────────────────
//
// Wave 66 taught the walk to NOTICE a draft child by comparing two numbers from two
// endpoints. It then refused, and told the reader to go run `bp task get <parent>` BY HAND
// to find out WHICH rows were in the gap. The response that produced the count ALREADY
// CARRIES THAT LIST: `/v1/tasks/:id` answers `{child_count, children:[{doc_id,
// lifecycle_status, title, criteria_progress, …}]}`, and `qTasks` was reading exactly one
// field off it and throwing the rest away one line above the refusal.
//
// Measured live against the epic this instrument exists to certify, 2026-09-01:
//
//   the walk read 921 published rows; /v1/tasks/cloud-console-hardening-epic said 925.
//   The four in the gap, straight out of the SAME response's `.children`:
//     drafts.task-c64f2a37d7f97bd8                                        cancelled
//     drafts.cch-w40-bl-probe-packet-audit-x1                             cancelled
//     drafts.cch-w40-s5-followup-reason-only-refusals-invisible-…-lens    cancelled
//     drafts.cch-w64-s5-law-0-repayment-twelve-closes-three-integers      OPEN
//   None of the four had a published twin in the walk — all four are draft-ONLY children.
//
// So the one epic Standing Law 0 is scored against had been UNMEASURABLE since wave 66 for
// want of a field read, while the answer sat in a variable the throw could see. A refusal
// that the program's own payload can discharge is not honesty; it is an unread response.
//
// THE FIX RESOLVES, IT DOES NOT SOFTEN. Draft-only children are ADMITTED into the roster
// carrying the lifecycle_status the task layer reports, so clause (a) counts a live draft
// as residue instead of never seeing it. Every case the walk CANNOT resolve from that list
// still refuses under the same `ROSTER-DRAFT-BLIND` code: no list at all, a list that does
// not account for the gap, a gap row with no lifecycle_status, or a `drafts.<id>` TWIN of a
// row already walked — whose remedy is destructive and stays a human's call.
const withChildren = (kids) => (s) => must(s,
  'return { doc: { child_count: ',
  'return { children: ' + JSON.stringify(kids) + ', doc: { child_count: ');
const pubKids = (n, status) => {
  const out = [];
  for (let i = 0; i < n; i += 1) out.push({ doc_id: 'row-' + i, lifecycle_status: status || 'done' });
  return out;
};

test('wave 67 THE GAP RESOLVES FROM THE RESPONSE ALREADY IN HAND: a draft-only child is ADMITTED, not refused', () => {
  // Seven published rows, a ledger that says eight children, and the eighth NAMED in the
  // same response: a draft-only row that is `done`. Pre-fix this refused ROSTER-DRAFT-BLIND
  // and asserted nothing whatever about clause (a).
  const resolved = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 8 }),
    withChildren([...pubKids(7), { doc_id: 'drafts.d-dead', lifecycle_status: 'done' }]),
    withPageLimit(3)));
  assert.notEqual(resolved.status, INFRA,
    `a gap the program can resolve from its own payload is not an infra fault: ${token(resolved.out)}`);
  assert.doesNotMatch(token(resolved.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(token(resolved.out), /\ba=PASS\b/);
  // THE DENOMINATOR IS THE WHOLE POPULATION, not the published half of it.
  assert.match(token(resolved.out), /\broster=8\b/, 'the admitted draft is counted in the roster');
  assert.match(token(resolved.out), /\bdrafts=1\b/,
    'and the token DISCLOSES how many rows came from the task layer rather than the published query');
});

test('wave 67 THE ADMITTED ROW CAN FAIL THE CLAUSE IT WAS INVISIBLE TO: an OPEN draft is residue', () => {
  // The whole point. All seven published rows are `done`, so the ONLY live row in this
  // parent is the one the published query cannot see. Admitting it must make it COUNT —
  // the refutation below is the previously-invisible row doing the work.
  const live = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 8 }),
    withChildren([...pubKids(7), { doc_id: 'drafts.d-open', lifecycle_status: 'open' }]),
    withPageLimit(3)));
  assert.equal(live.status, REFUSED, `TERMINAL is refuted by the admitted draft: ${token(live.out)}`);
  assert.match(token(live.out), /reason=TERMINAL-CLAIM-REFUTED/);
  assert.match(live.out, /drafts\.d-open/, 'the row that refutes TERMINAL is NAMED, and it is the draft');

  // NON-VACUOUS, PROVED BY MUTATION — and the mutant is WORSE than wave 66, not equal to
  // it. Resolve the gap and then DROP the admission (the one-line push) and the identical
  // run does not go back to refusing: it stops refusing AND never sees the open row, so it
  // certifies clause (a) CLEAN over a population it just finished proving was partial.
  // That is the false seal this arm exists to stop, and it is reachable by deleting one
  // line — so the assertion above is reading the admitted row, not reading past it.
  const notAdmitted = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 8 }),
    withChildren([...pubKids(7), { doc_id: 'drafts.d-open', lifecycle_status: 'open' }]),
    withPageLimit(3),
    (s) => must(s, 'for (const a of admitted) rows.push(a);', '')));
  assert.notEqual(notAdmitted.status, REFUSED, 'TERMINAL is no longer refuted — the row that refuted it is gone');
  assert.match(token(notAdmitted.out), /\ba=PASS\b/, 'and clause (a) passes over the seven it could see');
  assert.match(token(notAdmitted.out), /\broster=7\b/, 'the denominator silently loses the eighth row');
  assert.doesNotMatch(notAdmitted.out, /drafts\.d-open/, 'the live draft is invisible again');
});

test('wave 67 THE REFUSAL SURVIVES (no list): a gap with no `children` to resolve it still REFUSES', () => {
  // A cross-check endpoint that answers a count and no ids is exactly wave 66's world, and
  // it must still refuse there. `children` absent stands for every shape the list can fail
  // to arrive in.
  const blind = rosterRun(chain(withLedger({ rows: 7, total: 7, childCount: 8 }), withPageLimit(3)));
  assert.equal(blind.status, INFRA, 'an unresolvable gap is still a population this program could not read whole');
  assert.match(token(blind.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(blind.out, /carried no `children` list/);
  assert.doesNotMatch(blind.out, /VERDICT: SEAL/);
});

test('wave 67 THE REFUSAL SURVIVES (twin): a `drafts.<id>` TWIN of a walked row is NOT admitted', () => {
  // The destructive case, and the reason wave 66 refused to guess at all. A twin is the
  // SAME row twice, so admitting it would double-count the population, and publishing it
  // over its parent can un-stamp a met criterion. It stays a human's call, by name.
  const twin = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 8 }),
    withChildren([...pubKids(7), { doc_id: 'drafts.row-0', lifecycle_status: 'open' }]),
    withPageLimit(3)));
  assert.equal(twin.status, INFRA, 'a twin is not a row this program may resolve on its own');
  assert.match(token(twin.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(twin.out, /drafts\.row-0/, 'and the twin is NAMED rather than described');
  assert.match(twin.out, /published-wins/);
});

test('wave 67 THE REFUSAL SURVIVES (short list): a `children` list that does not account for the gap REFUSES', () => {
  // A list that is itself truncated resolves nothing, and a PARTIAL resolution is the exact
  // fail-open this file is written against: nine children claimed, eight named.
  const short = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 9 }),
    withChildren([...pubKids(7), { doc_id: 'drafts.d-dead', lifecycle_status: 'done' }]),
    withPageLimit(3)));
  assert.equal(short.status, INFRA, 'a list that cannot account for the gap has not resolved it');
  assert.match(token(short.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(short.out, /accounts for only 1 of the 2/);
});

test('wave 67 THE REFUSAL SURVIVES (no status): a gap row with no lifecycle_status REFUSES', () => {
  // An admitted row is admitted BECAUSE of its lifecycle_status — that is the single field
  // clause (a) reads off it. A row carrying none cannot be placed live or dead, and a row
  // this program cannot place must never be counted as clean.
  const noStatus = rosterRun(chain(
    withLedger({ rows: 7, total: 7, childCount: 8 }),
    withChildren([...pubKids(7), { doc_id: 'drafts.d-mute' }]),
    withPageLimit(3)));
  assert.equal(noStatus.status, INFRA, 'a row with no lifecycle_status cannot be placed');
  assert.match(token(noStatus.out), /code=ROSTER-DRAFT-BLIND/);
  assert.match(noStatus.out, /drafts\.d-mute/);
  assert.match(noStatus.out, /no lifecycle_status/);
});

// ── BACKPRESSURE IS NOT AN INFRA FAULT ──────────────────────────────────────
//
// MEASURED 2026-09-01 17:02Z: under this campaign's own load (18 agent lanes, each
// with a pulse loop and its own queries) the ledger answered `bp task ready` with
// HTTP 429 and `retry_after=1`. This file's readers turned that into an exit-2 INFRA
// FAULT, because the status gate is `!/^2\d\d$/` and a 429 is not a 2xx — so a
// ONE SECOND WAIT was reported to the operator as a broken machine.
//
// These tests use the shim idiom the wave-29/30 tests above established: a `curl`
// first on PATH for THIS spawn only. It is a hermetic fixture, not a network call,
// and it is invisible to the CI recorder by construction (console-harness.yml says so
// in as many words about the outage test's shim).
//
// A 429 shim that also COUNTS its invocations is what separates "retried" from
// "gave up on the first answer" — the exit code alone cannot tell those apart, which
// is precisely how the defect survived.
const throttleShim = (dir, callLog, { retryAfter = 0, thenBody = null } = {}) => {
  // `retry_after: 0` keeps the suite fast while still exercising the SERVER-NAMED
  // path (asked-for, not defaulted). The wait ARITHMETIC is proven by the Go
  // transport's own table; what only a spawn can prove is that this program retries
  // at all and names the condition when it stops.
  const body = `{"error":{"code":"rate_limited","message":"too many requests","request_id":"req_throttled_1","details":{"retry_after":${retryAfter}}}}`;
  const script = thenBody === null
    ? `#!/bin/sh\necho call >> ${callLog}\nprintf '%s\\n429\\n' '${body}'\n`
    : `#!/bin/sh\necho call >> ${callLog}\nif [ "$(wc -l < ${callLog} | tr -d ' ')" -le 1 ]; then printf '%s\\n429\\n' '${body}'; else printf '%s\\n200\\n' '${thenBody}'; fi\n`;
  writeFileSync(join(dir, 'curl'), script);
  spawnSync('chmod', ['+x', join(dir, 'curl')]);
};

const spawnPredicate = (shimDir) => {
  const r = spawnSync('node', [PREDICATE, '--repo', REPO, '--successor', 'TERMINAL'],
    { encoding: 'utf8', timeout: 120000, env: { ...process.env, PATH: `${shimDir}:${process.env.PATH}` } });
  return { status: r.status, out: `${r.stdout}${r.stderr}` };
};

const callCount = (log) => {
  try { return readFileSync(log, 'utf8').split('\n').filter(Boolean).length; } catch { return 0; }
};

test('wave 68: a 429 is RETRIED, not reported as a broken ledger on the first answer', () => {
  const shimDir = tmp('seal-pred-curl-429-');
  const log = join(shimDir, 'calls.txt');
  writeFileSync(log, '');
  throttleShim(shimDir, log);
  const r = spawnPredicate(shimDir);

  // THE COUNT IS THE WHOLE TEST. A predicate that gave up on the first 429 exits with
  // the SAME code as one that honored four backoffs; only the call log tells them
  // apart, which is how "no retry" hid behind a plausible exit 2 for as long as it did.
  assert.equal(callCount(log), 4,
    'the roster read must be attempted RATE_LIMIT_ATTEMPTS times before a throttle is called terminal; 1 means the 429 was never retried at all');
  assert.equal(r.status, INFRA,
    'a throttle that outlives the backoff still measured nothing, so it is still exit 2 — this program must never certify a roster it could not read');
});

test('wave 68: a throttle is DISTINGUISHABLE from an unreadable ledger on the token line', () => {
  // "the ledger is down" and "the ledger is busy and we are the ones making it busy"
  // are different operator problems with different remedies. One undifferentiated
  // exit 2 hides which one you have — which is the reason this file carries a
  // machine-readable `code` at all (see the Infra class comment).
  const shimDir = tmp('seal-pred-curl-429-code-');
  const log = join(shimDir, 'calls.txt');
  writeFileSync(log, '');
  throttleShim(shimDir, log);
  const r = spawnPredicate(shimDir);

  assert.match(token(r.out), /code=LEDGER-RATE-LIMITED/);
  assert.doesNotMatch(token(r.out), /code=LEDGER-UNREADABLE/,
    'the pre-fix shape: a 429 rendered as the same undifferentiated unreadable-ledger fault as a 500');
  assert.match(r.out, /BACKPRESSURE, not an outage/,
    'the message must say what this is, so nobody pages an operator over a rate limit');
  assert.match(r.out, /reduce the request rate/,
    'and it must name the remedy, which is not "restart the ledger"');
});

test('wave 68: each backoff ANNOUNCES itself on stderr, so a slow run is never a mystery', () => {
  // A predicate that quietly takes four seconds longer under load is a mystery, and a
  // mystery gets "fixed" by someone deleting the backoff.
  const shimDir = tmp('seal-pred-curl-429-say-');
  const log = join(shimDir, 'calls.txt');
  writeFileSync(log, '');
  throttleShim(shimDir, log);
  const r = spawnPredicate(shimDir);

  const lines = r.out.split('\n').filter((l) => /rate limited \(429\)/.test(l) && /waiting/.test(l));
  assert.equal(lines.length, 3, 'one line per backoff actually taken (4 attempts = 3 waits)');
  assert.match(lines[0], /BACKPRESSURE, not a fault/);
  assert.match(lines[0], /the server asked for it/,
    'the line must not claim the server asked for a wait this program invented');
  assert.match(lines[0], /attempt 1 of 4/);
});

test('wave 68: a 429 that CLEARS lets the read succeed — the retry recovers, it does not merely fail politely', () => {
  // The mirror arm, and the one that proves the fix is a fix. A guard that only ever
  // reds under 429 would be a different bug: the point is that the second attempt is
  // ALLOWED TO WORK.
  const shimDir = tmp('seal-pred-curl-429-recover-');
  const log = join(shimDir, 'calls.txt');
  writeFileSync(log, '');
  throttleShim(shimDir, log, {
    thenBody: '{"result":{"documents":[],"total":0,"count":0,"offset":0,"limit":500}}',
  });
  const r = spawnPredicate(shimDir);

  assert.ok(callCount(log) >= 2, 'the throttled attempt and at least the one that succeeded');
  assert.doesNotMatch(token(r.out), /code=LEDGER-RATE-LIMITED/,
    'a throttle that CLEARED must not still be reported as a rate-limit fault — the read succeeded');
});

// ═══ WAVE 28 — THE FOUR LEG-B PARSER BLIND SPOTS ════════════════════════════
// (dr-w28-bl-seal-predicate-parser-blind-spots-console-side)
//
// Deploy-reliability wave 28 mutation-swept the leg-B job-graph reader with EIGHT
// mutations of `.github/workflows/cloud.yml`. Three SURVIVED — the cases above
// already pin them. FOUR DID NOT, and this block is the executable spec for them.
// None was ever present on main: they are latent, not live. Confirmed at build time
// against a917280fb, and each mutator below re-asserts the absence on the tree it is
// handed, so the day one of these lands in cloud.yml the SANITY line reds first and
// says so rather than letting the case pass for the wrong reason.
//
// Every arm is a MUTATION PROOF in the shape this file already uses: the specimen is
// a cloud.yml variant fed through `synthRepo`, and the whole file re-runs against the
// PRE-FIX predicate through `SEAL_PREDICATE_PATH` (see the header). Pre-fix, all four
// specimens below answered WRONG; the expected pre-fix answer is recorded per arm.
//
// The control for all four is the wave-9 CONTROL above: unmutated workflow -> SEAL.

// Return the source of the `cloud-gate:` job alone, so a mutator cannot resolve
// through `report-main-failure:` (which also carries an inline `needs:`) — the same
// bounding the wave-9 `needs:` spelling case had to adopt.
const cloudGateSpan = (text) => {
  const from = text.search(/^ {2}cloud-gate:$/m);
  assert.notEqual(from, -1, 'sanity: cloud.yml must declare a cloud-gate job at column 2');
  const rest = text.slice(from + 1);
  const next = rest.search(/^ {2}[A-Za-z0-9_-]+:$/m);
  return { from: from + 1, to: next === -1 ? text.length : from + 1 + next };
};
const cloudGateBody = (text) => {
  const { from, to } = cloudGateSpan(text);
  return text.slice(from, to);
};

// …and APPLY a mutation inside that same span. Finding the target in cloud-gate's body
// and then handing the matched TEXT to `String.prototype.replace` over the whole file
// throws the bounding away: `replace` takes the FIRST substring match anywhere, and a
// job key at 4 spaces is a substring of a STEP key at 8. The day cloud.yml grew two
// step-level `if: always()` lines above `cloud-gate:`, M5's rewrap landed on the first
// of them and cloud-gate's own line stayed bare — the mutation still "applied", the run
// still produced a verdict, and that verdict was about a line the test does not name.
// Re-derive the collision: `grep -n '^ *if: always()$' .github/workflows/cloud.yml`.
// The needle must be a WHOLE line (matched with its newlines) and unique in the span,
// so a mutator that stops being well-defined says so instead of picking one silently.
// ONE implementation of that rule, not two. This used to hand-roll the whole-line
// search, the uniqueness check and the splice; it now names the span and delegates,
// so a fix to the rule reaches every caller instead of the one the fixer was looking at.
const replaceInCloudGate = (text, needle, replacement) => replaceWholeLine(
  text, needle, replacement, { span: cloudGateSpan(text), what: "a mutation of cloud-gate's body" });

// The `jobs:` block as raw text — everything a column-0 line has NOT yet ended.
const jobsBlock = (text) => {
  const at = text.search(/^jobs:$/m);
  assert.notEqual(at, -1, 'sanity: cloud.yml must declare a top-level jobs: block');
  return text.slice(at);
};

// ── M4 — a column-0 `#` comment INSIDE jobs: ────────────────────────────────
// PRE-FIX: `/^\S/.test(line)` read the `#` as "left the jobs: block", truncating the
// job graph at that line. With the comment above `cloud-gate:` the aggregator simply
// ceased to exist and all four rung-2 entries dropped to rung 3 —
// "NO job both `needs:` `test` and carries `if: always()`" x4, exit 1.
// A comment is not structure; it must move NOTHING.
test('wave 28 M4: a column-0 `#` comment inside jobs: does not truncate the job graph', () => {
  const { status, out } = synthRun({ workflow: (src) => {
    assert.doesNotMatch(jobsBlock(src), /^#/m,
      'sanity: this mutation must be LATENT — cloud.yml carries no column-0 comment inside jobs: today');
    const mutated = src.replace(/^ {2}cloud-gate:$/m,
      '# a column-0 comment, legal YAML, structurally meaningless\n  cloud-gate:');
    assert.notEqual(mutated, src, 'the column-0 comment must actually be inserted');
    assert.match(jobsBlock(mutated), /^#/m, 'the comment must land INSIDE the jobs: block');
    return mutated;
  } });
  assert.equal(status, SEAL, `a comment must satisfy nothing AND break nothing: ${token(out)}`);
  assert.match(out, /enforced through the REQUIRED status check "Cloud gate" on main/);
  assert.doesNotMatch(out, /NO job both `needs:`/,
    'the aggregator is still there — a `#` at column 0 must not end the job graph');
  assert.match(token(out), /b=PASS/);
});

// ── M5 — `if: ${{ always() }}` ──────────────────────────────────────────────
// THE DANGEROUS ONE. `if: ${{ always() }}` is idiomatic GitHub Actions and evaluates
// identically to `if: always()`; a reviewer would wave it through. PRE-FIX the leg
// compared the raw string against /^always\(\)$/, so the aggregator stopped being a
// candidate and ALL FOUR rung-2 entries silently dropped to rung 3 (exit 1) over a
// workflow that had not changed behaviour in any way.
test('wave 28 M5: `if: ${{ always() }}` is the same expression as `if: always()`', () => {
  const { status, out } = synthRun({ workflow: (src) => {
    assert.doesNotMatch(src, /\$\{\{\s*always\(\)\s*\}\}/,
      'sanity: this mutation must be LATENT — cloud.yml spells it bare today');
    const bare = cloudGateBody(src).match(/^ {4}if: always\(\)$/m);
    assert.ok(bare, 'sanity: cloud-gate must carry a bare `if: always()` for this case to rewrap');
    const mutated = replaceInCloudGate(src, bare[0], '    if: ${{ always() }}');
    assert.notEqual(mutated, src, 'the ${{ }} rewrap must actually apply');
    assert.ok(!/^ {4}if: always\(\)$/m.test(cloudGateBody(mutated)),
      'the bare spelling must be GONE from cloud-gate, else this resolves through the old form');
    return mutated;
  } });
  assert.equal(status, SEAL, `the envelope is transport, not meaning: ${token(out)}`);
  assert.match(out, /enforced through the REQUIRED status check "Cloud gate" on main/);
  assert.doesNotMatch(out, /NO job both `needs:`/);
  assert.match(token(out), /b=PASS/);
});

// ── M7 — a TAB-indented `needs:` ────────────────────────────────────────────
// PRE-FIX: every anchor is ` {4}`, so a tab-indented key matched nothing and the
// aggregator lost its `needs:` edge in silence — 4x "NO job both", exit 1.
// The fix is NOT to accept it. Tabs are illegal as YAML indentation: GitHub would
// refuse the workflow outright, so a parser that "read it anyway" would publish a job
// graph nobody runs. Exit 2 — a refusal, not a verdict — is the honest answer.
test('wave 28 M7: a TAB-indented key REFUSES rather than silently losing the edge', () => {
  const root = synthRepo({ workflow: (src) => {
    assert.doesNotMatch(src, /\t/, 'sanity: this mutation must be LATENT — cloud.yml has no tab anywhere today');
    const inline = cloudGateBody(src).match(/^ {4}needs: \[[^\]]*\]$/m);
    assert.ok(inline, 'sanity: cloud-gate must declare an inline needs: for this case to re-indent');
    const mutated = replaceInCloudGate(src, inline[0], inline[0].replace(/^ {4}/, '\t'));
    assert.notEqual(mutated, src, 'the tab re-indent must actually apply');
    assert.match(mutated, /^\tneeds: \[/m, 'the needs: key must really be tab-indented');
    return mutated;
  } });
  const { status, out } = run(['--ledger', FIX('ladder-no-waiver.json'), '--repo', root, '--guard-cmd', 'true']);
  assert.equal(status, INFRA, 'an unreadable job graph must not be reported through the verdict code');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /indents `needs:` with a TAB/);
  assert.match(out, /Tabs are not legal YAML indentation/);
  assert.match(out, /REFUSING to evaluate rung 2 rather than reporting a graph nobody runs/);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN/);
  assert.doesNotMatch(out, /NO job both `needs:`/,
    'the pre-fix answer was a measured-looking rung-3 claim over a file GitHub cannot even load');
});

// ── M8 — `cloud-gate:  # comment` after the job key ─────────────────────────
// The worst of the four, because it is not blindness but a WRONG ANSWER. PRE-FIX the
// job-key pattern required nothing after the colon, so the line matched neither the
// job-key anchor nor the four-space key anchor and was SKIPPED — which left `cur`
// pointing at the PRECEDING job, and every one of cloud-gate's keys (`name:`, `if:`,
// `needs:`) was attributed to it. On main today that neighbour is `census`, which is
// matrixed, so leg B reported "the only job(s) aggregating `test` (census) carry a
// `strategy.matrix` … rung 3" — a confident, specific, false diagnosis.
test('wave 28 M8: a trailing comment on a job key does not hand the job to its neighbour', () => {
  const { status, out } = synthRun({ workflow: (src) => {
    assert.doesNotMatch(jobsBlock(src), /^ {2}[A-Za-z0-9_.-]+:[ \t]*#/m,
      'sanity: this mutation must be LATENT — no job key in cloud.yml carries a trailing comment today');
    const mutated = src.replace(/^ {2}cloud-gate:$/m, '  cloud-gate:  # the aggregator');
    assert.notEqual(mutated, src, 'the trailing comment must actually be added');
    return mutated;
  } });
  assert.equal(status, SEAL, `a trailing comment on a job key changes no structure: ${token(out)}`);
  assert.match(out, /enforced through the REQUIRED status check "Cloud gate" on main/);
  assert.doesNotMatch(out, /carry a `strategy\.matrix`/,
    'the pre-fix answer blamed the PRECEDING job\'s matrix for a job that has none');
  assert.match(token(out), /b=PASS/);
});

// M8, the DURABLE arm. The case above reds pre-fix only while cloud-gate's neighbour
// happens to be matrixed — true today (`census`), true at wave 28 (`test`), but that
// is cloud.yml's business and not this file's. This arm removes the coincidence: with
// `name:` dropped the aggregator renders as its KEY, so the run says out loud WHICH
// job it resolved. Post-fix that is `cloud-gate`; pre-fix it was whatever job
// preceded it, under that job's own identity.
test('wave 28 M8 (durable): the commented job key is read AS ITS OWN JOB, named in the output', () => {
  const { status, out } = synthRun({
    workflow: (src) => {
      const body = cloudGateBody(src);
      const named = body.match(/^ {4}name: .+$/m);
      assert.ok(named, 'sanity: cloud-gate must carry a name: for this case to drop');
      // `name:` first, while the job key is still plain — commenting the key is exactly
      // what makes `cloudGateSpan`'s `/^ {2}cloud-gate:$/` stop matching.
      return replaceInCloudGate(src, named[0],
        '    # name: dropped, so the rendered context is the job KEY')
        .replace(/^ {2}cloud-gate:$/m, '  cloud-gate:  # the aggregator');
    },
    requiredChecks: (rc) => {
      rc.protection.required_status_checks.checks =
        rc.protection.required_status_checks.checks.filter((c) => c.context !== AGG);
      rc.protection.required_status_checks.checks.push({ context: 'cloud-gate', app_id: 15368 });
      return rc;
    },
  });
  assert.equal(status, SEAL, `the aggregator must resolve under its own key: ${token(out)}`);
  assert.match(out, /enforced through the REQUIRED status check "cloud-gate" on main/,
    'the job resolved must be cloud-gate itself, not the job declared above it');
  assert.match(token(out), /b=PASS/);
});

// ── M8 GENERALISED — the skip is gone, not special-cased ────────────────────
// A two-case list ("plain key, or key plus comment") would be a snapshot. The defect
// M8 exposed is that ANY unreadable line at job-key indent silently re-homes the keys
// below it, so the silent skip itself is removed: an unrecognised structural line is
// a refusal, never a guess. `cloud-gate: {}` is legal YAML this parser does not read.
test('wave 28: an unreadable line at job-key indent REFUSES instead of mis-attributing', () => {
  const root = synthRepo({ workflow: (src) =>
    src.replace(/^ {2}cloud-gate:$/m, '  cloud-gate: {}') });
  const { status, out } = run(['--ledger', FIX('ladder-no-waiver.json'), '--repo', root, '--guard-cmd', 'true']);
  assert.equal(status, INFRA);
  assert.match(out, /sits at job-key indent but is not a job key this parser can read/);
  assert.match(out, /attribute the keys below it to the PRECEDING job/);
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE INFRA-FAULT/);
});

// ── THE FOUR ARE LATENT ON THIS TREE, AND THAT IS ASSERTED, NOT ASSUMED ─────
// Criterion c1 as a test. Each mutator above asserts its own absence, but only over
// the source it is handed; this reads the COMMITTED cloud.yml once and states the
// whole claim in one place, so "latent, not live" reds the day it stops being true
// rather than being re-derived by whoever next reads the row.
test('wave 28: all four specimens are absent from the committed cloud.yml', () => {
  const src = readFileSync(CLOUD_WF, 'utf8');
  const block = jobsBlock(src);
  assert.doesNotMatch(block, /^#/m, 'M4: no column-0 comment inside jobs:');
  assert.doesNotMatch(src, /\$\{\{\s*always\(\)\s*\}\}/, 'M5: always() is spelled bare');
  assert.doesNotMatch(src, /\t/, 'M7: no tab anywhere in the file');
  assert.doesNotMatch(block, /^ {2}[A-Za-z0-9_.-]+:[ \t]*#/m, 'M8: no job key carries a trailing comment');
  // …and the controls, so a doesNotMatch above cannot pass because the haystack is empty.
  assert.match(block, /^ {2}cloud-gate:$/m, 'control: the jobs: block really was read');
  assert.match(src, /^#/m, 'control: the file DOES carry column-0 comments — above jobs:, where they are legal to this parser');
  assert.match(src, /^ {4}if: always\(\)$/m, 'control: the bare always() this suite rewraps really is there');
});

// ── WAVE 25 — THE TWO FROZEN REGISTERS ARE KEYED BY EPIC ────────────────────
//
// THE DEFECT, MEASURED AT a333e4b58 BEFORE THE FENCE:
//
//   node seal-predicate.mjs --ledger <sealable> --repo <root> --guard-cmd true \
//        --epic task-fb4fb869490b4213            # the deploy-reliability GOAL
//   -> exit 0
//   -> VERDICT: SEAL
//   -> VERDICT-TOKEN: SEAL-PREDICATE SEAL a=PASS b=PASS c=PASS … epic=task-fb4fb869490b4213
//   -> and in its body, Cloud Console's own rows, printed as that epic's:
//        ✓ gr-ops-platform-admin-emails  status=open
//          parent=cloud-console-hardening-epic in-epic-roster=false
//        ✓ CCH-D1-overview-refetch-storm  (rung 1)
//
// `PERMANENT_HUMAN_GATES` and `KNOWN_DEFECTS` were FLAT module constants and `--epic`
// parameterized clause (a) ONLY, so clauses b and c scored one epic's registers for
// every epic. The run even printed `in-epic-roster=false` on all three gates and passed
// them anyway.
//
// The registers are now selected by `--epic` out of `EPIC_REGISTERS`, an epic with no
// entry is REFUSED (`UNREGISTERED-EPIC`) before any clause, and every token carries
// `registers=` so a reader of the machine line knows which population produced b and c.
const DR_EPIC = 'task-fb4fb869490b4213';   // the deploy-reliability goal, unregistered here
const CCH_DEFECT_IDS = [
  'CCH-D1-overview-refetch-storm',
  'CCH-D2-session-peer-ip-is-the-docker-bridge',
  'CCH-D3-bearer-token-in-the-access-log',
  'CCH-D4-head-prober-gets-a-session-token',
  'CCH-D5-rate-limiter-sees-every-user-as-one',
  'CCH-D6-css-check-passes-on-deleted-code',
];
const CCH_GATE_IDS = [
  'gr-ops-platform-admin-emails',
  'gr-backlog-qr-live-scan-proof',
  'cch-hg-compose-network-recreation',
];

// c3 — THE FENCE IS ADDED, NO REGISTER CONTENT IS LOST. The six defect rows and the
// three gate ids must still be exactly the register this epic is judged on: same six,
// same three, same cardinalities on the disclosure line.
test('wave 25: the Cloud Console register survives the move to EPIC_REGISTERS intact', () => {
  const { status, out } = fixtureRun('sealable.json');
  assert.equal(status, SEAL, 'the registered epic still reaches a verdict');
  assert.match(out, /^CLAUSE \(b\) known user-facing defects — 6 registered$/m);
  for (const id of CCH_DEFECT_IDS) assert.match(out, new RegExp(`^  [✓◐] ${id}  \\(rung [12]`, 'm'), `${id} is still registered`);
  for (const id of CCH_GATE_IDS) assert.match(out, new RegExp(`^  ✓ ${id}  status=`, 'm'), `${id} is still disclosed`);
  // Cardinality, so a SEVENTH row silently added to the register reds here too.
  assert.equal(out.split('\n').filter((l) => /^  [✓✗] [a-z]/.test(l)).length, 3, 'exactly three human gates, no more');
  // And the disclosure line states the population b and c were scored over.
  assert.match(out, /^registers: clause \(b\) and bucket \(c\) are scored off the cloud-console-hardening-epic register — 6 registered defect\(s\), 3 permanent human gate\(s\)$/m);
});

// c0 — THE TOKEN STATES WHICH EPIC'S REGISTERS PRODUCED b AND c.
test('wave 25: every verdict token names the register that produced b and c', () => {
  assert.match(token(fixtureRun('sealable.json').out), / registers=cloud-console-hardening-epic /);
  assert.match(token(fixtureRun('sealable.json', ['--epic', DR_EPIC]).out), / registers=NONE /);
  // The ladder-only reading is clause (b) and nothing else, so it must name its register too.
  const ladder = run(['--ledger', withRequired('ladder-no-waiver.json'), '--repo', REPO, '--ladder-only']);
  assert.match(token(ladder.out), / registers=cloud-console-hardening-epic /);
  assert.match(ladder.out, /^registers: the ladder below is the cloud-console-hardening-epic register — 6 registered defect\(s\)$/m);
});

// c4 — THE REFUSAL IS RUN, AND ITS STDOUT IS READ.
test('wave 25: --epic naming an epic with NO register is REFUSED, and says why', () => {
  const { status, out } = fixtureRun('sealable.json', ['--epic', DR_EPIC]);
  assert.equal(status, REFUSED, 'nothing was measured, so this is exit 3 and never a verdict');
  assert.match(out, /^VERDICT: NO SEAL — REFUSED$/m);
  assert.doesNotMatch(out, /^VERDICT: SEAL$/m);
  assert.match(out, new RegExp(`REFUSED at .*, before any clause was evaluated: ${DR_EPIC} has no entry in EPIC_REGISTERS`));
  assert.match(out, /Registered epics: cloud-console-hardening-epic\./, 'the refusal names what IS registered');
  assert.match(out, /VERDICT-TOKEN: SEAL-PREDICATE REFUSED reason=UNREGISTERED-EPIC a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED/);
  // THE PIN THE ROW ASKED FOR, IN ITS OWN WORDS: a deploy-reliability run made before
  // DR's register is filed cannot print b=PASS. Not "does not today" — cannot: b is
  // UNEVALUATED on the only line that carries it.
  assert.doesNotMatch(out, /b=PASS/, 'a DR run before DR has a register must never print b=PASS');
  assert.doesNotMatch(out, /c=PASS/);
  // And it never got as far as another epic's rows.
  for (const id of CCH_DEFECT_IDS) assert.doesNotMatch(out, new RegExp(id), `${id} belongs to another epic and must not appear`);
  for (const id of CCH_GATE_IDS) assert.doesNotMatch(out, new RegExp(id), `${id} belongs to another epic and must not appear`);
  // The refusal fires BEFORE R1/R7 rather than letting an empty register wear their
  // sentence — "this epic was never registered" and "somebody gutted the register" are
  // different diagnoses, and the diagnosis is the whole value of a refusal.
  assert.doesNotMatch(out, /KNOWN_DEFECTS is empty/);
  assert.doesNotMatch(out, /PERMANENT_HUMAN_GATES is empty/);
});

// c1 — TWO EPICS, AND THE DEFECT/GATE SETS DIFFER. The same fixture, the same flags,
// one flag value apart: the registered epic is scored over six defects and three gates,
// the unregistered one over NOTHING. A register that answered the same for both is the
// defect this row was filed for.
test('wave 25: MUTATION — two epics, two different register populations', () => {
  const cch = fixtureRun('sealable.json');
  const dr = fixtureRun('sealable.json', ['--epic', DR_EPIC]);
  const idsIn = (out) => [...CCH_DEFECT_IDS, ...CCH_GATE_IDS].filter((id) => out.includes(id));
  assert.deepEqual(idsIn(cch.out), [...CCH_DEFECT_IDS, ...CCH_GATE_IDS], 'the registered epic sees all nine rows');
  assert.deepEqual(idsIn(dr.out), [], 'the unregistered epic sees none of them');
  assert.notEqual(cch.status, dr.status, `the two runs must not reach the same outcome (${cch.status} vs ${dr.status})`);
  assert.equal(cch.status, SEAL);
  assert.equal(dr.status, REFUSED);
});

// c5 — THE GUARD CAN LOSE. The mutation re-flattens the registers exactly as they stood
// at a333e4b58 — `REGISTER` resolved to the Cloud Console entry whatever `--epic` said,
// and `REGISTERED` was unconditionally true so no refusal could fire — and the run that
// this suite now asserts is a refusal becomes, verbatim, the contaminated SEAL.
test('wave 25: the contamination REPRODUCES on the old flat-register shape', () => {
  const flatten = (src) => replaceUnique(
    replaceUnique(src,
      'const REGISTERED = Object.prototype.hasOwnProperty.call(EPIC_REGISTERS, EPIC);',
      'const REGISTERED = true;'),
    'const REGISTER = REGISTERED ? EPIC_REGISTERS[EPIC] : null;',
    "const REGISTER = EPIC_REGISTERS['cloud-console-hardening-epic'];");
  const pre = mutatedRun(flatten,
    ['--ledger', withRequired('sealable.json'), '--repo', REPO, '--guard-cmd', 'true', '--epic', DR_EPIC]);
  // The old shape: exit 0, VERDICT: SEAL, b=PASS c=PASS, over an epic whose registers
  // this program has never held.
  assert.equal(pre.status, SEAL, `the mutation must reproduce the defect, or this proves nothing: ${pre.out}`);
  assert.match(pre.out, /^VERDICT: SEAL$/m);
  assert.match(token(pre.out), new RegExp(`SEAL a=PASS b=PASS c=PASS .*epic=${DR_EPIC}`));
  assert.match(pre.out, /CCH-D1-overview-refetch-storm/, 'another epic\'s defect, printed as this one\'s');
  assert.match(pre.out, /gr-ops-platform-admin-emails  status=\w+ parent=cloud-console-hardening-epic in-epic-roster=false/,
    'the run even prints the gate is not in this epic\'s roster and passes it anyway');
  // The SAME invocation against the committed file: refused, nothing certified.
  const now = fixtureRun('sealable.json', ['--epic', DR_EPIC]);
  assert.equal(now.status, REFUSED);
  assert.match(token(now.out), /REFUSED reason=UNREGISTERED-EPIC/);
});

// …AND THE FENCE IS A KEY LOOKUP ON THIS TABLE, NOT A PROTOTYPE WALK. `--epic
// constructor` resolves on Object.prototype to a truthy FUNCTION; a bare
// `EPIC_REGISTERS[EPIC]` would take it for a register, read `undefined` off it, and
// refuse with the WRONG code (EMPTY-DEFECT-REGISTER) — or, with a different downstream,
// throw. Two inherited names are driven because one could pass by accident.
test('wave 25: an inherited property name is NOT a registered epic', () => {
  for (const name of ['constructor', 'toString', '__proto__']) {
    const { status, out } = fixtureRun('sealable.json', ['--epic', name]);
    assert.equal(status, REFUSED, `--epic ${name} must be refused, not resolved off the prototype`);
    assert.match(out, /reason=UNREGISTERED-EPIC/, `--epic ${name} refuses with the register code, not a downstream one`);
  }
});

// ═══ WAVE 26 — CLAUSE (a) IS A SUBTREE, AND A POPULATION CAN SHRINK BY FILING ═══
//
// THE DEFECT, IN ONE SENTENCE: `fetchRoster` reads ONE `filter[parent_id]` level, and
// clause (a) was scored over that level alone — so reparenting live rows one step down,
// under a sibling that is already `done`, emptied the counted population without
// finishing a single row. A filing act, printed as `VERDICT: SEAL a=PASS orphans=0`.
//
// THE SAME BLINDNESS RAN THE OTHER WAY and produced a FALSE FAIL beside the false pass:
// a row correctly forwarded to a GRANDCHILD of the successor — the ordinary shape once a
// successor epic has waves — was absent from the successor's DIRECT roster and got
// printed under UNNAMED RESIDUE. Both halves are driven below, in both directions.
//
// THE MUTATION IS ONE LINE AND IT RECONSTRUCTS THE ONE-LEVEL READER EXACTLY: blind
// `subtreeOf` to a fixture's `subtrees` map and every walk collapses to its seed — the
// epic's direct `children`, the successor's direct `forwarded`. That is the pre-fix
// program, and the two fixtures are graded against it and against the committed file.
const oneLevel = (src) => {
  const out = replaceUnique(src, 'const map = (fixture && fixture.subtrees) || {};', 'const map = {};');
  assert.notEqual(out, src, 'the one-level mutation must actually apply');
  return out;
};
// A ledger fixture written on the fly, for shapes no committed fixture should carry (a
// parent CYCLE is not a tree and has no business sitting in the fixture directory).
const adHocLedger = (obj) => {
  const p = join(tmp('seal-pred-adhoc-'), 'ledger.json');
  writeFileSync(p, JSON.stringify({ requiredContexts: [AGG], ...obj }));
  return p;
};
const adHocRun = (obj, extra = []) =>
  run(['--ledger', adHocLedger(obj), '--repo', REPO, '--guard-cmd', 'true', ...extra]);
const SEALABLE = JSON.parse(readFileSync(FIX('sealable.json'), 'utf8'));

// c0 — THE FILING ACT SEALS THE ONE-LEVEL READER AND IS REFUSED BY THIS FILE.
test('wave 26: MUTATION — 69 rows reparented under a done sibling SEAL the one-level reader', () => {
  const ledger = withRequired('filing-act-reparent.json');
  const args = ['--ledger', ledger, '--repo', REPO, '--guard-cmd', 'true'];
  const pre = mutatedRun(oneLevel, args);
  // THE OLD TOKEN. Exit 0, over a population of ONE done row, with 69 open rows one
  // level below it that this reading never asked about.
  assert.equal(pre.status, SEAL, `the mutation must reproduce the defect, or this proves nothing: ${pre.out}`);
  assert.match(pre.out, /^VERDICT: SEAL$/m);
  assert.match(token(pre.out), /SEAL a=PASS b=PASS c=PASS orphans=0 /);
  assert.match(token(pre.out), /\broster=1\b/, 'the whole certified population was the done sink');

  // THE NEW TOKEN, same fixture, same flags.
  const now = run(args);
  assert.equal(now.status, NO_SEAL, 'a filing act must not seal');
  assert.match(now.out, /^VERDICT: NO SEAL$/m);
  assert.match(token(now.out), /NO-SEAL a=FAIL /);
  assert.match(token(now.out), /\borphans=69\b/, 'all 69 reparented rows are residue');
  assert.match(token(now.out), /\broster=70\b/, 'the population is the SUBTREE, not the level');
  assert.match(token(now.out), /\bdirect=1\b/, 'and the direct level is printed beside it');
  assert.match(token(now.out), /\bdepth=2 subtree-unread=0\b/);
  assert.match(now.out, /^depth: 2 level\(s\) walked \(cap 8\)  direct 1 \+ below 69 = 70  subtree-unread 0$/m,
    'the RELATION is printed as a relation — both numbers, of this run');
  assert.match(now.out, /✗ gr-fixture-reparented-01/, 'and the residue is named, not merely counted');
});

// c0 — THE WALK IS BOUNDED, AND A BOUND IT HIT IS A REFUSAL, NEVER A CLEAN READ.
test('wave 26: a subtree the walk could not descend REFUSES and names the nodes', () => {
  const capOne = (src) => {
    const out = replaceUnique(src, 'const ROSTER_MAX_DEPTH = 8;', 'const ROSTER_MAX_DEPTH = 1;');
    assert.notEqual(out, src, 'the depth-cap mutation must actually apply');
    return out;
  };
  const capped = mutatedRun(capOne,
    ['--ledger', withRequired('filing-act-reparent.json'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(capped.status, INFRA, 'a subtree it could not read is not a subtree it read and found clean');
  assert.match(capped.out, /could not be descended to the end/);
  assert.match(capped.out, /1 node\(s\) whose children were NEVER READ \[gr-fixture-done-sink\]/);
  assert.match(token(capped.out), /INFRA-FAULT .*code=SUBTREE-UNREAD/);
  // AND THE CONTROL: the very same fixture, at the committed cap, is READ — so the
  // refusal above is the cap firing and not the fixture being unreadable.
  const read = run(['--ledger', withRequired('filing-act-reparent.json'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(read.status, NO_SEAL);
  assert.match(token(read.out), /\bsubtree-unread=0\b/);
});

// task-8532dae7b075f4b3 CHANGED WHERE THIS IS CAUGHT, and the arm says so rather than
// hiding it. The cycle below lists `cyc-a` under the epic AND under `cyc-b` — two parents,
// which `parent_id` cannot emit — so the committed predicate now refuses the FIXTURE first
// (FIXTURE-TWO-PARENTS) and never walks it. With the assertions below unchanged that arm
// RED. The walk's own guard is still the defence for a LIVE store whose rosters disagree
// with each other (the same class as the wave-64..67 paging arms), and this is still the
// only arm that reaches it, so it is driven with the fixture refusal switched off.
test('wave 26: a parent CYCLE is named where it happens, not blamed on the depth cap', () => {
  const cycle = {
    successor: SEALABLE.successor, tasks: SEALABLE.tasks, gates: SEALABLE.gates,
    landed: SEALABLE.landed, unmeasuredWaivers: SEALABLE.unmeasuredWaivers, defectCommits: {},
    children: [{ _id: 'cyc-a', lifecycle_status: 'done' }],
    forwarded: [],
    subtrees: { 'cyc-a': [{ _id: 'cyc-b', lifecycle_status: 'done' }], 'cyc-b': [{ _id: 'cyc-a', lifecycle_status: 'done' }] },
  };
  const refused = adHocRun(cycle);
  assert.equal(refused.status, INFRA);
  assert.match(token(refused.out), /INFRA-FAULT .*code=FIXTURE-TWO-PARENTS/,
    'the committed program refuses the unproducible fixture before any walk');
  assert.match(refused.out, /cyc-a <- \{cloud-console-hardening-epic, cyc-b\}/);

  const { status, out } = mutatedRun((src) => replaceUnique(src, '    if (twoParents.length)\n', '    if (false)\n'),
    ['--ledger', adHocLedger(cycle), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(status, INFRA);
  assert.match(out, /is NOT A TREE: cyc-a was reached twice, the second time under cyc-b at depth 3/);
  assert.match(token(out), /INFRA-FAULT .*code=ROSTER-CYCLE/);
});

// c1 — FORWARDING RECURSES, AND THE FALSE FAIL IS DRIVEN IN BOTH DIRECTIONS.
//
// RE-CUT LEGALLY by task-8532dae7b075f4b3. The fixture used to list the deep row in the
// epic's `children` AND under the successor's wave — two parents — and this arm asserted
// the one-level reader's false FAIL as `a=FAIL orphans=1`. Over the LEGAL shape (the row
// under the successor's wave ONLY, the epic's claim carried by `priorCensus`) that
// assertion RED: the one-level reader still refuses to seal, but it reads `a=PASS
// … filing-events=1` — a correctly forwarded row charged as a DISAPPEARANCE, not as an
// orphan. A row with a forwarding address has left the epic's roster, so it cannot be an
// orphan of it; the false FAIL wave 26 fixed only exists, legally, in the anti-filing arm.
// And that arm consults the recursive walk only through wave 36's re-home line — so the
// last block below pins the other finding: WITHOUT re-home, recursion buys nothing on a
// legal ledger. Wave 26's recursion had no legal consumer until wave 36.
test('wave 26: MUTATION — a row forwarded to a GRANDCHILD read as an orphan', () => {
  // THE PRECONDITION, off the JSON: one parent, and it is the successor's wave.
  const fx = JSON.parse(readFileSync(FIX('forward-to-grandchild.json'), 'utf8'));
  const ROW = 'gr-fixture-forwarded-deep';
  assert.ok(!fx.children.some((c) => c._id === ROW), 'the precondition: the row is NOT in the epic\'s `children`');
  assert.ok(fx.subtrees['cch-fixture-successor-wave-1'].some((r) => r._id === ROW),
    'the precondition: it IS under the successor\'s first wave — a GRANDCHILD of the successor');
  assert.equal(fx.priorCensus[ROW], 'open', 'the precondition: the census remembers the epic owed it');

  const args = ['--ledger', withRequired('forward-to-grandchild.json'), '--repo', REPO, '--guard-cmd', 'true'];
  const pre = mutatedRun(oneLevel, args);
  assert.equal(pre.status, NO_SEAL, `the mutation must reproduce the false FAIL: ${pre.out}`);
  assert.match(token(pre.out), /\bfiling-events=1\b/);
  assert.match(pre.out, /^ {6}✗ gr-fixture-forwarded-deep {2}was=open now=open$/m,
    'the one-level reader charges a row that HAS a forwarding address as a disappearance');

  const now = run(args);
  assert.equal(now.status, SEAL, 'a row forwarded one level deeper is still forwarded');
  assert.match(token(now.out), /SEAL a=PASS .*\bfiling-events=0 re-homed=1\b/);
  assert.match(token(now.out), /\borphans=0\b/);
  assert.doesNotMatch(now.out, /✗ gr-fixture-forwarded-deep/);
  assert.match(now.out, /^forwarding: successor subtree 2 row\(s\) over 2 level\(s\)$/m,
    'and the successor subtree it consulted is printed, so the PASS names its own evidence');
  // The forwarded row is counted on the forwarding line, not exempted.
  assert.match(now.out, /^ {2}forwarded under successor : 1 {2}\(0 still in the epic's roster, 1 RE-HOMED out of it: gr-fixture-forwarded-deep\)$/m);

  // WITHOUT THE RE-HOME LINE the committed recursion reads the same NO SEAL as the
  // one-level reader: on a legal ledger the recursive walk's only consumer is re-home.
  const noReHomeRun = mutatedRun((src) => replaceUnique(src,
    "      if (forwarded.has(id)) { reHomed.push({ id, was, now: now || 'UNREADABLE' }); continue; }\n", ''), args);
  assert.equal(noReHomeRun.status, NO_SEAL);
  assert.match(noReHomeRun.out, /^forwarding: successor subtree 2 row\(s\) over 2 level\(s\)$/m,
    'the walk DID descend to the grandchild');
  assert.match(token(noReHomeRun.out), /\bfiling-events=1\b/, 'and nothing but re-home ever reads what it found');
});

// c2 — THE ANTI-FILING ARM. Recursion does NOT subsume it: this compares against what
// was COUNTED BEFORE, and the mutation pair is the whole proof that it can lose.
test('wave 26: a census row that LEFT the population without a transition blocks the seal', () => {
  const red = fixtureRun('census-departure.json');
  assert.equal(red.status, NO_SEAL, 'a population that shrank by filing is not one that was swept');
  assert.match(token(red.out), /\bcensus=fixture filing-events=1\b/);
  assert.match(red.out, /✗ gr-fixture-departed-1  was=open now=open/, 'the row is named, not counted');
  assert.match(red.out, /LEFT the counted population without a transition to done or cancelled/);
  // Clause (a) itself is CLEAN on this fixture — so the red is the arm's, and only the
  // arm's. Without this line the test could pass on an orphan nobody intended.
  assert.match(token(red.out), /a=PASS b=PASS c=PASS orphans=0 /);

  // THE OTHER DIRECTION, one field apart: the same departure, EARNED.
  const green = fixtureRun('census-departure-transitioned.json');
  assert.equal(green.status, SEAL);
  assert.match(token(green.out), /\bcensus=fixture filing-events=0\b/);
  assert.match(green.out, /✓ 0 filing event\(s\)/);
});

test('wave 26: MUTATION — dropping the arm from `ok` re-seals the filed row', () => {
  const drop = (src) => {
    const out = replaceUnique(src, '&& defectUnread.length === 0 && filingEvents.length === 0;',
                            '&& defectUnread.length === 0;');
    assert.notEqual(out, src, 'the arm mutation must actually apply');
    return out;
  };
  const pre = mutatedRun(drop,
    ['--ledger', withRequired('census-departure.json'), '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(pre.status, SEAL, 'without the arm the filed row seals — which is what the arm is for');
  assert.match(token(pre.out), /SEAL a=PASS/);
  // …and it STILL prints filing-events=1. A field a verdict ignores is the shape this
  // row was filed against: the number was legible and nothing acted on it.
  assert.match(token(pre.out), /\bfiling-events=1\b/);
});

test('wave 26: with NO census the arm is NOT RUN, and no green claims it passed', () => {
  const { status, out } = fixtureRun('sealable.json');
  assert.equal(status, SEAL);
  assert.match(token(out), /\bcensus=NONE filing-events=0\b/);
  assert.match(out, /NOT RUN — no census\. A population can shrink by filing and this run cannot tell\./,
    'an arm that did not run says so IN the output, not only in a field');
});

test('wave 26: a census file with no `rows` object is refused, never read as empty', () => {
  const p = join(tmp('seal-pred-census-'), 'census.json');
  writeFileSync(p, JSON.stringify({ epic: 'cloud-console-hardening-epic' }));
  const { status, out } = fixtureRun('sealable.json', ['--census', p]);
  assert.equal(status, INFRA, 'a census this run could not read is not a census it read and found clean');
  assert.match(out, /carries no `rows` object/);
  assert.match(token(out), /code=CENSUS-UNREADABLE/);
  // The positive control: the SAME flag with a real census is read and scored.
  const ok = join(tmp('seal-pred-census-'), 'census.json');
  writeFileSync(ok, JSON.stringify({ epic: 'cloud-console-hardening-epic', captured_at: '2026-09-11', rows: { 'gr-fixture-gone': 'open' } }));
  const scored = fixtureRun('sealable.json', ['--census', ok]);
  assert.equal(scored.status, NO_SEAL);
  assert.match(token(scored.out), /\bfiling-events=1\b/);
  assert.match(scored.out, /✗ gr-fixture-gone  was=open now=UNREADABLE/,
    'a row that left and cannot be resolved is not a proven transition');
});

// c3 — PAID BY #17798 (R8 UNREGISTERED-EPIC), PINNED HERE ON THE LADDER-ONLY PATH.
// Wave 25 pinned the refusal on the FIXTURE path and pinned `registers=` on a
// ladder-only reading of a REGISTERED epic. Neither run is this one: `--ladder-only`
// with an UNREGISTERED `--epic` is the invocation the row named, and nothing held it.
test('wave 26: --ladder-only with an unregistered --epic is REFUSED, not read', () => {
  const { status, out } = run(['--ladder-only', '--repo', REPO, '--epic', 'totally-fake-epic-xyz']);
  assert.equal(status, REFUSED, 'exit 3 — nothing was measured, so nothing may be quoted');
  assert.match(token(out), /REFUSED reason=UNREGISTERED-EPIC a=UNEVALUATED b=UNEVALUATED c=UNEVALUATED epic=totally-fake-epic-xyz registers=NONE /);
  assert.doesNotMatch(out, /LADDER-ONLY/, 'no reading may be printed off a register this run never held');
  assert.doesNotMatch(out, /b-clean=/, 'the six Cloud Console rungs may not be scored under another epic\'s label');
  for (const id of CCH_DEFECT_IDS) assert.doesNotMatch(out, new RegExp(id), `${id} belongs to another epic`);
  // AND THE CONTROL, one flag value apart: the registered epic DOES get a reading.
  const read = run(['--ladder-only', '--repo', REPO, '--epic', EPIC]);
  assert.equal(read.status, SEAL);
  assert.match(token(read.out), /LADDER-ONLY .* registers=cloud-console-hardening-epic /);
});

// c2 — THE COMMITTED CENSUS IS THE REGISTER, AND IT IS READ BY THE PROGRAM, NOT BY EYE.
test('wave 26: the committed census for this epic parses and the predicate can load it', () => {
  const path = join(HERE, 'fixtures', 'seal-predicate', 'census', `${EPIC}.json`);
  const c = JSON.parse(readFileSync(path, 'utf8'));
  assert.equal(c.epic, EPIC, 'the census names the epic it was captured for');
  assert.match(c.captured_at, /^\d{4}-\d{2}-\d{2}/, 'a census with no capture date dates nothing');
  const ids = Object.keys(c.rows);
  assert.ok(ids.length > 0, 'an empty census would pass by construction');
  for (const id of ids) {
    assert.equal(typeof c.rows[id], 'string', `${id} carries no lifecycle_status`);
    assert.ok(!['done', 'cancelled'].includes(c.rows[id]),
      `${id} was already closed at capture — a closed row can never be a filing event, so recording it only grows the file`);
  }
  // AND THE PROGRAM READS IT. Pointed at a fixture whose population is three rows, every
  // census id is a departure — which is the loud proof that the file is loadable, keyed
  // by _id, and scored, rather than merely well-formed JSON sitting in the tree.
  const { status, out } = fixtureRun('sealable.json', ['--census', path]);
  assert.equal(status, NO_SEAL);
  assert.match(token(out), new RegExp(`census=${EPIC} filing-events=${ids.length}\\b`));
  assert.match(out, new RegExp(`✗ ${ids[0]}  was=${c.rows[ids[0]]} now=`));
});

// ═══ WAVE 69 — A STALE TREE IS A TREE THIS PROGRAM DID NOT READ ═══════════════════════
//
// THE THIRD SIGHTING OF ONE DISEASE. Wave 27 gave the predicate a root guard because five
// clause-(b) legs resolve under `--repo` and each reports its own miss as a DEFECT
// sentence, so a wrong DIRECTORY printed six false claims about the PRODUCT. The ancestry
// legs read `origin/main`; the guard files, the workflow file and every `measured_by`
// path are read off the WORKING TREE. A tree that is merely BEHIND therefore scores
// today's frozen register against an older tree — the identical failure one fact over,
// and it is the DATE rather than the path.
//
// MEASURED BEFORE THIS LEG EXISTED, by the row that filed it: the same binary in one
// session printed `b=FAIL` with four failing register entries from a 678-commit-stale
// primary checkout and `b=PASS` from a tree at `origin/main`. It is SYMMETRIC — a stale
// tree can also carry a guard whose register entry was since rewritten and read a false
// `b=PASS` — so this is not a fail-closed accident that could be left alone.
//
// THE FIXTURE IS A REAL GIT REPOSITORY, built here, with a real `refs/remotes/origin/main`
// written by `update-ref`. No network, no second clone, no dependence on where THIS
// checkout happens to sit — a test whose N came from the tree it runs in would measure the
// campaign's merge rate rather than the leg.
function synthRepoBehind(n) {
  const root = synthRepo({});
  const g = (...a) => {
    const r = spawnSync('git', ['-C', root, ...a], { encoding: 'utf8' });
    assert.equal(r.status, 0, `git ${a.join(' ')} failed, so this fixture measured nothing: ${r.stderr}`);
    return r.stdout.trim();
  };
  g('init', '--quiet', '-b', 'main');
  g('config', 'user.email', 'seal-predicate-test@invalid');
  g('config', 'user.name', 'seal predicate test');
  g('add', '-A');
  g('commit', '--quiet', '--no-gpg-sign', '-m', 'base');
  const base = g('rev-parse', 'HEAD');
  for (let i = 0; i < n; i += 1) {
    writeFileSync(join(root, 'moved-ahead.txt'), `${i}\n`);
    g('add', 'moved-ahead.txt');
    g('commit', '--quiet', '--no-gpg-sign', '-m', `ahead ${i}`);
  }
  if (n) g('update-ref', 'refs/remotes/origin/main', g('rev-parse', 'HEAD'));
  else g('update-ref', 'refs/remotes/origin/main', base);
  g('checkout', '--quiet', '--detach', base);
  // THE PRECONDITION OF THE CONTROL, asserted rather than assumed: a `git init` that
  // half-worked, or an `update-ref` that wrote nothing, would leave a tree that is 0
  // behind, and every assertion below would then pass for the WRONG reason.
  const behind = g('rev-list', '--count', 'HEAD..origin/main');
  assert.equal(behind, String(n), `the fixture is ${behind} behind, not the ${n} this case is about`);
  return root;
}

test('wave 69: a --repo BEHIND origin/main is an INFRA FAULT that NAMES THE COUNT, never a b letter', () => {
  const root = synthRepoBehind(7);
  const { status, out } = run(['--ladder-only', '--repo', root]);
  assert.equal(status, INFRA, 'a stale tree is an environment fact, so it may not travel in a verdict code');
  assert.match(out, /INFRA FAULT at /);
  assert.match(out, /is 7 commit\(s\) BEHIND origin\/main \(`git rev-list --count HEAD\.\.origin\/main` = 7\)/,
    'the count is the whole finding: "stale" without a number is unactionable and unreproducible');
  assert.match(token(out), /INFRA-FAULT a=UNKNOWN b=UNKNOWN c=UNKNOWN epic=\S+ code=REPO-BEHIND-ORIGIN-MAIN/,
    'the code is APPENDED AFTER epic=, exactly as UNREADABLE-REPO-ROOT is, so the clause letters keep their run');
  assert.match(out, /does NOT fetch/, 'the leg states its own ceiling: a stale origin/main ref reads 0 and is invisible');
  // NOT ONE clause-(b) row may be rendered off a tree whose date makes every one of them
  // a claim about yesterday. Counted over RENDERED rows, never over vocabulary — the
  // refusal deliberately QUOTES the sentence it prevents.
  assert.doesNotMatch(out, /^ {2}[✗◐✓·] CCH-D/m, 'no register entry may be scored against a tree this program declined to read');
  assert.doesNotMatch(out, /LADDER-ONLY/, 'no reading may be printed off a read that never happened');
  assert.doesNotMatch(out, /VERDICT: NO SEAL/, 'an infra fault is never a verdict');

  // MUTATION CONTROL — remove ONLY this leg and the IDENTICAL run over the IDENTICAL
  // stale tree walks straight into the ladder, which is the pre-fix behaviour the filing
  // measured at 678 commits behind. Without this the case above would be green for any
  // reason at all, including a fixture the predicate refused one leg earlier.
  const unguarded = mutatedRun(
    (src) => replaceUnique(src, '  assertRepoNotBehindOriginMain();\n', ''),
    ['--ladder-only', '--repo', root]);
  assert.notEqual(unguarded.status, INFRA, 'with the leg gone the stale tree is no longer refused');
  assert.doesNotMatch(unguarded.out, /REPO-BEHIND-ORIGIN-MAIN/);
  assert.match(token(unguarded.out), /LADDER-ONLY b-rungs=/,
    'and it scores a b reading off a tree 7 commits out of date — the defect, reproduced');
});

test('wave 69: 0 behind PROCEEDS, and an UNREADABLE comparison is not a stale tree', () => {
  // (a) THE NEGATIVE CONTROL. A leg that refuses every tree measures nothing, so the same
  // fixture builder at n=0 must reach the ladder.
  const current = run(['--ladder-only', '--repo', synthRepoBehind(0)]);
  assert.notEqual(current.status, INFRA, 'a tree AT origin/main is exactly the tree this program wants');
  assert.doesNotMatch(current.out, /REPO-BEHIND-ORIGIN-MAIN/);
  assert.match(token(current.out), /LADDER-ONLY b-rungs=/, 'and it reaches the reading');

  // (b) NO `origin/main` AT ALL — actions/checkout@v4's depth-1 default, which is what
  // `console-unit` runs on every push. `rev-list` cannot answer, so this leg says NOTHING
  // and clause (b) keeps its own, far more precise discrimination (MISSING-REF /
  // HISTORY-UNAVAILABLE / `b-unavailable=N/M`). Refusing here would red the BLOCKING
  // Console gate for an environment fact, which is the trap charter D335 already names.
  const noRef = synthRepoBehind(3);
  const del = spawnSync('git', ['-C', noRef, 'update-ref', '-d', 'refs/remotes/origin/main'], { encoding: 'utf8' });
  assert.equal(del.status, 0, `update-ref -d failed, so this control measured nothing: ${del.stderr}`);
  const probe = spawnSync('git', ['-C', noRef, 'rev-list', '--count', 'HEAD..origin/main'], { encoding: 'utf8' });
  assert.notEqual(probe.status, 0, 'the precondition: with the ref gone the comparison CANNOT be made');
  const unreadable = run(['--ladder-only', '--repo', noRef]);
  assert.notEqual(unreadable.status, INFRA, 'an unanswerable comparison is not a finding about the tree');
  assert.doesNotMatch(unreadable.out, /REPO-BEHIND-ORIGIN-MAIN/,
    'silence, not a blunter sentence over the top of clause (b)\'s precise one');
  assert.match(token(unreadable.out), /LADDER-ONLY b-rungs=.* b-unavailable=[1-9]/,
    'and the condition is carried where it already was: in b-unavailable, in letters, at exit 0');

  // (c) THE FIXTURE PATH IS NOT SUBJECT TO IT, for the same reason Leg 2 is not: `--ledger`
  // stands `landed` in for every ancestry read, and twelve rung-2 leg cases drive a
  // deliberately synthetic root. A staleness leg on both paths would red them for
  // measuring something else entirely.
  const fixtured = run(['--ledger', FIX('sealable.json'), '--repo', synthRepoBehind(9)]);
  assert.doesNotMatch(fixtured.out, /REPO-BEHIND-ORIGIN-MAIN/, 'a ledger fixture reads no tree date');
});

// ONE WORLD PER RUN — the pin, driven at both polarities (task-76866f421d2b91c9).
//
// The mid-run move, compressed into one spawn: a synthetic repo starts AT origin/main,
// the caller records that sha, then origin/main moves one commit ahead — another lane's
// merge. Unpinned, the predicate re-reads the live ref and refuses (the 46-red shape).
// Pinned to the sha recorded before the move, it measures the world it started in.
test('ONE WORLD: an origin/main PINNED before a mid-run move is the one read; unpinned, the move refuses', () => {
  const root = synthRepoBehind(0);
  const g = (...a) => {
    const r = spawnSync('git', ['-C', root, ...a], { encoding: 'utf8' });
    assert.equal(r.status, 0, `git ${a.join(' ')} failed, so this case measured nothing: ${r.stderr}`);
    return r.stdout.trim();
  };
  const atStart = g('rev-parse', 'refs/remotes/origin/main');
  const merged = g('commit-tree', 'HEAD^{tree}', '-p', atStart, '-m', 'another lane merged mid-run');
  g('update-ref', 'refs/remotes/origin/main', merged);
  assert.equal(g('rev-list', '--count', 'HEAD..origin/main'), '1', 'the precondition: the live ref really moved one ahead');

  const base = { ...process.env };
  delete base.SEAL_ORIGIN_MAIN_PIN;
  delete base.SEAL_ORIGIN_MAIN_PIN_REPO;
  const spawnWith = (extra, path = PREDICATE) => {
    const r = spawnSync('node', [path, '--ladder-only', '--repo', root],
      { encoding: 'utf8', timeout: 120000, env: { ...base, ...extra } });
    assert.notEqual(r.status, null, `the predicate produced no exit status (signal ${r.signal})`);
    return { status: r.status, out: `${r.stdout}${r.stderr}` };
  };
  const pinned = { SEAL_ORIGIN_MAIN_PIN: atStart, SEAL_ORIGIN_MAIN_PIN_REPO: root };

  // RED WITHOUT THE PIN — the live read sees the move and refuses. This is the arm-by-arm
  // red the suite used to print N times over one merge.
  const live = spawnWith({});
  assert.equal(live.status, INFRA);
  assert.match(token(live.out), /code=REPO-BEHIND-ORIGIN-MAIN/);

  // GREEN WITH IT — same tree, same move, measured against the sha the caller held.
  const held = spawnWith(pinned);
  assert.notEqual(held.status, INFRA, `a pinned run is not refused for a move after its start: ${token(held.out)}`);
  assert.doesNotMatch(held.out, /REPO-BEHIND-ORIGIN-MAIN/);
  assert.match(token(held.out), /LADDER-ONLY b-rungs=/, 'and it reaches the reading');

  // SCOPED — a pin for ANOTHER repository binds nothing here, so the live move refuses again.
  const elsewhere = spawnWith({ ...pinned, SEAL_ORIGIN_MAIN_PIN_REPO: tmp('seal-pred-pin-elsewhere-') });
  assert.equal(elsewhere.status, INFRA);
  assert.match(token(elsewhere.out), /code=REPO-BEHIND-ORIGIN-MAIN/);

  // A BAD PIN IS REFUSED BY NAME, never silently replaced by the live ref.
  for (const [why, env] of [
    ['half-set', { SEAL_ORIGIN_MAIN_PIN: atStart }],
    ['not a sha', { ...pinned, SEAL_ORIGIN_MAIN_PIN: 'origin/main' }],
    ['absent from the store', { ...pinned, SEAL_ORIGIN_MAIN_PIN: 'f'.repeat(40) }],
  ]) {
    const bad = spawnWith(env);
    assert.equal(bad.status, INFRA, `${why}: an unreadable pin is an infra fault`);
    assert.match(token(bad.out), /code=ORIGIN-MAIN-PIN-UNREADABLE/, `${why}: named by its own code`);
  }

  // MUTATION CONTROL — ignore the pin and the pinned run refuses on the move again, so the
  // green above is the pin's doing and not the fixture's.
  const src = readFileSync(PREDICATE, 'utf8');
  const blind = replaceUnique(src, "const ORIGIN_MAIN = ORIGIN_MAIN_PIN || 'origin/main';", "const ORIGIN_MAIN = 'origin/main';");
  const blindPath = join(tmp('seal-pred-pin-blind-'), 'blind.mjs');
  writeFileSync(blindPath, blind);
  const unheld = spawnWith(pinned, blindPath);
  assert.equal(unheld.status, INFRA, 'with the pin ignored, the move refuses the pinned run too');
  assert.match(token(unheld.out), /code=REPO-BEHIND-ORIGIN-MAIN/);

  // AND THIS SUITE EXPORTED ITS OWN PIN — resolved once at load, scoped to REPO — whenever
  // origin/main resolved then. Without that every other arm is back on the live ref.
  if (ORIGIN_MAIN_AT_LOAD) {
    assert.equal(process.env.SEAL_ORIGIN_MAIN_PIN, ORIGIN_MAIN_AT_LOAD);
    assert.equal(process.env.SEAL_ORIGIN_MAIN_PIN_REPO, REPO);
  } else {
    assert.equal(process.env.SEAL_ORIGIN_MAIN_PIN, undefined, 'no ref at load, no pin: the depth-1 runner keeps its live read');
  }
});

// ═══════════════════════════════════════════════════════════════════════════
// WAVE 36 — THE FORWARDED BUCKET WAS STRUCTURALLY UNREACHABLE
//
// THE DEFECT, from the source. `forwarded` was built from a subtree walk of the
// SUCCESSOR; the classify loop ran over `residue`, drawn from `children`, the subtree
// walk of the EPIC. R4 forbids `successor === epic`, R6 forbids a successor whose
// parent chain reaches the epic, R9 (task-5f6267283fe7a277) forbids a successor ABOVE the
// epic — which R4 and R6 alone let through — and `parent_id` is ONE field — so on every
// invocation those refusals ALLOW, the two sets are disjoint BY CONSTRUCTION and `fwd` could only
// ever print 0. Measured live 2026-09-20 at 149119d00: twelve rows re-parented onto the
// successor with `bp task move` and read back on the successor's roster, and the next
// run printed `forwarded under successor : 0` while the anti-filing arm named the same
// twelve as having LEFT the population without a transition.
//
// WHY THAT IS A SEAL-CORRECTNESS PROBLEM AND NOT COSMETICS: "forward the residue to a
// named address" and "empty the roster by re-parenting" reached the reader in IDENTICAL
// letters, which makes charter D93's paced, partially-forwarded roster inexpressible —
// the only path to a=PASS was live==0 AND considering==0, the all-or-nothing pressure
// D93/D94/D83 exist to relieve.
//
// THE FENCES ARE NOT TOUCHED. R4 and R6 stay exactly as committed: relaxing either one
// to make the intersection non-empty is the one-flag path to a false PASS they were
// added to close (83 live rows -> `forwarded: 79`, `orphans: 0`, `a=PASS`). The fix is
// WHICH POPULATION IS CLASSIFIED — the prior census is the only register that remembers
// the epic ever owed a row that has since left its subtree.
//
// THE FIXTURES ARE LEGAL, and that word is load-bearing. `forward-to-grandchild.json`
// reaches `fwd > 0` only by placing one `_id` in BOTH the epic's `children` and the
// successor's `subtrees` — a world with two parents for one row, which the live ledger
// cannot produce. The wave-36 fixtures place the re-homed row under the successor and
// NOWHERE else, which is the shape a real `bp task move` leaves behind.
const W36_REPARENT = 'reparent-to-successor.json';
const W36_PACED = 'paced-forwarding.json';
// THE PRE-FIX CLASSIFICATION, reconstructed in one line: delete the re-home arm and
// every census departure is charged as a disappearance again.
const noReHome = (src) => {
  const out = replaceUnique(src,
    "      if (forwarded.has(id)) { reHomed.push({ id, was, now: now || 'UNREADABLE' }); continue; }\n", '');
  assert.notEqual(out, src, 'the no-re-home mutation must actually apply');
  return out;
};

// c1 — THE ARM THAT REDS IF THE FORWARDED BUCKET IS UNREACHABLE.
test('wave 36: a legally re-homed row REACHES the forwarded bucket (and could not before)', () => {
  // THE PRECONDITION, asserted rather than assumed: the re-homed row is under the
  // successor and is NOT in the epic's own roster. Were it in both, this fixture would
  // describe a row with two parents and would prove nothing about the live ledger.
  const fx = JSON.parse(readFileSync(FIX(W36_REPARENT), 'utf8'));
  const ROW = 'gr-fixture-reparented-to-successor';
  assert.ok(!fx.children.some((c) => c._id === ROW),
    'the precondition: a re-parented row has LEFT the epic\'s roster — it is not in `children`');
  assert.ok(Object.values(fx.subtrees).some((rows) => rows.some((r) => r._id === ROW)),
    'the precondition: and it IS somewhere under the successor');
  assert.equal(fx.priorCensus[ROW], 'open', 'the precondition: the census remembers the epic owed it');

  // RED ON THE OLD CLASSIFICATION. forwarded stays 0 over a row that has an address,
  // and the row is charged as a filing event — the two acts in one set of letters.
  const args = ['--ledger', withRequired(W36_REPARENT), '--repo', REPO, '--guard-cmd', 'true'];
  const pre = mutatedRun(noReHome, args);
  assert.equal(pre.status, NO_SEAL, `the mutation must reproduce the defect: ${pre.out}`);
  assert.match(pre.out, /^ {2}forwarded under successor : 0$/m,
    'THE DEFECT: the bucket prints 0 over a row that IS under the successor');
  assert.match(token(pre.out), /\bfiling-events=1\b/);
  assert.doesNotMatch(pre.out, /\bre-homed=/, 'and nothing in the old letters tells the two acts apart');
  assert.match(pre.out, new RegExp(`✗ ${ROW}`),
    'a correct forwarding, printed with the same ✗ as a disappearance');

  // GREEN ON THE COMMITTED FILE, same fixture, same flags.
  const now = run(args);
  assert.equal(now.status, SEAL, `a row forwarded by re-parenting is forwarded: ${now.out}`);
  assert.match(now.out, /^ {2}forwarded under successor : 1 {2}\(0 still in the epic's roster, 1 RE-HOMED out of it: gr-fixture-reparented-to-successor\)$/m,
    'forwarded>0 — the bucket is REACHABLE, and it names the row and which half it came from');
  assert.match(token(now.out), /\bfiling-events=0 re-homed=1\b/);
  assert.doesNotMatch(now.out, new RegExp(`✗ ${ROW}`), 'and it is no longer charged as a departure');
  // c0, in its own words: forwarded, not an orphan, not only an anti-filing departure.
  assert.match(token(now.out), /\borphans=0\b/);
  assert.match(now.out, /Sealed 3 children of cloud-console-hardening-epic: 2 evidence-closed, 1 forwarded by name/,
    'and the SCOPE paragraph counts it too, so the green says what it certified');
});

// c2 — THE TWO DEPARTURES, IN DIFFERENT LETTERS. A paced roster (D93, ~10 rows a wave)
// is only expressible if "re-homed under the successor" and "vanished without a
// transition" do not read identically.
test('wave 36: a PACED roster reads re-homed and vanished in different letters', () => {
  const args = ['--ledger', withRequired(W36_PACED), '--repo', REPO, '--guard-cmd', 'true'];

  // THE OLD LETTERS: three departures, one bucket, one ✗ apiece. Two of them were
  // correctly forwarded and the reader cannot tell which.
  const pre = mutatedRun(noReHome, args);
  assert.equal(pre.status, NO_SEAL);
  // The mutation changes the CLASSIFICATION, not the wording, so the assertion is on
  // where the rows land: all three in the one blocking bucket, none re-homed.
  assert.match(pre.out, /^ {2}FILING EVENT\(S\) : 3 —/m);
  assert.doesNotMatch(pre.out, /RE-HOMED UNDER/, 'pre-fix there is no second class to land in');
  assert.match(pre.out, /^ {2}forwarded under successor : 0$/m,
    'and the bucket that should have held two of them prints 0');
  assert.match(pre.out, /✗ gr-fixture-paced-1/);
  assert.match(pre.out, /✗ gr-fixture-paced-2/);
  assert.match(pre.out, /✗ gr-fixture-vanished/);
  assert.match(token(pre.out), /\bfiling-events=3\b/,
    'THE DEFECT: an honest paced forwarding is scored identically to a swept population');

  // THE NEW LETTERS: two rows under RE-HOMED with →, one under FILING EVENT(S) with ✗.
  const now = run(args);
  assert.equal(now.status, NO_SEAL, 'the one true disappearance still blocks the seal');
  assert.match(now.out, /^ {2}✓ RE-HOMED UNDER cch-fixture-successor-epic : 2 —/m);
  assert.match(now.out, /^ {6}→ gr-fixture-paced-1 {2}was=open now=open$/m);
  assert.match(now.out, /^ {6}→ gr-fixture-paced-2 {2}was=open now=in_progress$/m);
  assert.match(now.out, /^ {2}FILING EVENT\(S\) : 1 — left the population with NO transition to done\/cancelled and NO forwarding address under cch-fixture-successor-epic$/m);
  assert.match(now.out, /^ {6}✗ gr-fixture-vanished {2}was=open now=open$/m);
  // The two acts are told apart by SYMBOL, by HEADING and in the machine token.
  assert.doesNotMatch(now.out, /✗ gr-fixture-paced-/, 'a re-homed row never wears the disappearance mark');
  assert.doesNotMatch(now.out, /→ gr-fixture-vanished/, 'and a disappearance never wears the forwarding arrow');
  assert.match(token(now.out), /\bfiling-events=1 re-homed=2\b/);
  assert.match(now.out, /^ {2}forwarded under successor : 2 {2}\(0 still in the epic's roster, 2 RE-HOMED out of it: gr-fixture-paced-1, gr-fixture-paced-2\)$/m);
  // And the partition arithmetic stays checkable: re-homed rows are NOT residue.
  assert.match(now.out, /^ {2}── buckets partition residue: 0 \+ 0 \+ 0 \+ 0 = 0$/m);
  assert.match(now.out, /^ {5}\(\+2 re-homed row\(s\) are NOT in residue/m);
});

// THE INVARIANT, DRIVEN: clause (a) must still FAIL over genuinely unaddressed residue.
// A re-home arm that lowered that bar would have traded a dead bucket for a false green,
// which is the exact trade R4 and R6 were written to refuse.
test('wave 36: the re-home arm cannot rescue unaddressed residue, and R4/R6 are untouched', () => {
  // (a) An orphan is still an orphan with the arm in place.
  const orphan = fixtureRun('orphan-residue.json');
  assert.equal(orphan.status, NO_SEAL, 'unaddressed residue still fails clause (a)');
  assert.match(token(orphan.out), /NO-SEAL a=FAIL /);
  assert.doesNotMatch(orphan.out, /\bre-homed=/, 'and no re-home count is claimed where nothing was re-homed');

  // (b) A departure with NO forwarding address is still a filing event.
  const gone = fixtureRun('census-departure.json');
  assert.equal(gone.status, NO_SEAL);
  assert.match(token(gone.out), /\bcensus=fixture filing-events=1\b/);
  assert.doesNotMatch(token(gone.out), /\bre-homed=/);

  // (c) THE FENCES, READ OFF THE COMMITTED SOURCE. This row's fix was explicitly not
  // allowed to widen them, so the two refusals are asserted to still fire.
  const self = fixtureRun('self-successor.json');
  assert.equal(self.status, REFUSED, 'R4 still refuses a successor that IS the epic');
  assert.match(token(self.out), /REFUSED reason=SELF-SUCCESSOR/);
});


// ── task-8532dae7b075f4b3 · A FIXTURE `parent_id` COULD NOT EMIT IS REFUSED, NEVER SCORED ──
//
// THE DEFECT. The wave-36 block above says the fixtures are LEGAL and asserts that
// precondition for its own two. Nothing asserted it for the rest: `forward-to-grandchild.json`,
// `considering-forwarded.json` and `orphan-residue.json` each listed one `_id` under TWO
// parents (the epic's `children` AND the successor), and the first two were the only
// fixtures that ever scored the in-roster `forwarded` bucket above zero — the bucket R4/R6/R9
// make empty on every legal invocation. Their arms were green over a world that cannot
// exist, which is the one kind of green that could never have caught the bucket being dead.
//
// THE FIX IS IN THE PROGRAM, not only here: the predicate refuses such a fixture with
// INFRA `FIXTURE-TWO-PARENTS` before any refusal or clause, so a future fixture cannot buy
// a verdict by being unproducible, whichever arm loads it. The arms below drive that
// refusal in both directions, prove it load-bearing by mutation, and derive the population
// from the directory rather than from a list.
const plantSecondParent = (name, row, status) => {
  const fx = JSON.parse(readFileSync(FIX(name), 'utf8'));
  assert.ok(!fx.children.some((c) => c._id === row), `the plant must ADD a parent: ${row} is already in ${name}'s children`);
  fx.children = [...fx.children, { _id: row, lifecycle_status: status }];
  fx.requiredContexts = [AGG];
  const p = join(tmp('seal-pred-two-parents-'), name);
  writeFileSync(p, JSON.stringify(fx));
  return p;
};

test('task-8532: a fixture listing one _id under TWO parents is REFUSED by name — and its legal twin still seals', () => {
  // GREEN: the wave-36 fixture exactly as committed — one parent per row.
  const legal = fixtureRun(W36_REPARENT);
  assert.equal(legal.status, SEAL, `the legal fixture must still seal: ${token(legal.out)}`);
  assert.doesNotMatch(legal.out, /FIXTURE-TWO-PARENTS/);

  // RED: the same fixture with ONE row added — the re-homed row ALSO in the epic's
  // `children`, which is the shape `forward-to-grandchild.json` carried until this row.
  const planted = run(['--ledger', plantSecondParent(W36_REPARENT, 'gr-fixture-reparented-to-successor', 'open'),
    '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(planted.status, INFRA, `a world with a two-parent row is not a world: ${token(planted.out)}`);
  assert.match(token(planted.out), /INFRA-FAULT .*code=FIXTURE-TWO-PARENTS/);
  assert.match(planted.out,
    /gr-fixture-reparented-to-successor <- \{cloud-console-hardening-epic, cch-fixture-successor-wave-1\}/,
    'the refusal names the row AND both parents');
  assert.doesNotMatch(planted.out, /^VERDICT: /m, 'nothing is scored over it');
});

test('task-8532: the `forwarded`-seed spelling of a second parent is refused too — and R4 is not mistaken for it', () => {
  // The exact pre-fix shape of `considering-forwarded.json`: the row in the epic's
  // `children` AND in the successor's direct roster.
  const planted = run(['--ledger', plantSecondParent('considering-forwarded.json', 'gr-fixture-considering-1', 'considering'),
    '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(planted.status, INFRA);
  assert.match(token(planted.out), /INFRA-FAULT .*code=FIXTURE-TWO-PARENTS/);
  assert.match(planted.out, /gr-fixture-considering-1 <- \{cloud-console-hardening-epic, cch-fixture-successor-epic\}/);

  // A successor that IS the epic lists its rows under ONE id twice, not under two
  // parents — so `self-successor.json` still reaches R4, whose refusal it exists to pin.
  const self = fixtureRun('self-successor.json');
  assert.equal(self.status, REFUSED);
  assert.match(token(self.out), /REFUSED reason=SELF-SUCCESSOR/);
});

test('task-8532 MUTATION: with the refusal removed, the planted two-parent world SCORES a green', () => {
  const planted = plantSecondParent('considering-forwarded.json', 'gr-fixture-considering-1', 'considering');
  // The planted row sits in BOTH walks, so R9 (task-5f6267283fe7a277) now refuses it as an
  // overlap too. With only the two-parent refusal gone, R9 answers; with both gone, the
  // world buys the green this arm exists to show.
  const noTwoParents = (src) => replaceUnique(src, '    if (twoParents.length)\n', '    if (false)\n');
  const backstop = mutatedRun(noTwoParents, ['--ledger', planted, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(backstop.status, REFUSED, `with only FIXTURE-TWO-PARENTS gone, R9 still refuses: ${token(backstop.out)}`);
  assert.match(token(backstop.out), /REFUSED reason=SUCCESSOR-OVERLAPS-EPIC/);
  const r = mutatedRun((src) => DROP_R9(noTwoParents(src)),
    ['--ledger', planted, '--repo', REPO, '--guard-cmd', 'true']);
  assert.equal(r.status, SEAL, `without the refusal the unproducible fixture buys a seal: ${token(r.out)}`);
  assert.match(r.out, /^ {2}forwarded under successor : 1$/m,
    'scored through the in-roster bucket — the one R4/R6/R9 make unreachable on a legal ledger');
});

test('task-8532: EVERY committed fixture is producible — the population is read off the directory, not a list', () => {
  // The check is lifted out of the PREDICATE's own source, so this arm and the program
  // cannot disagree about what a second parent is.
  const src = readFileSync(PREDICATE, 'utf8');
  const fn = src.match(/^function fixtureParentConflicts\([\s\S]*?\n\}\n/m);
  assert.ok(fn, 'fixtureParentConflicts must be a top-level function declaration in the predicate');
  const conflicts = new Function(`${fn[0]}\nreturn fixtureParentConflicts;`)();
  const successorOf = (fx) => String(fx.successor || '(no successor)').trim();

  // CONTROL: the check can say YES — the pre-fix shape, planted in memory, is caught.
  const plantedFx = JSON.parse(readFileSync(FIX('considering-forwarded.json'), 'utf8'));
  plantedFx.children.push({ _id: 'gr-fixture-considering-1', lifecycle_status: 'considering' });
  assert.deepEqual(conflicts(plantedFx, EPIC, successorOf(plantedFx)),
    [['gr-fixture-considering-1', [EPIC, 'cch-fixture-successor-epic']]]);

  // THE POPULATION: every `.json` directly under the fixture directory (`census/` holds
  // the committed prior census, a register and not a fixture). Not vacuous: the three
  // fixtures this row re-cut and the wave-36 pair must be in it.
  const dir = dirname(FIX('sealable.json'));
  const names = readdirSync(dir).filter((f) => f.endsWith('.json')).sort();
  for (const must of ['considering-forwarded.json', 'forward-to-grandchild.json', 'orphan-residue.json', W36_REPARENT, W36_PACED])
    assert.ok(names.includes(must), `the population read off ${dir} is missing ${must}`);
  const offenders = names
    .map((n) => { const fx = JSON.parse(readFileSync(join(dir, n), 'utf8')); return [n, conflicts(fx, EPIC, successorOf(fx))]; })
    .filter(([, c]) => c.length);
  assert.deepEqual(offenders, [], `${offenders.length} of ${names.length} committed fixture(s) list an _id under two parents`);
});


// ── task-3e2226c69000587d · A RUNTIME REFUSAL IS NOT A MEASURED DEFECT ──────
//
// THE DEFECT: clause (b)'s spawn site read `spawnSync('node', …)` — `node` off
// PATH — and turned ANY non-zero into `guard exited N — the defect is still
// measurable at origin/main`. `cloud/priv/static/__app.test.mjs` carries the
// cchi-w61-bl runtime self-check, which reds when the running major is not the
// one `cloud/priv/static/__node-version` declares; a `node --test` file reds
// with exit 1, so that refusal was indistinguishable from a product red and the
// predicate published it as one. Measured at 8b7219e90: `--ladder-only` read
// `b-clean=5/6` with CCH-D1 marked "still measurable" on a host whose PATH node
// is 22 — including when the PREDICATE itself was launched from a v20 binary,
// because the child took PATH's node either way.
//
// THE EARLIER FIX, and why this one is an EXTENSION of it and not a new idea:
// the "WHY A GUARD'S EXIT 2 IS AN INFRA FAULT" block already refuses to launder
// a REFUSAL into a defect claim — but it keys that entirely on the guard exiting
// **2**, a vocabulary a node:test guard cannot speak. This row adds the second
// key: a fact the PREDICATE measures about the runtime, independent of anything
// the guard says.
//
// THE INVARIANT, and these three arms exist to drive it in BOTH directions:
// UNREADABLE is reachable ONLY when this program could not obtain the runtime
// the guard DECLARES. It is never reachable from an exit code and never from
// output text — so a genuine product red is still "still measurable", whether or
// not the guard carries a declaration.
const GUARD_DECL = "__node-version";

// A guard planted outside the repo and pointed at by a mutated register entry.
// `exitWith` is the guard's OWN exit code, so each arm states what kind of
// non-zero it is driving. `declares` writes a sibling __node-version, or null.
// `ran` is a SENTINEL FILE, not a line of the guard's stdout: the predicate
// captures a guard's output and never echoes it, so asserting on "the guard
// printed X" would pass vacuously in the arm that expects no spawn — a control
// that cannot fire. A file on disk is a fact about whether the process started.
function plantGuard({ exitWith, declares }) {
  const dir = tmp("seal-pred-rt-");
  const g = join(dir, "planted-guard.mjs");
  const ran = join(dir, "ran");
  // ESM, because the plant is a `.mjs` — `require` is not defined there, and a
  // guard that crashes on load would make every arm below measure the crash.
  writeFileSync(g, "import { writeFileSync } from 'node:fs';\n" +
    "writeFileSync(" + JSON.stringify(ran) + ", 'yes');\n" +
    "process.exit(" + exitWith + ");\n");
  if (declares !== null) writeFileSync(join(dir, GUARD_DECL), declares + "\n");
  return { rel: relative(REPO, g), ran };
}
const guardRan = (ran) => { try { statSync(ran); return true; } catch { return false; } };

// Swap CCH-D1's guard path for the planted one and read the ladder. Everything
// else about the entry — its commit, its diff proof — is left alone, so the only
// thing that can change the entry's mark is the guard.
function ladderWithPlantedGuard(rel, env) {
  return mutatedRun(
    (src) => replaceUnique(src, "    guard: 'cloud/priv/static/__app.test.mjs',",
      "    guard: '" + rel + "',"),
    ["--repo", REPO, "--ladder-only"], env);
}

const D1 = "CCH-D1-overview-refetch-storm";
const LAUNDERED = /guard exited \d+ — the defect is still measurable at origin\/main/;

// ── WHY NOT ONE OF THESE ARMS PINS `b-clean=` OR `b-unavailable=` ───────────
//
// MEASURED THE HARD WAY, on this very row: the first cut of these arms asserted
// `b-unavailable=1/6`, `b-unavailable=0/6` and `b-clean=6/6`. All four passed on
// a developer box with whole history and THREE of them redded the required
// Console gate, which reads:
//
//   b-rungs=rung1:2,rung2:4,rung3:0 b-clean=0/6 b-unavailable=6/6
//
// That is the CORRECT reading there and it has nothing to do with runtimes:
// `console-unit` checks out at `actions/checkout@v4`'s depth-1 default, so every
// registered commit answers HISTORY-UNAVAILABLE. Note `rung2:4` — four of those
// six entries carry no `guard:` at all and can never reach the runtime resolver.
// The block at the head of this file and `wave 29 SELECTOR` both already say so
// in as many words ("0/6 in a checkout with whole history, 6/6 in a depth-1 CI
// clone — because pinning a value would red the whole suite in exactly the
// environment `console-unit` runs in"), and this row walked into it anyway.
//
// So every assertion below is RUNTIME-SCOPED: the per-entry sentences this row
// owns, and counts of THOSE. Nothing here reads a number that moves with how
// much history the checkout happens to have.
const runtimeUnavailableLines = (out) =>
  out.split("\n").filter((l) => /^ {8}RUNTIME-UNAVAILABLE: guard /.test(l));
const launderedLines = (out) => out.split("\n").filter((l) => LAUNDERED.test(l));

test("w37: a guard whose DECLARED Node major does not exist here reads UNREADABLE, never measured", () => {
  // 999 is a major no host has and none ever will — so the refusal is a property
  // of the declaration, not of which runtimes this particular machine happens to
  // carry. The guard exits 1: if the exit code could reach the verdict this arm
  // would see the laundered sentence.
  const planted = plantGuard({ exitWith: 1, declares: "999" });
  const { status, out } = ladderWithPlantedGuard(planted.rel);
  assert.equal(status, 0, "a reading exits 0; an unreadable entry is not a failure of the run:\n" + out);
  assert.equal(runtimeUnavailableLines(out).length, 1,
    "EXACTLY one entry may be refused for a runtime reason — the one this arm planted:\n" + out);
  assert.match(out, /RUNTIME-UNAVAILABLE: guard .*planted-guard\.mjs declares Node major 999/,
    "the refusal must name the guard and the major it could not obtain:\n" + out);
  assert.match(out, /Looked in — PATH node and node999/, "…and state where it looked:\n" + out);
  assert.match(out, /^ {2}\? CCH-D1/m, "…and the entry's MARK must be `?`, not `✗`:\n" + out);
  assert.equal(launderedLines(out).length, 0,
    "THE DEFECT: a runtime this host cannot provide was reported as a product defect:\n" + out);
  // The token's unread count must ACCOUNT for it, without pinning a value: whatever
  // history this checkout has, the runtime refusal is inside `b-unavailable`.
  const m = token(out).match(/ b-clean=(\d+)\/(\d+) b-unavailable=(\d+)\/(\d+) /);
  assert.ok(m, "the token must carry b-clean and b-unavailable: " + token(out));
  assert.ok(Number(m[3]) >= 1,
    "a runtime refusal is counted as UNREAD, never as unclean: " + token(out));
  assert.ok(Number(m[1]) + Number(m[3]) <= Number(m[2]),
    "an entry read as unavailable is never also counted clean: " + token(out));
  // The guard must not have RUN at all — an unreadable entry that still executed
  // the guard would be asserting nothing while paying for a measurement.
  assert.equal(guardRan(planted.ran), false,
    "the guard must not be spawned at all — an unreadable entry that still ran the guard " +
    "would pay for a measurement and assert nothing:\n" + out);
});

test("w37: THE OTHER DIRECTION — a guard that declares NO runtime and reds is still a measured defect", () => {
  const planted = plantGuard({ exitWith: 1, declares: null });
  const { status, out } = ladderWithPlantedGuard(planted.rel);
  assert.equal(status, 0);
  assert.equal(launderedLines(out).length, 1,
    "a genuine guard red must STILL read as measurable — the refusal door may not become an escape hatch:\n" + out);
  assert.match(out, /^ {2}✗ CCH-D1/m, "…and the entry's mark is `✗`:\n" + out);
  assert.match(out, /RUNTIME: .*planted-guard\.mjs declares none .*ran this process's own v\d+\./,
    "…and the reading still names the runtime it ran on:\n" + out);
  assert.equal(runtimeUnavailableLines(out).length, 0, "nothing here is refused for a runtime reason:\n" + out);
  assert.equal(guardRan(planted.ran), true, "and the guard really ran:\n" + out);
});

test("w37: and a guard that declares the runtime it GOT and reds is a measured defect too", () => {
  // The sharp arm: the declaration is present AND satisfied. If the distinction
  // had been keyed on "this guard has a __node-version" rather than on a measured
  // mismatch, this red would have been laundered into UNREADABLE — a real defect
  // escaping behind an environment word. The declared major is read from the
  // running process, so this arm is correct on any host.
  const running = String(process.versions.node).split(".")[0];
  const planted = plantGuard({ exitWith: 1, declares: running });
  const { status, out } = ladderWithPlantedGuard(planted.rel);
  assert.equal(status, 0);
  assert.equal(launderedLines(out).length, 1, "a satisfied declaration buys a red guard no amnesty:\n" + out);
  assert.match(out, new RegExp("RUNTIME RESOLVED: .*planted-guard\\.mjs declares Node " + running),
    "…and the resolved runtime is stated on the passing-resolution path too:\n" + out);
  assert.equal(runtimeUnavailableLines(out).length, 0);
  assert.equal(guardRan(planted.ran), true, "the guard really ran — this arm measured something:\n" + out);
});

test("w37: THE RUNNER'S SHAPE — the ambient `node` IS the declaration, and nothing is located", () => {
  // THE OVER-FIRE THIS ROW COULD HAVE SHIPPED, driven as an arm. A CI runner has
  // no nvm, no fnm, no volta, no asdf and exactly one `node` on PATH, put there by
  // actions/setup-node and already the declared major. If resolution went looking
  // for a VERSIONED binary — an nvm path, a `node20` name, a directory layout —
  // it would find nothing there and refuse all six guards, and clause (b) would
  // become structurally unmeasurable in the one environment that gates merges:
  // a silent false NEGATIVE, which is a worse trade than the loud false positive
  // this row was filed to delete.
  //
  // Every version-manager root is pointed at a directory that does not exist, so
  // the ONLY door left is the running interpreter answering `--version` about
  // itself. The guard declares the major this process really is.
  const running = String(process.versions.node).split(".")[0];
  const planted = plantGuard({ exitWith: 0, declares: running });
  const env = {
    ...process.env,
    CONSOLE_HARNESS_NVM_DIR: "/nonexistent-nvm",
    CONSOLE_HARNESS_FNM_DIR: "/nonexistent-fnm",
    CONSOLE_HARNESS_VOLTA_HOME: "/nonexistent-volta",
    CONSOLE_HARNESS_ASDF_DIR: "/nonexistent-asdf",
    CONSOLE_HARNESS_TOOL_CACHE: "/nonexistent-tool-cache",
  };
  delete env.NVM_DIR; delete env.FNM_DIR; delete env.VOLTA_HOME; delete env.ASDF_DATA_DIR;
  const { status, out } = ladderWithPlantedGuard(planted.rel, env);
  assert.equal(status, 0, out);
  assert.equal(runtimeUnavailableLines(out).length, 0,
    "NOT ONE guard may be refused for a runtime reason when the running interpreter " +
    "already satisfies the declaration — this is the all-six-unavailable over-fire:\n" + out);
  assert.match(out, new RegExp("RUNTIME RESOLVED: .*planted-guard\\.mjs declares Node " + running),
    "…and it resolved, naming the runtime:\n" + out);
  assert.equal(guardRan(planted.ran), true, "the guard really ran on the ambient node:\n" + out);
});

test("w37: the live ladder states the runtime it resolved for every guard it spawned", () => {
  // c2's second half, driven against the COMMITTED register rather than a plant:
  // a reading that names the runtime only on the failure path cannot be compared
  // across two hosts, which is the question this row was filed to answer.
  //
  // DEPTH-AGNOSTIC BY CONSTRUCTION. It asserts what this row owns — that no guard
  // was refused for a runtime reason and none was laundered — and never `b-clean=`,
  // which is 6/6 with whole history and 0/6 in the depth-1 clone `console-unit`
  // checks out. The 6/6 claim is a MEASUREMENT, reported on both majors in the PR,
  // not something a suite can assert in an environment that has no history to read.
  const { status, out } = run(["--repo", REPO, "--ladder-only"]);
  assert.equal(status, 0, out);
  assert.match(out,
    /RUNTIME RESOLVED: cloud\/priv\/static\/__app\.test\.mjs declares Node 20 \(__node-version beside it\); ran v20\.\d+\.\d+ from \S+/,
    "CCH-D1's guard must be spawned on the major its own __node-version declares:\n" + out);
  assert.equal(runtimeUnavailableLines(out).length, 0,
    "no registered guard may be refused for a runtime reason on a host that has Node 20:\n" + out);
  assert.equal(launderedLines(out).length, 0,
    "and no registered guard reads as still-measurable once it runs on its declared runtime:\n" + out);
});

// ── task-88edd0348e6f703d · THE RUNNER TOOL CACHE IS A CANDIDATE ROOT ────────
//
// actions/setup-node installs into `$RUNNER_TOOL_CACHE/node/<version>/<arch>/bin/node`,
// and a runner image may pre-cache majors there. Neither resolver searched it. This
// arm puts a binary reporting a major nothing else on this host has (77) ONLY under a
// fake tool cache laid out that way, with every other root pointed at nothing. The
// stub answers `--version` itself and hands every other invocation to this process's
// node, so the guard really runs. The same planted guard is then read again with the
// tool-cache root pointed at nothing too: that control must refuse it, or the green
// half was reached through some other door and measured nothing about this root.
test("w88: a Node of the declared major found ONLY under RUNNER_TOOL_CACHE resolves; without that root it is refused", () => {
  const cache = tmp("seal-pred-toolcache-");
  const stub = join(cache, "node", "77.1.0", "x64", "bin", "node");
  mkdirSync(dirname(stub), { recursive: true });
  writeFileSync(stub, "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo v77.1.0; exit 0; fi\nexec " +
    JSON.stringify(process.execPath) + " \"$@\"\n");
  chmodSync(stub, 0o755);
  const planted = plantGuard({ exitWith: 0, declares: "77" });
  const base = {
    ...process.env,
    CONSOLE_HARNESS_NVM_DIR: "/nonexistent-nvm",
    CONSOLE_HARNESS_FNM_DIR: "/nonexistent-fnm",
    CONSOLE_HARNESS_VOLTA_HOME: "/nonexistent-volta",
    CONSOLE_HARNESS_ASDF_DIR: "/nonexistent-asdf",
  };
  delete base.NVM_DIR; delete base.FNM_DIR; delete base.VOLTA_HOME; delete base.ASDF_DATA_DIR;
  delete base.RUNNER_TOOL_CACHE;

  // Control first: no tool-cache root reachable -> refused, and the guard never ran.
  const off = ladderWithPlantedGuard(planted.rel, { ...base, CONSOLE_HARNESS_TOOL_CACHE: "/nonexistent-tool-cache" });
  assert.equal(off.status, 0, off.out);
  assert.match(off.out, /RUNTIME-UNAVAILABLE: guard .*planted-guard\.mjs declares Node major 77/,
    "CONTROL: with the tool cache pointed at nothing, major 77 must be unobtainable here:\n" + off.out);
  assert.match(off.out, /\$RUNNER_TOOL_CACHE\/node\/77\.\*/, "…and the refusal must say it looked in the tool cache:\n" + off.out);
  assert.equal(guardRan(planted.ran), false, "CONTROL: the guard must not have run:\n" + off.out);

  // Through RUNNER_TOOL_CACHE itself (the variable the runner sets), not the override.
  const on = ladderWithPlantedGuard(planted.rel, { ...base, RUNNER_TOOL_CACHE: cache });
  assert.equal(on.status, 0, on.out);
  assert.equal(runtimeUnavailableLines(on.out).length, 0,
    "a Node 77 under $RUNNER_TOOL_CACHE/node/77.*/x64/bin/node was not found:\n" + on.out);
  assert.ok(on.out.includes("planted-guard.mjs declares Node 77 (__node-version beside it); ran v77.1.0 from " + stub),
    "…it must resolve to the tool-cache binary by its exact path:\n" + on.out);
  assert.equal(guardRan(planted.ran), true, "…and the guard really ran on it:\n" + on.out);
});

// ── THE TWO RESOLVERS SEARCH THE SAME ROOTS, and a test says so ─────────────
//
// seal-predicate.mjs's guardRuntimeCandidates and scripts/console-harness.sh's
// candidates() answer the same question, and both carry a comment saying their lists
// must match. Until now nothing checked it. This arm derives each list FROM ITS
// SOURCE (never retyped here) as a set of canonical keys:
//   versioned root -> `<override var>|<env var>|<default>|<subpath>/<want>.*/<tail>`
//   fixed path     -> the path with the major written `<want>`
//   PATH lookups   -> `PATH:node`, `PATH:node<want>`
// and reds on any key one side has and the other lacks, naming it. It also requires
// every versioned root's env var to appear in BOTH "looked in" messages, so a refusal
// never omits a place the resolver actually searched.
function predicateRoots(src) {
  const body = src.slice(src.indexOf("function guardRuntimeCandidates("), src.indexOf("const GUARD_RUNTIME_LOOKED_IN"));
  assert.ok(body.length > 0, "could not find guardRuntimeCandidates in the predicate source");
  const vars = {};
  for (const m of body.matchAll(/const (\w+) = E\('(\w+)', E\('(\w+)', (?:`\$\{home\}([^`]*)`|'([^']*)')\)\);/g))
    vars[m[1]] = `${m[2]}|${m[3]}|${m[4] !== undefined ? "$HOME" + m[4] : m[5]}`;
  const keys = new Set();
  for (const m of body.matchAll(/versionedInstalls\(`\$\{(\w+)\}\/([^`]*)`, want, '([^']+)'\)/g)) {
    assert.ok(vars[m[1]], `versionedInstalls uses \${${m[1]}}, which no E(...) declaration defines`);
    keys.add(`${vars[m[1]]}|${m[2]}/<want>.*/${m[3]}`);
  }
  for (const m of body.matchAll(/`(\/[^`$]*)\$\{want\}([^`]*)`/g)) keys.add(`${m[1]}<want>${m[2]}`);
  const pathM = body.match(/for \(const n of \[([^\]]*)\]\)/);
  assert.ok(pathM, "could not find the PATH lookup in guardRuntimeCandidates");
  for (const n of pathM[1].split(",").map((x) => x.trim())) {
    if (n === "'node'") keys.add("PATH:node");
    else if (n === "`node${want}`") keys.add("PATH:node<want>");
    else assert.fail(`unrecognised PATH lookup ${n} — teach predicateRoots()`);
  }
  return keys;
}
function harnessRoots(src) {
  const body = src.slice(src.indexOf("\ncandidates() {"), src.indexOf("\nlooked_in() {"));
  assert.ok(body.length > 0, "could not find candidates() in console-harness.sh");
  const vars = {};
  for (const m of body.matchAll(/^\s*(\w+)="\$\{(\w+):-\$\{(\w+):-([^}]*)\}\}"$/gm)) vars[m[1]] = `${m[2]}|${m[3]}|${m[4]}`;
  const keys = new Set();
  for (const m of body.matchAll(/^\s*for c in (.+); do$/gm)) {
    for (const tok of m[1].trim().split(/\s+/)) {
      const t = tok.replace(/"/g, "");
      const v = /^\$(\w+)\/(.+?)\/v?\$want\.\*\/(.+)$/.exec(t);
      if (v) {
        assert.ok(vars[v[1]], `candidates() uses $${v[1]}, which no \${A:-\${B:-default}} assignment defines`);
        keys.add(`${vars[v[1]]}|${v[2]}/<want>.*/${v[3]}`);
      } else if (t.startsWith("/")) keys.add(t.replace(/\$want/g, "<want>"));
      else assert.fail(`unrecognised candidates() token ${tok} — teach harnessRoots()`);
    }
  }
  if (/command -v node 2>/.test(body)) keys.add("PATH:node");
  if (/command -v "node\$want"/.test(body)) keys.add("PATH:node<want>");
  return keys;
}

test("w88: LOCK — seal-predicate's and console-harness.sh's Node search roots are the SAME set, and both refusals name them", () => {
  const pSrc = readFileSync(PREDICATE, "utf8");
  const hSrc = readFileSync(join(REPO, "scripts", "console-harness.sh"), "utf8");
  const p = predicateRoots(pSrc);
  const h = harnessRoots(hSrc);
  const onlyP = [...p].filter((k) => !h.has(k));
  const onlyH = [...h].filter((k) => !p.has(k));
  assert.deepEqual({ onlyInPredicate: onlyP, onlyInHarness: onlyH }, { onlyInPredicate: [], onlyInHarness: [] },
    "the two resolvers search DIFFERENT roots — change both in the same PR");
  // A parser that went blind would make both sets empty and "equal", so the
  // comparison above is followed by a floor: what both files have carried since the
  // resolver shipped, plus the tool cache. It comes SECOND so that a real divergence
  // is reported as one (onlyInPredicate / onlyInHarness), not as a parser fault.
  for (const must of ["PATH:node", "PATH:node<want>", "CONSOLE_HARNESS_TOOL_CACHE|RUNNER_TOOL_CACHE|/opt/hostedtoolcache|node/<want>.*/x64/bin/node"])
    assert.ok(p.has(must) && h.has(must), `PARSER CONTROL: ${must} must be derived from BOTH sources. predicate=${[...p]} harness=${[...h]}`);
  assert.ok(p.size >= 10, `PARSER CONTROL: only ${p.size} predicate roots derived: ${[...p]}`);
  const pLooked = pSrc.slice(pSrc.indexOf("const GUARD_RUNTIME_LOOKED_IN"), pSrc.indexOf("function resolveGuardRuntime("));
  const hLooked = hSrc.slice(hSrc.indexOf("\nlooked_in() {"), hSrc.indexOf("\nresolve_node() {"));
  for (const k of p) {
    const env = k.split("|")[1];
    if (!env || k.startsWith("PATH:") || k.startsWith("/")) continue;
    assert.ok(pLooked.includes("$" + env), `the predicate's "looked in" text omits $${env}, a root it searches`);
    assert.ok(hLooked.includes("\\$" + env), `console-harness.sh's "looked in" text omits $${env}, a root it searches`);
  }
});
