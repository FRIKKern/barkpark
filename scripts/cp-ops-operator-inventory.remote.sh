#!/usr/bin/env bash
# cp-ops-operator-inventory.remote.sh — the REMOTE body of cp-ops'
# guerrilla-operator-inventory arm (gh-36444). scripts/cp-ops.sh streams this
# file over ssh stdin to guerrilla, where `bash -c "$(cat)"` runs it; it is
# never run on the runner and takes NO input of any kind (no argv is read, no
# dispatch input reaches it, no runner-side variable expands into it).
#
# STRICTLY READ-ONLY. It reads the journal, systemd unit state, a running
# slot's /proc/<pid>/environ and /proc/<pid>/comm, /opt/barkpark/.env, the
# slots' /opt/barkpark/.slots/<slot>.env and the agent health-token file, and
# it SELECTs from api_tokens and chat tables inside `BEGIN READ ONLY` with
# default_transaction_read_only=on. It creates no file of its own: the fixed
# SQL is piped to psql with printf (no here-doc, so bash makes no here-doc temp
# file either); it restarts nothing and edits nothing.
#
# THE REPO IS PUBLIC, so this output is published. Nothing a TENANT wrote is
# printed: an api_tokens label prints only when it is EXACTLY one of the fixed
# system labels in SYSTEM_LABELS below (the strings the minting code writes),
# and every other label prints as `label=<other, N chars>` — counted in SQL,
# so the text never leaves the database. Every other printed column is a uuid,
# a boolean, a timestamp, or a value forced through a fixed shape in SQL.
#
# IT PRINTS EXACTLY FIVE THINGS:
#   1. operator-route call counts over the last 14 days — the route TEMPLATE
#      (never the concrete path: a path carries secret names, slugs and token
#      ids), its HTTP status and a count — plus the journal's oldest entry so
#      the real window is known. No IPs, bodies, request ids or tokens.
#   2. every non-revoked api_tokens row whose permissions include admin:
#      id, label (allow-listed, see above), kind, has_owner_user,
#      last_used_at. Never token_hash.
#   3. the id(s) of Cloud's held admin token (label `barkpark cloud admin`),
#      EACH with its kind and has_owner_user — a label is tenant-writable, so
#      a tenant can label their own token the same. No token Cloud MINTS has
#      an owner user (adoption, admin-token rotation and the warm-pool
#      adminTokenStep all mint without one), but Cloud also HOLDS tokens it
#      never minted: the operator adopt door (`bp cloud hetzner instance
#      adopt --admin-token`, POST /v1/internal/barkparks) stores the token it
#      is given as-is, and that one may have an owner. So has_owner_user=true
#      on a row Cloud holds means "handed to Cloud", not "not Cloud's"; the
#      cp-ops arm cloud-admin-token-match says whether Cloud holds it. Each
#      row also prints its ORIGIN as fixed shapes
#      (gh-36474): inserted (timestamp), pat_shaped (name or created_by set,
#      which only the PAT self-mint writes), seat_scope (a word or -),
#      owner_created (the owner user's creation time or -) and mint_audit
#      (the first token audit action on its id, a code-fixed word, or none).
#      `cloud_admin_token_id=AMBIGUOUS` when more than one row matches. Then
#      whether /etc/barkpark/agent.health.token maps to one of those ids —
#      hashed HERE (sha256, the ApiToken.hash_token/1 form) and looked up by
#      hash; the file's contents and the hash are never printed — with that
#      row's SCOPE as one fixed word (instance_health | admin | api_non_admin
#      | other | none) and its revoked_at.
#   4. allow_bundle_import as true/false: from each running barkpark unit's
#      boot environ (with its /proc/<pid>/comm, expect beam.smp), by
#      runtime.exs's own rule, and for the NEXT boot of each slot from its
#      two env sources (.slots/<slot>.env via EnvironmentFile=, then
#      /opt/barkpark/.env, which api/start.sh sources over it) and of the
#      plain unit from .env alone. Never a raw value, never an env file.
#   5. whether a running unit has a nonempty operator token-id list, and the
#      count of registered-host chat turns over the last 14 days.
# The runner (scripts/cp-ops.sh) still refuses to print any LINE of this
# script's output that looks like a secret — this file is the first boundary,
# not the only one. So no fixed text here may look like one either: every key
# stays under 32 characters of [A-Za-z0-9_+-] (the first real run lost section
# 3 to its own key, agent_health_token_same_as_cloud_admin — 38), and
# scripts/cp-ops.test.sh (clause D3) runs the fixture output through the real
# guard, which must print it whole.
#
# CP_OPS_INV_ROOT prefixes every FILESYSTEM path read below (/proc, /opt,
# /etc). It is unset on guerrilla; scripts/cp-ops.test.sh sets it to a fixture
# tree so the parsing is tested without a box.
# Interpreter guard (posix-vacuous-green census): the cloud-row loop below
# reads a process substitution, which sh and bash --posix parse differently.
# cp-ops.sh always runs this body as `bash -c`; anything else refuses here.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-operator-inventory.remote.sh: needs bash" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "cp-ops-operator-inventory.remote.sh: refuses to run in POSIX mode" >&2; exit 2 ;;
esac
set -uo pipefail
R="${CP_OPS_INV_ROOT:-}"
APP="$R/opt/barkpark"
HEALTH_FILE="$R/etc/barkpark/agent.health.token"
UNITS="barkpark-slot@blue barkpark-slot@green barkpark"
SLOTS="blue green"
# SYSTEM_LABELS — the only api_tokens labels this output may print verbatim,
# as an SQL list of fixed literals. Each is a constant in the code that mints
# an admin-tier token:
#   'barkpark cloud admin'  Cloud's held admin token — cloud/lib/barkpark_cloud/
#                           registry/adoption.ex @cloud_label, and the warm-pool
#                           mint in internal/cli/cloud/warmpool.go
#                           (adminTokenStep). None of the three sets an
#                           owner user; a token handed to Cloud through
#                           the operator adopt door keeps whatever owner
#                           it was minted with (see 3. above). Until
#                           gh-36474 warmpool.go also
#                           handed the agent secrets.AdminToken, i.e. this
#                           same token; since then the box mints the agent its
#                           own health-only token (kind instance_health,
#                           label 'barkpark agent health', never admin).
#   'admin (bp setup)'      the seed admin token `bp setup` / the baked image
#                           mints on every fleet box — api/lib/barkpark/seeds/
#                           clean.ex mint_admin_token!/2.
# NOT listed: fleet support tokens (`fleet-support-<name>`,
# fleet_support_token_controller.ex) — the <name> is caller-written and the
# tokens are read/write, never admin. A label matching a fixed string is not
# proof of who minted it; that is what kind/has_owner_user are printed for.
SYSTEM_LABELS="'barkpark cloud admin', 'admin (bp setup)'"
rc=0
cd /tmp 2>/dev/null || cd /

