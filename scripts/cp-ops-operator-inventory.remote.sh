#!/usr/bin/env bash
# cp-ops-operator-inventory.remote.sh — the REMOTE body of cp-ops'
# guerrilla-operator-inventory arm (gh-36444). scripts/cp-ops.sh streams this
# file over ssh stdin to guerrilla, where `bash -c "$(cat)"` runs it; it is
# never run on the runner and takes NO input of any kind (no argv is read, no
# dispatch input reaches it, no runner-side variable expands into it).
#
# STRICTLY READ-ONLY. It reads the journal, systemd unit state, a running
# slot's /proc/<pid>/environ, /opt/barkpark/.env and the agent health-token
# file, and it SELECTs from api_tokens inside `BEGIN READ ONLY` with
# default_transaction_read_only=on. It writes no file (not even a temp file),
# restarts nothing, and edits nothing.
#
# IT PRINTS EXACTLY FOUR THINGS:
#   1. operator-route call counts over the last 14 days — the route TEMPLATE
#      (never the concrete path: a path carries secret names, slugs and token
#      ids), its HTTP status and a count — plus the journal's oldest entry so
#      the real window is known. No IPs, bodies, request ids or tokens.
#   2. every non-revoked api_tokens row whose permissions include admin:
#      id, label, kind, has_owner_user, last_used_at. Never token_hash.
#   3. the id(s) of Cloud's held admin token (label `barkpark cloud admin`),
#      and whether /etc/barkpark/agent.health.token maps to the same id —
#      hashed HERE (sha256, the ApiToken.hash_token/1 form) and looked up by
#      hash; the file's contents and the hash are never printed.
#   4. allow_bundle_import as true/false: from each running barkpark unit's
#      boot environ, by runtime.exs's own rule, and from /opt/barkpark/.env
#      (what the next boot gets). Never a raw value, never the .env.
# The runner (scripts/cp-ops.sh) still refuses to print this script's output
# if any line looks like a secret — this file is the first boundary, not the
# only one.
#
# CP_OPS_INV_ROOT prefixes every FILESYSTEM path read below (/proc, /opt,
# /etc). It is unset on guerrilla; scripts/cp-ops.test.sh sets it to a fixture
# tree so the parsing is tested without a box.
set -uo pipefail
R="${CP_OPS_INV_ROOT:-}"
APP="$R/opt/barkpark"
HEALTH_FILE="$R/etc/barkpark/agent.health.token"
UNITS="barkpark-slot@blue barkpark-slot@green barkpark"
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

# env_of UNIT KEY — KEY's value in UNIT's running boot environ, on stdout,
# for CAPTURE into a variable only (never echoed). Returns 1 when the unit is
# not active or has no such key, 2 when it is not running at all.
env_of() {
  local st pid line
  st=$(systemctl is-active "$1" 2>/dev/null)
  [ "$st" = active ] || return 2
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [ -n "$pid" ] && [ "$pid" != 0 ] && [ -r "$R/proc/$pid/environ" ] || return 2
  # grep reads its whole input (no -q, no -m): nothing upstream can SIGPIPE.
  line=$(tr '\0' '\n' < "$R/proc/$pid/environ" | grep -E "^$2=") || return 1
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}

