#!/usr/bin/env bash
# cp-ops.test.sh — scripts/cp-ops.sh against .github/workflows/cp-ops.yml.
#
# Usage: bash scripts/cp-ops.test.sh            run every clause
#        bash scripts/cp-ops.test.sh --regen    rewrite the golden from the
#                                               CURRENT script (an arm edit)
#
# task-2ea65cb8f1c71a2a. Before this file, deleting a cp-ops arm (menu option +
# case branch) reddened nothing. Four clauses:
#
#   A  PARITY, BOTH WAYS. The workflow_dispatch choice list and the script's
#      top-level case arms are the same set. An option with no arm dispatches
#      into `unknown operation`; an arm with no option is dead code nobody can
#      reach. Either half alone is a red that NAMES the operation.
#   B  CONTROLS FOR A. A copy of the workflow with one option deleted, and a
#      copy of the script with one arm deleted, must each red clause A — so a
#      parser that returns the empty set on both sides cannot pass as "equal".
#   C  GOLDEN. Every case below runs the real script with a stub `ssh` first on
#      PATH (and CP_OPS_DRY_RUN=1, so no key is written). The stub prints its
#      argv and says what arrived on stdin; the run's output + exit code must
#      equal scripts/fixtures/cp-ops/golden.txt, which was captured from the
#      ORIGINAL workflow `run:` block (origin/main 6d6804020) before the arms
#      moved. That is the byte-for-byte proof: same validation verdicts, same
#      ssh argv, same quoting, same runner-side vs remote-side expansion. One
#      deliberate delta since: a `lineref-ok` hatch appended to one COMMENT line
#      inside box-migrate's remote body (scripts/new-lineref-check.sh reads it
#      as a new comment citation) — a remote `#` comment, no behaviour.
#      Every choice option must also be exercised by at least one case.
#   D  guerrilla-operator-inventory (gh-36444): its ROUTES == the router's
#      operator routes; its remote body on a fixture box; the secret guard.
#   E  guerrilla-disable-bundle-import / guerrilla-restore-bundle-import
#      (gh-36444, STANDBY): their remote body on a fixture box — the key from
#      runtime.exs, backups, only the key's lines rewritten, already-off,
#      restore, refusals — and the same secret guard.
#
# Hermetic: no network, no ssh, no secrets; mktemp only. Exit 0 = all green.
# shellcheck disable=SC2016 # literal $(…) inputs and a literal "$OP" pattern are the point
# Interpreter guard (scripts/posix-vacuous-green-census.sh pins it above the
# first process substitution): under `sh` the `<(…)` below cannot parse, and
# everything above it would already have run.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops.test.sh: needs bash (this script uses process substitution); run: bash scripts/cp-ops.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*)
    echo "cp-ops.test.sh: bash is in POSIX mode (invoked as \`sh\`?), which cannot parse this script's process substitution; run: bash scripts/cp-ops.test.sh" >&2
    exit 2
    ;;
esac
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
WORKFLOW="${CP_OPS_WORKFLOW:-.github/workflows/cp-ops.yml}"
SCRIPT="${CP_OPS_SCRIPT:-scripts/cp-ops.sh}"
RUNNER="${CP_OPS_RUNNER:-$SCRIPT}"
GOLDEN="scripts/fixtures/cp-ops/golden.txt"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILS=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); }

# ── parsers ─────────────────────────────────────────────────────────────────
# The choice list: the `- item` lines directly under the ONE `options:` key.
choice_list() {
  local n
  n=$(grep -c '^ *options: *$' "$1" || true)
  [ "$n" = 1 ] || { echo "PARSE-ERROR: $1 has $n options: keys, want 1" >&2; return 1; }
  awk '/^ *options: *$/ {f=1; next}
       f && /^ *- / {sub(/^ *- */, ""); sub(/ *$/, ""); print; next}
       f {exit}' "$1" | sort
}
# The script's arms: labels at the top-level case's indent (two spaces). The
# nested `case "$UNIT"` in box-logs sits deeper and is not an operation; `*)`
# is the unknown-operation arm.
script_arms() {
  grep -E '^  [a-z][a-z0-9-]*\)$' "$1" | sed -E 's/^  ([a-z0-9-]+)\)$/\1/' | sort
}

# parity WORKFLOW SCRIPT — prints one line per mismatch, returns 1 on any.
parity() {
  local list arms rc=0 op
  list=$(choice_list "$1") || return 1
  arms=$(script_arms "$2")
  [ -n "$list" ] || { echo "EMPTY choice list in $1"; return 1; }
  [ -n "$arms" ] || { echo "EMPTY arm set in $2"; return 1; }
  for op in $(comm -23 <(printf '%s\n' "$list") <(printf '%s\n' "$arms")); do
    echo "in the choice list, NOT in the script: $op"; rc=1
  done
  for op in $(comm -13 <(printf '%s\n' "$list") <(printf '%s\n' "$arms")); do
    echo "in the script, NOT in the choice list: $op"; rc=1
  done
  return "$rc"
}

# ── the golden cases ────────────────────────────────────────────────────────
STUB="$WORK/bin"
mkdir -p "$STUB"
cat > "$STUB/ssh" <<'STUBEOF'
#!/usr/bin/env bash
# Stub ssh: print argv verbatim, then what arrived on stdin. Never connects.
printf '>>> ssh argc=%d\n' "$#"
i=0
for a in "$@"; do printf -- '--- argv[%d]\n%s\n' "$i" "$a"; i=$((i + 1)); done
in=$(mktemp); cat > "$in"
known=""
for f in deploy/site-runtime-install.sh scripts/cp-ops-operator-inventory.remote.sh scripts/cp-ops-bundle-import.remote.sh; do
  if [ -s "$in" ] && cmp -s "$in" "$f"; then known="$f"; break; fi
done
if [ -n "$known" ]; then
  echo "--- stdin: $known (byte-identical)"
else
  printf -- '--- stdin: %d bytes\n' "$(wc -c < "$in" | tr -d ' ')"
fi
rm -f "$in"
# clause D: CP_OPS_STUB_EMIT is printed as if the remote side had said it;
# CP_OPS_STUB_EMIT_ESC the same through printf %b, so a test can emit the
# bytes an env var cannot carry (a NUL, an ESC, a CR).
[ -z "${CP_OPS_STUB_EMIT:-}" ] || printf '%s\n' "$CP_OPS_STUB_EMIT"
[ -z "${CP_OPS_STUB_EMIT_ESC:-}" ] || printf '%b\n' "$CP_OPS_STUB_EMIT_ESC"
STUBEOF
chmod +x "$STUB/ssh"

UUID=0123abcd-4567-89ab-cdef-0123456789ab
# run_case NAME OP [VAR=value ...] — one golden record.
run_case() {
  local name="$1" op="$2" rc=0
  shift 2
  printf '=== case %s: op=%s' "$name" "$op"
  local kv; for kv in "$@"; do printf ' [%s]' "$kv"; done
  printf '\n'
  env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    OP="$op" "$@" bash "$RUNNER" "$op" < /dev/null 2>&1 || rc=$?
  printf '=== exit %d\n' "$rc"
}

