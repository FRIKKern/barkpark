<!-- doc-tier: agent | canonical-for: block-schema-split | budget: 1100tok -->
# 0014 — Split the block schema before the R4.2 flip, and build the render registry later

**Status:** Accepted 2026-12-11
**Deciders:** owner, 11 Dec 2026, via the core & add-ons plan v2 (decision A); lead (drafting)
**Related:** [0006](0006-canonical-block-type-count.md) · #24956 (R4.2) · `Barkpark.PortableDoc.Tiers.known_types/0`

## Context

- Portable Doc has 81 block types (`Tiers.known_types/0`, pinned in `tiers_test.exs`, decision 0006). `spec/blocks.schema.json` holds them in one closed enum with the 10 drift aliases of 0006 C, 91 names in all.
- 37 of the 81 depend on a Barkpark app: tasks, agent chat, schema fields, papers, forms, sheets, sport. On guerrilla they are 696 of 72,538 stored blocks (0.96 %). The 29 general types below hold 97.1 %.
- R4.2 makes portable-doc the source of the schema. After it, a minor version may only add (portable-doc QUALITY.md, Z1 and Z7). Flipping with all 81 would freeze app shapes, such as Claude Code tool inputs, into the public format.
- Guerrilla stores `spacer`, `text` and `code_block`, which are neither types nor aliases. `task-list` is stored in 18 papers, `tasks` in 2.
- Agility binds fields with a `binding` property on ordinary blocks. The spec has no `binding` yet.
- A spike of a runtime render registry broke 25 Elixir and 15 Go tests for two types. All app types would take 23 to 32 engineer-days.

## Decision

1. Before R4.2, split the schema into `core.schema.json` and one schema per pack. Schema and data only.
2. **Core, 29 types.** Prose: `paragraph`, `heading`, `list`, `blockquote`, `pullquote`, `eyebrow`, `byline`, `ingress`. Media: `divider`, `image`, `video`, `figure`. Code and math: `code`, `diagram`, `equation`. Widgets: `callout`, `note`, `notes`, `card`, `cards`, `action`. Layout: `table`, `section`, `columns`, `tabs`, `expandable`, `steps`, `toc`, `footnote`.
3. **Two optional packs** in portable-doc, versioned apart from core. Developer docs, 6: `code-tabs`, `diff`, `filetree`, `api-endpoint`, `terminal`, `asciicast`. Data viz, 11: `stat`, `stats`, `stat-grid`, `chart`, `heatmap`, `bar-chart`, `gauge-list`, `pipeline`, `stage`, `lineage`, `duel`. Before data viz freezes, `query` leaves `stat`, `chart` and `heatmap` for the tasks pack, and `gauge-list` drops its unused `count` mode.
4. **Seven app packs outside the public format:** tasks, agent chat, schema fields, papers, forms, sheets and sport. `pre-gate-badge` leaves every schema, because it is never stored.
5. Stored names stay. **`task-list` is the canonical name** in the tasks pack, and `tasks` becomes its alias. No paper is rewritten.
6. A document declares the packs it uses. Every validator, JS, Elixir and MCP, accepts core plus the declared packs and refuses any other type with `unknown_block_type`.
7. **`binding`** joins core as an optional block property before R4.2 if it is ready when the split lands. If not, it comes later as an addition, which Z1 allows.
8. Before the split, migrate the stored `spacer`, `text` and `code_block` blocks. Unblock the portable-doc sync first, so the split reaches portable-doc.
9. Defer the render registry. Build it when the first add-on block needs one, as a third path next to the hand-built emitters. Core always wins, and lowering returns core blocks only.

## Consequences

- The owner can flip R4.2 without freezing Barkpark's app shapes.
- Renderers keep drawing the app types they know until the registry exists. When it lands, the owner chooses between a placeholder and a stored fallback for a block whose plugin is off.
- The split PR touches `api/lib/barkpark/portable_doc`, so the Barkdown parity gate runs on it.
- portable-doc's README and SPEC.md describe the packs.
- Still unmeasured: Barkdown's per-type usage, and blocks nested in inline content.
