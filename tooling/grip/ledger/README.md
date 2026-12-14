<!-- doc-tier: human -->

# tooling/grip/ledger — the recipe store

Every `*.json` beside this file is **one immutable file**: written once, never
modified, never deleted by tooling. Most are run files. The rest are foreign
notes that other epics parked here, and the fold reports each of them as
`NOT-A-RUN`. The store is read by folding all of them together:
`node tooling/grip/ledger.mjs fold`.

Notes and sidecars from before 2026-12-12 are in git history at c318eed604d083fb233a9c36f38de99f046d483b.
Nine files stay because something outside grip still reads them: seven notes and one sidecar that `scripts/required-checks.test.sh` and `scripts/required-checks-verify.sh` pin, and `pds-w25-shard-count.py`, which `disposition_owner_registry.py --derive/--check` opens.
`disposition_owner_registry.py` and the `census_walk.py` it imports stay: `tooling/pds/README.md` documents them
and they read `tooling/pds/disposition-owner-registry.json`.

## Index

- **How to write a row, the row schema, the fold and its shapes:**
  [`../README.md`](../README.md#how-to-write-a-row). Never hand-edit a file
  here; `node tooling/grip/ledger.mjs write` is the only write path.
- **Run files:** `grip-<stamp>-<digest>.json`, one per write, plus foreign
  `{claim, rerun}` row sets written by other epics.
- **Foreign notes (`NOT-A-RUN`):** JSON documents with neither `run_id` nor
  `recipes`. Seven that nothing read were deleted on 2026-12-13; git history
  has them.
- **Kept notes and sidecars:** the `*.md` files and `sidecars-*/` here, pinned
  by `scripts/required-checks.test.sh` and `scripts/required-checks-verify.sh`.
- **PDS tools:** `disposition_owner_registry.py`, `census_walk.py` and
  `pds-w25-shard-count.py` (see `tooling/pds/README.md`).
- **Tests:** `node --test tooling/grip/test/ledger.test.mjs`.