all_cases() {
  run_case grant-forever/ok grant-forever TEAM="$UUID"
  run_case grant-forever/not-uuid grant-forever TEAM='x"); System.halt()'
  run_case cp-app-logs/tail cp-app-logs
  run_case cp-app-logs/needle cp-app-logs NEEDLE=req_ABC-123
  run_case cp-app-logs/bad-needle cp-app-logs "NEEDLE=a'b;c"
  run_case guerrilla-logs-grep/ok guerrilla-logs-grep NEEDLE=F1a2b3c4
  run_case guerrilla-logs-grep/empty guerrilla-logs-grep
  run_case guerrilla-db-probe/ok guerrilla-db-probe NEEDLE='$(ignored)'
  run_case guerrilla-operator-inventory/ok guerrilla-operator-inventory NEEDLE='$(ignored)' UNIT='x;id'
  run_case guerrilla-disable-bundle-import/ok guerrilla-disable-bundle-import NEEDLE='$(ignored)' UNIT='x;id' TEAM="$UUID"
  run_case guerrilla-restore-bundle-import/ok guerrilla-restore-bundle-import NEEDLE='$(ignored)' UNIT='x;id' TEAM="$UUID"
  run_case site-runtime-install/ok site-runtime-install BOX_IP=10.0.0.7
  run_case site-runtime-install/bad-ip site-runtime-install 'BOX_IP=10.0.0.7;id'
  run_case site-artifact-fetch/ok site-artifact-fetch BOX_IP=10.0.0.7 ARTIFACT_REPO=acme/site.web ARTIFACT_REF=feature/x-1
  run_case site-artifact-fetch/bad-repo site-artifact-fetch BOX_IP=10.0.0.7 'ARTIFACT_REPO=acme/site;id' ARTIFACT_REF=main
  run_case site-artifact-fetch/bad-ref site-artifact-fetch BOX_IP=10.0.0.7 ARTIFACT_REPO=acme/site 'ARTIFACT_REF=main$(id)'
  run_case box-logs/ok box-logs BOX_IP=10.0.0.7 UNIT=barkpark-runtime
  run_case box-logs/bad-unit box-logs BOX_IP=10.0.0.7 UNIT=sshd
  run_case box-file-tail/ok box-file-tail BOX_IP=10.0.0.7 FILE_PATH=/var/log/barkpark-builder/build-1.log
  run_case box-file-tail/escape box-file-tail BOX_IP=10.0.0.7 FILE_PATH=/var/log/barkpark-builder/../../etc/shadow
  run_case caddy-repair/ok caddy-repair BOX_IP=10.0.0.7
  run_case box-probe/ok box-probe BOX_IP=10.0.0.7
  run_case box-probe/bad-ip box-probe BOX_IP=box.example
  run_case box-prune/ok box-prune BOX_IP=10.0.0.7
  run_case box-unit-repair/list box-unit-repair BOX_IP=10.0.0.7
  run_case box-unit-repair/unit box-unit-repair BOX_IP=10.0.0.7 UNIT=barkpark-slot@b
  run_case box-unit-repair/bad-unit box-unit-repair BOX_IP=10.0.0.7 'UNIT=caddy;id'
  run_case box-migrate/ok box-migrate BOX_IP=10.0.0.7
  run_case unknown-op nope
}

if [ "${1:-}" = --regen ]; then
  mkdir -p "$(dirname "$GOLDEN")"
  all_cases > "$GOLDEN"
  echo "wrote $GOLDEN ($(grep -c '^=== case ' "$GOLDEN") cases, $(wc -c < "$GOLDEN" | tr -d ' ') bytes)"
  exit 0
