<!-- doc-tier: human -->
# tooling/aesthetics

Grades how tidy the file tree is: root clutter, tracked build output, dead docs, debris tasks (from `bp task ls` when `bp` is on PATH) and unreferenced scratch files. `node tooling/aesthetics/aesthetics.mjs` writes `aesthetics-report.json`. `compare.mjs <base-report> <head-report>` reports structural findings a change adds; the task signal is left out because CI has no `bp`. The `aesthetics` job in `pr-meta.yml` runs both on the base and head trees (advisory), `tooling/status/status.mjs` runs `aesthetics.mjs`, and `research-coverage-suite.yml` runs the tests here.