# The 37 routes piped through :require_platform_operator in
# api/lib/barkpark_web/router.ex, as METHOD TEMPLATE. scripts/cp-ops.test.sh
# (clause D) re-derives this set from the router and reds on any drift, both
# ways — a new operator route without a row here, or a row the router dropped.
ROUTES='POST /v1/status/incidents
POST /v1/status/incidents/:id/resolve
GET /v1/instance/site-deploy
GET /v1/instance/metrics
GET /v1/plugins
GET /v1/plugins/settings/:plugin_name
PUT /v1/plugins/settings/:plugin_name
DELETE /v1/plugins/settings/:plugin_name
GET /v1/secrets
GET /v1/secrets/:name/audit
GET /v1/secrets/:name
PUT /v1/secrets/:name
DELETE /v1/secrets/:name
POST /v1/admin/self-update
GET /v1/admin/self-update
POST /v1/admin/rollback
POST /v1/admin/site-deploy
GET /v1/admin/site-deploy
POST /v1/admin/workspaces/:slug/reinstate
POST /v1/admin/tokens/:id/seats/restore
POST /v1/admin/media/sha1-backfill
POST /v1/admin/orgs
PUT /v1/admin/orgs/:org_slug/workspaces/:workspace_slug
PUT /v1/admin/orgs/:org_slug/auth-methods
POST /v1/admin/orgs/:org_slug/oidc
PATCH /v1/admin/orgs/:org_slug/oidc
PUT /v1/admin/orgs/:org_slug/oidc/client-secret
DELETE /v1/admin/orgs/:org_slug/oidc
POST /v1/admin/orgs/:org_slug/domains
POST /v1/admin/orgs/:org_slug/domains/:domain/verify
GET /v1/admin/write-admission
POST /v1/admin/write-admission/hold
GET /v1/admin/write-admission/hold/:capability
DELETE /v1/admin/write-admission/hold/:capability
POST /v1/admin/write-admission/recover
POST /api/playground
POST /api/workspaces/:workspace_slug/import'