fi
[ $# -eq 0 ] || { echo "usage: $0 [--regen]" >&2; exit 2; }

# ── A: parity, both ways ────────────────────────────────────────────────────
if out=$(parity "$WORKFLOW" "$SCRIPT"); then
  pass "A  choice list == script arms ($(choice_list "$WORKFLOW" | wc -l | tr -d ' ') operations)"
else
  fail "A  choice list != script arms:"; printf '        %s\n' "$out"
fi
if grep -Eq '^ +run: bash scripts/cp-ops\.sh "\$OP"$' "$WORKFLOW"; then
  pass 'A  the workflow step runs `bash scripts/cp-ops.sh "$OP"`'
else
  fail "A  $WORKFLOW does not run bash scripts/cp-ops.sh \"\$OP\""
fi

# ── B: controls — each half alone must red A, naming the operation ─────────
victim=$(script_arms "$SCRIPT" | tail -1)
grep -v -E "^ +- ${victim}\$" "$WORKFLOW" > "$WORK/wf-minus.yml"
if out=$(parity "$WORK/wf-minus.yml" "$SCRIPT"); then
  fail "B  option '$victim' deleted from the choice list, parity still GREEN"
elif grep -qx "in the script, NOT in the choice list: $victim" <<< "$out"; then
  pass "B  option '$victim' deleted from the choice list -> red: in the script, NOT in the choice list: $victim"
else
  fail "B  option deleted, red for the wrong reason: $out"
fi
grep -v -E "^  ${victim}\)\$" "$SCRIPT" > "$WORK/script-minus.sh"
if out=$(parity "$WORKFLOW" "$WORK/script-minus.sh"); then
  fail "B  arm '$victim' deleted from the script, parity still GREEN"
elif grep -qx "in the choice list, NOT in the script: $victim" <<< "$out"; then
  pass "B  arm '$victim' deleted from the script -> red: in the choice list, NOT in the script: $victim"
else
  fail "B  arm deleted, red for the wrong reason: $out"
fi

# ── C: golden — every arm's emitted ssh argv/stdin + verdict ────────────────
all_cases > "$WORK/actual.txt"
if [ ! -f "$GOLDEN" ]; then
  fail "C  golden missing: $GOLDEN"
elif cmp -s "$GOLDEN" "$WORK/actual.txt"; then
  pass "C  $(grep -c '^=== case ' "$GOLDEN") cases byte-identical to $GOLDEN"
else
  fail "C  output differs from $GOLDEN (an arm changed; if intended: --regen and review the diff)"
  diff -u "$GOLDEN" "$WORK/actual.txt" > "$WORK/golden.diff" || true
  head -60 "$WORK/golden.diff"
fi
# Each option is exercised by a case that reaches ssh.
for op in $(choice_list "$WORKFLOW"); do
  if awk -v op="$op" '$0 ~ "^=== case .*: op=" op "( |$)" {c=1; next}
                      c && /^>>> ssh / {hit=1}
                      /^=== exit / {c=0}
                      END {exit !hit}' "$WORK/actual.txt"; then
    :
  else
    fail "C  option '$op' has no golden case that reaches ssh"
  fi
done
[ "$FAILS" -gt 0 ] || pass "C  every choice option has a case that reaches ssh"

# ── D: guerrilla-operator-inventory (gh-36444) ──────────────────────────────
# D1 ROUTE CENSUS. The remote script's ROUTES rows == every route in a router
#    scope piped through :require_platform_operator, both ways, plus a control.
# D2 SELFTEST. The remote body runs against a fixture tree (CP_OPS_INV_ROOT)
#    with stub journalctl/systemctl/sudo/psql: the four sections come out
#    exactly, every SQL batch is BEGIN READ ONLY … COMMIT with no write verb
#    under default_transaction_read_only=on, and no fixture secret, hash, URL,
#    concrete path, non-system label or forged status reaches the output.
#    The psql stub holds a TOKEN TABLE and answers like real `psql -A`: a
#    column the SQL selects raw prints raw, newlines and control bytes
#    included; only the shapes the SQL itself imposes (the label allow-list
#    CASE, the kind regex) are applied.
# D3 SECRET GUARD. The real arm, with the ssh stub emitting a token-shaped
#    line, withholds the output and exits 1; a clean UUID line passes; a NUL
#    (grep's "binary file" case), any other control byte, or a grep that
#    cannot scan (exit 2) withholds too.
# D4 HOSTILE TOKEN TABLE. A label carrying newlines/ESC cannot forge a report
#    line (and a control run with the label selected raw DOES forge, so the
#    stub is proven to reproduce -A); two 'barkpark cloud admin' tokens print
#    AMBIGUOUS with kind/has_owner_user; a non-system label prints as
#    <other, N chars> and never as text; .slots/<slot>.env feeds next boot.
INV_REMOTE="${CP_OPS_INV_REMOTE:-scripts/cp-ops-operator-inventory.remote.sh}"
ROUTER="${CP_OPS_ROUTER:-api/lib/barkpark_web/router.ex}"
router_operator_routes() {
  awk '
    /^  scope "/ { sc = $0; sub(/^  scope "/, "", sc); sub(/".*/, "", sc); blk = 1; op = 0; n = 0; next }
    blk && /pipe_through\(\[.*:require_platform_operator\]\)/ { op = 1; next }
    blk && /^  end/ { if (op) for (i = 1; i <= n; i++) print r[i]; blk = 0; next }
    blk && /^ +scope / { n++; r[n] = "UNPARSED nested scope: " $0; next }
    blk && /^    (get|post|put|patch|delete)\("/ {
      l = $0; sub(/^ +/, "", l); m = l; sub(/\(.*/, "", m)
      p = l; sub(/^[a-z]+\("/, "", p); sub(/".*/, "", p)
      n++; r[n] = toupper(m) " " (p == "/" ? sc : sc p); next
    }
    blk && /^ +(get|post|put|patch|delete)\(/ { n++; r[n] = "UNPARSED route: " $0 }
  ' "$1" | sort
}
script_routes() {
  sed -n "/^ROUTES='/,/'\$/p" "$1" | sed "s/^ROUTES='//; s/'\$//" | sort
}
route_parity() {
  local a b
  a=$(router_operator_routes "$1"); b=$(script_routes "$2")
  if [ -z "$a" ] || [ -z "$b" ]; then
    echo "EMPTY route set (router: $(wc -l <<< "$a"), script: $(wc -l <<< "$b"))"; return 1
  fi
  [ "$a" = "$b" ] && return 0
  comm -23 <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sed 's/^/operator route NOT in the inventory: /'
  comm -13 <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sed 's/^/inventory row NOT an operator route: /'
  return 1
}
if out=$(route_parity "$ROUTER" "$INV_REMOTE"); then
  pass "D1 inventory ROUTES == the router's :require_platform_operator routes ($(script_routes "$INV_REMOTE" | wc -l | tr -d ' '))"
else
  fail "D1 inventory ROUTES drifted from the router:"; printf '        %s\n' "$out"
fi
grep -v -x 'POST /api/playground' "$INV_REMOTE" > "$WORK/inv-minus.sh"
if out=$(route_parity "$ROUTER" "$WORK/inv-minus.sh"); then
  fail "D1 control: a ROUTES row deleted, census still GREEN"
elif grep -qx 'operator route NOT in the inventory: POST /api/playground' <<< "$out"; then
  pass "D1 control: a ROUTES row deleted -> red, naming POST /api/playground"
else
  fail "D1 control: red for the wrong reason: $out"
fi

# D2 — fixture box.
FX="$WORK/inv"
mkdir -p "$FX/bin" "$FX/root/proc/4242" "$FX/root/opt/barkpark" "$FX/root/etc/barkpark"
HEALTH_RAW=bpk_fixtureHealthToken0123456789abcdefXYZ
printf '%s\n' "$HEALTH_RAW" > "$FX/root/etc/barkpark/agent.health.token"
HEALTH_HASH=$(printf '%s' "$HEALTH_RAW" | sha256sum); HEALTH_HASH=${HEALTH_HASH%% *}
printf 'DATABASE_URL=postgres://bp:fixturepw@localhost/barkpark_prod?ssl=false\0BARKPARK_ALLOW_BUNDLE_IMPORT=true\0SECRET_KEY_BASE=fixtureskb\0' \
  > "$FX/root/proc/4242/environ"
printf 'beam.smp\n' > "$FX/root/proc/4242/comm"
printf '%s\n' 'DATABASE_URL=postgres://bp:fixturepw@localhost/barkpark_prod' \
  'BARKPARK_ALLOW_BUNDLE_IMPORT=1' '# BARKPARK_ALLOW_BUNDLE_IMPORT=on' \
  'export BARKPARK_ALLOW_BUNDLE_IMPORT="0"  # off again' > "$FX/root/opt/barkpark/.env"
mkdir -p "$FX/root/opt/barkpark/.slots"
printf '%s\n' 'BARKPARK_PORT_OVERRIDE=4001' 'BARKPARK_ALLOW_BUNDLE_IMPORT=on' > "$FX/root/opt/barkpark/.slots/blue.env"
# The token table the psql stub answers from, one row per line, TAB-separated:
# id, label (printf %b escapes), kind, has_owner_user, last_used_at, admin?,
# revoked?. INV_TOKENS names the table a run uses.
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  11111111-1111-1111-1111-111111111111 'barkpark cloud admin' api false '2026-12-09 10:00:00+00' 1 0 \
  22222222-2222-2222-2222-222222222222 'ops laptop' api true never 1 0 \
  77777777-7777-7777-7777-777777777777 'old cloud admin' api false never 1 1 \
  88888888-8888-8888-8888-888888888888 'reader' api true never 0 0 \
  > "$FX/tokens.tsv"
cat > "$FX/journal.txt" <<'JEOF'
2026-11-26T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=AAA1 [info] GET /v1/secrets/STRIPE_FIXTURE_KEY
2026-11-26T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.003 request_id=AAA1 [info] Sent 200 in 3ms
2026-11-27T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=BBB2 workspace_slug=fixtureacme [info] POST /api/workspaces/fixtureacme/import
2026-11-27T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.001 request_id=BBB2 workspace_slug=fixtureacme [info] Sent 403 in 1ms
2026-11-28T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=CCC3 [info] GET /v1/secrets/
2026-11-28T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.001 request_id=CCC3 [info] Sent 200 in 1ms
2026-11-28T10:00:01+0000 guerrilla start.sh[11]: 10:00:01.000 request_id=DDD4 [info] GET /v1/documents/x
2026-11-28T10:00:01+0000 guerrilla start.sh[11]: 10:00:01.001 request_id=DDD4 [info] Sent 200 in 1ms
2026-11-29T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=EEE5 [info] GET /v1/secrets/OTHER_FIXTURE
2026-11-29T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.001 request_id=EEE5 [info] Sent 200 in 1ms
2026-11-30T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=FFF6 [info] DELETE /v1/admin/write-admission/hold/writes
2026-12-01T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=GGG7 [info] HEAD /v1/plugins
2026-12-01T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.001 request_id=GGG7 [info] Sent 200 in 1ms
2026-12-02T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=HHH8 [info] GET /v1/instance/metrics
2026-12-02T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.001 request_id=HHH8 [info] Sent 2000FORGED in 1ms
2026-12-02T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.002 request_id=HHH8 [info] Sent 204 in 2ms
2026-12-03T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.000 request_id=III9 [info] GET /v1/instance/site-deploy
2026-12-03T10:00:00+0000 guerrilla start.sh[11]: 10:00:00.001 request_id=III9 [info] Sent bpk_ForgedStatusToken0123 in 1ms
JEOF
cat > "$FX/bin/journalctl" <<'SEOF'
#!/usr/bin/env bash
case " $* " in
  *" --list-boots "*)
    echo 'IDX BOOT ID                          FIRST ENTRY                 LAST ENTRY'
    echo ' -1 0123456789abcdef0123456789abcdef Mon 2026-11-02 08:00:00 UTC Thu 2026-11-19 09:00:00 UTC'
    echo '  0 fedcba9876543210fedcba9876543210 Thu 2026-11-19 09:01:00 UTC Thu 2026-12-10 12:00:00 UTC' ;;
  *" -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since 14 days ago -o short-iso -q --no-pager ") cat "$INV_FX/journal.txt" ;;
  *) echo "STUB-JOURNALCTL-UNEXPECTED: $*"; exit 9 ;;
esac
SEOF
cat > "$FX/bin/systemctl" <<'SEOF'
#!/usr/bin/env bash
case "$*" in
  "is-active barkpark-slot@blue") echo active ;;
  "show -p MainPID --value barkpark-slot@blue") echo 4242 ;;
  is-active*) echo inactive; exit 3 ;;
  show*) echo 0 ;;
  *) echo "STUB-SYSTEMCTL-UNEXPECTED: $*"; exit 9 ;;
