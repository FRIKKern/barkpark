#!/usr/bin/env bash
# cp-ops.test.sh — scripts/cp-ops.sh against .github/workflows/cp-ops.yml.
#
# Usage: bash scripts/cp-ops.test.sh            run every clause
#        bash scripts/cp-ops.test.sh --regen    rewrite the golden from the
#                                               CURRENT script (an arm edit)
#
# task-2ea65cb8f1c71a2a. Before this file, deleting a cp-ops arm (menu option +
# case branch) reddened nothing. Five clauses:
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
#      as a new comment citation) — a remote `#` comment, no behaviour. And
#      #36455 pinned the runner-side host key: every first-hop argv now carries
#      StrictHostKeyChecking=yes + UserKnownHostsFile=deploy/known_hosts.
#      Every choice option must also be exercised by at least one case.
#   D  guerrilla-operator-inventory (gh-36444): its ROUTES == the router's
#      operator routes; its remote body on a fixture box; the secret guard.
#   E  cloud-admin-token-match (gh-36474): one answer line, end to end through
#      executing stubs, with a canary token whose value and hash never print.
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
# cloud-admin-token-match's two hops print NOTHING remote (the arm maps each
# hop's stdout to its own constants), so for them this report goes to the
# SIDE CHANNEL file $CP_OPS_STUB_SIDE instead, which run_case appends to the
# record; stdout then carries only what the remote side would answer.
hop=""
case "${!#}" in
  *"# cloud-admin-token-match: control-plane hop"*) hop=cp ;;
  *"# cloud-admin-token-match: guerrilla hop"*) hop=guerrilla ;;
esac
if [ -n "$hop" ]; then exec 3>> "$CP_OPS_STUB_SIDE"; else exec 3>&1; fi
printf '>>> ssh argc=%d\n' "$#" >&3
i=0
for a in "$@"; do printf -- '--- argv[%d]\n%s\n' "$i" "$a" >&3; i=$((i + 1)); done
in=$(mktemp); cat > "$in"
known=""
for f in deploy/site-runtime-install.sh scripts/cp-ops-operator-inventory.remote.sh; do
  if [ -s "$in" ] && cmp -s "$in" "$f"; then known="$f"; break; fi
done
if [ -n "$known" ]; then
  echo "--- stdin: $known (byte-identical)" >&3
elif [ "$hop" = guerrilla ]; then
  # The hash line: its SHAPE only, never its value.
  l1=$(head -n 1 "$in"); shape="NOT 64 lowercase hex"
  [[ "$l1" =~ ^[0-9a-f]{64}$ ]] && shape="64 lowercase hex"
  printf -- '--- stdin: %d line(s); line 1 is %s (value not shown)\n' "$(wc -l < "$in" | tr -d ' ')" "$shape" >&3
else
  printf -- '--- stdin: %d bytes\n' "$(wc -c < "$in" | tr -d ' ')" >&3
fi
rm -f "$in"
# cloud-admin-token-match's answers. The control plane answers the sha256 of
# the stub's CANARY token (a file beside this stub, never an argument or env),
# or CP_OPS_STUB_CP_OUT through printf %b; guerrilla answers
# CP_OPS_STUB_G_OUT (default yes).
if [ "$hop" = cp ]; then
  if [ -n "${CP_OPS_STUB_CP_OUT+x}" ]; then
    printf '%b\n' "$CP_OPS_STUB_CP_OUT"
  else
    h=$(sha256sum < "$(dirname "$0")/canary-token"); printf '%s\n' "${h%% *}"
  fi
  exit 0
fi
if [ "$hop" = guerrilla ]; then printf '%s\n' "${CP_OPS_STUB_G_OUT:-yes}"; exit 0; fi
# clause D: CP_OPS_STUB_EMIT is printed as if the remote side had said it;
# CP_OPS_STUB_EMIT_ESC the same through printf %b, so a test can emit the
# bytes an env var cannot carry (a NUL, an ESC, a CR); CP_OPS_STUB_EMIT_RAW
# through printf %b with no line feed after it; CP_OPS_STUB_EMIT_ERR through
# printf %b on STDERR.
[ -z "${CP_OPS_STUB_EMIT:-}" ] || printf '%s\n' "$CP_OPS_STUB_EMIT"
[ -z "${CP_OPS_STUB_EMIT_ESC:-}" ] || printf '%b\n' "$CP_OPS_STUB_EMIT_ESC"
[ -z "${CP_OPS_STUB_EMIT_RAW:-}" ] || printf '%b' "$CP_OPS_STUB_EMIT_RAW"
[ -z "${CP_OPS_STUB_EMIT_ERR:-}" ] || printf '%b\n' "$CP_OPS_STUB_EMIT_ERR" >&2
STUBEOF
chmod +x "$STUB/ssh"
# The synthetic token the stub's control plane "holds" (no trailing newline:
# the hash is of the token's bytes, as ApiToken.hash_token/1 takes them).
CANARY_TOKEN=bpk_canaryCloudHeldAdminTokenQ7Zx0x9Lm3Vt
printf '%s' "$CANARY_TOKEN" > "$STUB/canary-token"
CANARY_HASH=$(printf '%s' "$CANARY_TOKEN" | sha256sum); CANARY_HASH=${CANARY_HASH%% *}

