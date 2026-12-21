<!-- doc-tier: human -->
# tooling/fleet

The provider-neutral worker loop for the Personal Dev Fleet. `fleet-run.sh` turns any headless agent (Claude Code, Codex, or a custom command) into a worker that listens for `bp` tasks, claims one, runs it and closes it; Usage: `bash tooling/fleet/fleet-run.sh capacity | listen <worker> | once <task-id> <worker>`, with `FLEET_AGENT` naming the agent. `spend-aggregate.py` totals spend from the per-worker ledgers for the dispatch cap. The contract is in `fleet-protocol.md`. CI runs `fleet-run-verdict-test.sh` and `spend-aggregate.test.sh` as shell-harness legs (`.github/shell-harness-legs.json`, `shell-harnesses.yml`).