esac
SEOF
cat > "$FX/bin/sudo" <<'SEOF'
#!/usr/bin/env bash
[ "$1 $2" = "-u postgres" ] || { echo "STUB-SUDO-UNEXPECTED: $*"; exit 9; }
shift 2; exec "$@"
SEOF
cat > "$FX/bin/psql" <<'SEOF'
#!/usr/bin/env bash
sql=$(cat); printf '%s\n----\n' "$sql" >> "$INV_FX/sql.log"
case "$PGOPTIONS" in *default_transaction_read_only=on*) ;; *) echo STUB-PSQL-NOT-READ-ONLY-SESSION; exit 3 ;; esac
case " $* " in *" -d barkpark_prod "*) ;; *) echo "STUB-PSQL-WRONG-DB: $*"; exit 3 ;; esac
first=${sql%%$'\n'*}; last=${sql##*$'\n'}
[ "$first" = "BEGIN READ ONLY;" ] && [ "$last" = "COMMIT;" ] || { echo STUB-PSQL-NOT-READ-ONLY-TXN; exit 3; }
if grep -Eiq '\b(insert|update|delete|alter|drop|create|truncate|grant|revoke|copy|call|do)\b' <<< "$sql"; then
  echo STUB-PSQL-WRITE-VERB; exit 3
fi
# Rows: the token table at $INV_TOKENS, answered as real `psql -A -t -F ' | '`
# would: a column selected RAW prints raw — a label's newline starts a new
# output line — and only a shape the SQL itself spells out is applied.
rows() { # rows FILTER — admin | cloud: the matching, non-revoked rows
  local id lab kind own last adm rev
  while IFS=$'\t' read -r id lab kind own last adm rev; do
    lab=$(printf '%b' "$lab"); kind=$(printf '%b' "$kind")
    [ "$rev" = 0 ] || continue
    case "$1" in
      admin) [ "$adm" = 1 ] || continue ;;
      cloud) [ "$lab" = "barkpark cloud admin" ] || continue ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$(printf '%s' "$lab" | od -An -tx1 | tr -d ' \n')" \
      "$(printf '%s' "$kind" | od -An -tx1 | tr -d ' \n')" "$own" "$last"
  done < "$INV_TOKENS"
}
unhex() { printf '%s' "$1" | sed 's/../\\x&/g' | { read -r e; printf '%b' "$e"; }; }
label_col() { # the label column as the SQL spells it
  local lab="$1" allow
  case "$sql" in
    *"WHEN label IN ("*)
      allow=${sql#*WHEN label IN (}; allow=${allow%%) THEN*}
      case ", $allow," in
        *", '$lab',"*) printf 'label=%s' "$lab" ;;
        *) printf 'label=<other, %d chars>' "${#lab}" ;;
      esac ;;
    *"coalesce(label, '-')"*) printf '%s' "${lab:--}" ;;
    *) echo STUB-PSQL-LABEL-COLUMN-UNKNOWN; exit 9 ;;
  esac
}
kind_col() {
  case "$sql" in
    *"CASE WHEN kind ~ '^[a-z_]{1,16}\$' THEN kind ELSE '?' END"*)
      if [[ "$1" =~ ^[a-z_]{1,16}$ ]]; then printf '%s' "$1"; else printf '?'; fi ;;
    *) printf '%s' "$1" ;;
  esac
}
case "$sql" in
  *token_hash*)
    case "$sql" in *"'$INV_HASH'"*) echo '11111111-1111-1111-1111-111111111111 | f' ;; esac ;;
  *"WHERE label = 'barkpark cloud admin'"*)
    rows cloud | while IFS=$'\t' read -r id lab kind own last; do
      kind=$(unhex "$kind")
      case "$sql" in
        *"'kind=' ||"*) printf '%s | kind=%s | has_owner_user=%s\n' "$id" "$(kind_col "$kind")" "$own" ;;
        *) printf '%s\n' "$id" ;;
      esac
    done ;;
  *"ANY(permissions)"*)
    rows admin | while IFS=$'\t' read -r id lab kind own last; do
      lab=$(unhex "$lab"); kind=$(unhex "$kind")
      printf '%s | %s | %s | %s | %s\n' "$id" "$(label_col "$lab")" "$(kind_col "$kind")" "$own" "$last"
    done ;;
  *) echo STUB-PSQL-UNEXPECTED; exit 9 ;;
esac
SEOF
chmod +x "$FX/bin/"*
# inv_run TOKENS ROOTDIR [REMOTE] — the remote body on the fixture box.
inv_run() {
  (cd "$WORK" && env -i PATH="$FX/bin:$PATH" HOME="$WORK" LC_ALL=C \
    INV_FX="$FX" INV_HASH="$HEALTH_HASH" INV_TOKENS="$1" CP_OPS_INV_ROOT="$2" \
    bash -c "$(cat "${3:-$ROOT/$INV_REMOTE}")" guerrilla-operator-inventory 2>&1)
}
inv_rc=0
inv_out=$(inv_run "$FX/tokens.tsv" "$FX/root") || inv_rc=$?
cat > "$WORK/inv-want.txt" <<'WEOF'
== 1. operator-route calls, last 14 days (units: barkpark-slot@blue barkpark-slot@green barkpark) ==
-- journal retention: oldest retained entry on this box, any unit --
journal_oldest_entry=Mon 2026-11-02 08:00:00 UTC
-- METHOD TEMPLATE status=CODE count=N (status=none: request logged, no Sent line in the window) --
window_oldest_unit_entry=2026-11-26T10:00:00+0000
POST /api/playground status=- count=0
POST /api/workspaces/:workspace_slug/import status=403 count=1
POST /v1/admin/media/sha1-backfill status=- count=0
POST /v1/admin/orgs status=- count=0
PUT /v1/admin/orgs/:org_slug/auth-methods status=- count=0
POST /v1/admin/orgs/:org_slug/domains status=- count=0
POST /v1/admin/orgs/:org_slug/domains/:domain/verify status=- count=0
DELETE /v1/admin/orgs/:org_slug/oidc status=- count=0
PATCH /v1/admin/orgs/:org_slug/oidc status=- count=0
POST /v1/admin/orgs/:org_slug/oidc status=- count=0
PUT /v1/admin/orgs/:org_slug/oidc/client-secret status=- count=0
PUT /v1/admin/orgs/:org_slug/workspaces/:workspace_slug status=- count=0
POST /v1/admin/rollback status=- count=0
GET /v1/admin/self-update status=- count=0
POST /v1/admin/self-update status=- count=0
GET /v1/admin/site-deploy status=- count=0
POST /v1/admin/site-deploy status=- count=0
POST /v1/admin/tokens/:id/seats/restore status=- count=0
POST /v1/admin/workspaces/:slug/reinstate status=- count=0
GET /v1/admin/write-admission status=- count=0
POST /v1/admin/write-admission/hold status=- count=0
DELETE /v1/admin/write-admission/hold/:capability status=none count=1
GET /v1/admin/write-admission/hold/:capability status=- count=0
POST /v1/admin/write-admission/recover status=- count=0
GET /v1/instance/metrics status=204 count=1
GET /v1/instance/site-deploy status=none count=1
GET /v1/plugins status=200 count=1
DELETE /v1/plugins/settings/:plugin_name status=- count=0
GET /v1/plugins/settings/:plugin_name status=- count=0
PUT /v1/plugins/settings/:plugin_name status=- count=0
GET /v1/secrets status=200 count=1
DELETE /v1/secrets/:name status=- count=0
GET /v1/secrets/:name status=200 count=2
PUT /v1/secrets/:name status=- count=0
GET /v1/secrets/:name/audit status=- count=0
POST /v1/status/incidents status=- count=0
POST /v1/status/incidents/:id/resolve status=- count=0
== database: barkpark_prod (from running barkpark-slot@blue DATABASE_URL), session read-only ==
== 2. non-revoked admin-tier api_tokens: id | label | kind | has_owner_user | last_used_at ==
11111111-1111-1111-1111-111111111111 | label=barkpark cloud admin | api | false | 2026-12-09 10:00:00+00
22222222-2222-2222-2222-222222222222 | label=<other, 10 chars> | api | true | never
== 3. Cloud's held admin token and the agent health token ==
cloud_admin_token_id=11111111-1111-1111-1111-111111111111 kind=api has_owner_user=false
agent_health_token_id=11111111-1111-1111-1111-111111111111
agent_health_token_same_as_cloud_admin=yes
== 4. allow_bundle_import (runtime.exs: BARKPARK_ALLOW_BUNDLE_IMPORT in 1|true|yes|on, else false) ==
allow_bundle_import[running barkpark-slot@blue]=true (pid comm=beam.smp)
allow_bundle_import[next boot, slot blue]=false (from .env, sourced over .slots/blue.env)
allow_bundle_import[next boot, slot green]=false (from .env; no .slots/green.env)
allow_bundle_import[next boot, barkpark.service]=false (from .env)
guerrilla-operator-inventory complete
WEOF
if [ "$inv_rc" = 0 ] && [ "$inv_out" = "$(cat "$WORK/inv-want.txt")" ]; then
  pass "D2 remote body on a fixture box: the four sections, exactly"
