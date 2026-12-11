<!-- doc-tier: agent | canonical-for: core-boundary-enforcement | budget: 850tok -->
# 0020 — The Barkdown test is the rule for core, and CI enforces plugin tests 3 and 4

**Status:** Accepted 2026-12-11
**Deciders:** owner, 11 Dec 2026, via the core & add-ons plan v2 (open question 1, ruling (c); plan-v2 ANALYSE.md:157); lead (drafting the checks)
**Related:** [product-era.md](../contracts/product-era.md) · [0005](0005-pr-body-criteria.md) · #3516

## Context

- product-era.md gives the test of record for anything new: if we deleted it, would an app like Barkdown still work? Yes means attached, no means core. Plugin test 3 says core never calls a plugin by name. Test 4 says switching a plugin off leaves no routes, processes, tabs or jobs.
- A second rule was proposed: if two plugins need something, it is core. Several of the shared needs it found only looked alike.
- Core still names plugins. router.ex wires Bulldocs routes by hand, some of them twice. endpoint.ex mounts the Pulse and Quiz sockets. The core editor renders OnixPreview. Indx has no manifest.
- Nothing in CI checks test 3. For test 4, `elixir.yml` boots with every plugin off, and `core-without-owned-tables.yml` runs the suite weekly with plugins off. Nothing boots with one plugin removed at a time (#3516).
- The process freeze: no new gate lands without a named incident it answers (product-era.md).

## Decision

1. The Barkdown test is the test of record for core. "Two plugins need it" is a reason to look, never a reason to move code into core.
2. Test 3 gets a ratchet over `mix xref graph` in the existing `elixir.yml` gate job. A new edge from a core file to a plugin module fails. Today's edges sit in an allowlist that may only shrink, with its own row for Sheets.
3. Test 4 gets a boot per plugin in the existing `elixir-nightly.yml`. Core boots with each plugin removed from `BARKPARK_PLUGINS`, and nothing of it is left.
4. The shortcuts in the context are cut before the ratchet turns on, because each has a mechanism already.
5. No new workflow and no release-notes step. Each check names the incident it answers: the Bulldocs double mount, the hand-wired sockets, and #3516.
6. Per-plugin migrations use S2, squashed baselines with a bridge release, as #20342 recommends (owner, 11 Dec 2026, decision B). Nothing changes until the first add-on that owns its tables (the plan's trigger T2). That work lands then, with migrate on start (#19919).

## Consequences

- Agents learn at once when they cross the boundary.
- Most plugins can be switched off cleanly without hand edits.
- The per-plugin boot costs nightly minutes, not PR time.
