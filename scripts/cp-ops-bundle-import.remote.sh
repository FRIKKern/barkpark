#!/usr/bin/env bash
# cp-ops-bundle-import.remote.sh — the REMOTE body of cp-ops' STANDBY arms
# guerrilla-disable-bundle-import (MODE=disable) and
# guerrilla-restore-bundle-import (MODE=restore) (gh-36444). scripts/cp-ops.sh
# streams this file over ssh stdin to guerrilla, where `bash -c "$(cat)" NAME
# MODE` runs it. MODE is a LITERAL in the runner's arm — no dispatch input, no
# runner-side variable and no free text reaches this file; any other $1 exits 2.
#
# WHY IT EXISTS. A pre-existing COPY field-shift lets a crafted remap bundle
# write rows into another workspace while bundle import is on (R3 of #36451
# fixes the code). The Executive pre-authorised ONE mitigation: if the
# inventory arm shows allow_bundle_import is ON on guerrilla, turn it OFF. This
# arm is that mitigation, written and reviewed ahead of time.
#
# WHAT disable DOES, in order, failing closed at every step:
#   1. Reads the env var name from the BOX'S OWN api/config/runtime.exs: the
#      `System.get_env("<NAME>") in ~w(<truthy>)` line whose body sets
#      `:allow_bundle_import, true`. The name and the truthy list are parsed,
#      never assumed; an unparseable or ambiguous runtime.exs stops the arm
#      before anything is touched.
#   2. Takes the deploy lock (instance-deploy.sh's /var/lock/barkpark-instance-
#      deploy.lock) NON-blocking: a running deploy or self-update is flipping
#      slots, and this arm must never race it. Held for the whole run.
#   3. Finds the LIVE slot the way instance-deploy.sh does — the Caddy upstream
#      `localhost:4000|4001` — and requires that slot active and the other not.
#   4. before = the live unit's boot environ (/proc/<MainPID>/environ, that ONE
#      key only), by runtime.exs's rule.
#   5. If before is false and no env file assigns a truthy value: prints
#      `already-off` and changes nothing (no backup, no restart).
#   6. Backs up /opt/barkpark/.env and every .slots/<slot>.env that assigns the
#      key into /var/backups/barkpark-bundle-import/off-<UTC ts>/ (dir 0700,
#      files 0600, `cp -p` so the original's owner/times ride along).
#   7. Rewrites ONLY the lines that assign the key (`KEY=`, `export KEY=`, any
#      indentation) to `<same prefix>KEY=false`, by instance-deploy.sh's safe
#      method: the new text goes into a temp file next to the original (cp -p
#      first, so mode and owner match), the arm checks every OTHER line is
#      byte-identical, then `mv -f` replaces the file atomically.
#   8. Restarts the LIVE slot. The deploy's zero-downtime path (boot the idle
#      slot, health-gate it, flip Caddy) is NOT available here: both slots
#      share one checkout, and the idle slot's api/_build_<idle> holds the
#      PREVIOUS deploy's build. Booting it would `mix phx.server`-recompile the
#      current source into that stale root — instance-deploy.sh's rollback
#      block ("Flip+reset, never flip-only") and deploy/README.md ("never
#      rebuilt under the live BEAM") rule that out, and only a full clean build
#      + migrate (minutes of CPU, the whole forward deploy) makes it safe. So
#      this arm prints a WARNING and runs `systemctl restart
#      barkpark-slot@<live>`: a short outage (the 60s TimeoutStopSec drain at
#      most, plus boot), on a build that is already compiled for this sha.
#   9. Waits for the slot's own port to answer /status.json 200 (the deploy's
#      40 x 5s gate), reads the NEW MainPID's environ for the one key, and
#      probes the public health URL the way the deploy does (Caddy on this box,
#      --resolve <host>:443:127.0.0.1). Exit 0 only if after=false and both 200.
#
# WHAT restore DOES: steps 1-4, then takes the NEWEST off-<ts> backup and, for
# each file in it, puts back ONLY the lines that assign the key (the i-th
# assignment in the file gets the backup's i-th assignment; every other line
# stays as it is NOW). A file whose count of assignments changed since the
# backup stops the arm before any write. It backs the current files up into
# on-<ts>/ first, then restarts and verifies the same way; success is after =
# the value the restored files give the live slot (.env wins over the slot
# file, as api/start.sh sources it last).
#
# OUTPUT. Only fixed-shape lines: before=<true|false>, after=<true|false>,
# backup=<path>, warning=<fixed text>, restarted=<slot|none>,
# health=<3 digits>, already-off / already-restored, error=<fixed code>
# [file=<fixed label>]. No word in them runs to 32 [A-Za-z0-9_+-] characters,
# which the guard would read as a token (scripts/cp-ops.test.sh checks). An
# env file's contents and a raw value are never printed. The runner
# (scripts/cp-ops.sh) still runs the output through the inventory arm's
# fail-closed secret guard.
#
# CP_OPS_BI_ROOT prefixes every FILESYSTEM path (/opt, /proc, /etc, /var); it
# is unset on guerrilla. CP_OPS_BI_SLEEP is the health-poll interval (default
# 5). scripts/cp-ops.test.sh sets both to run this on a fixture box.
set -uo pipefail
MODE="${1:-}"
case "$MODE" in disable|restore) ;; *) echo "error=bad-mode"; exit 2 ;; esac
R="${CP_OPS_BI_ROOT:-}"
APP="$R/opt/barkpark"
RUNTIME_EXS="$APP/api/config/runtime.exs"
CADDYFILE="$R/etc/caddy/Caddyfile"
LOCK="$R/var/lock/barkpark-instance-deploy.lock"
BK="$R/var/backups/barkpark-bundle-import"
# instance-deploy.sh's defaults (BLUE_PORT, GREEN_PORT, HEALTH_HOST, HEALTH_PATH).
BLUE_PORT=4000
GREEN_PORT=4001
HEALTH_HOST=guerrilla.barkpark.cloud
HEALTH_PATH=/status.json
NAP="${CP_OPS_BI_SLEEP:-5}"
[[ "$NAP" =~ ^[0-9]{1,2}$ ]] || NAP=5
umask 077
export LC_ALL=C
cd /tmp 2>/dev/null || cd /

