#!/usr/bin/env bash
# read-instance-pause.sh: is the content server's autoupdate paused in Cloud?
#
# Prints two lines, `paused=true|false|unknown` and `reason=...`, and nothing
# else on stdout. deploy.yml reads it three times: in `instance-pause`, to skip the
# deploy job, in that job before anything reaches the server, and there once more
# when it has the server's lock (ask-before-deploy.sh).
#
# THE READ: SSH to the control plane, take WORKER_TOKEN from the running
# container and call Cloud's own API, `GET /v1/internal/barkparks`, from there.
# The token stays on that host and is never printed. The row is the one whose
# `host` equals GUERRILLA_HOST.
#
# FAILS CLOSED. `true` and `false` come only from a clear answer. A missing
# secret, SSH, the container, the token, the HTTP answer, a body that does not
# parse, no such row, or a field that is absent or no boolean give `unknown`.
# It tries again for two minutes first: the same run may be replacing the
# control plane, which then answers a moment later.
#
# Env: DEPLOY_SSH_KEY CP_HOST GUERRILLA_HOST GITHUB_WORKSPACE (for deploy/known_hosts)
#      PAUSE_READ_FOR   seconds in which a new try may start (default 120)
#      PAUSE_READ_WAIT  seconds between two tries (default 15)
# Exit: always 0. A caller deploys on the word `false` alone.
set -u

KEY="$(mktemp)" || { printf 'paused=unknown\nreason=no temporary file\n'; exit 0; }
trap 'rm -f "$KEY"' EXIT
chmod 600 "$KEY"
printf '%s\n' "${DEPLOY_SSH_KEY:-}" > "$KEY"

# Runs on the control plane. It prints KEY=value lines and always exits 0, so
# this script goes by what it says. The container is found by its compose
# service, never by the image tag `latest`: a build takes that tag from the
# running container before the new one is up. Blue and green share one token.
REMOTE='set -u
CID="$(docker ps --format "{{.ID}} {{.Label \"com.docker.compose.service\"}}" | sed -n "s/ control_plane.*//p" | sed -n 1p)"
if [ -z "$CID" ]; then echo "PAUSE_ERROR=no_control_plane_container"; exit 0; fi
WT="$(docker exec "$CID" printenv WORKER_TOKEN)"
if [ -z "$WT" ]; then echo "PAUSE_ERROR=empty_worker_token"; exit 0; fi
F="$(mktemp)"
CODE="$(curl -s -o "$F" -w "%{http_code}" --max-time 30 -H "authorization: Bearer $WT" https://barkpark.cloud/v1/internal/barkparks)"
echo "PAUSE_CURL_RC=$?"
echo "PAUSE_HTTP=$CODE"
echo "PAUSE_BODY=$(tr -d "\n" < "$F")"
rm -f "$F"
exit 0'

paused=unknown
reason=""
read_once() { # sets paused and reason
  local out err http curl_rc body state
  if ! out="$(ssh -i "$KEY" -o StrictHostKeyChecking=yes -o UserKnownHostsFile="${GITHUB_WORKSPACE:-.}/deploy/known_hosts" \
    -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 "root@${CP_HOST}" "$REMOTE")"; then
    reason="the control plane could not be reached over SSH"
    return
  fi
  err="$(sed -n 's/^PAUSE_ERROR=//p' <<<"$out")"
  http="$(sed -n 's/^PAUSE_HTTP=//p' <<<"$out")"
  curl_rc="$(sed -n 's/^PAUSE_CURL_RC=//p' <<<"$out")"
  body="$(sed -n 's/^PAUSE_BODY=//p' <<<"$out")"
  # The reason ends in a public issue. It is made of the words in this file and of
  # numbers, never of what the other side sent.
  case "$err" in
    "") ;;
    no_control_plane_container|empty_worker_token) reason="$err"; return ;;
    *) reason="the control plane gave an answer that is not known"; return ;;
  esac
  case "$http" in [0-9][0-9][0-9]) ;; *) http="" ;; esac
  case "$curl_rc" in [0-9]|[0-9][0-9]) ;; *) curl_rc="" ;; esac
  if [ "$curl_rc" != "0" ] || [ "$http" != "200" ]; then
    reason="GET /v1/internal/barkparks answered http=${http:-none} curl_rc=${curl_rc:-none}"
    return
  fi
  # jq prints an answer for a good document and then fails on what follows it,
  # so its exit code counts too.
  state="$(jq -r --arg h "$GUERRILLA_HOST" '
    [.barkparks | arrays | .[] | select(.host == $h)] as $rows
    | if ($rows | length) == 0 then "none"
      elif any($rows[]; .autoupdate_paused == true) then "true"
      elif all($rows[]; .autoupdate_paused == false) then "false"
      elif all($rows[]; has("autoupdate_paused")) then "unclear"
      else "absent" end' <<<"$body" 2>/dev/null)" || state=""
  case "$state" in
    true) paused=true ;;
    false) paused=false ;;
    none) reason="no Cloud row has the content server's host" ;;
    absent) reason="Cloud does not serve autoupdate_paused" ;;
    unclear) reason="autoupdate_paused is neither true nor false" ;;
    *) reason="the fleet list did not parse" ;;
  esac
}

if [ -z "${DEPLOY_SSH_KEY:-}" ] || [ -z "${CP_HOST:-}" ] || [ -z "${GUERRILLA_HOST:-}" ]; then
  reason="DEPLOY_SSH_KEY, CP_HOST or GUERRILLA_HOST is not set"
else
  wait="${PAUSE_READ_WAIT:-15}"
  end=$((SECONDS + ${PAUSE_READ_FOR:-120}))
  while read_once; [ "$paused" = unknown ] && [ $((SECONDS + wait)) -lt "$end" ]; do
    sleep "$wait"
  done
  [ "$paused" = unknown ] || reason=""
fi
# One line: a line break here would start a new output in the workflow.
reason="$(tr -s '[:space:]' ' ' <<<"$reason" | cut -c1-200)"
printf 'paused=%s\nreason=%s\n' "$paused" "${reason% }"
exit 0
