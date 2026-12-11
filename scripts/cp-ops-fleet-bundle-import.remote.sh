#!/usr/bin/env bash
# cp-ops-fleet-bundle-import.remote.sh — the CONTROL-PLANE body of cp-ops'
# fleet-bundle-import-inventory arm (gh-36474). scripts/cp-ops.sh streams this
# file over ssh stdin to the CP, where `bash -c "$(cat)"` runs it; it takes NO
# input of any kind (no argv is read, no dispatch input reaches it, no
# runner-side variable expands into it).
#
# THE QUESTION. On which live Cloud-managed instances is allow_bundle_import
# true, and how many POST /api/workspaces/:workspace_slug/import calls did each
# serve in the last 14 days? (guerrilla, not Cloud-managed, is answered by
# guerrilla-operator-inventory sections 1 and 4.)
#
# 1. THE BOX LIST is the control plane's own registry, read from the running
#    release with `bin/barkpark_cloud rpc`: every `barkparks` row
#    (Registry.all_barkparks/0, cloud/lib/barkpark_cloud/registry.ex) whose
#    `host` is set — the registry's own definition of LIVE ("a live box (`host`
#    set)", checkable_scope/1). Billing-suspended rows are KEPT: a suspended
#    box still runs, so it can still serve an import. The rpc ends with the row
#    count, so a truncated read is caught, not taken for a smaller fleet.
# 2. EACH BOX is reached the way box-probe reaches one: CP -> box as root with
#    the CP's warm-pool key /root/.ssh/barkpark_indx. The box body (fbi_box
#    below, shipped with `declare -f`) is read-only: systemctl is-active/show,
#    /proc/<pid>/environ, /opt/barkpark/.env, /opt/barkpark/.slots/<slot>.env,
#    journalctl, (for the counts in 3) read-only SELECTs, and each running
#    unit's own GET /v1/version on 127.0.0.1 (fbi_ro_get). It writes nothing,
#    restarts nothing, edits nothing. The only persistent write is on the CP,
#    where SSH saves first-seen host keys to root's known_hosts and refuses
#    changed keys. Every ssh runs under `timeout`; the whole fan-out has a
#    budget, after which the remaining boxes print `unknown`.
# 3. IT PRINTS ONE FIXED-SHAPE LINE PER LIVE ROW, never skipping one:
#      instance=<id> allow_bundle_import=<true|false|unknown> import_calls_14d=<N|unknown> journal_oldest=<YYYY-MM-DD|unknown> imports_with_api_tokens_14d=<N|unlogged|unknown|n/a> imported_operator_owned_tokens=<N|unknown|n/a> operator_email_arm=<yes|no|unknown> operator_email_nonprintable=<N|unknown> signup_open=<yes|no|unknown> operator_token_ids_armed=<yes|no|unknown> host_turns_app_tokens_14d=<N|unknown|n/a> host_turns_14d=<N|unknown|n/a>
#    each followed by  box=<the id's first 8 characters> version=<A.B.C[.D]|unknown>
#    then  instances=<N> true=<N> unknown=<N> email_arm=<N> email_arm_and_signup=<N> token_ids_armed=<N> host_turns_app_tokens=<sum> host_turns=<sum>
#    (scripts/cp-ops.sh folds the box= lines into min_version= and, given
#    MIN_VERSION, at_or_above=; nothing of that reaches this file.)
#    (email_arm: rows with operator_email_arm=yes; email_arm_and_signup: of
#    those, rows with signup_open=yes). The operator and signup fields are read
#    from every running unit's environ (fbi_unit_auth) on every box. Host turns are read from the database; no
#    field name is 32 characters or longer, so the runner's guard passes it.
#    imports_with_api_tokens_14d and imported_operator_owned_tokens are
#    counted only where the flag is not false or an
#    import was answered 2xx in the window (else n/a) — see fbi_box (e) and
#    fbi_operator_tokens for what they read and what each `unknown` means.
#    imported_operator_owned_tokens is a number only when the provenance of
#    every operator-matching token is known and no owner email or allowlist
#    entry has a byte outside printable ASCII; otherwise it is `unknown`.
#    That count reads the box's DB read-only (psql as postgres, a read-only
#    session AND BEGIN READ ONLY, fixed SELECTs); emails, ids and the
#    allowlists stay in the box shell and only a count leaves it.
#    <id> is the registry row's id forced through ^[a-z0-9-]{1,63}$, else `?`.
#    No IP, hostname, env value, token or path is ever printed: every printed
#    value is a fixed word, a count, a shape-checked date, or the forced id. The
#    box's answer is parsed here, field by field, against those shapes; anything
#    else is `unknown`. ssh's and docker's own stderr (which names hosts) goes to
#    /dev/null. The runner (scripts/cp-ops.sh) still passes every line through
#    its per-line secret guard — this file is the first boundary, not the only.
#
# allow_bundle_import, PER BOX, by api/config/runtime.exs's exact rule
# (BARKPARK_ALLOW_BUNDLE_IMPORT in 1|true|yes|on, case-sensitive; anything else,
# unset included, is false), over the sources guerrilla-operator-inventory's
# section 4 reads: each RUNNING barkpark unit's boot environ, and the NEXT boot
# of each installed slot (.slots/<slot>.env, then .env sourced over it) and of
# the plain unit (.env). `true` when ANY source says true; else `unknown` when
# any source could not be read (or no barkpark unit is running); else `false`.
# Unlike the inventory's dotenv_of, an env file grep cannot read (a directory, an
# I/O error) is `unknown` here, never "key unset" — fail closed.
#
# import_calls_14d counts REQUEST lines for the route TEMPLATE in the barkpark
# units' journal, as section 1 does (Phoenix's `[info] POST <path>` line with a
# request_id; the path matched as ^/api/workspaces/[^/]+/import/?$ and never
# printed). journal_oldest is the oldest retained entry, any unit, from
# --list-boots by SHAPE: if it is younger than 14 days the count covers less.
#
# CP_OPS_FBI_ROOT prefixes the CP-side key path, CP_OPS_FBI_BUDGET overrides
# the fan-out budget, and on the box CP_OPS_INV_ROOT prefixes every filesystem
# path (as in the inventory). All are unset in production (ssh forwards no such
# variable); scripts/cp-ops.test.sh (clause F) sets them to run on fixtures.
# shellcheck disable=SC2329 # the fbi_* box functions are invoked on the box, shipped by declare -f
# Interpreter guard (posix-vacuous-green census): the box body reads process
# substitutions, which sh and bash --posix parse differently. cp-ops.sh always
# runs this file as `bash -c`; anything else refuses here.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-fleet-bundle-import.remote.sh: needs bash" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "cp-ops-fleet-bundle-import.remote.sh: refuses to run in POSIX mode" >&2; exit 2 ;;
esac
set -uo pipefail
KEY="${CP_OPS_FBI_ROOT:-}/root/.ssh/barkpark_indx"
KNOWN="${CP_OPS_FBI_ROOT:-}/root/.ssh/known_hosts"
BUDGET="${CP_OPS_FBI_BUDGET:-1200}"
PER_BOX=45
cd /tmp 2>/dev/null || cd /

