<!-- doc-tier: agent | canonical-for: tasks-agent-ledger | budget: 800tok -->
# 0019 — Tasks is the agent ledger, shipped as a bundled first-party app

**Status:** Accepted 2026-12-11
**Deciders:** owner, 11 Dec 2026, via the core & add-ons plan v2 (open question 6); lead (drafting)
**Related:** [product-era.md](../contracts/product-era.md) · [0014](0014-block-schema-split-before-r4-2.md) · `api/priv/plugins/tasks/plugin.json`

## Context

- Tasks is most of what guerrilla stores: 22,540 of 25,916 documents in default/default/production (87 %). 22,506 tasks mirror GitHub issues.
- CLAUDE.md makes `bp task` the only tracker.
- product-era.md lists Tasks as attached, and its census counts the `tasks` directory as plugin code in core, with a target of 0. The Tasks manifest says the core `Barkpark.Tasks` machinery stays in core. The two disagree.
- The core writer and graph depend on task code, and Tasks and GitHub call each other.
- `bp` hard-codes task paths, and `min_cli` is still `1.0.0` (`Barkpark.Plugins.Capabilities`), so the server cannot refuse an old CLI.
- The Azure guide sets `BARKPARK_PLUGINS=media`, so Tasks is missing there.

## Decision

1. Tasks is the agent ledger. It is a bundled first-party app, shipped in this repo, installed and on in every profile.
2. It is not core. A box with Tasks off still boots and serves content, so the Barkdown test holds.
3. product-era.md gets a third column, bundled apps, next to core and attached. Tasks goes there, and the census counts its code apart from plugin code in core.
4. The seams are cut through hooks: the writer and graph call a criteria hook and a twin-resolver hook, the edge projector calls a hydration hook, and GitHub registers into a Tasks hook instead of being called by name.
5. `bp` reads task paths from `/v1/capabilities`, and `min_cli` rises so an old CLI gets a clear refusal.
6. The task block family goes to the tasks pack (0014), with `task-list` as its canonical name.
7. Tasks stays in this repo while it is the agent ledger.

## Consequences

- Every install profile includes Tasks, the Azure one too.
- The seam work in points 4 and 5 starts when the core-and-add-ons plan's wave 2 is done, not before.
- GitHub can later leave for barkpark-lab, as #19960 says.
- Still unknown: how many self-hosters use Tasks without agents.
