#!/usr/bin/env bash
# cp-ops-revoke-stale-admin.remote.sh — the REMOTE body of cp-ops'
# guerrilla-revoke-stale-admin-plan and guerrilla-revoke-stale-admin arms
# (issue #36474, gh-36530). scripts/cp-ops.sh streams this file over ssh stdin
# to guerrilla, where `bash -c "$(cat)" <role>` runs it. The role ($0) is one
# of two fixed words the runner writes, never a dispatch input:
#
#   rsa-plan   read-only: the selection and the operator list, nothing written.
#   rsa-write  the same selection, then the revoke THROUGH THE APP, then a
#              re-read.
#
# It takes NO other input: no argv, no dispatch input, no runner variable.
#
# WHAT IT REVOKES (the Executive's decision on #36474: two stale non-system
# admin tokens, last used 2026-10-09 and 2026-10-13). The rows are SELECTED
# HERE, on the box, and their ids never leave it:
#   - api_tokens with 'admin' in permissions,
#   - revoked_at IS NULL,
#   - last used on 2026-10-09 or 2026-10-13 (UTC date; the session pins
#     TIME ZONE 'UTC', because last_used_at is a naive utc_datetime_usec
#     column and `AT TIME ZONE 'UTC'` then yields a timestamptz whose ::date
#     would otherwise follow the server's TimeZone),
#   - and NOT used on or after 2026-11-01 (Cloud's held token is used daily),
#   - NOT labelled 'barkpark cloud admin' — the "Cloud-labelled row"
#     cloud-admin-token-match keys on (label = 'barkpark cloud admin'); every
#     such row is excluded, revoked or not,
#   - NOT on the instance's operator list: every entry of
#     BARKPARK_OPERATOR_TOKEN_IDS in each running unit's boot environ, plus
#     every row of an operator_token_ids table if the database has one.
# FAIL CLOSED: the selection must be EXACTLY 2 rows, else `refused:count=<n>`
# and nothing changes. An operator list that cannot be read (no unit running,
# an unreadable environ, an unreadable table) refuses too: an unknown list
# cannot be excluded.
#
# THE REVOKE (rsa-write) goes through the app, never a raw UPDATE: a one-shot
# boot of the box's own checkout (Barkpark.OneShot.boot!, the narrowed tree
# the agent-health-token and admin-token one-shots use; guerrilla runs
# `mix phx.server` with no distributed node, so there is no release rpc to
# attach to) calls Barkpark.Auth.revoke_token/2 — the function
# DELETE /v1/tokens/:id (MemberController.revoke_token) calls — once per id.
# It stamps revoked_at, writes the `token/token_revoked` audit row and sends
# the socket teardown, exactly as a normal revoke. The ids reach the BEAM on
# its STDIN (never argv), and it re-checks each row is still an unrevoked
# admin token before revoking it. Its stdout is captured; only the one
# fixed-shape `rsa-revoked=<n>` line is kept, everything else is counted.
#
# OUTPUT. THE REPO IS PUBLIC, so the output is published. It prints counts,
# dates, label LENGTHS (counted in SQL) and yes/no words — never an id, a hash
# or a label:
#   count=<n>
#   last_used=<YYYY-MM-DD> label_len=<n> has_owner=<yes|no> [would-revoke]
#   operator_token_ids_armed=<yes|no>
#   operator_list_size=<n>
#   refused:count=<n> | refused:<word>        (exit 1; refused:count=<n> in
#                                              rsa-plan exits 78, declined)
# rsa-write adds, after the revoke:
#   app_exit=<n> app_lines_withheld=<n>
#   revoked=<n> audit_entries=<n>
#   operator_token_ids_armed=<yes|no> operator_list_size=<n>  (re-read)
#   operator_list_unchanged=<yes|no>
#   cloud_token_live=<yes|no>
#   count_after=<n>
# The runner still puts every line through the per-line secret guard in
# STRICT-ALL mode (a uuid or 64-hex run on ANY line, stdout included, is
# withheld) — so no fixed text here may hold a 32-character run either.
#
# CP_OPS_RSA_ROOT prefixes every FILESYSTEM path read below (/proc, /opt). It
# is unset on guerrilla; scripts/cp-ops.test.sh (clause K) sets it to a
# fixture tree.
{ set +x; } 2>/dev/null
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-revoke-stale-admin.remote.sh: needs bash" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "cp-ops-revoke-stale-admin.remote.sh: refuses to run in POSIX mode" >&2; exit 2 ;;
esac
set -uo pipefail
case "$0" in
  rsa-plan) MODE="plan" ;;
  rsa-write) MODE="write" ;;
  *) echo "refused:role"; exit 2 ;;