else
  fail "D2 remote body on a fixture box: exit $inv_rc, output differs"
  diff -u "$WORK/inv-want.txt" <(printf '%s\n' "$inv_out") | head -40 || true
fi
leak=""
for s in "$HEALTH_RAW" "$HEALTH_HASH" fixturepw fixtureskb STRIPE_FIXTURE_KEY OTHER_FIXTURE fixtureacme AAA1 0123456789abcdef \
         'ops laptop' FORGED ForgedStatusToken; do
  case "$inv_out" in *"$s"*) leak="$leak $s" ;; esac
done
if [ -z "$leak" ]; then
  pass "D2 no token, hash, DB URL, environ secret, concrete path, request/boot id, non-system label or forged status in the output"
else
  fail "D2 output leaked:$leak"
fi
nsql=$(grep -c '^BEGIN READ ONLY;$' "$FX/sql.log" || true)
if [ "$nsql" = 3 ] && ! grep -q '^STUB-PSQL' <<< "$inv_out"; then
  pass "D2 3 SQL batches, each BEGIN READ ONLY … COMMIT, no write verb, read-only session"
else
  fail "D2 SQL batches: $nsql BEGIN READ ONLY (want 3), stub verdicts: $(grep '^STUB-' <<< "$inv_out" | tr '\n' ' ')"
fi