# dotenv_of KEY — KEY's value from /opt/barkpark/.env, LAST line wins (that is
# what api/start.sh's `set -a; source ../.env` leaves). Captured, never echoed.
dotenv_of() {
  local line v
  [ -r "$APP/.env" ] || return 2
  line=$(grep -E "^[[:space:]]*(export[[:space:]]+)?$1=" "$APP/.env") || return 1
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
ro_sql() {
  { echo "BEGIN READ ONLY;"; cat; echo "COMMIT;"; } \
    | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on" \
        psql -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -d "$DB"
}

echo "== 1. operator-route calls, last 14 days (units: $UNITS) =="
echo "-- journal retention: oldest retained entry on this box, any unit --"
journalctl --list-boots --no-pager 2>/dev/null \
  | awk '$1 ~ /^-?[0-9]+$/ && !done { print "journal_oldest_entry=" $3 " " $4 " " $5 " " $6; done = 1 }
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
        if (rid in pend) { cnt[pend[rid] " status=" $(lvl + 2)]++; delete pend[rid] }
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
  ro_sql <<'SQL' || { echo "PSQL-FAILED (admin tokens)"; rc=1; }
SELECT id, coalesce(label, '-'), kind,
       CASE WHEN owner_user_id IS NULL THEN 'false' ELSE 'true' END,
       coalesce(last_used_at::text, 'never')
  FROM api_tokens
 WHERE revoked_at IS NULL AND 'admin' = ANY(permissions)
 ORDER BY inserted_at;
SQL

  echo "== 3. Cloud's held admin token and the agent health token =="
  cloud_ids=$(ro_sql <<'SQL'
SELECT id FROM api_tokens
 WHERE label = 'barkpark cloud admin' AND revoked_at IS NULL
 ORDER BY inserted_at;
SQL
  ) || { echo "PSQL-FAILED (cloud admin id)"; rc=1; cloud_ids=""; }
  if [ -n "$cloud_ids" ]; then
    for id in $cloud_ids; do echo "cloud_admin_token_id=$id"; done
  else
    echo "cloud_admin_token_id=none (no non-revoked token labelled 'barkpark cloud admin')"
  fi

  if [ -s "$HEALTH_FILE" ]; then
    # barkpark-agent strings.TrimSpace()s the file; ApiToken.hash_token/1 is
    # lowercase-hex sha256 of the raw token. The digest stays in this shell.
    h=$(tr -d '[:space:]' < "$HEALTH_FILE" | sha256sum) || h=""
    h=${h%% *}
    if [[ "$h" =~ ^[0-9a-f]{64}$ ]]; then
      health=$(printf "SELECT id, (revoked_at IS NOT NULL) FROM api_tokens WHERE token_hash = '%s';\n" "$h" \
        | ro_sql) || { echo "PSQL-FAILED (health token lookup)"; rc=1; health=""; }
      unset h
      hid=${health%% | *}; hrev=${health##* | }
      if [ -z "$health" ]; then
        echo "agent_health_token_id=none (the file's hash matches no api_tokens row)"
        echo "agent_health_token_same_as_cloud_admin=no"
      else
        echo "agent_health_token_id=$hid$([ "$hrev" = t ] && echo ' (REVOKED)')"
        same=no
        for id in $cloud_ids; do [ "$id" = "$hid" ] && same=yes; done
        echo "agent_health_token_same_as_cloud_admin=$same"
      fi
    else
      unset h
      echo "HEALTH-TOKEN-HASH-FAILED"; rc=1
    fi
  else
    echo "agent_health_token_id=none (/etc/barkpark/agent.health.token absent or empty)"
    echo "agent_health_token_same_as_cloud_admin=no"
  fi
fi

echo "== 4. allow_bundle_import (runtime.exs: BARKPARK_ALLOW_BUNDLE_IMPORT in 1|true|yes|on, else false) =="
running=0
for u in $UNITS; do
  v=$(env_of "$u" BARKPARK_ALLOW_BUNDLE_IMPORT); st=$?
  [ "$st" = 2 ] && continue
  running=1
  echo "allow_bundle_import[running $u]=$(bundle_import_bool "$v")"
done
[ "$running" = 1 ] || echo "allow_bundle_import[running]=unknown (no barkpark unit active)"
v=$(dotenv_of BARKPARK_ALLOW_BUNDLE_IMPORT); st=$?
if [ "$st" = 2 ]; then
  echo "allow_bundle_import[.env, next boot]=unknown (/opt/barkpark/.env unreadable)"
else
  echo "allow_bundle_import[.env, next boot]=$(bundle_import_bool "$v")"
fi
unset v

[ "$rc" -eq 0 ] || { echo "guerrilla-operator-inventory INCOMPLETE"; exit 1; }
echo "guerrilla-operator-inventory complete"
