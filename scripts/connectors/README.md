# scripts/connectors — the Cloud sandbox runner and its proofs

This folder holds the runner that executes a Studio chat turn inside an isolated
Vercel Sandbox (the `:cloud` execution profile), plus the scripts that prove how
it behaves. The connectors bridge service itself lives in `connectors/`; its
design history is in `.claude/workflows/bp-connectors-charter.md`.

## What is here

| File | What it is | How it runs |
|---|---|---|
| `cloud-sandbox-runner.mjs` | The runner. A dependency-free Node script over the `vercel` CLI. ClaudeChat spawns it for a `:cloud` turn (`api/lib/barkpark/studio_chat/provider/claude.ex`). | Deployed: `deploy/instance-deploy.sh` copies it to `/usr/local/bin/` on each deploy. CI: `node --check`, and every proof below drives it. |
| `cloud-claude-pinned-version.txt` | The `claude` CLI version the runner installs and checks inside the sandbox. Separate from `scripts/claude-pinned-version.txt`. | Read by the runner at start-up. |
| `preflight-vercel.sh` | Checks a host is ready for a live turn: `vercel` installed, logged in, Sandbox access under the team scope, `ANTHROPIC_API_KEY` set. Never creates a sandbox. | CI: `--self-test`. By hand before any live turn. |
| `w12-shim-confinement-proof.sh` | Proves the local `vercel` child only sees an allowlisted environment, so the Barkpark token and the Anthropic key do not leak into it. | CI |
| `w14-session-sandbox-proof.sh` | Proves the session lifecycle: reuse with `--sandbox-id`, stop-not-remove with `--keep-sandbox`, and the `bp_sandbox` side frame. | CI |
| `w19-claude-version-pin-proof.sh` | Proves the pinned `claude` version is installed, and that a different version in the sandbox is reported loudly. | By hand only; no workflow runs it. `--check` lints and prints the plan. |
| `w25-credential-embed-proof.sh` | Proves tool credentials reach the sandbox as a copied 0600 file, never through argv or env, and that a cross-workspace request is refused. | CI |
| `w29-egress-allowlist-proof.sh` | Proves the `--allowed-domain` set on sandbox create is exactly the base set plus each installed connector's hosts. | CI |
| `w30-shim-sanitize-proof.sh` | Proves secret-shaped text from the `vercel` child's stderr is removed before the runner prints an error. | CI |
| `w11-isolated-turn-proof.sh` | One real sandbox turn with a deliberately wrong API key; passes when the turn returns the expected 401 and no sandbox is left behind. | By hand only (needs a logged-in `vercel`); no workflow runs it. `--check` provisions nothing. |
| `w35-live-turn-driver.sh` | The driver a person uses for a real turn with a real key: `bake`, `single`, `multiturn`, `teardown`. Runs the preflight first. | CI: `--self-test` (fake `vercel`, no credentials). Live modes by hand. |

The CI proofs (`w12`, `w14`, `w25`, `w29`, `w30`, plus `--self-test` on
`preflight-vercel.sh` and `w35-live-turn-driver.sh`) run against a generated
fake `vercel`: no real sandbox, no real key, no network. CI runs them in the
`shim-confinement` job of `.github/workflows/connectors.yml`, which names each
script; it does not discover new files in this folder, so a new proof needs its
own step there. That job is not a required check.

The remaining scripts are run by hand: `w19-claude-version-pin-proof.sh` also
uses a fake `vercel` and provisions no live sandbox (it is only not in CI;
`--check` just lints and prints the plan), while `w11-isolated-turn-proof.sh`
starts a real sandbox turn unless `--check` is passed and
`w35-live-turn-driver.sh` live modes (`bake`, `single`, `multiturn`,
`teardown`) run against a real sandbox and key.

## Running a proof locally

```bash
node --check scripts/connectors/cloud-sandbox-runner.mjs
shellcheck -S error scripts/connectors/w12-shim-confinement-proof.sh
bash scripts/connectors/w12-shim-confinement-proof.sh
bash scripts/connectors/preflight-vercel.sh --self-test
bash scripts/connectors/w35-live-turn-driver.sh --self-test
```

The other fake-`vercel` proofs (`w14`, `w19`, `w25`, `w29`, `w30`) run the same
way: `bash scripts/connectors/<name>.sh` (`w19` provisions no live sandbox; it
is only not in CI). Only `w11-isolated-turn-proof.sh` needs `--check` to avoid
provisioning a live sandbox.

## On a deployed host

`deploy/instance-deploy.sh` installs two files on every deploy:

- `/usr/local/bin/cloud-sandbox-runner.mjs`, a copy of the runner;
- `/usr/local/bin/cloud-sandbox-runner`, a two-line wrapper that runs it with
  `/usr/local/bin/barkpark-node`. The service PATH has no `node`, so the
  runner's own `#!/usr/bin/env node` line would not work there.

ClaudeChat finds the wrapper by its bare name, so `:sandbox_runner` stays unset.
`deploy/instance-deploy_test.sh` checks the wrapper's content and that the
installed `.mjs` matches the source. More in `deploy/README.md`.

## Snapshot storage

In keep mode (`--keep-sandbox`) the runner stops a sandbox instead of removing
it, and every stop leaves a snapshot (about 246 MB, kept 30 days). `vercel
sandbox remove` does not delete those snapshots, and stopped sandboxes do not
show in `sandbox ls`, so a long session builds up storage. On a keep-mode
create the runner passes `--keep-last-snapshots` and `--snapshot-expiration`
when `vercel sandbox create --help` lists them; otherwise nothing removes these
snapshots automatically, and `vercel sandbox snapshots ls` shows them.

## Live turns

A live turn needs a host where `preflight-vercel.sh` passes. Use
`w35-live-turn-driver.sh`; it removes the sandboxes and snapshots it made when
it exits. The step-by-step human checklist is
[`connectors/docs/live-gates-packet.md`](../../connectors/docs/live-gates-packet.md).