# D3 — the runner-side secret guard, through the real arm.
# arm_emit LINE [ESC-LINE] [EXTRA-PATH] — the real arm, the ssh stub emitting
# LINE verbatim and ESC-LINE through printf %b.
arm_emit() {
  env -i PATH="${3:+$3:}$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 \
    DEPLOY_SSH_KEY=dummy-key CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    CP_OPS_STUB_EMIT="$1" CP_OPS_STUB_EMIT_ESC="${2:-}" \
    bash "$RUNNER" guerrilla-operator-inventory < /dev/null 2>&1
}
for emit in 'label leak bpk_AbCdEfGh12345678' 'raw bpapp_Zz0123456789' \
            "hash $HEALTH_HASH" 'b64 QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVowMTIzNDU2Nzg5Ky8vKys=' \
            'url-safe Qk9HVVNfVE9LRU5fQk9EWV9GT1JfVEhFX0dVQVJE'; do
  rc=0; out=$(arm_emit "$emit") || rc=$?
  secret=${emit#* }
  if [ "$rc" = 1 ] && grep -q '^SECRET-GUARD: output withheld' <<< "$out" && [[ "$out" != *"$secret"* ]]; then
    pass "D3 guard withholds and fails on: ${emit%% *}"
  else
    fail "D3 guard let through (exit $rc): ${emit%% *}"
  fi
done
rc=0; out=$(arm_emit 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111') || rc=$?
if [ "$rc" = 0 ] && grep -qx 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111' <<< "$out"; then
  pass "D3 guard passes a token-id (UUID) line through"
else
  fail "D3 guard blocked a clean UUID line (exit $rc)"
fi
# A NUL makes the output "binary" to grep (GNU grep then says "binary file
# matches" on stderr and exits 0 with no line numbers); a NUL — or any other
# control byte — withholds on its own, token or no token.
for esc in 'clean line\0bpk_AbCdEfGh12345678 after a NUL' 'cloud_admin_token_id=none\0' \
           'ansi \033[2Jcleared' 'carriage\rreturn'; do
  rc=0; out=$(arm_emit '' "$esc") || rc=$?
  if [ "$rc" = 1 ] && grep -q '^SECRET-GUARD: output withheld — .*control character' <<< "$out" \
     && [[ "$out" != *AbCdEfGh12345678* ]] && [[ "$out" != *cleared* ]] && [[ "$out" != *return* ]]; then
    pass "D3 guard withholds on a control byte: $(printf '%s' "$esc" | cut -c1-24)"
  else
    fail "D3 guard let a control byte through (exit $rc): $(printf '%s' "$esc" | cut -c1-24)"
  fi
done
# A grep that cannot scan (exit 2) is a hit, not a pass.
mkdir -p "$WORK/grep2"
REAL_GREP=$(command -v grep)
cat > "$WORK/grep2/grep" <<GEOF
#!/usr/bin/env bash
case " \$* " in *" -anE "*) echo "grep: simulated read error" >&2; exit 2 ;; esac
exec "$REAL_GREP" "\$@"
GEOF
chmod +x "$WORK/grep2/grep"
rc=0; out=$(arm_emit 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111' '' "$WORK/grep2") || rc=$?
if [ "$rc" = 1 ] && grep -q '^SECRET-GUARD: output withheld — the scan itself failed (grep exit 2)' <<< "$out" \
   && [[ "$out" != *cloud_admin_token_id* ]]; then
  pass "D3 guard withholds when grep exits 2 (fails closed, not open)"
else
  fail "D3 guard passed output through a grep that exited 2 (exit $rc)"
fi

# D4 — a hostile token table.
FORGED='cloud_admin_token_id=99999999-9999-9999-9999-999999999999 kind=api has_owner_user=false'
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  11111111-1111-1111-1111-111111111111 'barkpark cloud admin' api false '2026-12-09 10:00:00+00' 1 0 \
  33333333-3333-3333-3333-333333333333 'barkpark cloud admin' api true never 1 0 \
  44444444-4444-4444-4444-444444444444 "x\\n$FORGED\\n\\033[2Jzz" api true never 1 0 \
  55555555-5555-5555-5555-555555555555 'Acme Prod Deploy Key' api true never 1 0 \
  66666666-6666-6666-6666-666666666666 'admin (bp setup)' 'api\nforged' false never 1 0 \
  > "$FX/tokens-hostile.tsv"
FORGED_LEN=$(printf "x\\n%s\\n\\033[2Jzz" "$FORGED" | wc -c | tr -d ' ')
cp -R "$FX/root" "$FX/root4"
printf '%s\n' 'DATABASE_URL=postgres://bp:fixturepw@localhost/barkpark_prod' > "$FX/root4/opt/barkpark/.env"
printf '%s\n' 'BARKPARK_PORT_OVERRIDE=4002' > "$FX/root4/opt/barkpark/.slots/green.env"
h_rc=0; h_out=$(inv_run "$FX/tokens-hostile.tsv" "$FX/root4") || h_rc=$?
sec() { sed -n "/^== $1\\. /,/^== /p" <<< "$h_out" | sed '1d;$d'; }
want2="11111111-1111-1111-1111-111111111111 | label=barkpark cloud admin | api | false | 2026-12-09 10:00:00+00
33333333-3333-3333-3333-333333333333 | label=barkpark cloud admin | api | true | never
44444444-4444-4444-4444-444444444444 | label=<other, $FORGED_LEN chars> | api | true | never
55555555-5555-5555-5555-555555555555 | label=<other, 20 chars> | api | true | never
66666666-6666-6666-6666-666666666666 | label=admin (bp setup) | ? | false | never"
want3="cloud_admin_token_id=11111111-1111-1111-1111-111111111111 kind=api has_owner_user=false
cloud_admin_token_id=33333333-3333-3333-3333-333333333333 kind=api has_owner_user=true
cloud_admin_token_id=AMBIGUOUS (2 non-revoked tokens labelled 'barkpark cloud admin' — a label is tenant-writable; tell them apart by kind/has_owner_user)
agent_health_token_id=11111111-1111-1111-1111-111111111111
agent_health_token_same_as_cloud_admin=yes (cloud admin id AMBIGUOUS)"
want4="allow_bundle_import[running barkpark-slot@blue]=true (pid comm=beam.smp)
allow_bundle_import[next boot, slot blue]=true (from .slots/blue.env; .env does not set it)
allow_bundle_import[next boot, slot green]=false (from .slots/green.env: key unset; .env does not set it)
allow_bundle_import[next boot, barkpark.service]=false (from .env)
guerrilla-operator-inventory complete"
if [ "$h_rc" = 0 ] && [ "$(sec 2)" = "$want2" ]; then
  pass "D4 hostile labels: system labels verbatim, every other label <other, N chars>, a forged kind '?'"
else
  fail "D4 hostile labels: exit $h_rc, section 2 differs"; diff -u <(printf '%s\n' "$want2") <(sec 2) || true
fi
if ! grep -q '99999999-9999' <<< "$h_out" && [ "$(LC_ALL=C tr -cd '\000-\011\013-\037\177' <<< "$h_out" | wc -c | tr -d ' ')" = 0 ]; then
  pass "D4 a label with a newline and ESC forges no line and leaks no control byte"
else
  fail "D4 a label forged a line or leaked a control byte"
fi
for s in 'Acme Prod Deploy Key' 'Acme' '[2J' 'zz'; do
  case "$h_out" in *"$s"*) fail "D4 non-system label text reached the output: $s" ;; esac
done
if [ "$(sed -n '/^== 3\. /,/^== 4\. /p' <<< "$h_out" | sed '1d;$d')" = "$want3" ]; then
  pass "D4 two 'barkpark cloud admin' tokens: each with kind/has_owner_user, then AMBIGUOUS"
else
  fail "D4 cloud admin id section differs"
  diff -u <(printf '%s\n' "$want3") <(sed -n '/^== 3\. /,/^== 4\. /p' <<< "$h_out" | sed '1d;$d') || true
fi
if [ "$(sed -n '/^== 4\. /,$p' <<< "$h_out" | sed '1d')" = "$want4" ]; then
  pass "D4 next boot: .slots/<slot>.env counts when .env leaves the key unset"
else
  fail "D4 next-boot section differs"; diff -u <(printf '%s\n' "$want4") <(sed -n '/^== 4\. /,$p' <<< "$h_out" | sed '1d') || true
fi
# Control: the label selected RAW (the pre-fix SQL) — the stub must then
# reproduce psql -A's raw newline and the forged line must appear. Proves the
# stub can catch a regression, not merely agree with the fix.
awk '
  /CASE WHEN label IS NULL THEN/ { print "    \"       coalesce(label, '"'"'-'"'"'),\" \\"; skip = 2; next }
  skip > 0 { skip--; next }
  { print }
' "$ROOT/$INV_REMOTE" > "$WORK/inv-rawlabel.sh"
r_out=$(inv_run "$FX/tokens-hostile.tsv" "$FX/root4" "$WORK/inv-rawlabel.sh") || true
if grep -qx "$FORGED" <<< "$r_out"; then
  pass "D4 control: the label selected raw DOES forge '$FORGED' — the stub reproduces psql -A"
else
  fail "D4 control: a raw label did not forge a line — the stub does not reproduce psql -A"
fi

# ── E: guerrilla-disable-bundle-import / guerrilla-restore-bundle-import ────
# STANDBY arms (gh-36444). The remote body runs on a fixture box
# (CP_OPS_BI_ROOT) whose api/config/runtime.exs is THIS repo's, with stub
# systemctl (a restart re-reads the slot env + .env into a new pid's environ,
# as start.sh would), curl, flock:
# E1 the key comes from runtime.exs, not a guess: the repo's file names
#    BARKPARK_ALLOW_BUNDLE_IMPORT; a runtime.exs without the mapping stops the
#    arm before any write.
# E2 disable, before true: before=true, 0600 backups of .env + the slot file
#    that sets the key (dir 0700, bytes identical), the live slot restarted,
#    after=false from the NEW pid's environ, health=200.
# E3 no other line changed: only the lines that assign the key differ, a
#    commented-out assignment and the other slot's file are untouched, mode
#    0600 kept; no env value leaks into the output.
# E4 already-off: a second disable changes nothing, restarts nothing.
# E5 restore puts the original lines back byte for byte, restarts, after=true.
# E6 refusals (deploy lock held, both slots active, unparseable runtime.exs,
#    a restore whose file changed shape) write nothing and restart nothing.
# E7 the guard: every line the arms print passes it; through the real arms a
#    token-shaped line is withheld; dispatch inputs never reach the argv.
BI_REMOTE="${CP_OPS_BI_REMOTE:-scripts/cp-ops-bundle-import.remote.sh}"
BX="$WORK/bi"
bi_fixture() { # the box: blue live on :4000 with the key ON from .env and blue.env
  mkdir -p "$BX/state" "$BX/root/opt/barkpark/api/config" "$BX/root/opt/barkpark/.slots" \
    "$BX/root/etc/caddy" "$BX/root/var/lock" "$BX/root/proc"
  cp "$ROOT/api/config/runtime.exs" "$BX/root/opt/barkpark/api/config/runtime.exs"
  printf '%s\n' 'DATABASE_URL=postgres://bp:fixturepw@localhost/barkpark_prod' \
    'SECRET_KEY_BASE=fixtureskb' \
    '# BARKPARK_ALLOW_BUNDLE_IMPORT=on  (commented out: not an assignment)' \
    '  export BARKPARK_ALLOW_BUNDLE_IMPORT="1"  # W1 pull target' \
    'BARKPARK_KEK=fixturekek' \
    'BARKPARK_ALLOW_BUNDLE_IMPORT_NOTE=keep' > "$BX/root/opt/barkpark/.env"
  chmod 0600 "$BX/root/opt/barkpark/.env"
  printf '%s\n' 'BARKPARK_PORT_OVERRIDE=4000' 'MIX_BUILD_ROOT=/opt/barkpark/api/_build_blue' \
    'BARKPARK_ALLOW_BUNDLE_IMPORT=on' > "$BX/root/opt/barkpark/.slots/blue.env"
  printf '%s\n' 'BARKPARK_PORT_OVERRIDE=4001' 'MIX_BUILD_ROOT=/opt/barkpark/api/_build_green' \
    > "$BX/root/opt/barkpark/.slots/green.env"
  printf '%s\n' 'guerrilla.barkpark.cloud {' '  handle /mcp* { reverse_proxy localhost:4010 }' \
    '  reverse_proxy localhost:4000' '}' > "$BX/root/etc/caddy/Caddyfile"
  echo blue > "$BX/state/active"
  : > "$BX/state/log"
  BI_FX="$BX" "$BX/bin/boot" 4242
}
# boot PID — what start.sh leaves in the BEAM's environ: the slot's
# EnvironmentFile=, then .env sourced over it.
cat > "$WORK/bi-boot" <<'SEOF'
#!/usr/bin/env bash
r="$BI_FX/root"; s=$(cat "$BI_FX/state/active")
mkdir -p "$r/proc/$1"
v=$( set +u -a; . "$r/opt/barkpark/.slots/$s.env"; . "$r/opt/barkpark/.env"; printf '%s' "${BARKPARK_ALLOW_BUNDLE_IMPORT-<unset>}" )
{ printf 'DATABASE_URL=postgres://bp:fixturepw@localhost/barkpark_prod\0'
  [ "$v" = '<unset>' ] || printf 'BARKPARK_ALLOW_BUNDLE_IMPORT=%s\0' "$v"
  printf 'SECRET_KEY_BASE=fixtureskb\0'; } > "$r/proc/$1/environ"
echo "$1" > "$BI_FX/state/pid"
SEOF
cat > "$WORK/bi-systemctl" <<'SEOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$BI_FX/state/log"
act=$(cat "$BI_FX/state/active")
case "$*" in
  "is-active barkpark-slot@$act") echo active ;;
  "is-active barkpark-slot@"*) if [ -n "${BI_BOTH_ACTIVE:-}" ]; then echo active; else echo inactive; exit 3; fi ;;
  "show -p MainPID --value barkpark-slot@$act") cat "$BI_FX/state/pid" ;;
  "restart barkpark-slot@$act") "$BI_FX/bin/boot" $(( $(cat "$BI_FX/state/pid") + 1 )) ;;
  *) echo "STUB-SYSTEMCTL-UNEXPECTED: $*"; exit 9 ;;
