<!-- doc-tier: human -->
# tooling/ergonomics

The refactor axis of the codebase-intelligence pipeline: which files are too big (or too fragmented) for an agent to work in efficiently. `node tooling/ergonomics/ergonomics.mjs` writes `ergonomics-report.json` with a size class and a refactor-worth score per file (bloat × how often the file is read × how separable it is). `measure.mjs` gathers the raw size and churn data the thresholds were set from. `tooling/status/status.mjs` runs `ergonomics.mjs`, and `research-coverage-suite.yml` runs `safety-classifier.test.mjs`.