# unit_pid UNIT — 2: not active; 3: active but its MainPID or environ is
# unusable; 0: the pid on stdout.
unit_pid() {
  local st pid
  st=$(systemctl is-active "$1" 2>/dev/null)
  [ "$st" = active ] || return 2
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -f "$R/proc/$pid/environ" ] && [ -r "$R/proc/$pid/environ" ] || return 3
  printf '%s' "$pid"
}

# comm_of PID — /proc/PID/comm (the kernel's 15-byte process name; a real
# slot is beam.smp), forced through a fixed shape: anything else prints `?`.
comm_of() {
  local c
  c=$(head -c 64 "$R/proc/$1/comm" 2>/dev/null | tr -d '\n') || c=""
  [[ "$c" =~ ^[A-Za-z0-9._-]{1,15}$ ]] || c="?"
  printf '%s' "$c"
}

# env_of UNIT KEY — KEY's value in UNIT's running boot environ, on stdout,
# for CAPTURE into a variable only (never echoed). Returns 1 when the unit is
# active but has no such key, 2 when it is not running at all.
env_of() {
  local pid line
  pid=$(unit_pid "$1") || return 2
  # grep reads its whole input (no -q, no -m): nothing upstream can SIGPIPE.
  line=$(tr '\0' '\n' < "$R/proc/$pid/environ" | grep -E "^$2=") || return 1
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}

# proc_env PID KEY — KEY's value in the process environ (captured, never echoed);
# 1: no such key; 2: unreadable. The environ is NUL-separated and a value may
# hold a newline: each newline is read as the byte 0x01 first, so a value is
# never cut short at one and still carries a byte outside printable ASCII
# (printable rejects it).
# Both run in the C locale, where every byte is a character: grep never
# withholds a matching line as binary.
proc_env() {
  local environ line g=0
  environ=$(LC_ALL=C tr '\n\0' '\001\n' < "$R/proc/$1/environ") || return 2
  line=$(printf '%s\n' "$environ" | LC_ALL=C grep -E "^$2=") || g=$?
  [ "$g" = 0 ] || { [ "$g" = 1 ] && return 1; return 2; }
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}
# printable VALUE — 0 when VALUE has only printable ASCII bytes (0x20-0x7E),
# else 1 (grep's own failure included). VALUE is never printed.
printable() {
  local g=0
  printf '%s\n' "$1" | LC_ALL=C grep '[^ -~]' >/dev/null || g=$?
  [ "$g" = 1 ]
}
# Printable ASCII leaves only spaces to trim after splitting on commas.
unit_token_ids() {
  local v rc=0
  v=$(proc_env "$1" BARKPARK_OPERATOR_TOKEN_IDS) || rc=$?
  case "$rc" in
    0) if ! printable "$v"; then echo unknown
       elif [[ "$v" == *[!\ ,]* ]]; then echo yes
       else echo no; fi ;;
    1) echo no ;;
    *) echo unknown ;;
  esac
}

