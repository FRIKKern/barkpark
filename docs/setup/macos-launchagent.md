<!-- doc-tier: human | canonical-for: local-macos-launchagent | budget: 650tok -->
# Run the local server with launchd

Use launchd to start the server from a [local checkout](SETUP.md) at login, including after a reboot. The systemd `make` targets are production-only. `make api`, tmux `make dev`, and `./scripts/dev/run.sh` end with the session.

Install the LaunchAgent.

```bash
bp setup agent install --dry-run   # print the plist and its path; write nothing
bp setup agent install             # run inside the checkout, or pass --api-dir <checkout>/api
```

It writes `~/Library/LaunchAgents/dev.barkpark.server.plist` with `RunAtLoad` and `KeepAlive` set. launchd runs `bp setup agent run`, which starts `mix phx.server` in `api/` and writes its output to `~/.barkpark/barkpark-server.log`, rotated at 20 MB with 5 old files kept: at most 120 MB on disk (`--max-mb`, `--keep` change it).

Do not point `StandardOutPath` at the server log in a hand-written plist: launchd keeps that file open and never rotates it, so it only grows (one reached 462 MB). In bp's plist `StandardOutPath` is `~/.barkpark/barkpark-server.launchd.log`, for bp diagnostics. bp moves it aside at startup above 2 MB. When the server log cannot be written (a full disk, a read-only folder), bp drops the output, notes it once in that file, and keeps the server running; logging resumes by itself once the disk recovers.

When replacing a hand-written LaunchAgent (as on the Mini), list its keys without printing values. bp sets `MIX_ENV` and `PATH` by default.

```bash
plutil -extract EnvironmentVariables json -o - ~/Library/LaunchAgents/<old>.plist | python3 -c 'import json,sys; print(*json.load(sys.stdin))'
bp setup agent install --env PGPORT=55486 --env DATABASE_URL=<url>   # one --env per key the server needs
```

`--env KEY=VALUE` is repeatable. Values go into the plist’s `EnvironmentVariables` (mode 600). launchd passes them as environment variables. `print`, `--dry-run` and `install` show secret-looking values as `(hidden)`. Without `--env PATH=…`, `PATH` is copied from the shell that runs `install`, so run it from a normal login shell, not from a mise or agent session with temporary folders on its PATH. A plist with the same file name that bp did not write is kept as `<label>.plist.bak`. A job under another label must be stopped first: `launchctl bootout gui/$(id -u)/<old label>`. `install` needs this user logged in at the Mac's screen (launchd's `gui/<uid>` domain); an ssh session alone has none.

`KeepAlive=true` makes launchd respawn the server if it exits.
