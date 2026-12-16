<!-- doc-tier: agent | canonical-for: retire-scaffy | budget: 500tok -->
# 0023 — Retire Scaffy

**Accepted 2026-12-16** · task-4e56101fc9bf8ef8

## Decision

Retire the Scaffy command engine, CLI noun, catalog plugin, seeding job and dedicated checks. Git history preserves the implementation, catalog and benchmark harness. To inspect the last version, run `git log -- scaffy/` and use `git show` on the parent of the removal commit. Leave local `.scaffy/` receipts alone.

Scaffy encoded where to edit a repeated shape. A command could still apply cleanly after a new consumer appeared, leaving that consumer out. Maintaining another list of edit sites did not prove coverage.

**Touchpoints must either be discovered automatically or guarded by a check that names the exact missing file and line.** Derive consumers from the authoritative schema or manifest when possible. Where a separate declaration is necessary, test the omission by removing one entry and checking the diagnostic. See [CMS SDK touchpoints](../cards/js-sdk.md#cms-sdk-touchpoints).

## Consequences

Existing documents remain accessible through generic query and mutation. Studio keeps source fields read-only. Plugin authors can still start with `mix barkpark.plugin.new`. The cost meter and its frozen usage records live in `tooling/cost-meter/`. Grip continues to classify historical commands so old evidence remains comparable. A follow-up change removes the insertion markers from product and test files.
