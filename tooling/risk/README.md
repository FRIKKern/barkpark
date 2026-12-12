<!-- doc-tier: human -->
# tooling/risk

Three per-file risk signals for the codebase-intelligence pipeline: defect history (bug-fix and revert commits from git), test coverage (real coverage from `go test -cover` and `mix test --cover` where a suite runs, a sibling-test proxy elsewhere, via `test-proxy.mjs`), and ownership (top author's share and author count). `node tooling/risk/risk.mjs` writes `risk-report.json`; add `--no-coverage` to skip the Go and Elixir suites. `fn-coverage.mjs` finds uncovered public functions inside well-covered files from coverage data already on disk. `tooling/status/status.mjs` runs `risk.mjs`, and `research-coverage-suite.yml` runs the tests here.