# ── the box body: shipped to each box with declare -f, run there ──────────────
# fbi_unit_pid UNIT — 2: not active; 3: active but its MainPID or environ is
# unusable; 0: the pid on stdout.
fbi_unit_pid() {
  local st pid
  st=$(systemctl is-active "$1" 2>/dev/null)
  [ "$st" = active ] || return 2
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -f "$R/proc/$pid/environ" ] && [ -r "$R/proc/$pid/environ" ] || return 3
  printf '%s' "$pid"
}
# fbi_env PID KEY — KEY's value in the process environ (captured, never echoed);
# 1: no such key; 2: unreadable. The environ is NUL-separated and a value may
# hold a newline: each newline is read as the byte 0x01 first, so a value is
# never cut short at one and still carries a byte outside printable ASCII
# (fbi_printable rejects it; the flag reads it as false, as runtime.exs does).
# Both run in the C locale, where every byte is a character: grep never
# withholds a matching line as binary.
fbi_env() {
  local environ line g=0
  environ=$(LC_ALL=C tr '\n\0' '\001\n' < "$R/proc/$1/environ") || return 2
  line=$(printf '%s\n' "$environ" | LC_ALL=C grep -E "^$2=") || g=$?
  [ "$g" = 0 ] || { [ "$g" = 1 ] && return 1; return 2; }
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}
# fbi_dotenv KEY FILE — the inventory's dotenv_of (last line wins, export and
# quotes and a trailing comment stripped), but fail-closed: 2 when FILE is not
# a readable regular file OR grep could not read it; 1 when the key is unset.
fbi_dotenv() {
  local line v g=0
  [ -f "$2" ] && [ -r "$2" ] || return 2
  line=$(grep -E "^[[:space:]]*(export[[:space:]]+)?$1=" "$2") || g=$?
  [ "$g" = 0 ] || { [ "$g" = 1 ] && return 1; return 2; }
  line=${line##*$'\n'}
  v=${line#*=}
  v=${v%%[[:space:]]#*}
  v=${v%"${v##*[![:space:]]}"}
  v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
  printf '%s' "$v"
}
# runtime.exs: System.get_env("BARKPARK_ALLOW_BUNDLE_IMPORT") in ~w(1 true yes on)
fbi_bool() {
  case "$1" in 1|true|yes|on) echo true ;; *) echo false ;; esac
}
# fbi_ro_sql DB — the SQL on stdin against DB, read-only twice over (the
# session default AND BEGIN READ ONLY), as the inventory's ro_sql. Callers pipe
# FIXED SQL in with printf; no runtime value is ever inlined into it.
fbi_ro_sql() {
  { echo "BEGIN READ ONLY;"; cat; echo "COMMIT;"; } \
    | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on" \
        psql -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -d "$1"
}
# fbi_list VALUE — a comma list trimmed, downcased and blank-rejected, one per
# line (RequirePlatformOperator.allowlist/0's normalisation). Captured only.
# fbi_ro_get PORT — the one HTTP read: GET /v1/version on 127.0.0.1:PORT,
# fixed path, no request body, 5 s cap. The answer is captured, never echoed.
fbi_ro_get() {
  curl -fsS --max-time 5 "http://127.0.0.1:$1/v1/version" 2>/dev/null
}
# fbi_unit_version PID — the version that unit reports on its own /v1/version
# (BuildInfo.version/0), on the PORT in its environ (runtime.exs: 4000 when
# unset). A plain A.B.C or A.B.C.D on stdout, else 1.
fbi_unit_version() {
  local port rc=0 body re='"version":"([0-9]{1,6}[.][0-9]{1,6}[.][0-9]{1,6}([.][0-9]{1,6})?)"'
  port=$(fbi_env "$1" PORT) || rc=$?
  case "$rc" in 0) ;; 1) port=4000 ;; *) return 1 ;; esac
  [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
  body=$(fbi_ro_get "$port") || return 1
  [[ "$body" =~ $re ]] || return 1
  printf '%s' "${BASH_REMATCH[1]}"
}
# fbi_ver_key VERSION — four zero-padded segments (a missing fourth is 0), so
# two keys compare as strings: 0.2.42.94 sorts before 0.2.42.100.
fbi_ver_key() {
  local a b c d rest="$1"
  a=${rest%%.*}; rest=${rest#*.}; b=${rest%%.*}; rest=${rest#*.}; c=${rest%%.*}
  d=0; [ "$rest" = "$c" ] || d=${rest#*.}
  printf '%06d%06d%06d%06d' "$((10#$a))" "$((10#$b))" "$((10#$c))" "$((10#$d))"
}
fbi_list() {
  printf '%s\n' "$1" | tr ',' '\n' | tr '[:upper:]' '[:lower:]' \
    | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | grep -v '^$' || true
}
# fbi_printable VALUE — 0 when VALUE has only printable ASCII bytes (0x20-0x7E),
# else 1 (grep's own failure included). VALUE is never printed.
fbi_printable() {
  local g=0
  printf '%s\n' "$1" | LC_ALL=C grep '[^ -~]' >/dev/null || g=$?
  [ "$g" = 1 ]
}
# The database name from the first readable running unit.
fbi_db_pid() {
  local u
  for u in barkpark-slot@blue barkpark-slot@green barkpark; do
    fbi_unit_pid "$u" && return 0
  done
  return 1
}
fbi_db() {
  local db
  db=$(fbi_env "$1" DATABASE_URL) || return 1
  db=${db##*/}; db=${db%%\?*}
  [[ "$db" =~ ^[A-Za-z0-9_]{1,63}$ ]] || return 1
  printf '%s' "$db"
}
# The host records turn_started events against leases. The mint audit names
# the token by subject. Attribution requires an authorizing api_token_id on
# the lease; current leases and chat messages omit it.
fbi_host_turns() {
  local mode=$1 pid db schema projection aggregate
  pid=$(fbi_db_pid) || return 1
  db=$(fbi_db "$pid") || return 1
  schema=$(fbi_ro_sql "$db" <<'SQL'
SELECT CASE
  WHEN NOT EXISTS (
    SELECT 1 FROM pg_class
    WHERE relname IN ('chat_sessions', 'chat_messages', 'registered_chat_hosts',
                      'chat_execution_leases', 'chat_execution_events',
                      'chat_runtime_telemetry_events', 'chat_runtime_usage_receipts')
      AND pg_table_is_visible(oid)
  ) THEN 'n/a'
  WHEN EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = to_regclass('chat_execution_leases')
      AND attname = 'api_token_id' AND attnum BETWEEN 1 AND 32767 AND NOT attisdropped
  ) THEN 'attributed'
  ELSE 'present'
END;
SQL
  ) || return 1
  case "$schema:$mode" in
    n/a:*) printf '%s' n/a; return ;;
    present:app) printf '%s' unknown; return ;;
    attributed:app)
      projection=l.api_token_id
      aggregate="SELECT CASE WHEN count(*) FILTER (WHERE h.api_token_id IS NULL) != 0 THEN 'unknown'
  ELSE (count(*) FILTER (WHERE EXISTS (
    SELECT 1 FROM audit_events a
    WHERE a.action = 'app_token_minted' AND a.subject = h.api_token_id::text
      AND a.category = 'token'
  )))::text
