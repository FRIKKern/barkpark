<!-- doc-tier: human -->

# tooling/grip — the source-of-truth grip layer

Grip stops a **level-skip**: reading a fact at one authority level and claiming
it at a higher one. A fact carries the command that re-derives it, the level is
derived from that command, and only re-derivation recipes are stored, never
values. Charter: `.claude/workflows/bp-truth-grip-charter.md`.

## The fact record

```js
{ subject, quantity, claim, evidence, rerun, level, observed_at, deps: [] }
```

- **`rerun`** is ONE literal shell command. The level grammar (`level.mjs`)
  reads this and nothing else.
- **`evidence`** is free prose and is **L6 by construction**: never parsed,
  never able to raise a level. Markers fire on mention; only the invocation is
  levelled.

## The ladder

| Level | Derived from the `rerun` command when… |
|---|---|
| L1 | `ssh …@host` (flags allowed between `ssh` and the `@`) or `curl`/`wget` to a non-loopback host |
| L2 | `git show origin/…:path` (any remote ref) or `gh api` |
| L3 | local read, scoped grep, local test run, `node <script>`, loopback curl |
| L4 | a read whose target is a known generated artifact (`docs/openapi.json`, `*.golden.json`, …) |
| L6 | no command, or a shape the grammar cannot classify — **demoted, never rejected** |

The derived level is a **ceiling**. A record claiming more is rejected
`LEVEL-SKIP` naming both levels; claiming less is allowed.

Other rejections:

- `PATHLESS-REF` — a `path:line` reference with no directory component.
  Checked in `subject`/`claim`/`quantity`, never in `evidence`.
- `INADMISSIBLE-CONTINUOUS` — a continuous quantity (float + time unit, or a
  `t_total`-family observable) with no declared threshold predicate. Its
  re-derivation is a distribution, so conflict detection would fire on noise.

The grammar certifies **re-derivability** (the command, run again, answers at
that level). It never certifies **authorship**: a perfect `curl` the author
never ran still passes. Re-execution is the census's job, and its verdict is
"re-derived just now", nothing stronger.

## The ledger row

The durable store is `tooling/grip/ledger/` (see its [README](./ledger/README.md)).
A row is a recipe, not a value:

```json
{
  "subject": "api/lib/barkpark/plugin.ex",
  "quantity": "callback count",
  "rerun": "grep -c 'def ' api/lib/barkpark/plugin.ex",
  "derived_level": "L3",
  "deps": ["api/lib/barkpark/plugin.ex"],
  "observed_at": "2026-07-20T12:00:00Z"
}
```

- **No `value` field** (charter D26). `observed_at` means *when this recipe
  last ran*, never *when this was true*. A `value`-shaped key is rejected
  `VALUE-STORED`; any other unknown key is rejected `UNKNOWN-FIELD`, never
  stripped.
- **One immutable file per write**, `<run_id>-<digest>.json`, written with the
  `wx` flag. A colliding path means identical bytes (`already recorded`).
  Concurrent worktrees merge add/add clean. The directory is not gitignored.
- **`RIVAL-METHOD`**: the fold keeps and flags two or more distinct `rerun`
  commands for one `(subject, quantity)`. It means "more than one cheap check
  exists; run them and compare". It is deliberately not `CONFLICT`:
  `adjudicate.mjs`'s `detectConflicts` compares claim values and never reads
  `rerun`.
- **No clock.** `ledger.mjs` reads no clock and no randomness (charter D19);
  `observed_at` and `run_id` are caller-supplied, and `observed_at` must end in
  `Z` (`OFFSET-OBSERVED-AT` otherwise) because every ordering is a string
  comparison.

## How to write a row

```bash
node tooling/grip/ledger.mjs prescreen <facts.json>      # rehearse: writes nothing
node tooling/grip/ledger.mjs write <facts.json> [dir]    # the only write path
```

1. **Materialise `facts.json` yourself**: a JSON array of facts, or
   `{ "facts": [ … ] }`. Anything else exits 2.
2. **A fact is `{ claim, evidence, rerun }`.** `claim` and `evidence` are
   DROPPED. `subject` and `quantity` are minted out of the `rerun` command by
   `mint.mjs` (prose subjects never cluster, so the index would never lead
   anywhere). Write `rerun` as if it were the only thing you are saying. Do not
   feed raw facts to `admitRecipe`: they fail `UNKNOWN-FIELD` and
   `MISSING-SUBJECT`/`MISSING-QUANTITY`. `write` runs the mint for you.
3. **Run `prescreen` first.** It mints and screens every row with the same
   loader as `write`, prints the screen's reason verbatim, and exits `1`
   exactly when `write` would refuse the file. `write` is **all-or-nothing**:
   one refused row stores nothing.
4. **The clock is the shell's.** `write` reads `date -u` once for `observed_at`
   and a sanitised `run_id`; the payload cannot set them.
5. **`dir`** defaults to `DEFAULT_LEDGER_DIR`, resolved from `ledger.mjs`'s own
   location, so omitting it lands in `tooling/grip/ledger/` from any cwd. Pass a
   scratch dir for a run you will not commit.

Exit codes for `write`: `0` written or already recorded, `1` rejected or nothing
mintable, `2` usage/IO.

