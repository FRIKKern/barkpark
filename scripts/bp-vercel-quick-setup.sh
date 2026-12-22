#!/usr/bin/env bash
# bp-vercel-quick-setup — the old name of `bp vercel quick-setup`.
#
# It passes its arguments on, so there is one implementation: a new
# Barkpark-backed site (workspace, schema, content, read token) or a static one,
# deployed to Vercel. `bp vercel --help` describes the flags.
#
# Two things differ from the command:
#   --server <name|url>   defaults to `barkpark`, not to your active server
#   --admin-token <tok>   goes to bp in its environment; $BARKPARK_ADMIN_TOKEN works too
# --token-ssh and --token-remote-dir are ignored: bp gets the read token over HTTPS.
set -euo pipefail

SERVER="barkpark"
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --server) SERVER="${2:?--server needs a value}"; shift 2 ;;
    --admin-token) BARKPARK_ADMIN_TOKEN="${2:?--admin-token needs a value}"; shift 2 ;;
    --token-ssh|--token-remote-dir)
      echo "note: $1 is not needed any more and is ignored; bp gets the read token over HTTPS" >&2
      shift; [ $# -eq 0 ] || shift ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
if [ -n "${BARKPARK_ADMIN_TOKEN:-}" ]; then export BARKPARK_API_TOKEN="$BARKPARK_ADMIN_TOKEN"; fi
exec "${BP:-bp}" -s "$SERVER" vercel quick-setup ${ARGS[@]+"${ARGS[@]}"}