END"
      ;;
    present:all|attributed:all)
      projection=1
      aggregate='SELECT count(*)'
      ;;
    *) return 1 ;;
  esac
  fbi_ro_sql "$db" <<SQL
WITH host_turns AS (
  SELECT $projection
  FROM chat_execution_leases l
  JOIN chat_sessions s ON s.id = l.session_id
  WHERE s.execution_target = 'registered_host'
    AND EXISTS (
      SELECT 1 FROM chat_execution_events e
      WHERE e.lease_id = l.id AND e.kind = 'turn_started'
        AND (CURRENT_TIMESTAMP AT TIME ZONE 'UTC') - INTERVAL '14 days' <= e.inserted_at
        AND e.inserted_at <= CURRENT_TIMESTAMP AT TIME ZONE 'UTC'
    )
)
$aggregate
FROM host_turns h;
SQL
}
# fbi_operator_tokens — on stdout, the number of non-revoked api_tokens rows
# that match a platform operator and came in through a bundle import; returns
# 1 (the caller prints `unknown`) when that number is not known. It is a number
# ONLY when the provenance of EVERY operator-matching token is known; one
# token whose provenance is not makes the whole field unknown, never 0.
#
# OPERATOR-MATCHING, RequirePlatformOperator's two keys (operator?/3), from the
# RUNNING unit's environ: the token's OWN id on BARKPARK_OPERATOR_TOKEN_IDS
# (id_match?, whatever the owner, ownerless included — an import keeps ids),
# or its owner user's email (trimmed, downcased) on BARKPARK_OPERATOR_EMAILS
# (email_match?). Both lists unset (the legacy "admin suffices" mode) -> 1: no
# operator set to match. Emails and ids stay in this shell; only the count
# leaves, and neither is ever inlined into SQL.
#
# PROVENANCE. No api_tokens column records an import (no import_id), and the
# import COPYs the SOURCE's inserted_at verbatim, so a row's own timestamps
# cannot tell. The one record an import leaves is the workspace's
# settings.pull_provenance stamp (WorkspaceController's stamp_provenance ->
# Tenancy.set_pull_provenance, one {pulled_at, ...} per dataset slug). A token
# is `stamped` — counted as imported — when its workspace carries a stamp and
# its inserted_at is no later than that workspace's latest pulled_at; a token
# minted on the box before a merge import into the same workspace is counted
# too (counted, never dropped). Every other token is `unproven`: an import can
# leave NO stamp (stamp_provenance's no_dataset_in_manifest, e.g. a whole-
# workspace bundle with no datasets, or a set_pull_provenance write that
# failed), so an unstamped workspace, a token newer than its workspace's latest
# stamp, or a token with no workspace may still have come in through one.
# Nothing on the box proves a workspace was never imported into, so an
# operator-matching `unproven` token -> 1 (unknown). No operator-matching token
# at all -> 0, a true zero.
#
# NON-ASCII. Fail closed: an email or list entry with any byte outside
# printable ASCII makes the count unknown. The SQL answers such an owner email
# as the marker `!` (the email itself never leaves the DB), and either list
# holding such a byte -> 1 before any SQL runs.
fbi_operator_tokens() {
  local pid db rc emails ids rows line id st email hit n=0 unproven=0 nl=$'\n'
  pid=$(fbi_db_pid) || return 1
  db=$(fbi_db "$pid") || return 1
  rc=0; emails=$(fbi_env "$pid" BARKPARK_OPERATOR_EMAILS) || rc=$?
  [ "$rc" -le 1 ] || return 1
  fbi_printable "${emails:-}" || return 1
  emails=$(fbi_list "${emails:-}")
  rc=0; ids=$(fbi_env "$pid" BARKPARK_OPERATOR_TOKEN_IDS) || rc=$?
  [ "$rc" -le 1 ] || return 1
  fbi_printable "${ids:-}" || return 1
  ids=$(fbi_list "${ids:-}")
  [ -n "$emails$ids" ] || return 1
  # prov: the stamped workspaces, each with its latest pulled_at. Every
  # non-revoked token, stamped or not, with its provenance and owner email.
  local PROV="WITH prov AS (SELECT w.id, max((e.value->>'pulled_at')::timestamptz) AS pulled_at FROM workspaces w, jsonb_each(CASE WHEN jsonb_typeof(w.settings->'pull_provenance') = 'object' THEN w.settings->'pull_provenance' ELSE '{}'::jsonb END) e WHERE jsonb_typeof(e.value) = 'object' AND coalesce(e.value->>'pulled_at', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}' GROUP BY w.id)"
  rows=$(printf '%s\n' "$PROV SELECT t.id::text, CASE WHEN p.pulled_at IS NOT NULL AND (t.inserted_at AT TIME ZONE 'UTC') <= p.pulled_at THEN 'stamped' ELSE 'unproven' END, CASE WHEN u.email !~ '^[ -~]*\$' THEN '!' ELSE coalesce(nullif(lower(btrim(u.email)), ''), '-') END FROM api_tokens t LEFT JOIN prov p ON p.id = t.workspace_id LEFT JOIN users u ON u.id = t.owner_user_id WHERE t.revoked_at IS NULL ORDER BY t.id;" \
    | fbi_ro_sql "$db") || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    # id | stamped|unproven | email — an email carrying ' | ' or a newline
    # breaks the shape, and a row that does not parse makes the count unknown.
    [[ "$line" =~ ^([0-9a-f-]{36})\ \|\ (stamped|unproven)\ \|\ (.+)$ ]] || return 1
    id=${BASH_REMATCH[1]}; st=${BASH_REMATCH[2]}; email=${BASH_REMATCH[3]}
    # Whole-line membership by string match (no grep -q on a pipe, no
    # here-string: an older bash backs one with a temp file).
    hit=0
    case "$nl$ids$nl" in *"$nl$id$nl"*) hit=1 ;; esac
    if [ "$email" != - ]; then
      case "$nl$emails$nl" in *"$nl$email$nl"*) hit=1 ;; esac
    fi
    # `!`: the owner email has a byte outside printable ASCII -> unknown.
    [ "$email" != '!' ] || return 1
    [ "$hit" = 1 ] || continue
    if [ "$st" = stamped ]; then n=$((n + 1)); else unproven=1; fi
  done < <(printf '%s\n' "$rows")
  unset emails ids rows email id
  [ "$unproven" = 0 ] || return 1
  printf '%s' "$n"
}
# fbi_entries VALUE — "P Q" for a comma list: P entries of printable ASCII
# that are non-empty once spaces are trimmed, Q entries holding any byte
# outside printable ASCII (counted whole, never trimmed). An empty or
# all-space entry is neither (runtime.exs drops it). No entry is printed.
fbi_entries() {
  local rest="$1," e p=0 q=0
  while [ -n "$rest" ]; do
    e=${rest%%,*}; rest=${rest#*,}
    if ! fbi_printable "$e"; then q=$((q + 1)); continue; fi
    e=${e//' '/}
    [ -z "$e" ] || p=$((p + 1))
  done
  printf '%s %s' "$p" "$q"
}
# fbi_unit_auth PID — three words for one running unit, from its environ:
#   EMAIL-ARM: yes when BARKPARK_OPERATOR_EMAILS has a non-empty printable-ASCII
#     entry (runtime.exs: split on ",", trim, drop blanks); unknown when its only
#     entries hold bytes outside printable ASCII; else no.
#   NONPRINTABLE: the number of its entries with such a byte.
#   SIGNUP: no only when BARKPARK_SIGNUP is 0|false|no|off (runtime.exs's rule,
#     case-sensitive) AND BARKPARK_OIDC_BOOTSTRAP_ORG is unset or empty
#     (runtime.exs connects an OIDC sign-in at boot when it is not); else yes.
# A key whose read fails makes its word unknown.
fbi_unit_auth() {
  local v rc p q arm np sig org
  rc=0; v=$(fbi_env "$1" BARKPARK_OPERATOR_EMAILS) || rc=$?
  case "$rc" in
    0) q=$(fbi_entries "$v"); p=${q% *}; q=${q#* }
       np=$q
       if [ "$p" -gt 0 ]; then arm=yes; elif [ "$q" -gt 0 ]; then arm=unknown; else arm=no; fi ;;
    1) arm=no; np=0 ;;
    *) arm=unknown; np=unknown ;;
  esac
  rc=0; v=$(fbi_env "$1" BARKPARK_SIGNUP) || rc=$?
  case "$rc" in
    0) case "$v" in 0|false|no|off) sig=no ;; *) sig=yes ;; esac ;;
    1) sig=yes ;;
    *) sig=unknown ;;
  esac
  if [ "$sig" != yes ]; then
    rc=0; org=$(fbi_env "$1" BARKPARK_OIDC_BOOTSTRAP_ORG) || rc=$?
    case "$rc" in
      0) [ -z "$org" ] || sig=yes ;;
      1) ;;
      *) sig=unknown ;;
    esac
  fi
  unset v org
  printf '%s %s %s' "$arm" "$np" "$sig"
}
# Printable ASCII leaves only spaces to trim after splitting on commas.
fbi_unit_token_ids() {
  local v rc=0
  v=$(fbi_env "$1" BARKPARK_OPERATOR_TOKEN_IDS) || rc=$?
  case "$rc" in
    0) if ! fbi_printable "$v"; then echo unknown
       elif [[ "$v" == *[!\ ,]* ]]; then echo yes
       else echo no; fi ;;
    1) echo no ;;
    *) echo unknown ;;
  esac
}
fbi_box() {
  local R="${CP_OPS_INV_ROOT:-}" K=BARKPARK_ALLOW_BUNDLE_IMPORT
  local APP u s pid v rc sv sst env_v env_st running=0 t=0 unk=0 flag calls oldest jr ok withtok opown
  local ua ua_arm ua_np ua_sig arm=no np=0 sig=no ids_armed=no turns all_turns ver="" uv
  APP="$R/opt/barkpark"
  cd /tmp 2>/dev/null || cd /
  # (a) each running unit's boot environ, for the flag and for each unit's
  # fbi_unit_auth words, folded: yes when any unit says yes, else unknown when any
  # unit (or its environ) could not be read or none runs, else no; the
  # nonprintable count is the largest over the units, unknown on any unknown.
  # The version is the LOWEST any running unit reports (two run only while a
  # deploy flips slots); unknown when any running unit gives none, or none runs.
  for u in barkpark-slot@blue barkpark-slot@green barkpark; do
    rc=0; pid=$(fbi_unit_pid "$u") || rc=$?
    [ "$rc" = 2 ] && continue
    running=1
    [ "$rc" = 0 ] || { unk=1; [ "$arm" = yes ] || arm=unknown; np=unknown; [ "$ids_armed" = yes ] || ids_armed=unknown; [ "$sig" = yes ] || sig=unknown; ver=unknown; continue; }
    if [ "$ver" != unknown ]; then
      if uv=$(fbi_unit_version "$pid"); then
        if [ -z "$ver" ] || [[ "$(fbi_ver_key "$uv")" < "$(fbi_ver_key "$ver")" ]]; then ver=$uv; fi
      else
        ver=unknown
      fi
    fi
    case "$(fbi_unit_token_ids "$pid")" in
      yes) ids_armed=yes ;;
      unknown) [ "$ids_armed" = yes ] || ids_armed=unknown ;;
    esac
    ua=$(fbi_unit_auth "$pid")
    ua_arm=${ua%% *}; ua_sig=${ua##* }; ua_np=${ua#* }; ua_np=${ua_np% *}
    case "$ua_arm" in yes) arm=yes ;; unknown) [ "$arm" = yes ] || arm=unknown ;; esac
    case "$ua_sig" in yes) sig=yes ;; unknown) [ "$sig" = yes ] || sig=unknown ;; esac
    if [ "$np" != unknown ]; then
      if [[ "$ua_np" =~ ^[0-9]+$ ]]; then [ "$ua_np" -le "$np" ] || np=$ua_np; else np=unknown; fi
    fi
    rc=0; v=$(fbi_env "$pid" "$K") || rc=$?
    case "$rc" in
      0) [ "$(fbi_bool "$v")" = true ] && t=1 ;;
      1) ;;
      *) unk=1 ;;
    esac
  done
  [ "$running" = 1 ] || { unk=1; arm=unknown; np=unknown; sig=unknown; ids_armed=unknown; }
  [ -n "$ver" ] || ver=unknown
  unset ua
  # (b) next boot, the section-4 rule: per installed slot, .env sourced over
  # .slots/<slot>.env; the plain unit from .env alone.
  env_st=0; env_v=$(fbi_dotenv "$K" "$APP/.env") || env_st=$?
  for s in blue green; do
    if [ "$env_st" = 0 ]; then
      [ "$(fbi_bool "$env_v")" = true ] && t=1
    elif [ ! -e "$APP/.slots/$s.env" ]; then
      [ "$env_st" = 1 ] || unk=1
    else
      sst=0; sv=$(fbi_dotenv "$K" "$APP/.slots/$s.env") || sst=$?
      if [ "$sst" = 2 ] || [ "$env_st" = 2 ]; then
        unk=1   # an unreadable .env may override the slot file: its true is not yet a true
      elif [ "$sst" = 0 ] && [ "$(fbi_bool "$sv")" = true ]; then
        t=1
      fi
    fi
  done
  case "$env_st" in
    0) [ "$(fbi_bool "$env_v")" = true ] && t=1 ;;
    1) ;;
    *) unk=1 ;;
  esac
  unset v sv env_v
  if [ "$t" = 1 ]; then flag=true; elif [ "$unk" = 1 ]; then flag=unknown; else flag=false; fi
  # (c) the import route's request lines, 14 days, the barkpark units; and
  # how many of them were answered 2xx (the request's own `Sent <status>` line).
  # shellcheck disable=SC2016 # awk program: its $fields are awk's
  jr=$(journalctl -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since "14 days ago" -o short-iso -q --no-pager 2>/dev/null \
    | awk '
        {
          rid = ""; lvl = 0
          for (i = 2; i <= NF; i++) {
            if (substr($i, 1, 11) == "request_id=") rid = substr($i, 12)
            else if ($i == "[info]") { lvl = i; break }
          }
          if (rid == "" || lvl == 0) next
          m = $(lvl + 1)
          if (m == "Sent" || m == "Chunked") {
            if ((rid in pend) && $(lvl + 2) ~ /^2[0-9][0-9]$/) ok++
            delete pend[rid]
            next
          }
          if (NF != lvl + 2) next
          if (m == "POST" && $(lvl + 2) ~ /^\/api\/workspaces\/[^\/]+\/import\/?$/) { n++; pend[rid] = 1 }
        }
        END { print n + 0, ok + 0 }') || jr=""
  calls=${jr% *}; ok=${jr#* }
  [[ "$calls" =~ ^[0-9]+$ ]] && [[ "$ok" =~ ^[0-9]+$ ]] || { calls=unknown; ok=unknown; }
  # (d) the journal's oldest entry, any unit: the first --list-boots row's
  # first YYYY-MM-DD field (by shape, never by column: a row also carries a
  # 32-hex boot id). awk reads to the end (no exit), so journalctl cannot die
  # of SIGPIPE; no awk {n} intervals (an older mawk may not honour them).
  oldest=$(journalctl --list-boots --no-pager 2>/dev/null \
    | awk '$1 ~ /^-?[0-9]+$/ && !done {
             done = 1
             for (i = 2; i <= NF; i++) if ($i ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) { print $i; break }
           }') || oldest=unknown
  [[ "$oldest" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || oldest=unknown
  # (e) the counts, only where the flag is true now or MAY have been in the
  # window: flag not false, or the journal unreadable, or an import answered
  # 2xx (a merge import needs the flag; a clean one does not, and the journal
  # line cannot tell them apart, so a 2xx counts as a sign). Boot environs of
  # earlier boots are not kept anywhere readable. Elsewhere: n/a.
  if [ "$flag" = false ] && [ "$ok" = 0 ]; then
    withtok=n/a; opown=n/a
  else
    # The importer journals no member names or row counts for an import it
    # does not confine (only ImportConfinement.record's withheld/would-
    # withhold tables, for a confined one), so a nonzero count is unlogged.
    case "$calls" in 0) withtok=0 ;; unknown) withtok=unknown ;; *) withtok=unlogged ;; esac
    opown=$(fbi_operator_tokens 2>/dev/null) || opown=unknown
    [[ "$opown" =~ ^[0-9]+$ ]] || opown=unknown
  fi
  turns=$(fbi_host_turns app 2>/dev/null) || turns=unknown
  [[ "$turns" =~ ^([0-9]{1,9}|n/a)$ ]] || turns=unknown
  all_turns=$(fbi_host_turns all 2>/dev/null) || all_turns=unknown
  [[ "$all_turns" =~ ^([0-9]{1,9}|n/a)$ ]] || all_turns=unknown
  echo "fbi-flag=$flag"
  echo "fbi-calls=$calls"
  echo "fbi-oldest=$oldest"
  echo "fbi-withtok=$withtok"
  echo "fbi-opown=$opown"
  echo "fbi-arm=$arm"
  echo "fbi-np=$np"
  echo "fbi-signup=$sig"
  echo "fbi-ids=$ids_armed"
  echo "fbi-host-turns=$turns"
  echo "fbi-host-turns-all=$all_turns"
  echo "fbi-version=$ver"
  echo "fbi-end"
}
# What one box receives on stdin: the functions above and the call.
fbi_payload() {
  echo "set -uo pipefail"
  declare -f fbi_unit_pid fbi_env fbi_dotenv fbi_bool fbi_ro_sql fbi_ro_get fbi_unit_version fbi_ver_key fbi_list \
    fbi_printable fbi_operator_tokens fbi_db_pid fbi_db fbi_host_turns fbi_entries fbi_unit_auth fbi_unit_token_ids fbi_box
  echo "fbi_box"
}

