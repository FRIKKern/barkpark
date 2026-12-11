#!/usr/bin/env bash
# cp-ops-fleet-route-usage.remote.sh — the remote body of cp-ops'
# fleet-operator-route-usage arm (gh-36502). scripts/cp-ops.sh streams this ONE
# file over ssh stdin to the control plane; it never runs on the runner. `$0`
# picks the role, and the runner passes only one fixed word, so no dispatch
# input reaches the file:
#
#   fleet-operator-route-usage  on the CONTROL PLANE, run by `bash -c "$(cat)"`:
#       the two fixed boxes below, one block of rows each, then a summary.
#   oru-box                     on each BOX (the CP's hop), run by
#       `bash -c 'IFS= read -r H || H=""; eval "$(cat)"' oru-box`: stdin line 1
#       is the sha256 of the admin token Cloud holds for that box (read into
#       the unexported H: in no argv, ps line or file), the rest is the box
#       body (oru_payload: the route list, the oru_* functions, the call).
#
# THE QUESTION. On two Cloud-managed boxes, fleet-list-cloud-admin-token (R3)
# counted admin-tier tokens that are NOT Cloud's and were used within 14 days
# (1 and 2). Before BARKPARK_OPERATOR_TOKEN_IDS is set there, which of those
# tokens call the operator routes, and are the boxes single- or multi-tenant?
#
# STRICTLY READ-ONLY. Nothing is written, restarted or edited anywhere: on the
# CP two rpcs per box that only read (Registry.get_barkpark/1 and
# Registry.reveal_admin_token/1, whose token never leaves the BEAM: only its
# sha256 does, as in fleet-list-cloud-admin-token); on each box systemctl
# is-active/show, /proc/<pid>/environ, journalctl reads, and ONE psql session
# that is read-only twice over (the session default AND BEGIN READ ONLY) with
# statement logging off (the SQL carries Cloud's hash).
#
# 1. THE BOXES are the two registry ids in ORU_INSTANCES, FIXED here (a list in
#    the file, as a skip list would be; no input names a box). Per id, an rpc
#    loads the row and prints its host (or a fixed word: no row, self-hosted,
#    no host); a second rpc prints the sha256 of Cloud's admin token for it.
#    Each box is reached as the fleet arms reach one: CP -> box as root over the
#    CP's barkpark_indx key, BatchMode, under `timeout`, first-seen host keys
#    saved to the CP root's known_hosts and a changed key refused. A box with
#    no hash from Cloud is still read (tenancy and the
#    box-wide count need no hash); its token list is then `unknown`.
# 2. ON THE BOX (oru_box), all read-only:
#    a. The database name from the first running barkpark unit's DATABASE_URL.
#    b. ONE read-only session, three SELECTs, counts and ids only:
#       - workspaces: count(*) of `workspaces` (archived rows included);
#       - owner_users: the DISTINCT users holding an owner seat in any
#         workspace (workspace_memberships role 'owner', principal_type 'user');
#       - the OTHER ADMIN TOKENS, exactly R3's set: not revoked, not expired,
#         `admin` in permissions, token_hash <> Cloud's, last_used_at within
#         14 days. Their ids, ORDER BY id, stay in the box shell: the box
#         answers only how many there are and one count per token, in that
#         order; the CP labels them t1, t2, ... in that order.
#    c. The barkpark units' journal over 14 days, read once. A REQUEST line is
#       Phoenix's `[info] METHOD /path` with a request_id; it is an OPERATOR
#       request when METHOD and the path match a ROUTES row below (the 37
#       :require_platform_operator routes; scripts/cp-ops.test.sh clause I
#       holds this list equal to the router and to the inventory's). HEAD
#       counts as GET, as in the inventory. `operator_route_requests_14d_box`
#       is the number of such requests: the box-wide UPPER BOUND.
#    d. PER TOKEN. What the box records per request: the journal line carries
#       request_id and the tenant keys (config :logger metadata: request_id,
#       workspace_id, workspace_slug, project_id, dataset) and NO token id or
#       token prefix; api_tokens keeps only last_used_at; the audit tables
#       (secrets_audit.actor, audit_events.actor_id) name the token for a few
#       operator writes only (secret writes and reveals, org SSO changes), not
#       for the reads, self-update, site-deploy, metrics, plugins, import or
#       playground. So a per-token count is PROVABLE only when:
#       - the box-wide count is 0: then every token's count is 0; or
#       - EVERY operator request in the window carries an `api_token_id=<id>`
#         field (on its request line or another line of the same request_id),
#         which the box records only once :api_token_id joins the logger
#         metadata. Then each token's count is the requests naming its id.
#       Otherwise each token prints `unknown`, never a guess.
#    e. journal_oldest: the oldest retained journal entry (any unit), by shape.
#       If it is younger than 14 days, the counts cover less than 14 days.
#    The box answers fixed lines only (oru-ws, oru-own, oru-box, oru-oldest,
#    oru-ntok, one oru-tok per token, oru-end); its stderr goes to /dev/null.
# 3. OUTPUT, per box, never skipping one:
#      instance=<id> workspaces=<N|unknown> owner_users=<N|unknown> operator_route_requests_14d_box=<N|unknown> tokens=<N|unknown> journal_oldest=<YYYY-MM-DD|unknown>
#      token=t<k> operator_requests_14d=<N|unknown>     (one per token; none when tokens=unknown)
#    then
#      boxes=<N> boxes_unknown=<N> tokens=<N> token_counts_unknown=<N> box_operator_requests=<sum> box_operator_unknown=<N>
#    The box answer is parsed field by field against those shapes; anything
#    else leaves the whole box `unknown`. No token id, label, hash, host,
#    address, env value or path is printed. A box with any field but the
#    per-token counts unknown exits 1; a per-token `unknown` is an answer (no
#    attribution), not a failure. A failure before the boxes prints ONE line.
#
# CP_OPS_ORU_ROOT prefixes the CP-side key paths; on a box CP_OPS_INV_ROOT
# prefixes every filesystem path (as in the inventory). Both are unset in
# production (ssh forwards no such variable); scripts/cp-ops.test.sh (clause I)
# sets them to run on fixtures.
# shellcheck disable=SC2329 # the oru_* box functions run on the box, shipped by declare -f
{ set +x; } 2>/dev/null
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-fleet-route-usage.remote.sh: needs bash" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "cp-ops-fleet-route-usage.remote.sh: refuses to run in POSIX mode" >&2; exit 2 ;;
esac
set -uo pipefail