UUID=0123abcd-4567-89ab-cdef-0123456789ab
# run_case NAME OP [VAR=value ...] — one golden record.
run_case() {
  local name="$1" op="$2" rc=0
  shift 2
  printf '=== case %s: op=%s' "$name" "$op"
  local kv; for kv in "$@"; do printf ' [%s]' "$kv"; done
  printf '\n'
  : > "$WORK/side.txt"
  env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    CP_OPS_STUB_SIDE="$WORK/side.txt" \
    OP="$op" "$@" bash "$RUNNER" "$op" < /dev/null 2>&1 || rc=$?
  if [ -s "$WORK/side.txt" ]; then
    echo "--- side channel: the stub ssh's report (the arm itself prints none of it)"
    cat "$WORK/side.txt"
  fi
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
  run_case guerrilla-agent-health-token/ok guerrilla-agent-health-token NEEDLE='$(ignored)' UNIT='x;id'
  run_case cloud-admin-token-match/yes cloud-admin-token-match NEEDLE='$(ignored)' UNIT='x;id'
  run_case cloud-admin-token-match/no cloud-admin-token-match CP_OPS_STUB_G_OUT=no
  run_case cloud-admin-token-match/cp-uppercase-hash cloud-admin-token-match \
    CP_OPS_STUB_CP_OUT=ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789
  run_case cloud-admin-token-match/cp-withheld cloud-admin-token-match CP_OPS_STUB_CP_OUT=TOKEN-WITHHELD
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
# The health mint runs under umask 077 (gh-36474 R2): write_private opens its
# temp file before it chmods it 0600. Read off the golden case's remote body,
# with a control that the same body without the line reds.
umask_before_mint() {
  awk '/^=== case guerrilla-agent-health-token\/ok:/ {c=1; next}
       c && /^      umask 077$/ {u=NR}
       c && /agent-health-token --file "\$F"/ {m=NR; exit}
       END {exit !(u && m && u < m)}' "$1"
}
if umask_before_mint "$WORK/actual.txt"; then
  pass "C  guerrilla-agent-health-token sets umask 077 before the mint"
else
  fail "C  guerrilla-agent-health-token mints without umask 077 first"
fi
grep -v -x '      umask 077' "$WORK/actual.txt" > "$WORK/actual-no-umask.txt"
if umask_before_mint "$WORK/actual-no-umask.txt"; then
  fail "C  control: the umask check passes a body with no umask line"
else
  pass "C  control: the same body without umask 077 reds the check"
fi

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
# D3 SECRET GUARD, PER LINE. The real arm, the ssh stub emitting on stdout
#    and stderr: each token-shaped, 32+/40+ run or control-byte line becomes
#    ONE fixed-shape marker (its section, or `stderr`; its reasons), every
#    other line prints verbatim, stdout before stderr, and any marker fails the
#    job after a summary. A planted canary proves no marker carries a byte of
#    the line it replaces. D2's whole fixture report passes clean. A grep that
#    cannot scan (exit 2), on any of the three scans, withholds EVERYTHING.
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
    [ ! -f "$INV_FX/boots.txt" ] || { cat "$INV_FX/boots.txt"; exit 0; }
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
    # id | revoked? | scope word | revoked_at — INV_HEALTH_ROW overrides the row.
    case "$sql" in
      *"THEN 'instance_health'"*) ;;
      *) echo STUB-PSQL-HEALTH-SCOPE-COLUMN-MISSING; exit 9 ;;
    esac
    case "$sql" in *"'$INV_HASH'"*) printf '%s\n' "${INV_HEALTH_ROW:-11111111-1111-1111-1111-111111111111 | f | admin | -}" ;; esac ;;
  *"label = 'barkpark cloud admin' AND"*)
    rows cloud | while IFS=$'\t' read -r id lab kind own last; do
      kind=$(unhex "$kind")
      case "$sql" in
        *"'inserted=' ||"*)
          # The origin columns (gh-36474), as the SQL shapes them: an
          # owner-bearing row reads like a PAT self-mint, an ownerless one
          # like Cloud's elevated mint.
          if [ "$own" = true ]; then
            origin='inserted=2026-08-20T09:00:00 | pat_shaped=true | seat_scope=- | owner_created=2026-08-19T08:00:00 | mint_audit=personal_access_token_minted'
          else
            origin='inserted=2026-10-03T12:00:00 | pat_shaped=false | seat_scope=- | owner_created=- | mint_audit=token_minted'
          fi
          printf '%s | kind=%s | has_owner_user=%s | %s\n' "$id" "$(kind_col "$kind")" "$own" "$origin" ;;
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
    INV_HEALTH_ROW="${INV_HEALTH_ROW:-}" \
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
cloud_admin_token_id=11111111-1111-1111-1111-111111111111 kind=api has_owner_user=false inserted=2026-10-03T12:00:00 pat_shaped=false seat_scope=- owner_created=- mint_audit=token_minted
agent_health_token_id=11111111-1111-1111-1111-111111111111
agent_health_token_scope=admin
agent_health_token_revoked_at=-
agent_health_is_cloud_admin=yes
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
# D2 HEALTH SCOPE (gh-36474). The health token's row prints as one fixed
# scope word and a revoked_at; a live instance_health row is the fixed state,
# the revoked admin row is guerrilla's state in run 48570824692, and a scope or
# timestamp column the SQL did not shape prints `?`, never its text.
for spec in \
  "live#aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa | f | instance_health | -#agent_health_token_id=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
agent_health_token_scope=instance_health
agent_health_token_revoked_at=-
agent_health_is_cloud_admin=no" \
  "revoked#11111111-1111-1111-1111-111111111111 | t | admin | 2026-11-30T12:00:00#agent_health_token_id=11111111-1111-1111-1111-111111111111 (REVOKED)
agent_health_token_scope=admin
agent_health_token_revoked_at=2026-11-30T12:00:00
agent_health_is_cloud_admin=yes" \
  "hostile#cccccccc-cccc-cccc-cccc-cccccccccccc | f | admin x | 2026-11-30 12:00:00; bpk_Forged#agent_health_token_id=cccccccc-cccc-cccc-cccc-cccccccccccc
agent_health_token_scope=?
agent_health_token_revoked_at=?
agent_health_is_cloud_admin=no"; do
  name=${spec%%#*}; rest=${spec#*#}; row=${rest%%#*}; want=${rest#*#}
  hs_out=$(INV_HEALTH_ROW="$row" inv_run "$FX/tokens.tsv" "$FX/root") || true
  got=$(grep '^agent_health_' <<< "$hs_out" || true)
  if [ "$got" = "$want" ] && [[ "$hs_out" != *bpk_Forged* ]]; then
    pass "D2 health scope, $name row: $(grep '^agent_health_token_scope=' <<< "$got")"
  else
    fail "D2 health scope, $name row differs"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$got") || true
  fi
done
# D2 BOOT LIST BY SHAPE. journal_oldest_entry is read by the date's SHAPE,
# not by column: a layout with one more column (the 32-hex boot id where $3
# was) still prints the date and never the id; a row with no date prints
# `unknown`. The control runs the pre-fix `$3 $4 $5 $6` reader on the same
# layout and must print the id — so the layout is one that would have leaked.
BOOT_ID=a1b2c3d4e5f60718293a4b5c6d7e8f90
printf '%s\n' 'IDX OFFSET BOOT ID FIRST ENTRY LAST ENTRY' \
  " -1 7 $BOOT_ID Mon 2026-11-02 08:00:00 UTC Thu 2026-11-19 09:00:00 UTC" > "$FX/boots-wide.txt"
for spec in "wide|journal_oldest_entry=Mon 2026-11-02 08:00:00 UTC" \
            "nodate|journal_oldest_entry=unknown" \
            "emdash|journal_oldest_entry=Mon 2026-11-02 08:00:00"; do
  case "${spec%%|*}" in
    wide) cp "$FX/boots-wide.txt" "$FX/boots.txt" ;;
    nodate) printf '%s\n' " -1 $BOOT_ID garbled" > "$FX/boots.txt" ;;
    emdash) printf '%s\n' " -1 $BOOT_ID Mon 2026-11-02 08:00:00 UTC—Thu 2026-11-19 09:00:00 UTC" > "$FX/boots.txt" ;;
  esac
  b_out=$(inv_run "$FX/tokens.tsv" "$FX/root") || true
  if grep -qx "${spec#*|}" <<< "$b_out" && [[ "$b_out" != *"$BOOT_ID"* ]]; then
    pass "D2 --list-boots, ${spec%%|*} layout: ${spec#*|}, no boot id"
  else
    fail "D2 --list-boots, ${spec%%|*} layout: $(grep '^journal_oldest_entry' <<< "$b_out" || echo 'no journal_oldest_entry line')"
  fi