esac
R="${CP_OPS_RSA_ROOT:-}"
APP="$R/opt/barkpark"
UNITS="barkpark-slot@blue barkpark-slot@green barkpark"
CLOUD_LABEL="barkpark cloud admin"
UUID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
cd /tmp 2>/dev/null || cd /

refuse() { echo "refused:$1"; exit 1; }

# unit_pid UNIT — 2: not active; 3: active but MainPID/environ unusable; 0: pid.
unit_pid() {
  local st pid
  st=$(systemctl is-active "$1" 2>/dev/null)
  [ "$st" = active ] || return 2
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -f "$R/proc/$pid/environ" ] && [ -r "$R/proc/$pid/environ" ] || return 3
  printf '%s' "$pid"
}
# proc_env PID KEY — KEY's value (captured, never echoed); 1: no key; 2: unreadable.
# The inventory's newline-safe read: a newline in a value becomes 0x01.
proc_env() {
  local environ line g=0
  environ=$(LC_ALL=C tr '\n\0' '\001\n' < "$R/proc/$1/environ") || return 2
  line=$(printf '%s\n' "$environ" | LC_ALL=C grep -E "^$2=") || g=$?
  [ "$g" = 0 ] || { [ "$g" = 1 ] && return 1; return 2; }
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}
# dotenv_of KEY FILE — KEY's value, last line wins; 1: no key; 2: unreadable.
dotenv_of() {
  local line v f="$2"
  [ -r "$f" ] || return 2
  line=$(grep -E "^[[:space:]]*(export[[:space:]]+)?$1=" "$f") || return 1
  line=${line##*$'\n'}
  v=${line#*=}
  v=${v%%[[:space:]]#*}
  v=${v%"${v##*[![:space:]]}"}
  v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
  printf '%s' "$v"
}

# ── the database name (the inventory's rule: a running unit's DATABASE_URL,
# else .env's; only the NAME is kept) ────────────────────────────────────────
DB="" url=""
for u in $UNITS; do
  pid=$(unit_pid "$u") || continue
  url=$(proc_env "$pid" DATABASE_URL) && break
  url=""
done
[ -n "$url" ] || url=$(dotenv_of DATABASE_URL "$APP/.env") || url=""
DB=${url##*/}; DB=${DB%%\?*}; url=""
[[ "$DB" =~ ^[A-Za-z0-9_]+$ ]] || refuse db-unresolved

# ro_sql — the SQL on stdin, in a read-only session AND BEGIN READ ONLY, time
# zone UTC, statement logging off (the SQL names token ids).
ro_sql() {
  { echo "BEGIN READ ONLY;"; echo "SET TIME ZONE 'UTC';"; cat; echo "COMMIT;"; } \
    | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on -c log_statement=none -c log_min_duration_statement=-1 -c log_min_error_statement=panic" \
        psql -X -q -A -t -v ON_ERROR_STOP=1 -d "$DB" 2>/dev/null
}

# ── the operator list: OPS (uuid entries, space-separated, lowercase) and
# OPS_N (every nonblank entry, as the app counts it) ──────────────────────────
read_operator_list() {
  local u pid st v e running=0 t ids line
  OPS=" " OPS_N=0
  for u in $UNITS; do
    st=0; pid=$(unit_pid "$u") || st=$?
    [ "$st" = 2 ] && continue
    [ "$st" = 0 ] || return 3
    running=1
    e=0; v=$(proc_env "$pid" BARKPARK_OPERATOR_TOKEN_IDS) || e=$?
    case "$e" in 0) ;; 1) v="" ;; *) return 3 ;; esac
    v=${v//[[:space:]]/}
    while [ -n "$v" ]; do
      t=${v%%,*}
      if [ "$v" = "$t" ]; then v=""; else v=${v#*,}; fi
      [ -n "$t" ] || continue
      t=$(printf '%s' "$t" | tr 'A-F' 'a-f')
      case "$OPS" in *" $t "*) continue ;; esac
      OPS="$OPS$t "; OPS_N=$((OPS_N + 1))
    done
  done
  [ "$running" = 1 ] || return 2
  t=$(printf '%s\n' "SELECT to_regclass('public.operator_token_ids') IS NOT NULL;" | ro_sql) || return 4
  case "$t" in
    f) ;;
    t)
      ids=$(printf '%s\n' "SELECT token_id::text FROM operator_token_ids ORDER BY 1;" | ro_sql) || return 4
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        [[ "$line" =~ $UUID_RE ]] || return 4
        case "$OPS" in *" $line "*) continue ;; esac
        OPS="$OPS$line "; OPS_N=$((OPS_N + 1))
      done < <(printf '%s\n' "$ids")
      ids="" ;;
    *) return 4 ;;
  esac
  return 0
}
ops_or_refuse() {
  local r=0
  read_operator_list || r=$?
  case "$r" in
    0) ;;
    2) refuse no-unit-running ;;
    3) refuse operator-list-unreadable ;;
    *) refuse operator-table-unreadable ;;
  esac
  ARMED=no; [ "$OPS_N" = 0 ] || ARMED=yes
}
# excl_array — the uuid entries of OPS as a Postgres uuid[] literal.
excl_array() {
  local a="" t
  for t in $OPS; do
    [[ "$t" =~ $UUID_RE ]] || continue
    a="$a${a:+, }'$t'"
  done
  printf 'ARRAY[%s]::uuid[]' "$a"
}
# The selection. One row per line: <id> <UTC date> <label length> <yes|no>.
select_rows() {
  printf '%s\n' \
    "SELECT t.id::text || ' ' || to_char((t.last_used_at AT TIME ZONE 'UTC')::date, 'YYYY-MM-DD')" \
    "       || ' ' || char_length(coalesce(t.label, ''))" \
    "       || ' ' || CASE WHEN t.owner_user_id IS NULL THEN 'no' ELSE 'yes' END" \
    "  FROM api_tokens t" \
    " WHERE 'admin' = ANY(t.permissions)" \
    "   AND t.revoked_at IS NULL" \
    "   AND (t.last_used_at AT TIME ZONE 'UTC')::date IN (DATE '2026-10-09', DATE '2026-10-13')" \
    "   AND (t.last_used_at AT TIME ZONE 'UTC')::date < DATE '2026-11-01'" \
    "   AND t.label IS DISTINCT FROM '$CLOUD_LABEL'" \
    "   AND NOT (t.id = ANY($(excl_array)))" \
    " ORDER BY t.last_used_at, t.id;" \
    | ro_sql
}
cloud_live() {
  printf '%s\n' "SELECT count(*) FROM api_tokens WHERE label = '$CLOUD_LABEL' AND revoked_at IS NULL;" | ro_sql
}

