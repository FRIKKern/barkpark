<!-- doc-tier: agent | canonical-for: shell-danger-rules | budget: 150tok -->
# Agent Instructions

Canonical guide: **CLAUDE.md** (this directory). Read it first.

Danger rules — always apply:

- Non-interactive shell flags only: `cp -f`, `mv -f`, `apt-get -y`, `ssh`/`scp -o BatchMode=yes` — never hang on a y/n prompt.
- Never `rm` — use `trash` (recoverable).
- Never raw `mix compile` on the server — use `make rebuild` or `make deploy`.
- `api/_build/prod` is LIVE: never delete it by hand. `make rebuild`/`deploy` wipe `api/_build_next` whole (never partially), build aside there, migrate, swap.
- Always `systemctl restart` after compiling — the old BEAM stays in memory.