# dotenv_of KEY [FILE] — KEY's value from FILE (default /opt/barkpark/.env),
# LAST line wins (what api/start.sh's `set -a; source ../.env` leaves, and
# what systemd's EnvironmentFile= keeps). Captured, never echoed. Returns 1
# when the file has no such key, 2 when the file is unreadable.
dotenv_of() {
  local line v f="${2:-$APP/.env}"
  [ -r "$f" ] || return 2
  line=$(grep -E "^[[:space:]]*(export[[:space:]]+)?$1=" "$f") || return 1
  line=${line##*$'\n'}
  v=${line#*=}
  v=${v%%[[:space:]]#*}
  v=${v%"${v##*[![:space:]]}"}
  v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
  printf '%s' "$v"
}

# api/config/runtime.exs: `System.get_env("BARKPARK_ALLOW_BUNDLE_IMPORT") in
# ~w(1 true yes on)` — exact, case-sensitive. Anything else (unset included)
# leaves config.exs's `false`. prod.exs does not touch the key.
bundle_import_bool() {
  case "$1" in 1|true|yes|on) echo true ;; *) echo false ;; esac
}

# ro_sql — run the SQL on stdin against the barkpark DB, read-only twice over:
# the session default AND an explicit BEGIN READ ONLY around the statements.
# Callers pipe FIXED SQL in with printf — never a here-doc (bash backs a large
# here-doc with a temp file) and never a runtime value except the health
# token's sha256 hex, which is shape-checked to ^[0-9a-f]{64}$ first.
ro_sql() {
  { echo "BEGIN READ ONLY;"; cat; echo "COMMIT;"; } \
    | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on" \
        psql -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -d "$DB"
}

# Check schema presence before referencing the chat tables.
host_turn_count() {
  local schema
  schema=$(printf '%s\n' \
    "SELECT CASE" \
    "  WHEN NOT EXISTS (" \
    "    SELECT 1 FROM pg_class" \
    "    WHERE relname IN ('chat_sessions', 'chat_messages', 'registered_chat_hosts'," \
    "                      'chat_execution_leases', 'chat_execution_events'," \
    "                      'chat_runtime_telemetry_events', 'chat_runtime_usage_receipts')" \
    "      AND pg_table_is_visible(oid)" \
    "  ) THEN 'n/a'" \
    "  ELSE 'present'" \
    "END;" \
    | ro_sql) || return 1
  case "$schema" in
    n/a) printf '%s' n/a; return ;;
    present) ;;
    *) return 1 ;;
  esac
  printf '%s\n' \
    "WITH host_turns AS (" \
    "  SELECT 1" \
    "  FROM chat_execution_leases l" \
    "  JOIN chat_sessions s ON s.id = l.session_id" \
    "  WHERE s.execution_target = 'registered_host'" \
    "    AND EXISTS (" \
    "      SELECT 1 FROM chat_execution_events e" \
    "      WHERE e.lease_id = l.id AND e.kind = 'turn_started'" \
    "        AND (CURRENT_TIMESTAMP AT TIME ZONE 'UTC') - INTERVAL '14 days' <= e.inserted_at" \
    "        AND e.inserted_at <= CURRENT_TIMESTAMP AT TIME ZONE 'UTC'" \
    "    )" \
    ")" \
    "SELECT count(*)" \
    "FROM host_turns h;" \
    | ro_sql
}

echo "== 1. operator-route calls, last 14 days (units: $UNITS) =="
echo "-- journal retention: oldest retained entry on this box, any unit --"
# The FIRST row's first-entry time, found by SHAPE, never by column: every
# row also carries a 32-hex boot id, and nothing pins which column it sits in
# across systemd releases (newer ones add an "IDX BOOT ID FIRST ENTRY LAST
# ENTRY" header; a reader keyed on $3 is one added column from printing it).
# A field prints only as YYYY-MM-DD, HH:MM:SS, a three-letter weekday before
# it and a short zone after it; a row with no such date prints `unknown`.
# (No awk {n} intervals: an older mawk on the box may not honour them.)
journalctl --list-boots --no-pager 2>/dev/null \
  | awk '$1 ~ /^-?[0-9]+$/ && !done {
           done = 1
           for (i = 2; i <= NF; i++) if ($i ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) break
           if (i > NF) { print "journal_oldest_entry=unknown"; next }
           s = $i
           if ($(i - 1) ~ /^[A-Z][a-z][a-z]$/) s = $(i - 1) " " s
           if ($(i + 1) ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/) s = s " " $(i + 1)
           if (length($(i + 2)) <= 5 && $(i + 2) ~ /^([A-Z][A-Z]+|[+-][0-9][0-9]+)$/) s = s " " $(i + 2)
           print "journal_oldest_entry=" s
         }
         END { if (!done) print "journal_oldest_entry=unknown" }'