done
rm -f "$FX/boots.txt"
old_reader=$(awk '$1 ~ /^-?[0-9]+$/ && !done { print "journal_oldest_entry=" $3 " " $4 " " $5 " " $6; done = 1 }' "$FX/boots-wide.txt")
if [[ "$old_reader" == *"$BOOT_ID"* ]]; then
  pass "D2 control: the pre-fix \$3..\$6 reader DOES print the boot id on the wide layout"
else
  fail "D2 control: the pre-fix reader did not print the boot id — the wide layout proves nothing"
fi

# D3 — the runner-side secret guard, PER LINE, through the real arm.
# arm_emit LINE [ESC-LINE] [EXTRA-PATH] [ESC-STDERR] [RAW-TAIL] — the real
# arm, the ssh stub emitting LINE verbatim and ESC-LINE through printf %b on
# stdout, ESC-STDERR through printf %b on stderr, and RAW-TAIL through
# printf %b with NO trailing newline, last on stdout.
arm_emit() {
  env -i PATH="${3:+$3:}$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 \
    DEPLOY_SSH_KEY=dummy-key CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    CP_OPS_STUB_EMIT="$1" CP_OPS_STUB_EMIT_ESC="${2:-}" CP_OPS_STUB_EMIT_ERR="${4:-}" \
    CP_OPS_STUB_EMIT_RAW="${5:-}" \
    bash "$RUNNER" guerrilla-operator-inventory < /dev/null 2>&1
}
# The stub's own argv/stdin report comes first on stdout: PRE is it, NPRE its
# line count, so line N of what the remote "said" is line NPRE+N to the guard.
pre_rc=0; PRE=$(arm_emit '') || pre_rc=$?
NPRE=$(printf '%s\n' "$PRE" | wc -l | tr -d ' ')
if [ "$pre_rc" = 0 ] && [ "$NPRE" -gt 5 ] && ! grep -q 'SECRET-GUARD' <<< "$PRE"; then
  pass "D3 the stub's own report passes the guard clean ($NPRE lines, exit 0)"
else
  fail "D3 the stub's own report: exit $pre_rc, $NPRE lines: $PRE"
fi
# MARKER SHAPE: only digits vary; the section is a digit, `pre` or `stderr`.
MARK_RE='^SECRET-GUARD: line [0-9]+ withheld \((section ([0-9]|pre)|stderr); len [0-9]+; ctrl [0-9]+; reasons: (ctrl|b64url32|b64std40|tokenprefix)(,(ctrl|b64url32|b64std40|tokenprefix))*\)$'
SUM_RE='^SECRET-GUARD: [0-9]+ line\(s\) withheld \(stdout [0-9]+ of [0-9]+, stderr [0-9]+ of [0-9]+\); remote exit [0-9]+$'
# shapes_ok OUT — every SECRET-GUARD line in OUT is a marker or the summary.
shapes_ok() {
  local l
  while IFS= read -r l; do
    case "$l" in SECRET-GUARD:*) grep -Eqx "$MARK_RE|$SUM_RE" <<< "$l" || return 1 ;; esac
  done <<< "$1"
}