die() { echo "error=$1${2:+ file=$2}"; exit 1; } # code [label]
show() { printf '%s' "${1#"$R"}"; } # a path as it is on the box

# ── 1. the key, from runtime.exs ─────────────────────────────────────────────
# The `if System.get_env("NAME") in ~w(a b c) do` line, then the config line
# that sets :allow_bundle_import to true before the block's `end`. Prints
# "NAME a b c" once per such block.
# shellcheck disable=SC2016 # awk program
spec=$(awk '
  /System\.get_env\("[A-Z][A-Z0-9_]*"\) in ~w\([a-z0-9 ]+\) do/ {
    n = $0; sub(/.*System\.get_env\("/, "", n); sub(/".*/, "", n)
    w = $0; sub(/.*~w\(/, "", w); sub(/\).*/, "", w)
    cand = n " " w; next
  }
  cand != "" && /config :barkpark, :allow_bundle_import, true/ { print cand; cand = ""; next }
  /^end/ { cand = "" }
' "$RUNTIME_EXS" 2>/dev/null) || spec=""
[ -n "$spec" ] && [ "${spec%%$'\n'*}" = "$spec" ] || die runtime-exs-unparsed
KEY=${spec%% *}
TRUTHY=" ${spec#* } "
[[ "$KEY" =~ ^[A-Z][A-Z0-9_]*$ ]] || die runtime-exs-unparsed
case "$TRUTHY" in *" false "*) die runtime-exs-unparsed ;; esac
unset spec
ASSIGN_RE="^[[:space:]]*(export[[:space:]]+)?${KEY}="

as_bool() {
  case "$1" in ""|*[[:space:]]*) echo false; return 0 ;; esac
  case "$TRUTHY" in *" $1 "*) echo true ;; *) echo false ;; esac
}

# ── 2. the deploy lock ───────────────────────────────────────────────────────
exec 9>"$LOCK" || die deploy-lock-unopenable
flock -n 9 || die deploy-lock-held

# ── 3. the live slot ─────────────────────────────────────────────────────────
up=$(grep -oE "localhost:(${BLUE_PORT}|${GREEN_PORT})" "$CADDYFILE" 2>/dev/null) || die caddy-upstream-unread
up=${up%%$'\n'*}
case "${up#localhost:}" in
  "$BLUE_PORT") LIVE=blue; IDLE=green; PORT=$BLUE_PORT ;;
  "$GREEN_PORT") LIVE=green; IDLE=blue; PORT=$GREEN_PORT ;;
  *) die caddy-upstream-unread ;;
esac
[ "$(systemctl is-active "barkpark-slot@$LIVE" 2>/dev/null)" = active ] || die live-slot-not-active
[ "$(systemctl is-active "barkpark-slot@$IDLE" 2>/dev/null)" != active ] || die both-slots-active