echo "-- METHOD TEMPLATE status=CODE count=N (status=none: request logged, no Sent line in the window) --"
JUNITS=()
for u in $UNITS; do JUNITS+=(-u "$u"); done
# Captured whole, then split: the window line first, the rows sorted. Only
# counts and templates ever reach this variable. awk reads its whole input
# (no early exit), so journalctl cannot die of SIGPIPE under pipefail.
# shellcheck disable=SC2016 # awk program: its $fields are awk's, not the shell's
counts=$(journalctl "${JUNITS[@]}" --since "14 days ago" -o short-iso -q --no-pager \
  | ROUTES="$ROUTES" awk '
    BEGIN {
      n = split(ENVIRON["ROUTES"], L, "\n")
      for (k = 1; k <= n; k++) {
        split(L[k], f, " ")
        meth[k] = f[1]; tmpl[k] = f[2]
        r = f[2]; gsub(/:[a-z_]+/, "[^/]+", r)
        re[k] = "^" r "/?$"
      }
    }
    first == "" && $1 ~ /^[0-9][0-9][0-9][0-9]-/ { first = $1 }
    {
      rid = ""; lvl = 0
      for (i = 2; i <= NF; i++) {
        if (substr($i, 1, 11) == "request_id=") rid = substr($i, 12)
        else if ($i == "[info]") { lvl = i; break }
      }
      if (rid == "" || lvl == 0) next
      m = $(lvl + 1)
      if (m == "Sent" || m == "Chunked") {
        # A status is three digits or it is not a status: anything else
        # (a forged or garbled line) is ignored and never printed.
        s = $(lvl + 2)
        if ((rid in pend) && s ~ /^[0-9][0-9][0-9]$/) { cnt[pend[rid] " status=" s]++; delete pend[rid] }
        next
      }
      if (NF != lvl + 2) next
      if (m == "HEAD") m = "GET"
      p = $(lvl + 2)
      for (k = 1; k <= n; k++)
        if (m == meth[k] && p ~ re[k]) { pend[rid] = meth[k] " " tmpl[k]; break }
    }
    END {
      print "window_oldest_unit_entry=" (first == "" ? "none-in-window" : first)
      for (rid in pend) cnt[pend[rid] " status=none"]++
      for (k = 1; k <= n; k++) {
        hit = 0
        for (key in cnt) if (index(key, meth[k] " " tmpl[k] " status=") == 1) hit = 1
        if (!hit) print meth[k] " " tmpl[k] " status=- count=0"
      }
      for (key in cnt) print key " count=" cnt[key]
    }') || { echo "JOURNAL-READ-FAILED"; rc=1; }
printf '%s\n' "$counts" | grep '^window_oldest_unit_entry=' || echo "window_oldest_unit_entry=unknown"
printf '%s\n' "$counts" | grep -v '^window_oldest_unit_entry=' | sort -k2,2 -k1,1 -k3,3
unset counts

# The barkpark DB: named by the RUNNING unit's DATABASE_URL (its boot environ),
# else .env's. Only the database NAME is kept — the URL (it carries the
# password) is never printed and leaves this function as a name or nothing.
DB=""
for u in $UNITS; do
  if url=$(env_of "$u" DATABASE_URL); then DB_SRC="running $u"; break; fi
done
if [ -z "${DB_SRC:-}" ] && url=$(dotenv_of DATABASE_URL); then DB_SRC=".env"; fi
if [ -n "${DB_SRC:-}" ]; then
  DB=${url##*/}; DB=${DB%%\?*}
fi
unset url
if ! [[ "$DB" =~ ^[A-Za-z0-9_]+$ ]]; then
  echo "== 2/3. DB-NAME-UNRESOLVED: no usable DATABASE_URL in a running unit or .env =="
  DB=""; rc=1
else
  echo "== database: $DB (from $DB_SRC DATABASE_URL), session read-only =="
fi

if [ -n "$DB" ]; then
  echo "== 2. non-revoked admin-tier api_tokens: id | label | kind | has_owner_user | last_used_at =="
  # The label is CLASSIFIED in SQL, never printed raw: a fixed system label
  # verbatim, else its length only. kind is forced to ^[a-z_]{1,16}$ and id is
  # a uuid, so no column can carry a newline or a control character, and
  # psql -A (which prints a field's newlines raw) cannot be made to forge a
  # line of this report.
  printf '%s\n' \
    "SELECT id::text," \
    "       CASE WHEN label IS NULL THEN 'label=-'" \
    "            WHEN label IN ($SYSTEM_LABELS) THEN 'label=' || label" \
    "            ELSE 'label=<other, ' || char_length(label) || ' chars>' END," \
    "       CASE WHEN kind ~ '^[a-z_]{1,16}\$' THEN kind ELSE '?' END," \
    "       CASE WHEN owner_user_id IS NULL THEN 'false' ELSE 'true' END," \
    "       coalesce(last_used_at::text, 'never')" \
    "  FROM api_tokens" \
    " WHERE revoked_at IS NULL AND 'admin' = ANY(permissions)" \
    " ORDER BY inserted_at;" \
    | ro_sql || { echo "PSQL-FAILED (admin tokens)"; rc=1; }

  echo "== 3. Cloud's held admin token and the agent health token =="
  # A label is tenant-writable: a tenant can label its own admin token
  # 'barkpark cloud admin'. So every match prints with kind and
  # has_owner_user (no Cloud MINT sets an owner user; a token handed to Cloud
  # by the operator adopt door may have one) and its origin, and
  # more than one match prints AMBIGUOUS — the reader must not take any
  # single id on trust. Every origin column is a timestamp, a boolean, a word
  # forced through a regex, or a dash: nothing a tenant wrote prints.
  cloud_rows=$(printf '%s\n' \
    "SELECT t.id::text," \
    "       'kind=' || CASE WHEN t.kind ~ '^[a-z_]{1,16}\$' THEN t.kind ELSE '?' END," \
    "       'has_owner_user=' || CASE WHEN t.owner_user_id IS NULL THEN 'false' ELSE 'true' END," \
    "       'inserted=' || to_char(t.inserted_at, 'YYYY-MM-DD') || 'T' || to_char(t.inserted_at, 'HH24:MI:SS')," \
    "       'pat_shaped=' || CASE WHEN t.name IS NULL AND t.created_by IS NULL THEN 'false' ELSE 'true' END," \
    "       'seat_scope=' || CASE WHEN t.seat_scope IS NULL THEN '-' WHEN t.seat_scope ~ '^[a-z_]{1,24}\$' THEN t.seat_scope ELSE '?' END," \
    "       'owner_created=' || coalesce((SELECT to_char(u.inserted_at, 'YYYY-MM-DD') || 'T' || to_char(u.inserted_at, 'HH24:MI:SS')" \
    "                                       FROM users u WHERE u.id = t.owner_user_id), '-')," \
    "       'mint_audit=' || coalesce((SELECT CASE WHEN e.action ~ '^[a-z_]{1,31}\$' THEN e.action ELSE '?' END" \
    "                                    FROM audit_events e" \
    "                                   WHERE e.category = 'token' AND e.subject = t.id::text AND e.action <> 'token_revoked'" \
    "                                   ORDER BY e.occurred_at LIMIT 1), 'none')" \
    "  FROM api_tokens t" \
    " WHERE t.label = 'barkpark cloud admin' AND t.revoked_at IS NULL" \
    " ORDER BY t.inserted_at;" \
    | ro_sql) || { echo "PSQL-FAILED (cloud admin id)"; rc=1; cloud_rows=""; }
  cloud_ids=""; ncloud=0
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    id=${row%% | *}; rest=${row#* | }
    [[ "$id" =~ ^[0-9a-f-]{36}$ ]] || { echo "cloud_admin_token_id=UNPARSED-ROW"; rc=1; continue; }
    ncloud=$((ncloud + 1)); cloud_ids="$cloud_ids $id"
    rest=${rest//' | '/' '}
    echo "cloud_admin_token_id=$id $rest"
  done < <(printf '%s\n' "$cloud_rows")
  unset cloud_rows
  if [ "$ncloud" = 0 ]; then
    echo "cloud_admin_token_id=none (no non-revoked token labelled 'barkpark cloud admin')"
  elif [ "$ncloud" -gt 1 ]; then
    echo "cloud_admin_token_id=AMBIGUOUS ($ncloud non-revoked tokens labelled 'barkpark cloud admin' — a label is tenant-writable; tell them apart by kind/has_owner_user)"
  fi

  if [ -s "$HEALTH_FILE" ]; then
    # barkpark-agent strings.TrimSpace()s the file; ApiToken.hash_token/1 is
    # lowercase-hex sha256 of the raw token. The digest stays in this shell.
    h=$(tr -d '[:space:]' < "$HEALTH_FILE" | sha256sum) || h=""
    h=${h%% *}
    if [[ "$h" =~ ^[0-9a-f]{64}$ ]]; then
      # SCOPE (gh-36474), one fixed word: instance_health is the agent's
      # health-only token (kind + its one permission), admin any admin-tier
      # row, api_non_admin any other api row, other anything else.
      health=$(printf "SELECT id, (revoked_at IS NOT NULL), CASE WHEN kind = 'instance_health' AND permissions::text[] = ARRAY['instance:health']::text[] THEN 'instance_health' WHEN 'admin' = ANY(permissions) THEN 'admin' WHEN kind = 'api' THEN 'api_non_admin' ELSE 'other' END, coalesce(to_char(revoked_at, 'YYYY-MM-DD') || 'T' || to_char(revoked_at, 'HH24:MI:SS'), '-') FROM api_tokens WHERE token_hash = '%s';\n" "$h" \
        | ro_sql) || { echo "PSQL-FAILED (health token lookup)"; rc=1; health=""; }
      unset h
      rest=$health
      hid=${rest%% | *}; rest=${rest#* | }
      hrev=${rest%% | *}; rest=${rest#* | }
      hscope=${rest%% | *}; hrevat=${rest#* | }
      unset rest
      if [ -z "$health" ]; then
        echo "agent_health_token_id=none (the file's hash matches no api_tokens row)"
        echo "agent_health_token_scope=none"
        echo "agent_health_is_cloud_admin=no"
      else
        [[ "$hid" =~ ^[0-9a-f-]{36}$ ]] || hid="UNPARSED"
        [[ "$hscope" =~ ^(instance_health|admin|api_non_admin|other)$ ]] || hscope="?"
        [[ "$hrevat" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}|-)$ ]] || hrevat="?"
        echo "agent_health_token_id=$hid$([ "$hrev" = t ] && echo ' (REVOKED)')"
        echo "agent_health_token_scope=$hscope"
        echo "agent_health_token_revoked_at=$hrevat"
        same=no
        for id in $cloud_ids; do [ "$id" = "$hid" ] && same=yes; done
        [ "$same" = yes ] && [ "$ncloud" -gt 1 ] && same="yes (cloud admin id AMBIGUOUS)"
        echo "agent_health_is_cloud_admin=$same"
      fi
    else
      unset h
      echo "HEALTH-TOKEN-HASH-FAILED"; rc=1
    fi
  else
    echo "agent_health_token_id=none (/etc/barkpark/agent.health.token absent or empty)"
    echo "agent_health_token_scope=none"
    echo "agent_health_is_cloud_admin=no"
  fi
fi

echo "== 4. allow_bundle_import (runtime.exs: BARKPARK_ALLOW_BUNDLE_IMPORT in 1|true|yes|on, else false) =="
running=0
ids_armed=no
for u in $UNITS; do
  pid_status=0; pid=$(unit_pid "$u") || pid_status=$?
  [ "$pid_status" = 2 ] && continue
  if [ "$pid_status" != 0 ]; then
    [ "$ids_armed" = yes ] || ids_armed=unknown
    continue
  fi
  running=1
  case "$(unit_token_ids "$pid" 2>/dev/null)" in
    yes) ids_armed=yes ;;
    unknown) [ "$ids_armed" = yes ] || ids_armed=unknown ;;
  esac
  v=$(env_of "$u" BARKPARK_ALLOW_BUNDLE_IMPORT)
  echo "allow_bundle_import[running $u]=$(bundle_import_bool "$v") (pid comm=$(comm_of "$pid"))"
done
[ "$running" = 1 ] || echo "allow_bundle_import[running]=unknown (no barkpark unit active)"
# NEXT BOOT, per slot: barkpark-slot@.service loads .slots/<slot>.env
# (EnvironmentFile=), then api/start.sh sources .env over it, so .env wins
# where it sets the key and the slot file decides only where .env does not.
v=$(dotenv_of BARKPARK_ALLOW_BUNDLE_IMPORT); env_st=$?
for s in $SLOTS; do
  sf="$APP/.slots/$s.env"
  if [ "$env_st" = 0 ]; then
    if [ -e "$sf" ]; then src="from .env, sourced over .slots/$s.env"; else src="from .env; no .slots/$s.env"; fi
    echo "allow_bundle_import[next boot, slot $s]=$(bundle_import_bool "$v") ($src)"
  elif [ ! -e "$sf" ] && [ "$env_st" = 2 ]; then
    echo "allow_bundle_import[next boot, slot $s]=unknown (.env unreadable, no .slots/$s.env)"
  elif [ ! -e "$sf" ]; then
    echo "allow_bundle_import[next boot, slot $s]=unknown (no .slots/$s.env: slot not installed)"
  else
    sv=$(dotenv_of BARKPARK_ALLOW_BUNDLE_IMPORT "$sf"); sst=$?
    if [ "$sst" = 2 ]; then
      echo "allow_bundle_import[next boot, slot $s]=unknown (.slots/$s.env unreadable)"
    elif [ "$env_st" = 2 ]; then
      echo "allow_bundle_import[next boot, slot $s]=unknown (.env unreadable; .slots/$s.env alone says $(bundle_import_bool "$sv"))"
    else
      echo "allow_bundle_import[next boot, slot $s]=$(bundle_import_bool "$sv") (from .slots/$s.env$([ "$sst" = 1 ] && echo ': key unset'); .env does not set it)"
    fi
    unset sv
  fi
done
if [ "$env_st" = 2 ]; then
  echo "allow_bundle_import[next boot, barkpark.service]=unknown (/opt/barkpark/.env unreadable)"
else
  echo "allow_bundle_import[next boot, barkpark.service]=$(bundle_import_bool "$v") (from .env)"
fi
unset v

echo "== 5. operator token-id list and registered-host chat turns =="
[ "$running" = 1 ] || ids_armed=unknown
echo "operator_token_ids_armed=$ids_armed"
turns=unknown
if [ -n "$DB" ]; then
  turns=$(host_turn_count 2>/dev/null) || turns=unknown
  if ! [[ "$turns" =~ ^[0-9]+$ || "$turns" = n/a ]]; then turns=unknown; fi
fi
echo "host_turns_14d=$turns"

[ "$rc" -eq 0 ] || { echo "guerrilla-operator-inventory INCOMPLETE"; exit 1; }
echo "guerrilla-operator-inventory complete"