# ── 1. the selection (both modes) ─────────────────────────────────────────────
ops_or_refuse
rows=$(select_rows) || refuse psql-failed
IDS="" N=0 LINES=""
while IFS= read -r line; do
  [ -n "$line" ] || continue
  [[ "$line" =~ ^([0-9a-f-]{36})\ ([0-9]{4}-[0-9]{2}-[0-9]{2})\ ([0-9]{1,6})\ (yes|no)$ ]] || { rows=""; refuse row-malformed; }
  # Copy the groups out first: the next [[ =~ ]] resets BASH_REMATCH.
  r_id=${BASH_REMATCH[1]} r_day=${BASH_REMATCH[2]} r_len=${BASH_REMATCH[3]} r_own=${BASH_REMATCH[4]}
  [[ "$r_id" =~ $UUID_RE ]] || { rows=""; refuse row-malformed; }
  IDS="$IDS$r_id "; N=$((N + 1)); r_id=""
  LINES="${LINES}last_used=$r_day label_len=$r_len has_owner=$r_own"$'\n'
done < <(printf '%s\n' "$rows")
rows=""
echo "count=$N"
while IFS= read -r line; do
  [ -n "$line" ] || continue
  if [ "$N" = 2 ]; then echo "$line would-revoke"; else echo "$line"; fi
done < <(printf '%s' "$LINES")
echo "operator_token_ids_armed=$ARMED"
echo "operator_list_size=$OPS_N"
[ "$N" = 2 ] || { IDS=""; echo "refused:count=$N"; [ "$MODE" = plan ] && exit 78; exit 1; }
[ "$MODE" = write ] || { IDS=""; exit 0; }

