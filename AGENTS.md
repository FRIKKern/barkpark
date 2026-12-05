<!-- doc-tier: agent | canonical-for: shell-danger-rules | budget: 150tok -->
# Agent Instructions

Read **CLAUDE.md** (this directory) first.

Before every push: `make prepush` (CI's doc + size gates).

Danger rules (always):

- Non-interactive flags only: `cp -f`, `mv -f`, `apt-get -y`, `ssh`/`scp -o BatchMode=yes` — never hang on a prompt.
- Never `rm` — use `trash`. Sole exception: scripted `rm -rf api/_build/prod` in `make rebuild`/`precheck`/post-merge hook.
- Never raw `mix compile` on the server — use `make rebuild` or `make deploy`.
- Never partially clean `_build` — nuke all of `_build/prod`.
- Always `systemctl restart` after compiling — the old BEAM stays loaded.
