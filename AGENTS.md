<!-- doc-tier: agent | canonical-for: shell-danger-rules | budget: 150tok -->
# Agent Instructions

Canonical guide: **CLAUDE.md** (this directory). Read it first.

Danger rules — always apply:

- Non-interactive shell flags only: `cp -f`, `mv -f`, `apt-get -y`, `ssh`/`scp -o BatchMode=yes` — never hang on a y/n prompt.
- Never `rm` — use `trash` (recoverable).
- Never raw `mix compile` on the server — use `make rebuild` or `make deploy`.
- Never `rm -rf api/_build/prod` (LIVE) or build in it. `make rebuild`/`deploy` build aside in `api/_build_next`, migrate, swap. Never partially clean.
- Always `systemctl restart` after compiling — the old BEAM stays in memory.
