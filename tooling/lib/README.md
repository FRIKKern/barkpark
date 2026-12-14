<!-- doc-tier: human -->
# tooling/lib

Shared helpers for the codebase-intelligence passes, imported rather than run. `barkpark-env.mjs` decides which Barkpark a script talks to (flag, then env, then `barkpark.json`, then localhost) and backs off on 429. `scoring.mjs` computes the four composites from `tooling/fit/scoring-config.json`; `consensus.mjs` folds multiple agent votes into one verdict with a contested flag; `formula.mjs` evaluates tunable formulas safely (no `eval`); `thresholds.mjs` holds shared score cut-offs; `platform-reach.mjs` drops dependency edges the deployed platform never takes. `io.mjs` holds the repo-root JSON reader `rd` and the `git` runner; `quality`, `build-signals`, `fit` and `status` import them. `pr-meta.yml` runs `node --test tooling/lib/*.test.mjs`.