esac
SEOF
cat > "$WORK/bi-curl" <<'SEOF'
#!/usr/bin/env bash
echo "curl $*" >> "$BI_FX/state/log"
printf '%s' "${BI_CURL_CODE:-200}"
SEOF
cat > "$WORK/bi-flock" <<'SEOF'
#!/usr/bin/env bash
[ "$*" = "-n 9" ] || { echo "STUB-FLOCK-UNEXPECTED: $*"; exit 9; }
[ -z "${BI_LOCK_HELD:-}" ]
SEOF
bi_run() { # bi_run MODE [VAR=value ...] — the remote body on the fixture box
  local mode="$1"; shift
  (cd "$WORK" && env -i PATH="$BX/bin:$PATH" HOME="$WORK" LC_ALL=C \
    BI_FX="$BX" CP_OPS_BI_ROOT="$BX/root" CP_OPS_BI_SLEEP=0 "$@" \
    bash -c "$(cat "$ROOT/$BI_REMOTE")" "guerrilla-$mode-bundle-import" "$mode" 2>&1)
}
bi_install_stubs() {
  cp "$WORK/bi-boot" "$BX/bin/boot"; cp "$WORK/bi-systemctl" "$BX/bin/systemctl"
  cp "$WORK/bi-curl" "$BX/bin/curl"; cp "$WORK/bi-flock" "$BX/bin/flock"
  chmod +x "$BX/bin/"*
}
bi_fresh() { rm -rf "$BX"; mkdir -p "$BX/bin"; bi_install_stubs; bi_fixture; }
mode_is() { [ -n "$(find "$1" -prune -perm "$2" 2>/dev/null)" ]; } # mode_is PATH OCTAL — exactly those bits
snap() { # snap DIR — the box's env files, for before/after comparisons
  rm -rf "$1"; mkdir -p "$1"
  cp -p "$BX/root/opt/barkpark/.env" "$1/env"
  cp -p "$BX/root/opt/barkpark/.slots/blue.env" "$1/blue"
  cp -p "$BX/root/opt/barkpark/.slots/green.env" "$1/green"
}
same_box() { # same_box SNAPDIR — the env files are byte-identical to the snapshot
  cmp -s "$1/env" "$BX/root/opt/barkpark/.env" && cmp -s "$1/blue" "$BX/root/opt/barkpark/.slots/blue.env" \
    && cmp -s "$1/green" "$BX/root/opt/barkpark/.slots/green.env"
}
restarts() { grep -c '^systemctl restart' "$BX/state/log" || true; }

# E1 — the key is read from runtime.exs.
bi_fresh
sed -E 's/BARKPARK_ALLOW_BUNDLE_IMPORT/BARKPARK_RENAMED_IMPORT_FLAG/' "$ROOT/api/config/runtime.exs" \
  > "$BX/root/opt/barkpark/api/config/runtime.exs"
printf '%s\n' 'BARKPARK_RENAMED_IMPORT_FLAG=yes' >> "$BX/root/opt/barkpark/.env"
printf 'BARKPARK_RENAMED_IMPORT_FLAG=yes\0' >> "$BX/root/proc/4242/environ"
rc=0; out=$(bi_run disable) || rc=$?
if [ "$rc" = 0 ] && grep -qx 'BARKPARK_RENAMED_IMPORT_FLAG=false' "$BX/root/opt/barkpark/.env" \
   && grep -qx '  export BARKPARK_ALLOW_BUNDLE_IMPORT="1"  # W1 pull target' "$BX/root/opt/barkpark/.env"; then
  pass "E1 the key is the one runtime.exs names (a renamed var is the one rewritten; the old name is left alone)"
else
  fail "E1 the arm did not follow runtime.exs's var name (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi
bi_fresh; snap "$WORK/bi-s0"
grep -v 'allow_bundle_import, true' "$ROOT/api/config/runtime.exs" > "$BX/root/opt/barkpark/api/config/runtime.exs"
rc=0; out=$(bi_run disable) || rc=$?
if [ "$rc" = 1 ] && [ "$out" = "error=runtime-exs-unparsed" ] && same_box "$WORK/bi-s0" && [ "$(restarts)" = 0 ]; then
  pass "E1 control: a runtime.exs without the mapping -> error=runtime-exs-unparsed, nothing written or restarted"
else
  fail "E1 control: unparseable runtime.exs (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi

# E2 — disable, before true.
bi_fresh; snap "$WORK/bi-orig"
rc=0; out=$(bi_run disable) || rc=$?
bdir=""; for d in "$BX/root/var/backups/barkpark-bundle-import/off-"*; do [ -d "$d" ] && bdir=$d; done
ts=${bdir##*/off-}
want="before=true
backup=/var/backups/barkpark-bundle-import/off-$ts/env
backup=/var/backups/barkpark-bundle-import/off-$ts/slot-blue.env
warning=restarting the LIVE slot blue: a short outage (an idle-slot flip needs a full deploy build)
restarted=blue
after=false
health=200"
if [ "$rc" = 0 ] && [[ "$ts" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] && [ "$out" = "$want" ]; then
  pass "E2 before=true -> after=false: backups named, live slot restarted, health=200"
else
  fail "E2 disable output (exit $rc) differs"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$out") || true
fi
env4243=$(tr '\0' '\n' < "$BX/root/proc/4243/environ")
if grep -qx 'BARKPARK_ALLOW_BUNDLE_IMPORT=false' <<< "$env4243" \
   && [ "$(restarts)" = 1 ] && grep -qx 'systemctl restart barkpark-slot@blue' "$BX/state/log" \
   && grep -q -- '--resolve guerrilla.barkpark.cloud:443:127.0.0.1 https://guerrilla.barkpark.cloud/status.json' "$BX/state/log"; then
  pass "E2 exactly one restart, of the live slot; the new pid's environ has the key false; the public URL was probed"
else
  fail "E2 restart/verify trail wrong: $(tr '\n' '|' < "$BX/state/log")"
fi
if [ -n "$bdir" ] && mode_is "$bdir" 700 && mode_is "$bdir/env" 600 \
   && mode_is "$bdir/slot-blue.env" 600 && [ ! -e "$bdir/slot-green.env" ] \
   && cmp -s "$bdir/env" "$WORK/bi-orig/env" && cmp -s "$bdir/slot-blue.env" "$WORK/bi-orig/blue"; then
  pass "E2 backups exist: dir 0700, files 0600, byte-identical to the originals; the slot file without the key is not copied"
else
  fail "E2 backups missing or wrong in ${bdir:-<no off-* dir>}"
fi

# E3 — no other line changed.
d_env=$(diff "$WORK/bi-orig/env" "$BX/root/opt/barkpark/.env" | grep '^[<>]' || true)
d_blue=$(diff "$WORK/bi-orig/blue" "$BX/root/opt/barkpark/.slots/blue.env" | grep '^[<>]' || true)
if [ "$d_env" = '<   export BARKPARK_ALLOW_BUNDLE_IMPORT="1"  # W1 pull target
>   export BARKPARK_ALLOW_BUNDLE_IMPORT=false' ] \
   && [ "$d_blue" = '< BARKPARK_ALLOW_BUNDLE_IMPORT=on
> BARKPARK_ALLOW_BUNDLE_IMPORT=false' ] \
   && cmp -s "$WORK/bi-orig/green" "$BX/root/opt/barkpark/.slots/green.env" \
   && mode_is "$BX/root/opt/barkpark/.env" 600; then
  pass "E3 only the assigning lines changed (prefix kept; comment, look-alike key and green.env untouched; .env still 0600)"
else
  fail "E3 other lines changed: .env diff [$d_env] blue diff [$d_blue]"
fi
left=""; for t in "$BX/root/opt/barkpark/".bundle-import.* "$BX/root/opt/barkpark/.slots/".bundle-import.*; do
  [ -e "$t" ] && left="$left ${t##*/}"
done
if [ -z "$left" ]; then
  pass "E3 no temp file left beside the env files"
else
  fail "E3 a .bundle-import.* temp file was left behind"
fi
leak=""
for s in fixturepw fixtureskb fixturekek 'W1 pull' '"1"'; do case "$out" in *"$s"*) leak="$leak $s" ;; esac; done
if [ -z "$leak" ]; then pass "E3 no env value or env line in the output"; else fail "E3 output leaked:$leak"; fi
E2_OUT="$out"

# E4 — already-off.
snap "$WORK/bi-off"; : > "$BX/state/log"
rc=0; out=$(bi_run disable) || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "before=false
already-off" ] && same_box "$WORK/bi-off" && [ "$(restarts)" = 0 ] \
   && [ "$(find "$BX/root/var/backups/barkpark-bundle-import" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 1 ]; then
  pass "E4 already-off: no change, no backup, no restart"
else
  fail "E4 already-off (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi

# E5 — restore.
rc=0; out=$(bi_run restore) || rc=$?
odir=""; for d in "$BX/root/var/backups/barkpark-bundle-import/on-"*; do [ -d "$d" ] && odir=$d; done
ots=${odir##*/on-}
want="before=false
backup=/var/backups/barkpark-bundle-import/on-$ots/env
backup=/var/backups/barkpark-bundle-import/on-$ots/slot-blue.env
warning=restarting the LIVE slot blue: a short outage (an idle-slot flip needs a full deploy build)
restarted=blue
after=true
health=200"
env4244=$(tr '\0' '\n' < "$BX/root/proc/4244/environ" 2>/dev/null || true)
if [ "$rc" = 0 ] && [ "$out" = "$want" ] && same_box "$WORK/bi-orig" \
   && grep -qx 'BARKPARK_ALLOW_BUNDLE_IMPORT=1' <<< "$env4244"; then
  pass "E5 restore: the original lines back byte for byte, live slot restarted, after=true"
else
  fail "E5 restore (exit $rc) differs"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$out") || true
fi
if cmp -s "$odir/env" "$WORK/bi-off/env" && mode_is "$odir/env" 600; then
  pass "E5 restore backed up the pre-restore files first (0600)"
else
  fail "E5 restore made no usable backup"
fi
rc=0; out=$(bi_run restore) || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "before=true
already-restored" ]; then
  pass "E5 a second restore: already-restored, nothing done"
else
  fail "E5 second restore (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi
# Restore keeps lines added since the disable (a deploy appending a secret).
bi_fresh; bi_run disable > /dev/null || true
printf '%s\n' 'BARKPARK_CLOAK_KEY=fixturecloak' >> "$BX/root/opt/barkpark/.env"
rc=0; out=$(bi_run restore) || rc=$?
if [ "$rc" = 0 ] && grep -qx 'BARKPARK_CLOAK_KEY=fixturecloak' "$BX/root/opt/barkpark/.env" \
   && grep -qx '  export BARKPARK_ALLOW_BUNDLE_IMPORT="1"  # W1 pull target' "$BX/root/opt/barkpark/.env"; then
  pass "E5 restore touches only the key's lines: a line added after the disable survives"
else
  fail "E5 restore clobbered a later line (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi

# E6 — refusals: nothing written, nothing restarted.
for c in 'deploy-lock-held:BI_LOCK_HELD=1' 'both-slots-active:BI_BOTH_ACTIVE=1'; do
  bi_fresh; snap "$WORK/bi-s1"
  rc=0; out=$(bi_run disable "${c#*:}") || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = "error=${c%%:*}" ] && same_box "$WORK/bi-s1" && [ "$(restarts)" = 0 ] \
     && [ ! -d "$BX/root/var/backups" ]; then
    pass "E6 ${c%%:*}: refused before any write or restart"
  else
    fail "E6 ${c%%:*} (exit $rc): $(tr '\n' ' ' <<< "$out")"
  fi
done
bi_fresh; bi_run disable > /dev/null || true
printf '%s\n' 'BARKPARK_ALLOW_BUNDLE_IMPORT=false' >> "$BX/root/opt/barkpark/.env"
snap "$WORK/bi-s2"; : > "$BX/state/log"
rc=0; out=$(bi_run restore) || rc=$?
if [ "$rc" = 1 ] && [ "$out" = "before=false
error=restore-shape-changed file=env" ] && same_box "$WORK/bi-s2" && [ "$(restarts)" = 0 ]; then
  pass "E6 restore refuses a file whose assignments changed since the backup"
else
  fail "E6 restore-shape-changed (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi
bi_fresh
rc=0; out=$(bi_run disable BI_CURL_CODE=503) || rc=$?
if [ "$rc" = 1 ] && grep -qx 'health=503' <<< "$out" && grep -qx 'error=slot-unhealthy file=barkpark-slot@blue' <<< "$out"; then
  pass "E6 an unhealthy slot after the restart fails the arm (health=503)"
else
  fail "E6 unhealthy slot (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi
rc=0; out=$(cd "$WORK" && env -i PATH="$BX/bin:$PATH" LC_ALL=C bash -c "$(cat "$ROOT/$BI_REMOTE")" x 'disable;id' 2>&1) || rc=$?
if [ "$rc" = 2 ] && [ "$out" = "error=bad-mode" ]; then
  pass "E6 any mode but disable|restore exits 2 before reading anything"
else
  fail "E6 bad mode (exit $rc): $out"
fi

# E7 — the guard.
die_codes=$(grep -oE 'die "?[a-z0-9$-]+' "$ROOT/$BI_REMOTE" || true)
if [ -n "$E2_OUT" ] && [ -n "$die_codes" ] && ! LC_ALL=C grep -nE '(bpk|bpapp|bppat|bplt|bpts|bpshare|bp_admin)_[A-Za-z0-9_-]{8,}|[A-Za-z0-9_+-]{32,}|[A-Za-z0-9+/]{40,}' <<< "$E2_OUT" \
   && ! grep -qE '[A-Za-z0-9_+-]{32,}' <<< "$die_codes"; then
  pass "E7 the arm's lines (and every error code) stay under the guard's token patterns"
else
  fail "E7 an arm output line would trip the secret guard"
fi
for op in guerrilla-disable-bundle-import guerrilla-restore-bundle-import; do
  rc=0; out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 \
    DEPLOY_SSH_KEY=dummy-key CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    CP_OPS_STUB_EMIT="before=true
backup=/var/backups/x bpk_AbCdEfGh12345678" bash "$RUNNER" "$op" < /dev/null 2>&1) || rc=$?
  if [ "$rc" = 1 ] && grep -q '^SECRET-GUARD: output withheld' <<< "$out" && [[ "$out" != *AbCdEfGh12345678* ]]; then
    pass "E7 $op: a token-shaped line is withheld and fails the job"
  else
    fail "E7 $op: the guard let a token through (exit $rc)"
  fi
  rc=0; out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 \
    DEPLOY_SSH_KEY=dummy-key CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    CP_OPS_STUB_EMIT="$E2_OUT" bash "$RUNNER" "$op" < /dev/null 2>&1) || rc=$?
  if [ "$rc" = 0 ] && [[ "$out" == *"$E2_OUT" ]]; then
    pass "E7 $op: the real disable output passes the guard unchanged"
  else
    fail "E7 $op: the guard withheld the arm's own output (exit $rc)"
  fi
  a=$(run_case x "$op" | sed 1d); b=$(run_case x "$op" NEEDLE='$(id)' TEAM="$UUID" UNIT='a;b' FILE_PATH=/etc/shadow \
    BOX_IP=10.0.0.7 ARTIFACT_REPO=a/b ARTIFACT_REF=main | sed 1d)
  if [ "$a" = "$b" ]; then
    pass "E7 $op: every dispatch input set or empty, the ssh argv and stdin are identical (no input reaches the shell)"
  else
    fail "E7 $op: a dispatch input changed what reaches ssh"
  fi
done

if [ "$FAILS" -gt 0 ]; then
  echo "cp-ops.test.sh: $FAILS FAILED"; exit 1
fi
echo "cp-ops.test.sh: all green"