# ── 2. the revoke, through the app (rsa-write only) ──────────────────────────
ARMED0=$ARMED OPS0=$OPS OPSN0=$OPS_N
CLOUD0=$(cloud_live) || { IDS=""; refuse psql-failed; }
[[ "$CLOUD0" =~ ^[0-9]+$ ]] || { IDS=""; refuse psql-failed; }
# The active slot (docs/ops/PROD_OPS.md §Operator one-shots): its env file
# carries MIX_BUILD_ROOT, so mix boots the warm build the slot serves from
# instead of recompiling under it. start.sh then sources .env over it, as the
# slot unit does.
SLOT_ENV=""
if [ "$(systemctl is-active barkpark-slot@green 2>/dev/null)" = active ]; then SLOT_ENV="$APP/.slots/green.env"
elif [ "$(systemctl is-active barkpark-slot@blue 2>/dev/null)" = active ]; then SLOT_ENV="$APP/.slots/blue.env"
fi
[ -z "$SLOT_ENV" ] || [ -r "$SLOT_ENV" ] || { IDS=""; refuse slot-env-unreadable; }
[ -x "$APP/api/start.sh" ] || { IDS=""; refuse no-start-sh; }
# The Elixir is a fixed literal: the ids arrive on stdin, one per line.
EX='Barkpark.OneShot.boot!()
alias Barkpark.Auth.ApiToken
ids = IO.read(:stdio, :eof) |> String.split(~s(\n), trim: true)
n =
  Enum.count(ids, fn id ->
    case Barkpark.Repo.get(ApiToken, id) do
      %ApiToken{revoked_at: nil, permissions: perms} = t when is_list(perms) ->
        ~s(admin) in perms and match?({:ok, %ApiToken{revoked_at: %DateTime{}}}, Barkpark.Auth.revoke_token(t, nil))
      _ ->
        false
    end
  end)
IO.puts(~s(rsa-revoked=) <> Integer.to_string(n))'
app_rc=0
app_out=$(
  # shellcheck disable=SC1090 # the active slot's env file, chosen above
  if [ -n "$SLOT_ENV" ]; then set -a; . "$SLOT_ENV"; set +a; fi
  # shellcheck disable=SC2086 # IDS is a space-separated uuid list, split on purpose
  printf '%s\n' $IDS \
    | timeout -k 30 1500 nice -n 19 "$APP/api/start.sh" mix run --no-start -e "$EX" 2>&1
) || app_rc=$?
app_n="" app_held=0
while IFS= read -r line; do
  if [[ "$line" =~ ^rsa-revoked=([0-9])$ ]]; then app_n=${BASH_REMATCH[1]}
  elif [ -n "$line" ]; then app_held=$((app_held + 1)); fi
done < <(printf '%s\n' "$app_out")
app_out=""
echo "app_exit=$app_rc app_lines_withheld=$app_held app_revoked=${app_n:-none}"

# ── 3. the re-read ────────────────────────────────────────────────────────────
rc=0
id_list=""
for t in $IDS; do id_list="$id_list${id_list:+, }'$t'"; done
IDS=""
post=$(printf '%s\n' \
  "SELECT (SELECT count(*) FROM api_tokens WHERE revoked_at IS NOT NULL AND id = ANY(ARRAY[$id_list]::uuid[]))" \
  "       || ' ' || (SELECT count(DISTINCT subject) FROM audit_events WHERE category = 'token' AND action = 'token_revoked'" \
  "                    AND subject = ANY(ARRAY[$id_list]::text[]));" \
  | ro_sql) || post=""
id_list=""
if [[ "$post" =~ ^([0-9]+)\ ([0-9]+)$ ]]; then
  echo "revoked=${BASH_REMATCH[1]}"
  echo "audit_entries=${BASH_REMATCH[2]}"
  [ "${BASH_REMATCH[1]}" = 2 ] && [ "${BASH_REMATCH[2]}" = 2 ] || rc=1
else
  echo "revoked=unknown"; echo "audit_entries=unknown"; rc=1
fi
r=0; read_operator_list || r=$?
if [ "$r" = 0 ]; then
  ARMED=no; [ "$OPS_N" = 0 ] || ARMED=yes
  echo "operator_token_ids_armed=$ARMED"
  echo "operator_list_size=$OPS_N"
  if [ "$ARMED" = "$ARMED0" ] && [ "$OPS_N" = "$OPSN0" ] && [ "$OPS" = "$OPS0" ]; then
    echo "operator_list_unchanged=yes"
  else
    echo "operator_list_unchanged=no"; rc=1
  fi
else
  echo "operator_token_ids_armed=unknown"; echo "operator_list_size=unknown"
  echo "operator_list_unchanged=unknown"; rc=1
fi
CLOUD1=$(cloud_live) || CLOUD1=""
if [[ "$CLOUD1" =~ ^[0-9]+$ ]] && [ "$CLOUD1" -ge 1 ] && [ "$CLOUD1" = "$CLOUD0" ]; then
  echo "cloud_token_live=yes"
else
  echo "cloud_token_live=no"; rc=1
fi
after=0
while IFS= read -r line; do [ -z "$line" ] || after=$((after + 1)); done < <(select_rows 2>/dev/null || echo "?")
OPS="" OPS0=""
echo "count_after=$after"
[ "$after" = 0 ] || rc=1
[ "$app_rc" = 0 ] && [ "${app_n:-}" = 2 ] || rc=1
exit "$rc"