# ── the CP side ───────────────────────────────────────────────────────────────
T=$(mktemp -d) || { echo "fleet-bundle-import-inventory: NO-TEMP-DIR"; exit 1; }
trap 'rm -rf "$T"' EXIT
# A failure before the fan-out prints ONE line and no summary: a summary of
# zero would read as "no instance has it on".
fail() { echo "fleet-bundle-import-inventory: $1"; exit 1; }
[ -f "$KEY" ] || fail "WARM-POOL-KEY-MISSING (the CP has no barkpark_indx)"
# No pipe into head (SIGPIPE under pipefail): docker writes a FILE, head reads it.
docker ps -q --filter ancestor=cloud-control_plane:latest > "$T/cid" 2>/dev/null
c=$(head -1 "$T/cid")
[[ "$c" =~ ^[0-9a-f]{12,64}$ ]] || fail "NO-CONTROL-PLANE-CONTAINER"
# The rpc prints `cp-ops-box <id> <host>` per live row, then the row count.
# It only READS (Registry.all_barkparks/0 is one SELECT). Its output holds
# hosts: it goes to a file in $T and is never printed.
RPC='rows = Enum.filter(BarkparkCloud.Registry.all_barkparks(), fn b -> is_binary(b.host) and b.host != "" end); Enum.each(rows, fn b -> IO.puts("cp-ops-box " <> to_string(b.id) <> " " <> b.host) end); IO.puts("cp-ops-box-count " <> Integer.to_string(length(rows)))'
timeout 120 docker exec "$c" bin/barkpark_cloud rpc "$RPC" > "$T/registry" 2>/dev/null \
  || fail "REGISTRY-RPC-FAILED"
