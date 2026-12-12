<!-- doc-tier: human -->
# tooling/task-obsession

The re-land check: does a pull request touch files that a recently closed task already landed? `reland_fetch.py` pulls closed tasks from the task ledger and `reland_check.py` flags overlaps with the PR's files. It is advisory and never blocks a merge. `pr-meta.yml` runs both in its re-land job; `reland_check.test.sh` and the workflow simulation (`reland_workflow_sim.py`, `reland_loudfail.test.sh`) run as shell-harness legs. `CALIBRATION.md`, `gen_candidate_pairs.py`, `judge_prompt.md` and the `calibration-*.json` files are the July 2026 judge calibration the thresholds came from.