# D3a one line, one secret: the line becomes ONE marker naming its reasons,
# the secret never prints, the job fails, the clean stub report still prints.
for spec in 'tokenprefix|label leak bpk_AbCdEfGh12345678' 'tokenprefix|raw bpapp_Zz0123456789' \
            "b64url32,b64std40|hash $HEALTH_HASH" \
            'b64url32,b64std40|b64 QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVowMTIzNDU2Nzg5Ky8vKys=' \
            'b64url32,b64std40|url-safe Qk9HVVNfVE9LRU5fQk9EWV9GT1JfVEhFX0dVQVJE'; do
  why=${spec%%|*}; emit=${spec#*|}; secret=${emit#* }
  want="$PRE
SECRET-GUARD: line $((NPRE + 1)) withheld (section pre; len ${#emit}; ctrl 0; reasons: $why)
SECRET-GUARD: 1 line(s) withheld (stdout 1 of $((NPRE + 1)), stderr 0 of 0); remote exit 0"
  rc=0; out=$(arm_emit "$emit") || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = "$want" ] && [[ "$out" != *"$secret"* ]]; then
    pass "D3 one ${emit%% *} line -> one marker (reasons: $why), the rest printed, exit 1"
  else
    fail "D3 ${emit%% *} line (exit $rc):"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$out") | head -20 || true
  fi
done
rc=0; out=$(arm_emit 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111') || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$PRE
cloud_admin_token_id=11111111-1111-1111-1111-111111111111" ]; then
  pass "D3 guard passes a token-id (UUID) line through, exit 0"
else
  fail "D3 guard blocked a clean UUID line (exit $rc)"
fi

# D3b CLEAN REPORT: D2's fixture output, whole, through the real arm — every
# line verbatim, no marker, exit 0. Before this PR its section-3 key
# `agent_health_token_same_as_cloud_admin` (38 chars of [A-Za-z0-9_+-]) hit
# the 32+ pattern on EVERY run; the control proves the guard still flags it.
rc=0; out=$(arm_emit "$inv_out") || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$PRE
$inv_out" ]; then
  pass "D3 D2's full fixture report passes the guard verbatim, exit 0 ($(wc -l <<< "$inv_out" | tr -d ' ') lines)"
else
  fail "D3 D2's fixture report did not pass the guard clean (exit $rc):"
  grep '^SECRET-GUARD' <<< "$out" | head -5 || true
fi
rc=0; out=$(arm_emit 'agent_health_token_same_as_cloud_admin=yes') || rc=$?
if [ "$rc" = 1 ] && grep -qx "SECRET-GUARD: line $((NPRE + 1)) withheld (section pre; len 42; ctrl 0; reasons: b64url32)" <<< "$out"; then
  pass "D3 control: the pre-rename key agent_health_token_same_as_cloud_admin= IS withheld (b64url32) — the run-48558249780 line 52"
else
  fail "D3 control: the old 38-char key was not withheld (exit $rc)"
fi

# D3c MIXED REPORT, with sections and a canary. CANARY is built only from
# bytes that cannot occur in a marker or the summary (no digit, none of the
# marker's letters, no punctuation it uses), so "the marker carries no byte
# of the withheld line" is checkable byte for byte, not just as a substring.
CANARY='KMQVWXYZgjqvyz_+KMQVWXYZgjqvyz_+KMQVWXYZgjqvyz_+'
CANARY_BYTES='KMQVWXYZgjqvyz_+'
TABLINE="KMQV\\tWXYZgjqvyz"
mixed="$CANARY
== 1. routes
GET /v1/plugins status=200 count=1
== 2. tokens
11111111-1111-1111-1111-111111111111 | label=admin (bp setup) | api | false | never
row $CANARY
== 4. allow_bundle_import
allow_bundle_import[running barkpark-slot@blue]=true (pid comm=beam.smp)"
want="$PRE
SECRET-GUARD: line $((NPRE + 1)) withheld (section pre; len ${#CANARY}; ctrl 0; reasons: b64url32)
== 1. routes
GET /v1/plugins status=200 count=1
== 2. tokens
11111111-1111-1111-1111-111111111111 | label=admin (bp setup) | api | false | never
SECRET-GUARD: line $((NPRE + 6)) withheld (section 2; len $((${#CANARY} + 4)); ctrl 0; reasons: b64url32)
== 4. allow_bundle_import
allow_bundle_import[running barkpark-slot@blue]=true (pid comm=beam.smp)
SECRET-GUARD: line $((NPRE + 9)) withheld (section 4; len 15; ctrl 1; reasons: ctrl)
== stderr (ssh and the remote body; line numbers count from 1 again) ==
sudo: unable to resolve host guerrilla
SECRET-GUARD: line 2 withheld (stderr; len 13; ctrl 1; reasons: ctrl)
SECRET-GUARD: line 3 withheld (stderr; len $((${#CANARY} + 2)); ctrl 0; reasons: b64url32)
SECRET-GUARD: 5 line(s) withheld (stdout 3 of $((NPRE + 9)), stderr 2 of 3); remote exit 0"
rc=0; out=$(arm_emit "$mixed" "$TABLINE" '' "sudo: unable to resolve host guerrilla\\nNOTICE:\\tWXYZq\\nn $CANARY") || rc=$?
if [ "$rc" = 1 ] && [ "$out" = "$want" ]; then
  pass "D3 a 32+ run (sections pre and 2) and a tab line (section 4) -> markers; stdout's clean lines verbatim; then stderr, its hits labelled stderr; summary; exit 1"
else
  fail "D3 mixed report (exit $rc):"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$out") | head -40 || true
fi
marks=$(grep '^SECRET-GUARD' <<< "$out" || true)
if [ "$(wc -l <<< "$marks" | tr -d ' ')" = 6 ] && shapes_ok "$out" \
   && [ "$(printf '%s' "$marks" | LC_ALL=C tr -cd "$CANARY_BYTES" | wc -c | tr -d ' ')" = 0 ] \
   && [[ "$out" != *KMQV* ]] && [[ "$out" != *WXYZ* ]] && [[ "$out" != *gjqvyz* ]]; then
  pass "D3 canary: the 6 SECRET-GUARD lines are fixed-shape and carry NO byte of the canary; no canary fragment anywhere"
else
  fail "D3 canary: a marker carries a byte of a withheld line, or a fragment printed"
fi

# D3d CONTROL BYTES withhold their line, token or no token; a NUL (grep's
# "binary file" case) included.
for spec in 'ctrl,tokenprefix|clean line\0bpk_AbCdEfGh12345678 after a NUL' 'ctrl|cloud_admin_token_id=none\0' \
            'ctrl|ansi \033[2Jcleared' 'ctrl|carriage\rreturn'; do
  why=${spec%%|*}; esc=${spec#*|}
  rc=0; out=$(arm_emit '' "$esc") || rc=$?
  if [ "$rc" = 1 ] && grep -Eqx "SECRET-GUARD: line $((NPRE + 1)) withheld \(section pre; len [0-9]+; ctrl 1; reasons: $why\)" <<< "$out" \
     && shapes_ok "$out" && [[ "$out" != *AbCdEfGh12345678* ]] && [[ "$out" != *cleared* ]] && [[ "$out" != *return* ]] \
     && [[ "$out" != *cloud_admin_token_id* ]]; then
    pass "D3 a control byte withholds its line (reasons: $why): $(printf '%s' "$esc" | cut -c1-24)"
  else
    fail "D3 guard let a control byte through (exit $rc): $(printf '%s' "$esc" | cut -c1-24)"
  fi
done
# A last line that is NOTHING but a control byte, with no line feed after it,
# exists only in the .ctrl view — the guard must still count and mark it.
rc=0; out=$(arm_emit 'last clean line' '' '' '' '\r') || rc=$?
if [ "$rc" = 1 ] && grep -qx "SECRET-GUARD: line $((NPRE + 2)) withheld (section pre; len 1; ctrl 1; reasons: ctrl)" <<< "$out" \
   && grep -qx 'last clean line' <<< "$out"; then
  pass "D3 a trailing control-only line with no line feed still gets its marker"
else
  fail "D3 a trailing control-only, unterminated line went unmarked (exit $rc)"
fi

# D3e A grep that cannot scan (exit 2) withholds EVERYTHING — stdout and
# stderr, clean lines included — whichever of the three scans it was.
REAL_GREP=$(command -v grep)
for which in all b64std40; do
  mkdir -p "$WORK/grep2-$which"
  case "$which" in all) hit='*" -anE "*' ;; b64std40) hit='*"{40,}"*' ;; esac
  cat > "$WORK/grep2-$which/grep" <<GEOF
#!/usr/bin/env bash
case " \$* " in $hit) echo "grep: simulated read error" >&2; exit 2 ;; esac
exec "$REAL_GREP" "\$@"
GEOF
  chmod +x "$WORK/grep2-$which/grep"
  rc=0; out=$(arm_emit 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111' '' "$WORK/grep2-$which" 'stderr clean line') || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = 'SECRET-GUARD: output withheld — the scan itself failed (grep exit 2); nothing printed, stdout or stderr' ]; then
    pass "D3 grep exit 2 on the $which scan(s) withholds everything, both streams (fails closed, not open)"
  else
    fail "D3 grep exit 2 on the $which scan(s) let output through (exit $rc): $(head -3 <<< "$out")"
  fi
done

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
want3="cloud_admin_token_id=11111111-1111-1111-1111-111111111111 kind=api has_owner_user=false inserted=2026-10-03T12:00:00 pat_shaped=false seat_scope=- owner_created=- mint_audit=token_minted
cloud_admin_token_id=33333333-3333-3333-3333-333333333333 kind=api has_owner_user=true inserted=2026-08-20T09:00:00 pat_shaped=true seat_scope=- owner_created=2026-08-19T08:00:00 mint_audit=personal_access_token_minted
cloud_admin_token_id=AMBIGUOUS (2 non-revoked tokens labelled 'barkpark cloud admin' — a label is tenant-writable; tell them apart by kind/has_owner_user)
agent_health_token_id=11111111-1111-1111-1111-111111111111
agent_health_token_scope=admin
agent_health_token_revoked_at=-
agent_health_is_cloud_admin=yes (cloud admin id AMBIGUOUS)"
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
rc=0; out=$(arm_emit "$h_out") || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$PRE
$h_out" ]; then
  pass "D4 the hostile-table report passes the real guard verbatim, exit 0"
else
  fail "D4 the hostile-table report did not pass the guard clean (exit $rc)"; grep '^SECRET-GUARD' <<< "$out" | head -5 || true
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

# ── E: cloud-admin-token-match (gh-36474) ───────────────────────────────────
# The real arm, end to end, through EXECUTING stubs: an ssh that runs the
# remote body under bash (stdin passed through), a docker that plays the Cloud
# container (its held token is a FILE, never argv or env), and a psql that
# pins the SQL text, the read-only session and the logging-off options, and
# answers EXISTS from a token table the way Postgres would. Every stub logs its
# argv and environment; the remote bodies' stderr is logged as well. The
# canary token, its hash and the matched row's uuid must appear in none of
# them, nor in the output, nor in the golden.
#   E1 yes / no (no row, an unlabelled row, a revoked labelled row): ONE line.
#   E2 every failure: ONE fixed `refused=<word>` line, exit 1, no value; the
#      guerrilla hop is never reached on a control-plane failure.
#   E3 a malformed hash is refused at the runner (the report stub's control
#      plane answers it) and again on guerrilla (the body itself, fed a bad
#      line 1): psql is never called.
#   E4 debug: bash -x, SHELLOPTS=xtrace, DEBUG/CP_OPS_DEBUG/TRACE/VERBOSE, and
#      xtrace on both remote bodies: still one answer line, no canary, hash or
#      uuid anywhere. Controls: without the arm's `set +x` the runner trace
#      DOES carry the hash; without the bodies' `set +x` the remote trace does.
#   E5 writes nothing: TMPDIR and HOME stay empty, no $GITHUB_STEP_SUMMARY, and
#      the arm's text redirects only to /dev/null (plus a control).
#   E6 the golden shows the hash's SHAPE on guerrilla's stdin, never a value.
TM="$WORK/tm"
mkdir -p "$TM/bin" "$TM/fx" "$TM/emptyroot"
ROW_UUID=c3d4e5f6-0718-4293-a4b5-c6d7e8f90a1b
TOK_OTHER=bpk_fixtureOpsLaptopTokenR4Yh8Kc2Wn6Pd
TOK_OLD=bpk_fixtureOldCloudAdminTokenJ5Uf3Ga1Ze
TOK_NONE=bpk_fixtureMatchesNoRowTokenB8Xs6Qe4Hm
printf '%s\t%s\t%s\t%s\n' \
  "$ROW_UUID" 'barkpark cloud admin' 0 "$CANARY_TOKEN" \
  22222222-2222-2222-2222-222222222222 'ops laptop' 0 "$TOK_OTHER" \
  77777777-7777-7777-7777-777777777777 'barkpark cloud admin' 1 "$TOK_OLD" \
  > "$TM/fx/tokens.tsv"
cat > "$TM/bin/ssh" <<'SEOF'
#!/usr/bin/env bash
# Executing ssh: runs the remote command under bash, stdin passed through.
{ printf 'ssh'; printf ' %q' "$@"; echo; } >> "$TM_LOG/argv"
env >> "$TM_LOG/env"
host=""
for a in "$@"; do case "$a" in root@*) host=${a#root@} ;; esac; done
case "$host" in cp.example.invalid|guerrilla.example.invalid) ;; *) exit 255 ;; esac
printf '%s\n' "${host%%.*}" >> "$TM_LOG/hops"
[ ! -f "$TM_FX/ssh-fail-${host%%.*}" ] || exit 255
if [ "${TM_REMOTE_XTRACE:-}" = 1 ]; then
  exec bash -x -c "${!#}" 2>> "$TM_LOG/remote-stderr"
fi
exec bash -c "${!#}" 2>> "$TM_LOG/remote-stderr"
SEOF
cat > "$TM/bin/docker" <<'SEOF'
#!/usr/bin/env bash
# The Cloud container. Its held token is $TM_FX/cloud.token; cloud.mode picks
# what the rpc answers.
{ printf 'docker'; printf ' %q' "$@"; echo; } >> "$TM_LOG/argv"
env >> "$TM_LOG/env"
case "$1" in
  ps)
    [ "$*" = "ps -q --filter ancestor=cloud-control_plane:latest" ] || exit 9
    [ -f "$TM_FX/no-container" ] || printf '0123456789ab\nfedcba987654\n' ;;
  exec)
    [ "$#" = 5 ] && [ "$2" = 0123456789ab ] && [ "$3 $4" = "bin/barkpark_cloud rpc" ] || exit 9
    for frag in 'get_barkpark_by_public_host(~s(guerrilla.barkpark.cloud))' \
                'BarkparkCloud.Registry.reveal_admin_token(bp)' \
                'Base.encode16(:crypto.hash(:sha256, t), case: :lower)' 'IO.puts(answer)'; do
      case "$5" in *"$frag"*) ;; *) echo STUB-DOCKER-RPC-UNEXPECTED; exit 9 ;; esac
    done
    case "$(cat "$TM_FX/cloud.mode")" in
      token) h=$(sha256sum < "$TM_FX/cloud.token"); printf '%s\n' "${h%% *}" ;;
      raw) printf '%b\n' "$(cat "$TM_FX/cloud.raw")" ;;
      crash) echo "** (MatchError) $(cat "$TM_FX/cloud.token")"; echo "rpc crash $(cat "$TM_FX/cloud.token")" >&2; exit 1 ;;
      leak) cat "$TM_FX/cloud.token"; echo ;;
      *) cat "$TM_FX/cloud.mode" ;;
    esac ;;
  *) exit 9 ;;