want=$(sed -n 's/^cp-ops-box-count \([0-9][0-9]*\)$/\1/p' "$T/registry")
[[ "$want" =~ ^[0-9]+$ ]] || fail "REGISTRY-UNPARSED (no row count)"

n=0; nt=0; nu=0; na=0; nas=0; ni=0; nh=0; nht=0; rc=0; spent=0
while IFS=' ' read -r tag id host extra; do
  [ "$tag" = cp-ops-box ] || continue
  n=$((n + 1))
  [[ "$id" =~ ^[a-z0-9-]{1,63}$ ]] || id="?"
  flag=unknown; calls=unknown; oldest=unknown; withtok=unknown; opown=unknown; arm=unknown; np=unknown; sig=unknown; ids_armed=unknown; turns=unknown; all_turns=unknown; ver=unknown
  left=$((BUDGET - SECONDS))
  if [ -n "$extra" ] || ! [[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.:_-]{0,252}$ ]]; then
    :   # not an address the registry's own @host_format admits: never dialled
  elif [ "$left" -le 5 ]; then
    spent=1; rc=1  # budget spent: this and every later row print unknown, none is skipped
  else
    [ "$left" -lt "$PER_BOX" ] || left=$PER_BOX
    answer_rc=0
    # shellcheck disable=SC2016 # $(cat) expands on the box, not here
    fbi_payload | timeout -k 5 "$left" ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 \
      -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no \
      -o LogLevel=ERROR "root@$host" 'bash -c "$(cat)" fleet-box' > "$T/answer" 2>/dev/null || answer_rc=$?
    # The answer, line by line: exactly the thirteen lines fbi_box prints, in its
    # order and shapes. Anything else (a timeout's truncation, a garbled or
    # hostile answer) leaves every field unknown.
    f=""; k=""; o=""; w=""; p=""; a=""; q=""; g=""; i=""; h=""; ht=""; vv=""; e=""; nl=0
    while IFS= read -r l; do
      nl=$((nl + 1))
      case "$nl" in
        1) [[ "$l" =~ ^fbi-flag=(true|false|unknown)$ ]] && f=${BASH_REMATCH[1]} ;;
        2) [[ "$l" =~ ^fbi-calls=([0-9]{1,9}|unknown)$ ]] && k=${BASH_REMATCH[1]} ;;
        3) [[ "$l" =~ ^fbi-oldest=([0-9]{4}-[0-9]{2}-[0-9]{2}|unknown)$ ]] && o=${BASH_REMATCH[1]} ;;
        4) [[ "$l" =~ ^fbi-withtok=([0-9]{1,9}|unlogged|unknown|n/a)$ ]] && w=${BASH_REMATCH[1]} ;;
        5) [[ "$l" =~ ^fbi-opown=([0-9]{1,9}|unknown|n/a)$ ]] && p=${BASH_REMATCH[1]} ;;
        6) [[ "$l" =~ ^fbi-arm=(yes|no|unknown)$ ]] && a=${BASH_REMATCH[1]} ;;
        7) [[ "$l" =~ ^fbi-np=([0-9]{1,9}|unknown)$ ]] && q=${BASH_REMATCH[1]} ;;
        8) [[ "$l" =~ ^fbi-signup=(yes|no|unknown)$ ]] && g=${BASH_REMATCH[1]} ;;
        9) [[ "$l" =~ ^fbi-ids=(yes|no|unknown)$ ]] && i=${BASH_REMATCH[1]} ;;
        10) [[ "$l" =~ ^fbi-host-turns=([0-9]{1,9}|unknown|n/a)$ ]] && h=${BASH_REMATCH[1]} ;;
        11) [[ "$l" =~ ^fbi-host-turns-all=([0-9]{1,9}|unknown|n/a)$ ]] && ht=${BASH_REMATCH[1]} ;;
        12) [[ "$l" =~ ^fbi-version=([0-9]{1,6}[.][0-9]{1,6}[.][0-9]{1,6}([.][0-9]{1,6})?|unknown)$ ]] && vv=${BASH_REMATCH[1]} ;;
        13) [ "$l" = fbi-end ] && e=1 ;;
      esac
    done < "$T/answer"
    if [ "$answer_rc" = 0 ] && [ "$nl" = 13 ] && [ -n "$e" ] && [ -n "$f" ] && [ -n "$k" ] && [ -n "$o" ] && [ -n "$w" ] && [ -n "$p" ] \
       && [ -n "$a" ] && [ -n "$q" ] && [ -n "$g" ] && [ -n "$i" ] && [ -n "$h" ] && [ -n "$ht" ] && [ -n "$vv" ]; then
      flag=$f; calls=$k; oldest=$o; withtok=$w; opown=$p; arm=$a; np=$q; sig=$g; ids_armed=$i; turns=$h; all_turns=$ht; ver=$vv
    fi
    rm -f "$T/answer"
  fi
  [ "$flag" = true ] && nt=$((nt + 1))
  [ "$flag" = unknown ] && nu=$((nu + 1))
  [ "$arm" = yes ] && na=$((na + 1))
  [ "$arm" = yes ] && [ "$sig" = yes ] && nas=$((nas + 1))
  [ "$ids_armed" = yes ] && ni=$((ni + 1))
  [[ "$turns" =~ ^[0-9]+$ ]] && nh=$((nh + 10#$turns))
  [[ "$all_turns" =~ ^[0-9]+$ ]] && nht=$((nht + 10#$all_turns))
  echo "instance=$id allow_bundle_import=$flag import_calls_14d=$calls journal_oldest=$oldest imports_with_api_tokens_14d=$withtok imported_operator_owned_tokens=$opown operator_email_arm=$arm operator_email_nonprintable=$np signup_open=$sig operator_token_ids_armed=$ids_armed host_turns_app_tokens_14d=$turns host_turns_14d=$all_turns"
  echo "box=${id:0:8} version=$ver"
done < "$T/registry"
unset host
if [ "$n" != "$want" ]; then
  echo "fleet-bundle-import-inventory: REGISTRY-INCOMPLETE (rows read $n, row count says $want)"; rc=1
fi
[ "$n" -gt 0 ] || { echo "fleet-bundle-import-inventory: NO-LIVE-INSTANCES (nothing to check)"; rc=1; }
[ "$spent" = 0 ] || echo "fleet-bundle-import-inventory: BUDGET-SPENT (${BUDGET}s; the rows after it print unknown)"
echo "instances=$n true=$nt unknown=$nu email_arm=$na email_arm_and_signup=$nas token_ids_armed=$ni host_turns_app_tokens=$nh host_turns=$nht"
exit "$rc"
