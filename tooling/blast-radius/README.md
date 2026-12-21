<!-- doc-tier: human -->
# Blast-radius monitor (programmatic core)

Answers "what does this change affect?" across Barkpark's three stacks (Go,
Elixir, JS/TS) **without burning tokens on what static analysis already knows.**
This is the deterministic half. An agentic layer (not built yet) will later
consume `last-impact.json` to reason about the parts machines can't see.

## The split

```
build-index.mjs   SLOW · out-of-band (CI / manual) · invokes go list + mix xref
        │           writes index.json — the cached reverse-dependency graph
        ▼
index.json
        │
check.mjs         FAST · the pre-push hook · pure JSON traversal, ~70ms
        │           NEVER invokes a compiler
        ▼
last-impact.json  the structured impact-set (records the exact diff range)
```

## What each layer answers

| Question | Layer | How |
|---|---|---|
| Who depends on this Go package / JS workspace pkg? | **programmatic** | `index.json` reverse closure |
| What recompiles if I touch this Elixir file? | **programmatic** | `mix xref` reverse map (best-effort) |
| Did I touch the cross-language wire contract? | **programmatic** | `config.json` seam globs (no index needed) |
| Is a seam change *actually breaking* a consumer? | **agent (later)** | seeded from `last-impact.json` |
| Does a string-keyed / behaviour-dispatched edge matter? | **agent (later)** | promoted into `config.json` `dynamicEdges` |

The seam check is the highest-value, zero-cost output: it flags when a change to
`capabilities.ex`, `/v1` controllers, schema-v2 validators, or webhooks can break
the Go CLI or JS SDK — relationships **no single-language graph can see.**

## Use

```sh
node tooling/blast-radius/build-index.mjs          # build graph (add --skip-elixir to skip)
node tooling/blast-radius/check.mjs                # analyze @{u}..HEAD
node tooling/blast-radius/check.mjs --staged       # staged files
node tooling/blast-radius/check.mjs --range A..B   # arbitrary range
node tooling/blast-radius/check.mjs --json         # impact-set to stdout
node tooling/blast-radius/check.mjs --strict       # exit 1 when seam touched
sh   tooling/blast-radius/install-hook.sh          # wire the pre-push hook
```

`check.mjs` works with no index — it degrades to seam + file-level. Run
`build-index.mjs` (after a pull, or in CI) to get cross-package reachability.
`index.json` / `last-impact.json` are gitignored caches.

## Dossiers (removed)

`dossier.mjs` built a self-contained payload per touched edge for an agent to
judge, with a verdict cache. Nothing ran it, so it was removed; it is in git at
`ce7287231:tooling/blast-radius/dossier.mjs`.

## The flywheel

When the agent layer finds a real edge the graph missed, codify it under
`config.json` → `dynamicEdges`. The hook then catches it for free forever — you
pay tokens to discover each blind-spot edge once, not on every push.