# The two boxes, FIXED: gh-36502's registry ids. Nothing else is ever dialled.
ORU_INSTANCES='e587de28-2071-4844-82cb-8f3a35dd933b
b1ed9b5d-247f-4122-98ea-f4af7f317576'

# The 37 routes piped through :require_platform_operator in
# api/lib/barkpark_web/router.ex, as METHOD TEMPLATE (the inventory's list).
# scripts/cp-ops.test.sh (clauses D and I) re-derives it from the router.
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

# ── the box body: shipped to each box with declare -f, run there ──────────────
# oru_unit_pid UNIT — 2: not active; 3: active but its MainPID or environ is
# unusable; 0: the pid on stdout. (The inventory's fbi_unit_pid.)
oru_unit_pid() {
  local st pid
  st=$(systemctl is-active "$1" 2>/dev/null)
  [ "$st" = active ] || return 2
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -f "$R/proc/$pid/environ" ] && [ -r "$R/proc/$pid/environ" ] || return 3
  printf '%s' "$pid"
}
# oru_env PID KEY — KEY's value in the process environ (captured, never
# echoed); 1: no such key; 2: unreadable. (fleet-list-cloud-admin-token's oti_env.)
oru_env() {
  local line g=0
  line=$(LC_ALL=C tr '\n\0' '\001\n' < "$R/proc/$1/environ" | LC_ALL=C grep -E "^$2=") || g=$?
  [ "$g" = 0 ] || { [ "$g" = 1 ] && return 1; return 2; }
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}
# oru_ro_sql DB — the SQL on stdin against DB, read-only twice over (the
# session default AND BEGIN READ ONLY) and with statement logging off for the
# session, so the hash in the SQL text cannot reach the Postgres log.
oru_ro_sql() {
  { echo "BEGIN READ ONLY;"; cat; echo "COMMIT;"; } \
    | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on -c log_statement=none -c log_min_duration_statement=-1 -c log_min_error_statement=panic" \
        psql -X -q -A -t -v ON_ERROR_STOP=1 -d "$1"
}
# oru_journal IDS — the operator requests in the barkpark units' journal over
# 14 days: `box <N> <attributed>`, then `tok <N>` per id in IDS (one per line,
# in order). <attributed> is the number of those requests whose request_id
# carries an api_token_id field; each `tok` counts the ones naming that id.
# The ids reach awk in its environment only (never an argv); nothing but
# counts leaves it. awk reads its whole input (no early exit), so journalctl
# cannot die of SIGPIPE.
oru_journal() {
  # shellcheck disable=SC2016 # awk program: its $fields are awk's
  journalctl -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since "14 days ago" -o short-iso -q --no-pager 2>/dev/null \
    | ORU_ROUTES="$ROUTES" ORU_IDS="$1" LC_ALL=C awk '
      BEGIN {
        n = split(ENVIRON["ORU_ROUTES"], L, "\n")
        for (k = 1; k <= n; k++) {
          split(L[k], f, " ")
          meth[k] = f[1]; r = f[2]; gsub(/:[a-z_]+/, "[^/]+", r)
          re[k] = "^" r "/?$"
        }
        nt = split(ENVIRON["ORU_IDS"], T, "\n")
      }
      {
        rid = ""; lvl = 0; tid = ""
        for (i = 2; i <= NF; i++) {
          if (substr($i, 1, 11) == "request_id=") rid = substr($i, 12)
          else if (substr($i, 1, 13) == "api_token_id=") tid = tolower(substr($i, 14))
          else if ($i == "[info]") { lvl = i; break }
        }
        if (rid == "" || lvl == 0) next
        if (!(rid in op) && NF == lvl + 2) {
          m = $(lvl + 1); if (m == "HEAD") m = "GET"
          p = $(lvl + 2)
          for (k = 1; k <= n; k++) if (m == meth[k] && p ~ re[k]) { op[rid] = 1; nop++; break }
        }
        if ((rid in op) && tid != "") tk[rid] = tid
      }
      END {
        att = 0
        for (q in op) if (q in tk) { att++; cnt[tk[q]]++ }
        print "box " (nop + 0) " " att
        for (j = 1; j <= nt; j++) print "tok " (cnt[T[j]] + 0)
      }'
}
oru_box() {
  { set +x; } 2>/dev/null
  trap '' HUP PIPE
  local R="${CP_OPS_INV_ROOT:-}" h="${H:-}" u pid rc v db="" out line ids="" ni=0 bad=0
  local ws=unknown own=unknown box=unknown att="" ntok=unknown oldest=unknown jr toks="" t asked=0
  H=""
  cd / 2>/dev/null || true
  umask 077
  # A hash only as 64 lowercase hex; anything else is no hash (no token list).
  if [[ "$h" =~ ^[0-9a-f]{64}$ ]]; then asked=1; else h=""; fi
  # (a) the database name, from the first running unit that names one.
  for u in barkpark-slot@blue barkpark-slot@green barkpark; do
    rc=0; pid=$(oru_unit_pid "$u") || rc=$?
    [ "$rc" = 0 ] || continue
    rc=0; v=$(oru_env "$pid" DATABASE_URL) || rc=$?
    if [ "$rc" = 0 ]; then db=${v##*/}; db=${db%%\?*}; v=""; break; fi
    v=""
  done
  # (b) ONE read-only session: two counts, and R3's other admin tokens' ids
  # (only when Cloud's hash is known), ordered by id. Ids stay in this shell.
  if [[ "$db" =~ ^[A-Za-z0-9_]{1,63}$ ]]; then
    rc=0
    out=$( {
      echo "SELECT 'oru-ws ' || count(*)::text FROM workspaces;"
      echo "SELECT 'oru-own ' || count(DISTINCT principal_id)::text FROM workspace_memberships WHERE role = 'owner' AND principal_type = 'user';"
      [ -z "$h" ] || echo "SELECT 'oru-id ' || id::text FROM api_tokens WHERE token_hash <> \$h\$${h}\$h\$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND 'admin' = ANY(permissions) AND last_used_at > now() - interval '14 days' ORDER BY id;"
    } | oru_ro_sql "$db" 2>/dev/null) || rc=$?
    h=""
    local w="" o=""
    while IFS= read -r line; do
      case "$line" in
        "") ;;
        "oru-ws "*) if [ -z "$w" ]; then w=${line#oru-ws }; else bad=1; fi ;;
        "oru-own "*) if [ -z "$o" ]; then o=${line#oru-own }; else bad=1; fi ;;
        "oru-id "*)
          line=${line#oru-id }
          if [[ "$line" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
            ids="$ids$line"$'\n'; ni=$((ni + 1))
          else
            bad=1
          fi ;;
        *) bad=1 ;;
      esac
    done < <(printf '%s\n' "$out")
    out=""; line=""
    if [ "$rc" = 0 ] && [ "$bad" = 0 ] && [[ "$w" =~ ^[0-9]{1,9}$ ]] && [[ "$o" =~ ^[0-9]{1,9}$ ]]; then
      ws=$w; own=$o
      # The token list only from a read that ended well and asked for it.
      if [ "$asked" = 1 ]; then ntok=$ni; fi
    fi
    [ "$ntok" != unknown ] || { ids=""; ni=0; }
  fi
  h=""
  # (c) the journal, read once: the box-wide count, and per token what the
  # journal can attribute (d).
  rc=0; jr=$(oru_journal "${ids%$'\n'}") || rc=$?
  ids=""
  if [ "$rc" = 0 ]; then
    line=${jr%%$'\n'*}
    if [[ "$line" =~ ^box\ ([0-9]{1,9})\ ([0-9]{1,9})$ ]]; then
      box=${BASH_REMATCH[1]}; att=${BASH_REMATCH[2]}
      while IFS= read -r line; do
        [[ "$line" =~ ^tok\ ([0-9]{1,9})$ ]] || continue
        toks="$toks${BASH_REMATCH[1]}"$'\n'
      done < <(printf '%s\n' "$jr" | tail -n +2)
    fi
  fi
  jr=""
  # (e) the journal's oldest entry, any unit: the first --list-boots row's
  # first YYYY-MM-DD field, by shape (a row also carries a 32-hex boot id).
  oldest=$(journalctl --list-boots --no-pager 2>/dev/null \
    | awk '$1 ~ /^-?[0-9]+$/ && !done {
             done = 1
             for (i = 2; i <= NF; i++) if ($i ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) { print $i; break }
           }') || oldest=unknown
  [[ "$oldest" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || oldest=unknown
  printf 'oru-ws=%s\noru-own=%s\noru-box=%s\noru-oldest=%s\noru-ntok=%s\n' "$ws" "$own" "$box" "$oldest" "$ntok"
  if [ "$ntok" != unknown ]; then
    local k=0
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      k=$((k + 1))
      [ "$k" -le "$ntok" ] || break
      if [ "$box" = 0 ]; then
        echo "oru-tok=0"                 # no operator request at all: none is this token's
      elif [ "$box" != unknown ] && [ "$att" = "$box" ]; then
        echo "oru-tok=$t"                # every request names its token
      else
        echo "oru-tok=unknown"           # an unattributed request may be any token's
      fi
    done < <(printf '%s' "$toks")
    # A journal that could not be read leaves no tok lines: unknown each.
    while [ "$k" -lt "$ntok" ]; do k=$((k + 1)); echo "oru-tok=unknown"; done
  fi
  echo "oru-end"
}
# What one box receives on stdin after the hash line: the route list, the
# functions and the call.
oru_payload() {
  echo "set -uo pipefail"
  declare -p ROUTES
  declare -f oru_unit_pid oru_env oru_ro_sql oru_journal oru_box
  echo "oru_box"
}
# oru_parse FILE — the box answer, exactly: oru-ws, oru-own, oru-box,
# oru-oldest, oru-ntok, then ntok oru-tok lines, then oru-end. Prints the five
# fields on one line and each token count on its own line; anything else is
# `bad`, and the box prints unknown everywhere.
oru_parse() {
  local l nl=0 ws="" own="" box="" old="" nt="" toks="" nk=0 e=""
  while IFS= read -r l; do
    nl=$((nl + 1))
    case "$nl" in
      1) [[ "$l" =~ ^oru-ws=([0-9]{1,9}|unknown)$ ]] && ws=${BASH_REMATCH[1]} ;;
      2) [[ "$l" =~ ^oru-own=([0-9]{1,9}|unknown)$ ]] && own=${BASH_REMATCH[1]} ;;
      3) [[ "$l" =~ ^oru-box=([0-9]{1,9}|unknown)$ ]] && box=${BASH_REMATCH[1]} ;;
      4) [[ "$l" =~ ^oru-oldest=([0-9]{4}-[0-9]{2}-[0-9]{2}|unknown)$ ]] && old=${BASH_REMATCH[1]} ;;
      5) [[ "$l" =~ ^oru-ntok=([0-9]{1,2}|unknown)$ ]] && nt=${BASH_REMATCH[1]} ;;
      *)
        if [ -z "$e" ] && [[ "$l" =~ ^oru-tok=([0-9]{1,9}|unknown)$ ]]; then
          nk=$((nk + 1)); toks="$toks${BASH_REMATCH[1]}"$'\n'
        elif [ -z "$e" ] && [ "$l" = oru-end ]; then
          e=1
        else
          e=bad
        fi ;;
    esac
  done < "$1"
  if [ -n "$ws" ] && [ -n "$own" ] && [ -n "$box" ] && [ -n "$old" ] && [ -n "$nt" ] && [ "$e" = 1 ] \
     && { { [ "$nt" = unknown ] && [ "$nk" = 0 ]; } || [ "$nt" = "$nk" ]; }; then
    echo "$ws $own $box $old $nt"
    printf '%s' "$toks"
  else
    echo bad
  fi
}
# oru_rpc CONTAINER CODE — the rpc's one answer line into stdout, or RPC-FAILED.
oru_rpc() {
  local out
  out=$(timeout 60 docker exec "$1" bin/barkpark_cloud rpc "$2" 2>/dev/null) || { echo RPC-FAILED; return; }
  printf '%s\n' "$out"
}