`admitRecipe(input, { now, screen })` takes the future bound and the safety
screen as injected, optional arguments; the CLI supplies both on every write.
A refused command is `REFUSED-COMMAND`, a throwing screen is `SCREEN-FAILED`,
a row observed after `now` is `FUTURE-OBSERVED-AT`, and a malformed bound is
`BAD-OPTION`. `screenCommand` returns `{ ok, reason }`. It has no `.safe` key
(that is `rerun.mjs`'s `classifySafety`); reading `.safe` marks every row
refused.

## Reading the store back

`node tooling/grip/ledger.mjs fold [dir] [--scope=all|owned|attested]` folds
every file into JSON. `readLedgerRuns` names three file shapes and the fold
counts them on every run (`stats.not_a_run`, `stats.malformed_run`):

| shape | what it is |
|---|---|
| `NOT-A-RUN` | neither `run_id` nor `recipes`: a foreign note parked here. Not a defect. |
| `MALFORMED-RUN` | claims the run shape and fails it. A defect report. |
| a run | `recipes[]` present. A `run_id` string makes it grip-owned. |

`--scope` narrows by shape, never by filename. `attested` keeps only files whose
name reproduces the digest of their own bytes, so every row in them crossed
`admitRecipe`.

The fold re-derives each row's `quantity` and `derived_level` from its command
(the stored values become drift signals), so a grammar change cannot make old
rows lie. The fold's `screen` **defaults on**, so a library call and the CLI
fold the same population; `now` does not default. The JSON's top-level
`arming` object (`screen`: `screen.mjs` | `caller` | `none` | `invalid`; `now`:
an instant or `null`) says which bounds were in force. Two folds agree on counts
only when they agree on `arming`. Rejections accumulate per row, so the
`REFUSED-COMMAND` count is not a row count.

## The mint and a leading `cd`

A harvested rerun often starts `cd <somewhere> && …`, and that prefix answers
two separate questions:

| question | who answers | what it changes |
|---|---|---|
| does the prefix survive into the stored row? | `bindToCaller`, via `classifyBinding` | the `rerun` string only |
| where does the prefix put the root? | `cdRootOffset` | subject and path-shaped deps, never the stored `rerun` |

`cdRootOffset` only reads an absolute target that strips to a known checkout
root plus a non-empty remainder. A relative target (`cd api && …`) or a foreign
absolute one (`cd /tmp && …`) cannot be anchored without the cwd it was typed
in, so it is left as is.

## The node refusal

`screen.mjs` refuses every command whose head is `node`. That is a **reach**
line this layer chooses, not a security principle: `mix test` and `go test`
also run arbitrary repo code and are admitted. Almost no stored rerun is a bare
`node --test <path>`, so an exception would buy little and cost the simplest
rule the screen has. The cost: grip's own proof commands
(`node --test tooling/grip/test/*.test.mjs`) can never be ledger rows.

## Modules

| Module | Job |
|---|---|
| `record.mjs` | the fact record and its write-time admission check (`admitFact`) |
| `level.mjs` | pure grammar: derives a fact's authority level from its `rerun` command |
| `binding.mjs` | pure read-time grammar: which tree a stored recipe's answer is about |
| `rerun.mjs` | executor: refuses write-shaped commands, runs the rest, returns a verdict |
| `adjudicate.mjs` | verdict engine: composes `record.mjs` admission and `rerun.mjs` execution |
| `cli.mjs` | command-line face of the gate: adjudicate a file of facts, `--selftest` |
| `screen.mjs` | fail-closed screen between the census and `/bin/sh` (`screenCommand`) |
| `screen-shell.mjs` | shell-syntax and option-parser checks used by `screen.mjs` |
| `screen-allow.mjs` | execution gate (`screenForExecution`): the screen plus the allow-list |
| `exec.mjs` | the only shell in grip and pds; runs a command after `screen-allow.mjs` admits it |
| `exec-fixed.mjs` | fixed programs with an argv, never a shell; re-exported by `exec.mjs` |
| `mint.mjs` | turns a survey/verify fact into a storable ledger recipe |
| `ledger.mjs` | the recipe store: write rows, `fold` the ledger, `--selftest` |
| `leads.mjs` | read half: subsystem lookup that returns recipes, never values (`ledger.mjs leads`) |
| `census.mjs` | re-runs stored recipes and reports which still answer |
| `backfill.mjs` | one-shot minting run that filled the ledger by re-execution (D58); tests still import it |
| `harvest.mjs` | (re)makes and gates the two committed fixtures under `fixtures/` |
| `acceptance.mjs` | fires the six ratified level-skip specimens at the real adjudicator |
| `provenance.mjs` | reports which tree grip itself ran from (root, HEAD, stale, dirty) |
| `seal.mjs` | seal predicate for `truth-grip-epic`: exit 0 holds, 1 not yet, 2 infra |

## Run it

```bash
node tooling/grip/cli.mjs <facts.json>         # adjudicate a file of facts
node tooling/grip/cli.mjs --selftest           # prove the guard can still fail
node tooling/grip/census.mjs [--json]          # re-run the frozen corpus through the screen
node tooling/grip/screen.mjs --verify          # the screen's named sets + corpus rate
node tooling/grip/ledger.mjs fold              # fold the ledger to JSON
node tooling/grip/ledger.mjs --selftest        # exit 3 = a control stayed silent
```

Exit codes across the CLIs (charter D18): `0` clean, `1` a guard failure, `2`
usage/IO, `3` a control did not behave as a control (its result proves
nothing).

`census.mjs` prints which command heads are present and absent on this host,
and withholds every rate when no probe ran. A missing binary (rc 127) is
`TOOL-ABSENT`, outside the decayed set, so quote a decay rate together with that
list or not at all.

## Tests

```bash
node --test tooling/grip/test/*.test.mjs
```

`.github/workflows/grip-suite.yml` runs the same glob on every change under
`tooling/grip/**`, with a floor on the number of test files. Use the glob, not a
list of paths: `node --test a.test.mjs missing.test.mjs` silently skips the
missing file and exits 0, and no output line names it. Several tests read
module source as text, so run the suite after any edit to `tooling/grip/*.mjs`,
comments included.

Modules are dependency-free ESM using `node:` builtins only, with no side
effect on import.