esac
SEOF
cat > "$TM/bin/psql" <<'SEOF'
#!/usr/bin/env bash
# guerrilla's psql. Pins argv, session options and the SQL; never logs the SQL
# (it carries the hash). Answers EXISTS over $TM_FX/tokens.tsv.
{ printf 'psql'; printf ' %q' "$@"; echo; } >> "$TM_LOG/argv"
env >> "$TM_LOG/env"
echo call >> "$TM_LOG/psql-calls"
sql=$(cat)
for o in default_transaction_read_only=on log_statement=none log_min_duration_statement=-1 log_min_error_statement=panic; do
  case " $PGOPTIONS " in *" -c $o "*) ;; *) echo STUB-PSQL-OPTION-MISSING; exit 3 ;; esac
done
[ "$*" = "-X -q -A -t -v ON_ERROR_STOP=1 -d barkpark_prod" ] || { echo STUB-PSQL-ARGV; exit 3; }
want='BEGIN READ ONLY;
SELECT EXISTS (SELECT 1 FROM api_tokens WHERE token_hash = $h$<H>$h$ AND label = $l$barkpark cloud admin$l$ AND revoked_at IS NULL);
COMMIT;'
shaped=$(printf '%s\n' "$sql" | sed -E 's/\$h\$[0-9a-f]{64}\$h\$/$h$<H>$h$/')
[ "$shaped" = "$want" ] || { echo STUB-PSQL-SQL-UNEXPECTED; exit 3; }
case "$(cat "$TM_FX/psql.mode" 2>/dev/null)" in
  fail) exit 2 ;;
  garbage) echo 11111111-1111-1111-1111-111111111111; exit 0 ;;
