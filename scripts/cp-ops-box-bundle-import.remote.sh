#!/usr/bin/env bash
# cp-ops-box-bundle-import.remote.sh — the CONTROL-PLANE body of cp-ops'
# box-disable-bundle-import arm (gh-36474). scripts/cp-ops.sh streams this
# file over ssh stdin to the CP, where `bash -c "$(cat)"` runs it. It takes NO
# input: the one instance it acts on is the constant BDI_ID below, and the
# runner's arm refuses to start unless the dispatch input equals it.
#
# WHY. The Executive decided to turn BARKPARK_ALLOW_BUNDLE_IMPORT off on ONE
# Cloud-managed instance (it closes an open P1; the instance served 0 import
# calls since 2026-10-05). This is a one-box operation, not a general tool:
# changing BDI_ID is a reviewed diff in this file AND in scripts/cp-ops.sh.
#
# WHAT IT DOES, failing closed at every step:
#   1. CP: reads the instance's host from the control plane's own registry
#      (Registry.get_barkpark/1, one SELECT, in the running release over
#      `bin/barkpark_cloud rpc`), and refuses unless exactly one row comes back
#      with a host of the registry's address shape. The host is never printed.
#   2. CP -> box as root with the warm-pool key, as box-probe and
#      fleet-bundle-import-inventory reach a box. The box body (bdi_box, shipped
#      with `declare -f`) then, on the box:
#      a. checks the box's own api/config/runtime.exs still reads the flag by
#         the rule this file applies (`in ~w(1 true yes on)`), else refuses;
#      b. takes the deploy lock (instance-deploy.sh's) NON-blocking, held to
#         the end: a deploy flipping slots is never raced;
#      c. finds the SERVING unit: on a slot box (.slots/ exists) the Caddy
#         upstream localhost:4000|4001, that slot active and the other not; on
#         a plain box the `barkpark` unit on 4000. Anything else refuses;
#      d. before = the serving unit's boot environ (/proc/<MainPID>/environ,
#         that one key), by runtime.exs's rule;
#      e. in every env source the app reads at boot (.env, which api/start.sh
#         sources last, and .slots/blue.env, .slots/green.env), every line that
#         assigns the key with any value but `false` is rewritten to
#         `<same prefix>KEY=false`. Each such file is first copied NEXT TO
#         ITSELF as <file>.bundle-import-off-<UTC ts> (cp -p, then 0600), then
#         replaced atomically (temp file beside it, every other line proven
#         byte-identical, mv -f). If before is true and no file assigns a true,
#         the true comes from a source this arm does not edit: it refuses
#         before touching anything;
#      f. if before was true, `systemctl restart <serving unit>` — the
#         supported way, as #36462: the idle slot holds the previous build, so
#         a flip would need a whole deploy. A short outage on one box;
#      g. verifies: polls http://localhost:<port>/v1/version (40 x 5s, the
#         deploy's gate) for 200, and reads the (new) MainPID's environ again:
#         after must be false. Otherwise result=refused:verify, exit 1.
#
# OUTPUT. Exactly five fixed-shape lines, whatever happens:
#   box_bundle_import_before=<true|false|unknown>
#   edited <N|unknown> file(s)
#   box_bundle_import_after=<true|false|unknown>
#   box_version_http=<3 digits>
#   result=<ok|refused:<word>>
# The box's answer is parsed here line by line against those shapes; anything
# else is `unknown` and refused:box-answer. No env value, hostname, IP or path
# is printed; ssh's and docker's own stderr goes to /dev/null. The runner
# (scripts/cp-ops.sh) passes every line through its per-line secret guard.
#
# RESTORE (manual; not an arm): on the box, each edited file has its backup
# beside it. `cp -p <file>.bundle-import-off-<ts> <file>`, then
# `systemctl restart <serving unit>`.
#
# CP_OPS_BDI_ROOT prefixes the CP-side key path, and on the box
# CP_OPS_BDI_BOXROOT prefixes every filesystem path; CP_OPS_BDI_SLEEP is the
# health-poll interval. All are unset in production (ssh forwards no such
# variable); scripts/cp-ops.test.sh (clause G) sets them to run on fixtures.
# shellcheck disable=SC2329 # the bdi_* box functions are invoked on the box, shipped by declare -f
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-box-bundle-import.remote.sh: needs bash" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "cp-ops-box-bundle-import.remote.sh: refuses to run in POSIX mode" >&2; exit 2 ;;
esac
set -uo pipefail
BDI_ID=8974b239-6dcf-45f1-b1ff-479bc023291b
KEY="${CP_OPS_BDI_ROOT:-}/root/.ssh/barkpark_indx"
KNOWN="${CP_OPS_BDI_ROOT:-}/root/.ssh/known_hosts"
cd /tmp 2>/dev/null || cd /