# unit_pid — the live unit's MainPID, digits only, with a readable environ.
unit_pid() {
  local pid
  pid=$(systemctl show -p MainPID --value "barkpark-slot@$LIVE" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -r "$R/proc/$pid/environ" ] || return 1
  printf '%s' "$pid"
}
# running_bool PID — the key in PID's boot environ, as true/false. Unset is false.
running_bool() {
  local line
  line=$(tr '\0' '\n' < "$R/proc/$1/environ" | grep -E "^${KEY}=") || { echo false; return 0; }
  line=${line%%$'\n'*}
  as_bool "${line#*=}"
}
# assign_vals FILE — one line per assignment of the key: its value, unquoted,
# trailing comment and blanks dropped (what start.sh's `source` and systemd's
# EnvironmentFile= read for the plain forms an operator writes). For CAPTURE.
assign_vals() {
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
# effective — the live slot's next-boot value: .env's LAST assignment wins
# (api/start.sh sources it over the slot's EnvironmentFile=), else the slot
# file's last, else unset (false).
effective() {
  local v
  v=$(assign_vals "$APP/.env" 2>/dev/null)
  [ -n "$v" ] || v=$(assign_vals "$APP/.slots/$LIVE.env" 2>/dev/null)
  as_bool "${v##*$'\n'}"
}
# others FILE — every line that does NOT assign the key (the self-check).
others() { grep -vE "$ASSIGN_RE" "$1" || [ $? = 1 ]; }

# replace_atomically FILE NEWFILE — NEWFILE's bytes become FILE's, via a temp
# file beside FILE (cp -p: FILE's mode/owner), after proving every line that
# does not assign the key is unchanged. mv -f on one filesystem is atomic.
replace_atomically() {
  local f="$1" new="$2" tmp
  tmp=$(mktemp "$(dirname "$f")/.bundle-import.XXXXXX") || return 1
  if cp -p "$f" "$tmp" && cat "$new" > "$tmp" \
     && [ "$(others "$f" | cksum)" = "$(others "$tmp" | cksum)" ] \
     && [ "$(wc -l < "$f")" = "$(wc -l < "$tmp")" ] \
     && mv -f "$tmp" "$f"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# Files the key can come from, as label:path.
FILES="env:$APP/.env slot-blue.env:$APP/.slots/blue.env slot-green.env:$APP/.slots/green.env"

pid=$(unit_pid) || die live-pid-unreadable
BEFORE=$(running_bool "$pid")
echo "before=$BEFORE"

# ── 4. what changes ──────────────────────────────────────────────────────────
TS=$(date -u +%Y%m%dT%H%M%SZ)
[[ "$TS" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || die clock-unread
WORK=$(mktemp -d) || die tmp-unwritable
trap 'rm -rf "$WORK"' EXIT
CHANGE=""   # labels whose file gets rewritten
BACKUP=""   # labels backed up before any write

if [ "$MODE" = disable ]; then
  truthy=0
  for lf in $FILES; do
    l=${lf%%:*}; f=${lf#*:}
    [ -e "$f" ] || continue
    [ -r "$f" ] || die unreadable "$l"
    vals=$(assign_vals "$f")
    [ -n "$vals" ] || continue
    while IFS= read -r v; do [ "$(as_bool "$v")" = true ] && truthy=1; done <<< "$vals"
    grep -qvxF false <<< "$vals" && CHANGE="$CHANGE $l"
    # .env is backed up below in any case; a slot file only when it sets the key.
    [ "$l" = env ] || BACKUP="$BACKUP $l"
    sed -E "s/^([[:space:]]*(export[[:space:]]+)?)${KEY}=.*/\\1${KEY}=false/" "$f" > "$WORK/$l"
  done
  unset vals
  if [ "$BEFORE" = false ] && [ "$truthy" = 0 ]; then
    echo already-off
    exit 0
  fi
  BACKUP="env$BACKUP"
else
  [ -d "$BK" ] || die no-backup
  newest=""
  for d in "$BK"/off-*; do
    [ -d "$d" ] || continue
    [[ "${d##*/}" =~ ^off-[0-9]{8}T[0-9]{6}Z$ ]] || continue
    [[ "${d##*/}" > "${newest##*/}" ]] && newest=$d
  done
  [ -n "$newest" ] || die no-backup
  for lf in $FILES; do
    l=${lf%%:*}; f=${lf#*:}
    [ -e "$newest/$l" ] || continue
    [ -r "$f" ] || die restore-target-missing "$l"
    grep -E "$ASSIGN_RE" "$newest/$l" > "$WORK/$l.want" || [ $? = 1 ] || die unreadable "$l"
    grep -E "$ASSIGN_RE" "$f" > "$WORK/$l.now" || [ $? = 1 ] || die unreadable "$l"
    cmp -s "$WORK/$l.want" "$WORK/$l.now" && continue
    [ "$(wc -l < "$WORK/$l.want")" = "$(wc -l < "$WORK/$l.now")" ] || die restore-shape-changed "$l"
    # The i-th assignment line takes the backup's i-th; nothing else moves.
    # shellcheck disable=SC2016 # awk program
    awk -v re="$ASSIGN_RE" '
      NR == FNR { want[NR] = $0; next }
      $0 ~ re { i++; print want[i]; next }
      { print }
    ' "$WORK/$l.want" "$f" > "$WORK/$l" || die restore-build-failed "$l"
    CHANGE="$CHANGE $l"; BACKUP="$BACKUP $l"
  done
fi

# The value the live slot boots with once the change is in place.
if [ "$MODE" = disable ]; then
  WANT=false
else
  # Evaluated on the would-be files: copy, swap in the rebuilt ones, read.
  mkdir -p "$WORK/app/.slots"
  cp -p "$APP/.env" "$WORK/app/.env" 2>/dev/null || :
  cp -p "$APP/.slots/$LIVE.env" "$WORK/app/.slots/$LIVE.env" 2>/dev/null || :
  for l in $CHANGE; do
    case "$l" in
      env) cp "$WORK/$l" "$WORK/app/.env" ;;
      "slot-$LIVE.env") cp "$WORK/$l" "$WORK/app/.slots/$LIVE.env" ;;
    esac
  done
  WANT=$(APP="$WORK/app" effective)
  if [ -z "$CHANGE" ] && [ "$BEFORE" = "$WANT" ]; then
    echo already-restored
    exit 0
  fi
fi

# ── 5. backups, then the rewrite ─────────────────────────────────────────────
if [ -n "$BACKUP" ]; then
  [ "$MODE" = disable ] && dir="$BK/off-$TS" || dir="$BK/on-$TS"
  if ! { mkdir -p "$BK" && chmod 0700 "$BK" && mkdir "$dir" && chmod 0700 "$dir"; }; then
    die backup-dir-unwritable
  fi
  for l in $BACKUP; do
    for lf in $FILES; do [ "${lf%%:*}" = "$l" ] && f=${lf#*:}; done
    [ -e "$f" ] || continue
    if ! { cp -p "$f" "$dir/$l" && chmod 0600 "$dir/$l" && cmp -s "$f" "$dir/$l"; }; then
      die backup-failed "$l"
    fi
    echo "backup=$(show "$dir/$l")"
  done
fi
for l in $CHANGE; do
  for lf in $FILES; do [ "${lf%%:*}" = "$l" ] && f=${lf#*:}; done
  replace_atomically "$f" "$WORK/$l" || die rewrite-failed "$l"
done

# ── 6. apply: restart the live slot (see the header, step 8) ─────────────────
if [ "$BEFORE" = "$WANT" ]; then
  # The running slot already has the wanted value; only the files moved.
  echo "after=$BEFORE"
  echo "restarted=none"
else
  echo "warning=restarting the LIVE slot $LIVE: a short outage (an idle-slot flip needs a full deploy build)"
  systemctl restart "barkpark-slot@$LIVE" >/dev/null 2>&1 || die restart-failed "barkpark-slot@$LIVE"
  echo "restarted=$LIVE"
  ok=0
  for _ in $(seq 1 40); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://localhost:${PORT}${HEALTH_PATH}" 2>/dev/null) || code=000
    [ "$code" = 200 ] && { ok=1; break; }
    sleep "$NAP"
  done
  npid=$(unit_pid) || npid=""
  if [ -z "$npid" ]; then
    echo "after=unknown"
  else
    [ "$npid" != "$pid" ] || { echo "after=unknown"; die restart-kept-old-pid; }
    AFTER=$(running_bool "$npid")
    echo "after=$AFTER"
  fi
  [ "$ok" = 1 ] || { echo "health=$code"; die slot-unhealthy "barkpark-slot@$LIVE"; }
  [ -n "$npid" ] || die live-pid-unreadable
  [ "$AFTER" = "$WANT" ] || die "after-not-$WANT"
fi
code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 --resolve "${HEALTH_HOST}:443:127.0.0.1" "https://${HEALTH_HOST}${HEALTH_PATH}" 2>/dev/null) || code=000
[[ "$code" =~ ^[0-9]{3}$ ]] || code=000
echo "health=$code"
[ "$code" = 200 ] || die public-health-not-200