esac
h=${sql#*\$h\$}; h=${h%%\$h\$*}
ans=f
while IFS=$'\t' read -r _id lab rev tok; do
  th=$(printf '%s' "$tok" | sha256sum); th=${th%% *}
  [ "$th" = "$h" ] && [ "$lab" = "barkpark cloud admin" ] && [ "$rev" = 0 ] && ans=t
done < "$TM_FX/tokens.tsv"
echo "$ans"
SEOF
chmod +x "$TM/bin/"*
# tm_set MODE [TOKEN|RAW] — what the Cloud container holds, fresh fixture state.
tm_set() {
  rm -f "${TM:?}/fx/no-container" "${TM:?}/fx/ssh-fail-cp" "${TM:?}/fx/ssh-fail-guerrilla" \
    "${TM:?}/fx/psql.mode" "${TM:?}/fx/cloud.raw" "${TM:?}/fx/cloud.token"
  printf '%s\n' "$1" > "$TM/fx/cloud.mode"
  case "$1" in
    raw) printf '%s' "$2" > "$TM/fx/cloud.raw" ;;
    *) printf '%s' "${2:-$CANARY_TOKEN}" > "$TM/fx/cloud.token" ;;
  esac
}
# tm_fresh — empty log, TMPDIR and HOME for one run.
tm_fresh() {
  rm -rf "${TM:?}/log" "${TM:?}/tmp" "${TM:?}/home"
  mkdir -p "$TM/log" "$TM/tmp" "$TM/home"
}
# tm_run [VAR=value ...] — the real arm through the executing stubs; stdout and
# stderr together. TM_BASH_FLAGS / TM_RUNNER pick the interpreter flags and copy.
tm_run() {
  tm_fresh
  # shellcheck disable=SC2086 # TM_BASH_FLAGS is a flag list, split on purpose
  env -i PATH="$TM/bin:$FX/bin:$PATH" HOME="$TM/home" TMPDIR="$TM/tmp" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    TM_FX="$TM/fx" TM_LOG="$TM/log" CP_OPS_TM_ROOT="$FX/root" \
    GITHUB_STEP_SUMMARY="$TM/summary.md" "$@" \
    bash ${TM_BASH_FLAGS:-} "${TM_RUNNER:-$RUNNER}" cloud-admin-token-match < /dev/null 2>&1
}
SECRETS="canary-token=$CANARY_TOKEN canary-hash=$CANARY_HASH row-uuid=$ROW_UUID"
for t in "$TOK_OTHER" "$TOK_OLD" "$TOK_NONE"; do
  th=$(printf '%s' "$t" | sha256sum); SECRETS="$SECRETS fixture-token=$t fixture-hash=${th%% *}"
done
# tm_leaks OUT — the NAMES (never the values) of secrets found in OUT or any log.
tm_leaks() {
  local kv f found=""
  for kv in $SECRETS; do
    case "$1" in *"${kv#*=}"*) found="$found output:${kv%%=*}" ;; esac
    for f in "$TM/log"/*; do
      [ -f "$f" ] || continue
      if LC_ALL=C grep -aF -- "${kv#*=}" "$f" > /dev/null; then found="$found ${f##*/}:${kv%%=*}"; fi
    done
  done
  printf '%s' "$found"
}
# tm_wrote — what the run wrote where it may not: TMPDIR, HOME, the summary.
tm_wrote() {
  local w=""
  [ -z "$(ls -A "$TM/tmp")" ] || w="$w TMPDIR"
  [ -z "$(ls -A "$TM/home")" ] || w="$w HOME"
  [ ! -e "$TM/summary.md" ] || w="$w GITHUB_STEP_SUMMARY"
  printf '%s' "$w"
}
tm_hops() { [ ! -f "$TM/log/hops" ] || tr '\n' ' ' < "$TM/log/hops" | sed 's/ $//'; }