# ── the box body: shipped with declare -f, run on the box ─────────────────────
bdi_bool() { case "$1" in 1|true|yes|on) echo true ;; *) echo false ;; esac; }
# bdi_pid UNIT — its MainPID, digits only, with a readable environ; else 1.
bdi_pid() {
  local pid
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -r "$R/proc/$pid/environ" ] || return 1
  printf '%s' "$pid"
}
# bdi_running PID — the key in PID's boot environ by the rule; unset is false.
# Newlines in the environ are read as 0x01, so a value is never cut short.
bdi_running() {
  local line g=0
  line=$(LC_ALL=C tr '\n\0' '\001\n' < "$R/proc/$1/environ" | LC_ALL=C grep -E "^$K=") || g=$?
  [ "$g" -le 1 ] || return 1
  line=${line%%$'\n'*}
  if [ "$g" = 1 ]; then echo false; else bdi_bool "${line#*=}"; fi
}
# bdi_vals FILE — each assignment's value, unquoted, comment and blanks gone.
bdi_vals() {
  local line v
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ $ASSIGN_RE ]] || continue
    v=${line#*=}; v=${v%$'\r'}
    v=${v%%[[:space:]]#*}
    v=${v%"${v##*[![:space:]]}"}
    v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
    printf '%s\n' "$v"
  done < "$1"
}
bdi_others() { grep -vE "$ASSIGN_RE" "$1" || [ $? = 1 ]; }
bdi_box() {
  local R="${CP_OPS_BDI_BOXROOT:-}" K=BARKPARK_ALLOW_BUNDLE_IMPORT
  local APP ASSIGN_RE NAP before=unknown after=unknown edited=0 http=000
  local up unit port pid npid f vals v truthy=0 ts tmp ok code u
  local -a change=()
  APP="$R/opt/barkpark"
  ASSIGN_RE="^[[:space:]]*(export[[:space:]]+)?${K}="
  NAP="${CP_OPS_BDI_SLEEP:-5}"
  [[ "$NAP" =~ ^[0-9]{1,2}$ ]] || NAP=5
  umask 077
  cd /tmp 2>/dev/null || cd /
  out() {
    echo "bdi-before=$before"
    echo "bdi-edited=$edited"
    echo "bdi-after=$after"
    echo "bdi-http=$http"
    echo "bdi-result=$1"
    echo "bdi-end"
  }
  # a. runtime.exs reads the key by the rule bdi_bool applies.
  grep -Eq "^[[:space:]]*if System\.get_env\(\"$K\"\) in ~w\(1 true yes on\) do[[:space:]]*$" \
    "$APP/api/config/runtime.exs" 2>/dev/null || { out refused:runtime-rule; return 1; }
  # b. the deploy lock, held until this shell exits (the exec also sends this
  # shell's own stderr to /dev/null: nothing on it is printed anyway).
  exec 9>"$R/var/lock/barkpark-instance-deploy.lock" 2>/dev/null || { out refused:deploy-lock; return 1; }
  flock -n 9 || { out refused:deploy-lock; return 1; }
  # c. the serving unit.
  if [ -d "$APP/.slots" ]; then
    up=$(grep -oE 'localhost:(4000|4001)' "$R/etc/caddy/Caddyfile" 2>/dev/null) || up=""
    case "${up%%$'\n'*}" in
      localhost:4000) unit=barkpark-slot@blue; port=4000; u=barkpark-slot@green ;;
      localhost:4001) unit=barkpark-slot@green; port=4001; u=barkpark-slot@blue ;;
      *) out refused:serving-unit; return 1 ;;
    esac
    [ "$(systemctl is-active "$u" 2>/dev/null)" != active ] || { out refused:serving-unit; return 1; }
    [ "$(systemctl is-active barkpark 2>/dev/null)" != active ] || { out refused:serving-unit; return 1; }
  else
    unit=barkpark; port=4000
  fi
  [ "$(systemctl is-active "$unit" 2>/dev/null)" = active ] || { out refused:serving-unit; return 1; }
  # d. before.
  if ! { pid=$(bdi_pid "$unit") && before=$(bdi_running "$pid"); }; then
    before=unknown; out refused:environ; return 1
  fi
  # e. what changes.
  for f in "$APP/.env" "$APP/.slots/blue.env" "$APP/.slots/green.env"; do
    [ -e "$f" ] || continue
    if ! { [ -f "$f" ] && [ -r "$f" ] && vals=$(bdi_vals "$f"); }; then
      out refused:env-unreadable; return 1
    fi
    [ -n "$vals" ] || continue
    while IFS= read -r v; do [ "$(bdi_bool "$v")" = true ] && truthy=1; done <<< "$vals"
    grep -qvxF false <<< "$vals" && change+=("$f")
  done
  unset vals v
  if [ "$before" = true ] && [ "$truthy" = 0 ]; then out refused:source-unknown; return 1; fi
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  [[ "$ts" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || { out refused:clock; return 1; }
  for f in ${change[@]+"${change[@]}"}; do
    if ! { cp -p "$f" "$f.bundle-import-off-$ts" && chmod 0600 "$f.bundle-import-off-$ts" \
           && cmp -s "$f" "$f.bundle-import-off-$ts"; }; then
      out refused:backup; return 1
    fi
  done
  for f in ${change[@]+"${change[@]}"}; do
    tmp=$(mktemp "$(dirname "$f")/.bundle-import.XXXXXX") || { out refused:edit; return 1; }
    if cp -p "$f" "$tmp" \
       && sed -E "s/^([[:space:]]*(export[[:space:]]+)?)${K}=.*/\\1${K}=false/" "$f" > "$tmp" \
       && [ "$(bdi_others "$f" | cksum)" = "$(bdi_others "$tmp" | cksum)" ] \
       && [ "$(wc -l < "$f")" = "$(wc -l < "$tmp")" ] \
       && mv -f "$tmp" "$f"; then
      edited=$((edited + 1))
    else
      rm -f "$tmp"; out refused:edit; return 1
    fi
  done
  # f. restart the serving unit when it runs with the flag on.
  if [ "$before" = true ]; then
    systemctl restart "$unit" >/dev/null 2>&1 || { out refused:restart; return 1; }
  fi
  # g. verify.
  ok=0
  for _ in $(seq 1 40); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://localhost:${port}/v1/version" 2>/dev/null) || code=000
    [[ "$code" =~ ^[0-9]{3}$ ]] || code=000
    http=$code
    [ "$code" = 200 ] && { ok=1; break; }
    sleep "$NAP"
  done
  if npid=$(bdi_pid "$unit"); then
    after=$(bdi_running "$npid") || after=unknown
    if [ "$before" = true ] && [ "$npid" = "$pid" ]; then after=unknown; fi
  fi
  [ "$ok" = 1 ] && [ "$after" = false ] || { out refused:verify; return 1; }
  out ok
}
bdi_payload() {
  echo "set -uo pipefail"
  declare -f bdi_bool bdi_pid bdi_running bdi_vals bdi_others bdi_box
  echo "bdi_box"
}

# ── the CP side ───────────────────────────────────────────────────────────────
before=unknown; edited=0; after=unknown; http=000
report() {
  echo "box_bundle_import_before=$before"
  echo "edited $edited file(s)"
  echo "box_bundle_import_after=$after"
  echo "box_version_http=$http"
  echo "result=$1"
  [ "$1" = ok ] && exit 0
  exit 1
}
T=$(mktemp -d) || report refused:cp-temp
trap 'rm -rf "$T"' EXIT
[ -f "$KEY" ] || report refused:cp-key
docker ps -q --filter ancestor=cloud-control_plane:latest > "$T/cid" 2>/dev/null
c=$(head -1 "$T/cid")
[[ "$c" =~ ^[0-9a-f]{12,64}$ ]] || report refused:cp-container
# One row by id: `cp-ops-box <host>` when it has one, then the row count.
RPC='rows = case BarkparkCloud.Registry.get_barkpark("'"$BDI_ID"'") do nil -> []; b -> [b] end; Enum.each(rows, fn b -> IO.puts("cp-ops-box " <> to_string(b.host)) end); IO.puts("cp-ops-box-count " <> Integer.to_string(length(rows)))'
timeout 120 docker exec "$c" bin/barkpark_cloud rpc "$RPC" > "$T/registry" 2>/dev/null || report refused:registry
[ "$(sed -n 's/^cp-ops-box-count \([0-9][0-9]*\)$/\1/p' "$T/registry")" = 1 ] || report refused:registry
[ "$(grep -c '^cp-ops-box ' "$T/registry")" = 1 ] || report refused:registry
host=$(sed -n 's/^cp-ops-box //p' "$T/registry")
[[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.:_-]{0,252}$ ]] || report refused:host-shape
# From here a box may have been touched: an unparsed answer leaves `edited`
# unknown, never 0.
edited=unknown
# shellcheck disable=SC2016 # $(cat) expands on the box, not here
bdi_payload | timeout -k 5 600 ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 \
  -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$T/known_hosts $KNOWN" \
  -o LogLevel=ERROR "root@$host" 'bash -c "$(cat)" box-disable-bundle-import' > "$T/answer" 2>/dev/null
