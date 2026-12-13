<!-- doc-tier: human -->

# tooling/grip/ledger — the recipe store

Every `*.json` beside this file is **one immutable run file**. Written once,
never modified, never deleted by tooling. The store is read by folding all of
them together: `node tooling/grip/ledger.mjs fold`.

Notes and sidecars from before 2026-12-12 are in git history at c318eed604d083fb233a9c36f38de99f046d483b.
Nine files stay because something outside grip still reads them: seven notes and one sidecar that `scripts/required-checks.test.sh` and `scripts/required-checks-verify.sh` pin, and `pds-w25-shard-count.py`, which `disposition_owner_registry.py --derive/--check` opens.
`disposition_owner_registry.py` and the `census_walk.py` it imports stay: `tooling/pds/README.md` documents them
and they read `tooling/pds/disposition-owner-registry.json`.

## Index

- **How to write a row, the row schema, the fold and its shapes:**
  [`../README.md`](../README.md#how-to-write-a-row). Never hand-edit a file
  here; `node tooling/grip/ledger.mjs write` is the only write path.
- **Run files:** `grip-<stamp>-<digest>.json`, one per write, plus foreign
  `{claim, rerun}` row sets written by other epics. The fold reports every
  file that is not a run as `NOT-A-RUN`.
- **Kept notes and sidecars:** the `*.md` files and `sidecars-*/` here, pinned
  by `scripts/required-checks.test.sh` and `scripts/required-checks-verify.sh`.
- **PDS tools:** `disposition_owner_registry.py`, `census_walk.py` and
  `pds-w25-shard-count.py` (see `tooling/pds/README.md`).
- **Tests:** `node --test tooling/grip/test/ledger.test.mjs`.
