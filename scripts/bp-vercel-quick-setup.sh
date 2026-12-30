#!/usr/bin/env bash
# bp-vercel-quick-setup — the old name of `bp vercel quick-setup`.
#
# It passes its arguments on, so there is one implementation: a new
# Barkpark-backed site (workspace, schema, content, read token) or a static one,
# deployed to Vercel. `bp vercel --help` describes the flags.
#
# Two things differ from the command:
#   --server <name|url>   defaults to `barkpark`, not to your active server
#   --admin-token <tok>   is used instead of the server's saved token; so is
#                         $BARKPARK_ADMIN_TOKEN, which keeps it off the command line
# Without a terminal, pass --yes: a Barkpark-backed site on production stops (exit 2) without it.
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
BP="${BP:-bp}"
if [ -z "${BARKPARK_ADMIN_TOKEN:-}" ]; then
  exec "$BP" -s "$SERVER" vercel quick-setup ${ARGS[@]+"${ARGS[@]}"}
fi

# With -s, bp takes the token saved for that server before one in the
# environment. A token given here must win, so bp gets the address and the token
# in the environment and no -s. A saved name is looked up; that sends nothing.
stop() { echo "stopped, nothing was sent: $*" >&2; exit 2; }
case "$SERVER" in
  http://*|https://*) URL="$SERVER" ;;
  *)
    command -v jq >/dev/null 2>&1 || stop "looking up --server $SERVER needs jq. Give the server's address instead"
    URL="$("$BP" servers -o json | jq -r --arg s "$SERVER" '
      ($s | ascii_downcase) as $s
      | [.servers[]? | select([.name, .instance_id, .aliases[]?] | any(. != null and ascii_downcase == $s)) | .server][0] // empty')" \
      || stop "the saved servers could not be read"
    [ -n "$URL" ] || stop "no saved server is called $SERVER, and the given admin token needs an address. Pass --server https://…"
    ;;
esac
export BARKPARK_API_URL="$URL" BARKPARK_API_TOKEN="$BARKPARK_ADMIN_TOKEN"
exec "$BP" vercel quick-setup ${ARGS[@]+"${ARGS[@]}"}