# E1 + E2: the verdicts, one line each.
UPPER_HASH=$(printf '%s' "$CANARY_HASH" | tr 'a-f' 'A-F')
for spec in \
  "token|$CANARY_TOKEN|cloud_holds_labelled_admin_row=yes|0|cp guerrilla|the labelled live row's token" \
  "token|$TOK_NONE|cloud_holds_labelled_admin_row=no|0|cp guerrilla|a token matching no row" \
  "token|$TOK_OTHER|cloud_holds_labelled_admin_row=no|0|cp guerrilla|an unlabelled row's token" \
  "token|$TOK_OLD|cloud_holds_labelled_admin_row=no|0|cp guerrilla|a REVOKED labelled row's token" \
  "NO-BARKPARK-ROW||refused=cloud-no-guerrilla-row|1|cp|Cloud has no guerrilla row" \
  "NO-ADMIN-TOKEN||refused=cloud-no-admin-token|1|cp|Cloud holds no token" \
  "TOKEN-WITHHELD||refused=cloud-token-withheld|1|cp|Cloud withholds the token" \
  "crash||refused=cp-rpc-failed|1|cp|the rpc crashes with the token in its stdout and stderr" \
  "leak||refused=cp-rpc-malformed|1|cp|the rpc prints the raw token, exit 0" \
  "raw|$UPPER_HASH|refused=cp-rpc-malformed|1|cp|the rpc answers an UPPERCASE hash" \
  "raw|${CANARY_HASH}\\nextra|refused=cp-rpc-malformed|1|cp|the rpc answers the hash plus a line" \
  "no-container||refused=cp-no-container|1|cp|no Cloud container" \
  "ssh-fail-cp||refused=cp-hop-failed|1|cp|the control-plane ssh fails" \
  "ssh-fail-guerrilla||refused=guerrilla-hop-failed|1|cp guerrilla|the guerrilla ssh fails" \
  "psql-fail||refused=guerrilla-psql-failed|1|cp guerrilla|psql fails" \
  "psql-garbage||refused=guerrilla-answer-malformed|1|cp guerrilla|psql answers a row id, not t/f" \
  "db-unresolved||refused=guerrilla-db-unresolved|1|cp guerrilla|no DATABASE_URL on guerrilla"; do
  IFS='|' read -r mode arg want wrc whops what <<< "$spec"
  root="$FX/root"
  case "$mode" in
    token|raw) tm_set "$mode" "$arg" ;;
    no-container) tm_set token; : > "$TM/fx/no-container" ;;
    ssh-fail-*) tm_set token; : > "$TM/fx/$mode" ;;
    psql-*) tm_set token; printf '%s\n' "${mode#psql-}" > "$TM/fx/psql.mode" ;;
    db-unresolved) tm_set token; root="$TM/emptyroot" ;;
    *) tm_set "$mode" ;;
  esac
  rc=0; out=$(tm_run CP_OPS_TM_ROOT="$root") || rc=$?
  leaks=$(tm_leaks "$out"); wrote=$(tm_wrote); hops=$(tm_hops)
  if [ "$out" = "$want" ] && [ "$rc" = "$wrc" ] && [ "$hops" = "$whops" ] && [ -z "$leaks" ] && [ -z "$wrote" ]; then
    pass "E  $what -> $want, exit $wrc, hops: $whops; no secret anywhere, nothing written"
  else
    fail "E  $what: exit $rc, hops '$hops', leaks '$leaks', wrote '$wrote', output:"
    sed -n '1,5s/^/        /p' <<< "$out"
  fi
done
tm_set token "$CANARY_TOKEN"; tm_run > /dev/null || true
if [ "$(wc -l < "$TM/log/psql-calls" | tr -d ' ')" = 1 ] && grep -q '^ssh .*root@cp\.example\.invalid' "$TM/log/argv" \
   && grep -q '^ssh .*root@guerrilla\.example\.invalid' "$TM/log/argv" && grep -q '^docker exec ' "$TM/log/argv" \
   && grep -q '^psql ' "$TM/log/argv" && grep -q '^PGOPTIONS=' "$TM/log/env"; then
  pass "E  control: the yes run reached ssh x2, docker exec and psql (one batch), so the argv/env leak scan saw them"
else
  fail "E  control: the yes run did not reach every stub — the leak scan would prove nothing"
fi

# E3a: the runner refuses a malformed hash from the control plane; the
# guerrilla hop is never dialled (the report stub's side channel shows one hop).
for bad in "${CANARY_HASH%?}" "${CANARY_HASH}0" "$UPPER_HASH" "${CANARY_HASH} " \
           "${CANARY_HASH}\\n${CANARY_HASH}" '$(id)' "x\\033[2J"; do
  : > "$WORK/side.txt"; rc=0
  out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid CP_OPS_STUB_SIDE="$WORK/side.txt" \
    CP_OPS_STUB_CP_OUT="$bad" bash "$RUNNER" cloud-admin-token-match < /dev/null 2>&1) || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = "refused=hash-malformed" ] && [ "$(grep -c '^>>> ssh ' "$WORK/side.txt")" = 1 ] \
     && ! grep -q guerrilla.example.invalid "$WORK/side.txt"; then
    pass "E  runner: a malformed control-plane answer (${#bad} chars) -> refused=hash-malformed, guerrilla never dialled"
  else
    fail "E  runner: a malformed control-plane answer (${#bad} chars) was not refused (exit $rc): $(head -n 2 <<< "$out")"
  fi
done

# E3b: the guerrilla body refuses a malformed line 1 itself; psql is never
# called. The body is the arm's own text, cut out of the script; a control
# feeds the canary hash and must reach psql and answer yes.
GBODY=$(awk 'index($0, "    tm_g=$(printf ") == 1 {f = 1; next}
             f && $0 == "    '"'"' 2>/dev/null) || tm_grc=$?" {exit}
             f {print}' "$SCRIPT")