unset host
b=""; e=""; a=""; h=""; r=""; end=""; nl=0
while IFS= read -r l; do
  nl=$((nl + 1))
  case "$nl" in
    1) [[ "$l" =~ ^bdi-before=(true|false|unknown)$ ]] && b=${BASH_REMATCH[1]} ;;
    2) [[ "$l" =~ ^bdi-edited=([0-3])$ ]] && e=${BASH_REMATCH[1]} ;;
    3) [[ "$l" =~ ^bdi-after=(true|false|unknown)$ ]] && a=${BASH_REMATCH[1]} ;;
    4) [[ "$l" =~ ^bdi-http=([0-9]{3})$ ]] && h=${BASH_REMATCH[1]} ;;
    5) [[ "$l" =~ ^bdi-result=(ok|refused:[a-z-]{1,24})$ ]] && r=${BASH_REMATCH[1]} ;;
    6) [ "$l" = bdi-end ] && end=1 ;;
  esac
done < "$T/answer"
if [ "$nl" = 6 ] && [ -n "$b" ] && [ -n "$e" ] && [ -n "$a" ] && [ -n "$h" ] && [ -n "$r" ] && [ -n "$end" ]; then
  before=$b; edited=$e; after=$a; http=$h
  # ok only as the box's own verdict AND what it reports: never trust one alone.
  if [ "$r" = ok ] && { [ "$a" != false ] || [ "$h" != 200 ]; }; then r=refused:verify; fi
  report "$r"
fi
report refused:box-answer