case "$0" in
  fleet-operator-route-usage) ;;
  *) echo "cp-ops-fleet-route-usage.remote.sh: unknown role"; exit 2 ;;
esac

# ── the CP side ───────────────────────────────────────────────────────────────
KEY="${CP_OPS_ORU_ROOT:-}/root/.ssh/barkpark_indx"
KNOWN="${CP_OPS_ORU_ROOT:-}/root/.ssh/known_hosts"
PER_BOX=240
cd /tmp 2>/dev/null || cd /
T=$(mktemp -d) || { echo "fleet-operator-route-usage: NO-TEMP-DIR"; exit 1; }
trap 'rm -rf "$T"' EXIT
fail() { echo "fleet-operator-route-usage: $1"; exit 1; }
[ -f "$KEY" ] || fail "WARM-POOL-KEY-MISSING (the CP has no barkpark_indx)"
# No pipe into head (SIGPIPE under pipefail): docker writes a FILE, head reads it.
docker ps -q --filter ancestor=cloud-control_plane:latest > "$T/cid" 2>/dev/null
c=$(head -1 "$T/cid")
[[ "$c" =~ ^[0-9a-f]{12,64}$ ]] || fail "NO-CONTROL-PLANE-CONTAINER"

nb=0; nbu=0; ntk=0; ntu=0; sbox=0; sbu=0; rc=0
while IFS= read -r id; do
  [[ "$id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || continue
  nb=$((nb + 1))
  ws=unknown own=unknown box=unknown old=unknown nt=unknown toks=""
  # The host: one line, `cp-ops-host <host>` or a fixed word. Into a variable,
  # never printed.
  host=$(oru_rpc "$c" "
    bp = BarkparkCloud.Registry.get_barkpark(~s($id))
    answer =
      cond do
        is_nil(bp) -> ~s(NO-BARKPARK-ROW)
        bp.mode == ~s(self_hosted) -> ~s(SELF-HOSTED)
        is_binary(bp.host) and bp.host != ~s() -> ~s(cp-ops-host ) <> bp.host
        true -> ~s(NO-HOST)
      end
    IO.puts(answer)
    :ok
  ")
  if [[ "$host" =~ ^cp-ops-host\ ([A-Za-z0-9][A-Za-z0-9.:_-]{0,252})$ ]]; then
    host=${BASH_REMATCH[1]}
    # Cloud's token for the row, as its sha256 only (the token never leaves
    # the BEAM); anything but 64 lowercase hex is sent as an empty line.
    h=$(oru_rpc "$c" "
      bp = BarkparkCloud.Registry.get_barkpark(~s($id))
      answer =
        case bp && BarkparkCloud.Registry.reveal_admin_token(bp) do
          {:ok, t} when is_binary(t) and t != ~s() -> Base.encode16(:crypto.hash(:sha256, t), case: :lower)
          _ -> ~s(NO-HASH)
        end
      IO.puts(answer)
      :ok
    ")
    [[ "$h" =~ ^[0-9a-f]{64}$ ]] || h=""
    # shellcheck disable=SC2016 # the remote command expands on the box, not here
    { printf '%s\n' "$h"; oru_payload; } | timeout -k 5 "$PER_BOX" ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 \
      -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no \
      -o LogLevel=ERROR "root@$host" 'bash -c '\''IFS= read -r H || H=""; eval "$(cat)"'\'' oru-box' > "$T/answer" 2>/dev/null
    h=""
    oru_parse "$T/answer" > "$T/parsed"
    rm -f "$T/answer"
    if [ "$(head -n 1 "$T/parsed")" != bad ]; then
      read -r ws own box old nt < "$T/parsed"
      toks=$(tail -n +2 "$T/parsed")
    fi
  fi
  host=""
  echo "instance=$id workspaces=$ws owner_users=$own operator_route_requests_14d_box=$box tokens=$nt journal_oldest=$old"
  k=0
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    k=$((k + 1))
    echo "token=t$k operator_requests_14d=$t"
    [ "$t" != unknown ] || ntu=$((ntu + 1))
  done <<< "$toks"
  if [ "$ws" = unknown ] || [ "$own" = unknown ] || [ "$box" = unknown ] || [ "$nt" = unknown ]; then
    nbu=$((nbu + 1)); rc=1
  fi
  [ "$nt" = unknown ] || ntk=$((ntk + nt))
  if [ "$box" = unknown ]; then sbu=$((sbu + 1)); else sbox=$((sbox + box)); fi
done <<< "$ORU_INSTANCES"
echo "boxes=$nb boxes_unknown=$nbu tokens=$ntk token_counts_unknown=$ntu box_operator_requests=$sbox box_operator_unknown=$sbu"
exit "$rc"