tm_body() { # tm_body LINE1 — the guerrilla body alone, LINE1 (printf %b) on its stdin
  tm_fresh
  printf '%b' "$1" | env -i PATH="$TM/bin:$FX/bin:$PATH" HOME="$TM/home" LC_ALL=C TM_FX="$TM/fx" TM_LOG="$TM/log" \
    CP_OPS_TM_ROOT="$FX/root" bash -c "$GBODY" 2>/dev/null
}
tm_set token
rc=0; out=$(tm_body "$CANARY_HASH\\n") || rc=$?
if [[ "$GBODY" == *"# cloud-admin-token-match: guerrilla hop"* ]] && [ "$rc" = 0 ] && [ "$out" = yes ] && [ -s "$TM/log/psql-calls" ]; then
  pass "E  control: the guerrilla body cut from the script answers yes to the canary hash (psql reached)"
else
  fail "E  control: the cut guerrilla body did not answer yes (exit $rc): $out"
fi
for bad in "$UPPER_HASH\\n" "${CANARY_HASH%?}\\n" "${CANARY_HASH}0\\n" "${CANARY_HASH}\\r\\n" \
           "${CANARY_HASH}' OR '1'='1\\n" "\$h\$ OR true --\\n" "" "\\n"; do
  rc=0; out=$(tm_body "$bad") || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = HASH-MALFORMED ] && [ ! -e "$TM/log/psql-calls" ]; then
    pass "E  guerrilla body: a malformed line 1 ($(printf '%b' "$bad" | wc -c | tr -d ' ') bytes) -> HASH-MALFORMED, psql never called"
  else
    fail "E  guerrilla body: a malformed line 1 got through (exit $rc): $out"
  fi
done

# E4: every debug switch at once, the remote bodies under xtrace too.
DBG=(SHELLOPTS=xtrace DEBUG=1 CP_OPS_DEBUG=1 TRACE=1 VERBOSE=1 TM_REMOTE_XTRACE=1)
tm_set token
rc=0; out=$(TM_BASH_FLAGS=-x tm_run "${DBG[@]}") || rc=$?
leaks=$(tm_leaks "$out")
if [ "$rc" = 0 ] && [ "$(tail -n 1 <<< "$out")" = cloud_holds_labelled_admin_row=yes ] && [ -z "$leaks" ] \
   && grep -q '^+' <<< "$out" && grep -q '^+ set +x' "$TM/log/remote-stderr"; then
  pass "E  bash -x + SHELLOPTS=xtrace + DEBUG/CP_OPS_DEBUG/TRACE/VERBOSE + remote xtrace: traces ran, answer yes, no canary/hash/uuid in output or logs"
else
  fail "E  debug run: exit $rc, leaks '$leaks', last line: $(tail -n 1 <<< "$out")"
fi
mkdir -p "$WORK/ctl/scripts" "$WORK/ctl2/scripts"
grep -v -x '    { set +x; } 2>/dev/null' "$SCRIPT" > "$WORK/ctl/scripts/cp-ops.sh"
out=$(TM_BASH_FLAGS=-x TM_RUNNER="$WORK/ctl/scripts/cp-ops.sh" tm_run "${DBG[@]}") || true
if [[ "$(tm_leaks "$out")" == *"output:canary-hash"* ]]; then
  pass "E  control: the arm WITHOUT its set +x prints the hash under bash -x — the debug check can see a leak"
else
  fail "E  control: removing the arm's set +x leaked nothing — the debug check proves nothing"
fi
grep -v -x '      set +x' "$SCRIPT" > "$WORK/ctl2/scripts/cp-ops.sh"
out=$(TM_BASH_FLAGS=-x TM_RUNNER="$WORK/ctl2/scripts/cp-ops.sh" tm_run "${DBG[@]}") || true
if [[ "$(tm_leaks "$out")" == *"remote-stderr:canary-hash"* ]]; then
  pass "E  control: the remote bodies WITHOUT set +x trace the hash into remote stderr — that log is really scanned"
else
  fail "E  control: removing the bodies' set +x leaked nothing remotely — the remote check proves nothing"
fi

# E5: no writes. The arm's own text redirects only to /dev/null and names no
# writing command (comment lines aside); a planted write reds the same check.
tm_arm_writes() {
  awk '/^  cloud-admin-token-match\)$/ {f = 1; next} f && /^  [a-z][a-z0-9-]*\)$/ {exit} f' "$1" \
    | grep -v -E '^ *#' | sed -E 's/->|\|>//g' \
    | grep -n -E '>|(^|[^A-Za-z0-9_-])(tee|mktemp|touch|dd|install|cp|mv|sponge)([^A-Za-z0-9_-]|$)|GITHUB_(STEP_SUMMARY|OUTPUT|ENV)' \
    | grep -v -E '^[0-9]+:([^>]|[0-9&]?>/dev/null)*$' || true
}
if [ -z "$(tm_arm_writes "$SCRIPT")" ] && grep -q '^  cloud-admin-token-match)$' "$SCRIPT"; then
  pass "E  the arm's text redirects only to /dev/null and runs no writing command, here or in either remote body"
else
  fail "E  the arm writes somewhere:"; tm_arm_writes "$SCRIPT" | sed 's/^/        /'
fi
sed 's|^      IFS= read -r H [|][|] H=""$|&; echo "$H" > /tmp/h|' "$SCRIPT" > "$WORK/ctl/cp-ops-write.sh"
if ! cmp -s "$SCRIPT" "$WORK/ctl/cp-ops-write.sh" && [ -n "$(tm_arm_writes "$WORK/ctl/cp-ops-write.sh")" ]; then
  pass "E  control: a planted remote write (> /tmp/h) reds the no-write check"
else
  fail "E  control: a planted write passed the no-write check (or was not planted)"
fi

# E6: the golden carries the side channel, never the value.
gl=""
for kv in $SECRETS; do
  if LC_ALL=C grep -aF -- "${kv#*=}" "$GOLDEN" > /dev/null; then gl="$gl golden:${kv%%=*}"; fi
  if LC_ALL=C grep -aF -- "${kv#*=}" "$WORK/actual.txt" > /dev/null; then gl="$gl actual:${kv%%=*}"; fi
done
if [ -z "$gl" ] && grep -q '^--- stdin: 1 line(s); line 1 is 64 lowercase hex (value not shown)$' "$GOLDEN"; then
  pass "E  the golden shows the hash went over guerrilla's stdin as 64 lowercase hex, and holds no canary, hash or uuid"
else
  fail "E  golden: leaks '$gl' or no stdin hash-shape line"
fi

if [ "$FAILS" -gt 0 ]; then
  echo "cp-ops.test.sh: $FAILS FAILED"; exit 1
fi
echo "cp-ops.test.sh: all green"
