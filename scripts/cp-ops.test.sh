#!/usr/bin/env bash
# cp-ops.test.sh — scripts/cp-ops.sh against .github/workflows/cp-ops.yml.
#
# Usage: bash scripts/cp-ops.test.sh            run every clause
#        bash scripts/cp-ops.test.sh --regen    rewrite the golden from the
#                                               CURRENT script (an arm edit)
#
# task-2ea65cb8f1c71a2a. Before this file, deleting a cp-ops arm (menu option +
# case branch) reddened nothing. The clauses:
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
#   F  fleet-bundle-import-inventory (gh-36474): its CP body on a fixture
#      fleet (stub docker, ssh, systemctl, journalctl); read-only; the guard.
#   G  cp-set-platform-admin-ids: the one env line on a fixture control plane,
#      added / unchanged / replaced, everything else byte-identical, a backup;
#      refusals; the guard; a canary id that never prints.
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
  *"# cp-set-platform-admin-ids: control-plane hop"*) hop=pai ;;
esac
if [ -n "$hop" ]; then exec 3>> "$CP_OPS_STUB_SIDE"; else exec 3>&1; fi
printf '>>> ssh argc=%d\n' "$#" >&3
i=0
for a in "$@"; do printf -- '--- argv[%d]\n%s\n' "$i" "$a" >&3; i=$((i + 1)); done
in=$(mktemp); cat > "$in"
known=""
for f in deploy/site-runtime-install.sh scripts/cp-ops-operator-inventory.remote.sh \
         scripts/cp-ops-fleet-bundle-import.remote.sh; do
  if [ -s "$in" ] && cmp -s "$in" "$f"; then known="$f"; break; fi
done
if [ -n "$known" ]; then
  echo "--- stdin: $known (byte-identical)" >&3
elif [ "$hop" = guerrilla ]; then
  # The hash line: its SHAPE only, never its value.
  l1=$(head -n 1 "$in"); shape="NOT 64 lowercase hex"
  [[ "$l1" =~ ^[0-9a-f]{64}$ ]] && shape="64 lowercase hex"
  printf -- '--- stdin: %d line(s); line 1 is %s (value not shown)\n' "$(wc -l < "$in" | tr -d ' ')" "$shape" >&3
elif [ "$hop" = pai ]; then
  # The id list: its SHAPE and count only, never a value.
  l1=$(head -n 1 "$in"); u='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
  shape="NOT comma-separated UUIDs"
  if [[ "$l1" =~ ^$u(,$u)*$ ]]; then c=${l1//[!,]/}; shape="comma-separated UUIDs ($(( ${#c} + 1 )) id(s))"; fi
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
# cp-set-platform-admin-ids: the control plane's answer, CP_OPS_STUB_PAI_OUT
# through printf %b (default: a fresh line added), exit CP_OPS_STUB_PAI_RC;
# CP_OPS_STUB_EMIT_ERR on stderr as below.
if [ "$hop" = pai ]; then
  printf '%b\n' "${CP_OPS_STUB_PAI_OUT:-env_line=added\nbackup=yes\nresult=ok}"
  [ -z "${CP_OPS_STUB_EMIT_ERR:-}" ] || printf '%b\n' "$CP_OPS_STUB_EMIT_ERR" >&2
  exit "${CP_OPS_STUB_PAI_RC:-0}"
fi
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
# Stub timeout (fleet-bundle-import-inventory caps its hop with one): prints
# its own argv up to the command, then runs the command — the stub ssh above.
cat > "$STUB/timeout" <<'STUBEOF'
#!/usr/bin/env bash
pre=""
[ "$1" != -k ] || { pre="-k $2 "; shift 2; }
printf '>>> timeout %s%s\n' "$pre" "$1"
shift
exec "$@"
STUBEOF
chmod +x "$STUB/timeout"

UUID=0123abcd-4567-89ab-cdef-0123456789ab
INV_SECTION_5='== 5. operator token-id list and registered-host chat turns ==
operator_token_ids_armed=yes
host_turns_14d=2'
# run_case NAME OP [VAR=value ...] — one golden record.
run_case() {
  local name="$1" op="$2" rc=0 GOLDEN_EMIT=""
  [ "$1" != guerrilla-operator-inventory/ok ] || GOLDEN_EMIT="$INV_SECTION_5"
  shift 2
  printf '=== case %s: op=%s' "$name" "$op"
  local kv; for kv in "$@"; do printf ' [%s]' "$kv"; done
  printf '\n'
  : > "$WORK/side.txt"
  env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    PLATFORM_ADMIN_USER_IDS= CP_OPS_STUB_SIDE="$WORK/side.txt" \
    CP_OPS_STUB_EMIT="$GOLDEN_EMIT" OP="$op" "$@" bash "$RUNNER" "$op" < /dev/null 2>&1 || rc=$?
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
  run_case cloud-admin-token-match/yes cloud-admin-token-match NEEDLE='$(ignored)' UNIT='x;id'
  run_case cloud-admin-token-match/no cloud-admin-token-match CP_OPS_STUB_G_OUT=no
  run_case cloud-admin-token-match/cp-uppercase-hash cloud-admin-token-match \
    CP_OPS_STUB_CP_OUT=ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789
  run_case cloud-admin-token-match/cp-withheld cloud-admin-token-match CP_OPS_STUB_CP_OUT=TOKEN-WITHHELD
  run_case cp-set-platform-admin-ids/added cp-set-platform-admin-ids NEEDLE='$(ignored)' UNIT='x;id' \
    PLATFORM_ADMIN_USER_IDS=0a1b2c3d-0000-4000-8000-00000000c0de,0a1b2c3d-0000-4000-8000-00000000beef
  run_case cp-set-platform-admin-ids/unchanged cp-set-platform-admin-ids \
    PLATFORM_ADMIN_USER_IDS=0a1b2c3d-0000-4000-8000-00000000c0de 'CP_OPS_STUB_PAI_OUT=env_line=unchanged\nbackup=no\nresult=ok'
  run_case cp-set-platform-admin-ids/empty cp-set-platform-admin-ids
  run_case cp-set-platform-admin-ids/trailing-comma cp-set-platform-admin-ids \
    PLATFORM_ADMIN_USER_IDS=0a1b2c3d-0000-4000-8000-00000000c0de,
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
  run_case fleet-bundle-import-inventory/ok fleet-bundle-import-inventory NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id' UNIT='x;id'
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
  > "$FX/base-environ"
cat "$FX/base-environ" > "$FX/root/proc/4242/environ"
printf 'BARKPARK_OPERATOR_TOKEN_IDS= , fixture-id-canary ,\0' >> "$FX/root/proc/4242/environ"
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
  *pg_table_is_visible*"THEN 'n/a'"*)
    echo "$INV_CHAT_SCHEMA" ;;
  *"WITH host_turns AS ("*"SELECT 1"*"FROM chat_execution_leases l"*"JOIN chat_sessions s ON s.id = l.session_id"*"s.execution_target = 'registered_host'"*"AND EXISTS ("*"e.lease_id = l.id AND e.kind = 'turn_started'"*"INTERVAL '14 days' <= e.inserted_at"*"e.inserted_at <= CURRENT_TIMESTAMP AT TIME ZONE 'UTC'"*"SELECT count(*)"*)
    [ "$INV_CHAT_SCHEMA" = present ] || exit 9
    echo 2 ;;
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
# inv_run TOKENS ROOTDIR [REMOTE] [CHAT_SCHEMA] — the remote body on the fixture box.
inv_run() {
  (cd "$WORK" && env -i PATH="$FX/bin:$PATH" HOME="$WORK" LC_ALL=C \
    INV_CHAT_SCHEMA="${4:-present}" INV_FX="$FX" INV_HASH="$HEALTH_HASH" INV_TOKENS="$1" CP_OPS_INV_ROOT="$2" \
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
agent_health_is_cloud_admin=yes
== 4. allow_bundle_import (runtime.exs: BARKPARK_ALLOW_BUNDLE_IMPORT in 1|true|yes|on, else false) ==
allow_bundle_import[running barkpark-slot@blue]=true (pid comm=beam.smp)
allow_bundle_import[next boot, slot blue]=false (from .env, sourced over .slots/blue.env)
allow_bundle_import[next boot, slot green]=false (from .env; no .slots/green.env)
allow_bundle_import[next boot, barkpark.service]=false (from .env)
== 5. operator token-id list and registered-host chat turns ==
operator_token_ids_armed=yes
host_turns_14d=2
guerrilla-operator-inventory complete
WEOF
if [ "$inv_rc" = 0 ] && [ "$inv_out" = "$(cat "$WORK/inv-want.txt")" ]; then
  pass "D2 remote body on a fixture box: the five sections, exactly"
else
  fail "D2 remote body on a fixture box: exit $inv_rc, output differs"
  diff -u "$WORK/inv-want.txt" <(printf '%s\n' "$inv_out") | head -40 || true
fi
leak=""
for s in "$HEALTH_RAW" "$HEALTH_HASH" fixturepw fixtureskb fixture-id-canary STRIPE_FIXTURE_KEY OTHER_FIXTURE fixtureacme AAA1 0123456789abcdef \
         'ops laptop' FORGED ForgedStatusToken; do
  case "$inv_out" in *"$s"*) leak="$leak $s" ;; esac
done
if [ -z "$leak" ]; then
  pass "D2 no token, hash, DB URL, environ secret, concrete path, request/boot id, non-system label or forged status in the output"
else
  fail "D2 output leaked:$leak"
fi
nsql=$(grep -c '^BEGIN READ ONLY;$' "$FX/sql.log" || true)
if [ "$nsql" = 5 ] && ! grep -q '^STUB-PSQL' <<< "$inv_out"; then
  pass "D2 5 SQL batches, each BEGIN READ ONLY … COMMIT, no write verb, read-only session"
else
  fail "D2 SQL batches: $nsql BEGIN READ ONLY (want 5), stub verdicts: $(grep '^STUB-' <<< "$inv_out" | tr '\n' ' ')"
fi
# D2 SECTION 5 — split/trim, embedded newline and missing chat tables.
cp -R "$FX/root" "$FX/root5"
for variant in empty newline no-tables; do
  cat "$FX/base-environ" > "$FX/root5/proc/4242/environ"
  schema=present
  case "$variant" in
    empty) printf 'BARKPARK_OPERATOR_TOKEN_IDS= , , \0'; arm=no; turns=2 ;;
    newline) printf 'BARKPARK_OPERATOR_TOKEN_IDS=fixture-id-canary\n\0'; arm=unknown; turns=2 ;;
    no-tables) schema=n/a; arm=no; turns=n/a ;;
  esac >> "$FX/root5/proc/4242/environ"
  if variant_out=$(inv_run "$FX/tokens.tsv" "$FX/root5" "" "$schema") \
     && grep -qx "operator_token_ids_armed=$arm" <<< "$variant_out" \
     && grep -qx "host_turns_14d=$turns" <<< "$variant_out" \
     && [[ "$variant_out" != *fixture-id-canary* ]]; then
    pass "D2 section 5 ($variant): token-id arm=$arm, host turns=$turns"
  else
    fail "D2 section 5 ($variant): expected token-id arm=$arm, host turns=$turns"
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
want3="cloud_admin_token_id=11111111-1111-1111-1111-111111111111 kind=api has_owner_user=false
cloud_admin_token_id=33333333-3333-3333-3333-333333333333 kind=api has_owner_user=true
cloud_admin_token_id=AMBIGUOUS (2 non-revoked tokens labelled 'barkpark cloud admin' — a label is tenant-writable; tell them apart by kind/has_owner_user)
agent_health_token_id=11111111-1111-1111-1111-111111111111
agent_health_is_cloud_admin=yes (cloud admin id AMBIGUOUS)"
want4="allow_bundle_import[running barkpark-slot@blue]=true (pid comm=beam.smp)
allow_bundle_import[next boot, slot blue]=true (from .slots/blue.env; .env does not set it)
allow_bundle_import[next boot, slot green]=false (from .slots/green.env: key unset; .env does not set it)
allow_bundle_import[next boot, barkpark.service]=false (from .env)"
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
if [ "$(sec 4)" = "$want4" ]; then
  pass "D4 next boot: .slots/<slot>.env counts when .env leaves the key unset"
else
  fail "D4 next-boot section differs"; diff -u <(printf '%s\n' "$want4") <(sec 4) || true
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

# ── F: fleet-bundle-import-inventory (gh-36474) ─────────────────────────────
# F1 THE FLEET ON FIXTURES. The CP body runs against a stub `docker` (the
#    registry rpc answers from a fixture) and a stub CP-side `ssh` that runs
#    each box's payload on that box's fixture tree (CP_OPS_INV_ROOT) with stub
#    systemctl/journalctl. A true box, a false box, an unreachable one, one
#    whose .env cannot be parsed, one that answers garbage, one with a bad id,
#    one whose host is an ssh option, one that hangs: one golden row each,
#    none skipped, then the summary — exactly.
# F2 NOTHING LEAKS: no canary env value, IP, hostname or path in the output.
# F3 READ-ONLY: the stubs answer only read verbs and log anything else; the
#    rpc is exactly the one read; the box functions hold no write verb; every
#    box ssh is BatchMode, under timeout, with new host keys to a temp file.
# F4 SAME RULE AS SECTION 4: the box body and the inventory's section 4 agree
#    on every fixture tree both can read (D2's two included).
# F5 the budget, F6 the registry failures, F7 through the real arm's guard,
# F8 imported_operator_owned_tokens: a number only when every operator-
#    matching token's provenance is known — stamped and unstamped workspaces,
#    the token-id key on an ownerless token, a true zero, no allowlist, a
#    broken row, a non-ASCII owner email or list entry (unknown; a plain ASCII
#    one still counts), an environ value holding a newline (read whole, so
#    unknown), and that no id or email ever reaches the SQL.
# F9 the CP's answer parser: one malformed field is never taken.
# F10 operator_email_arm, operator_email_nonprintable and signup_open, from
#    each running unit's environ: armed with signup open, armed with signup
#    off, signup off but an OIDC org set at boot, not armed, entries holding
#    bytes outside printable ASCII counted, an environ that cannot be read
#    (unknown, all three), and a flag value holding a newline (false).
FBI_REMOTE="${CP_OPS_FBI_REMOTE:-scripts/cp-ops-fleet-bundle-import.remote.sh}"
case "$FBI_REMOTE" in /*) ;; *) FBI_REMOTE="$ROOT/$FBI_REMOTE" ;; esac   # the runs below cd away
FBI="$WORK/fbi"
mkdir -p "$FBI/cpbin" "$FBI/boxbin" "$FBI/cproot/root/.ssh" "$FBI/boxes"
printf 'synthetic fixture key, not a key\n' > "$FBI/cproot/root/.ssh/barkpark_indx"
CANARY_ENV=CanaryFleetEnvValue
CANARY_EMAIL=tenant-canary@example.invalid
CANARY_TOKEN_ID=cafecafe-0000-4000-8000-00000000c0de
CANARY_LABEL=CanaryTokenLabelValue
FBI_RPC='rows = Enum.filter(BarkparkCloud.Registry.all_barkparks(), fn b -> is_binary(b.host) and b.host != "" end); Enum.each(rows, fn b -> IO.puts("cp-ops-box " <> to_string(b.id) <> " " <> b.host) end); IO.puts("cp-ops-box-count " <> Integer.to_string(length(rows)))'
printf '%s' "$FBI_RPC" > "$FBI/rpc.want"
cat > "$FBI/cpbin/docker" <<'SEOF'
#!/usr/bin/env bash
case "$1" in
  ps) [ "$*" = "ps -q --filter ancestor=cloud-control_plane:latest" ] || { echo "docker $*" >> "$FBI/violations"; exit 9; }
      [ -f "$FBI/no-container" ] || echo 0123456789ab ;;
  exec) [ "$2 $3 $4" = "0123456789ab bin/barkpark_cloud rpc" ] && [ "$#" = 5 ] && [ "$5" = "$(cat "$FBI/rpc.want")" ] \
          || { echo "docker exec: unexpected argv" >> "$FBI/violations"; exit 9; }
        echo "warning: a log line the rpc parser must ignore"
        cat "$FBI/registry.txt" ;;
  *) echo "docker $*" >> "$FBI/violations"; exit 9 ;;
esac
SEOF
cat > "$FBI/cpbin/timeout" <<'SEOF'
#!/usr/bin/env bash
[ "$1" != -k ] || shift 2
echo "$1 $2" >> "$FBI/timeout.log"
shift; exec "$@"
SEOF
# CP -> box ssh: logs its argv, then plays the box named by root@<host>.
cat > "$FBI/cpbin/ssh" <<'SEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FBI/ssh.log"
host=""
for a in "$@"; do case "$a" in root@*) host=${a#root@} ;; esac; done
[ "${*: -1}" = 'bash -c "$(cat)" fleet-box' ] || { echo "ssh: unexpected remote command" >> "$FBI/violations"; exit 9; }
b="$FBI/boxes/$host"
case "$(cat "$b/mode" 2>/dev/null)" in
  unreachable) cat > /dev/null; echo "ssh: connect to host $host port 22: Connection refused" >&2; exit 255 ;;
  hang) cat > /dev/null; exit 124 ;;
  garbage) cat > /dev/null; printf '%s\n' "fbi-flag=true $host" 'fbi-calls=7' 'fbi-oldest=2026-11-02' 'fbi-end' 'extra' ;;
  badcalls) cat > /dev/null; printf '%s\n' 'fbi-flag=true' 'fbi-calls=7x' 'fbi-oldest=2026-11-02' 'fbi-withtok=unlogged' 'fbi-opown=1' \
               'fbi-arm=yes' 'fbi-np=0' 'fbi-signup=yes' 'fbi-ids=yes' 'fbi-host-turns=2' 'fbi-host-turns-all=3' 'fbi-end' ;;
  ok) env -i PATH="$FBI/boxbin:$PATH" HOME="$b" LC_ALL=C FBI="$FBI" FBI_BOX="$b" CP_OPS_INV_ROOT="$b/root" \
        bash -c "$(cat)" fleet-box ;;
  *) cat > /dev/null; echo "ssh: no fixture for this host" >> "$FBI/violations"; exit 255 ;;
esac
SEOF
cat > "$FBI/boxbin/systemctl" <<'SEOF'
#!/usr/bin/env bash
pid=$(awk -v u="${*: -1}" '$1 == u { print $2 }' "$FBI_BOX/units" 2>/dev/null)
case "$*" in
  "is-active "*) [ -n "$pid" ] && { echo active; exit 0; }; echo inactive; exit 3 ;;
  "show -p MainPID --value "*) echo "${pid:-0}" ;;
  *) echo "systemctl $*" >> "$FBI/violations"; exit 9 ;;
esac
SEOF
cat > "$FBI/boxbin/journalctl" <<'SEOF'
#!/usr/bin/env bash
case " $* " in
  " --list-boots --no-pager ") [ -f "$FBI_BOX/boots.txt" ] || exit 1; cat "$FBI_BOX/boots.txt" ;;
  " -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since 14 days ago -o short-iso -q --no-pager ")
    [ -f "$FBI_BOX/journal.txt" ] && cat "$FBI_BOX/journal.txt"; exit 0 ;;
  *) echo "journalctl $*" >> "$FBI/violations"; exit 9 ;;
esac
SEOF
printf '#!/usr/bin/env bash\necho "docker $*" >> "$FBI/violations"; exit 9\n' > "$FBI/boxbin/docker"
cat > "$FBI/boxbin/sudo" <<'SEOF'
#!/usr/bin/env bash
[ "$1 $2" = "-u postgres" ] || { echo "sudo $*" >> "$FBI/violations"; exit 9; }
shift 2; exec "$@"
SEOF
# psql: refuses anything but a read-only session + BEGIN READ ONLY … COMMIT with
# no write verb on barkpark_prod, then answers the box body's one query from
# the box's token table, evaluated as the SQL would: tokens.tsv (TAB-separated
# id, owner, email, workspace, inserted_at, revoked_at, label; `-` is NULL)
# and prov.tsv (workspace, latest pulled_at; ISO UTC, so they compare as
# strings). A token is `stamped` when its workspace is in prov.tsv and its
# inserted_at <= that pulled_at, else `unproven`; revoked rows are left out;
# the email is lower(btrim()), and `!` instead when the SQL asks for that
# marker and the stored email has any byte outside printable ASCII. rows.txt, when present, is answered raw instead
# (a hostile row). The SQL itself was checked against a real Postgres 15.20 on
# synthetic tables when it was written; this stub holds its semantics, shape
# and the read-only contract.
cat > "$FBI/boxbin/psql" <<'SEOF'
#!/usr/bin/env bash
sql=$(cat); printf '%s\n----\n' "$sql" >> "$FBI/sql.log"
v() { echo "psql: $1" >> "$FBI/violations"; exit 3; }
case "$PGOPTIONS" in *default_transaction_read_only=on*) ;; *) v "session not read-only" ;; esac
case " $* " in *" -d barkpark_prod "*) ;; *) v "wrong db: $*" ;; esac
first=${sql%%$'\n'*}; last=${sql##*$'\n'}
[ "$first" = "BEGIN READ ONLY;" ] && [ "$last" = "COMMIT;" ] || v "not BEGIN READ ONLY … COMMIT"
printf '%s\n' "$sql" > "$FBI/sql.one"
if grep -Eiq '(^|[^a-z_])(insert|update|delete|alter|drop|create|truncate|grant|revoke|copy|call|do)([^a-z_]|$)' "$FBI/sql.one"; then v "write verb"; fi
case "$sql" in
  *"attname = 'api_token_id'"*)
    if [ -f "$FBI_BOX/chat.schema" ]; then cat "$FBI_BOX/chat.schema"; else echo unknown; fi ;;
  *"FROM host_turns h;"*)
    case "$sql" in
      *"s.execution_target = 'registered_host'"*"e.kind = 'turn_started'"*"INTERVAL '14 days'"*"a.action = 'app_token_minted' AND a.subject = h.api_token_id::text"*)
        cat "$FBI_BOX/chat.count" ;;
      *"api_token_id"*|*"audit_events"*) v "unexpected token or audit filter" ;;
      *"s.execution_target = 'registered_host'"*"e.kind = 'turn_started'"*"INTERVAL '14 days'"*"SELECT count(*)"*)
        [ -r "$FBI_BOX/chat.total" ] || exit 3
        cat "$FBI_BOX/chat.total" ;;
      *) v "unexpected host turn query" ;;
    esac ;;
  *"FROM api_tokens t LEFT JOIN prov p ON p.id = t.workspace_id LEFT JOIN users u"*)
    if [ -f "$FBI_BOX/rows.txt" ]; then cat "$FBI_BOX/rows.txt"; exit 0; fi
    [ -f "$FBI_BOX/tokens.tsv" ] && [ -f "$FBI_BOX/prov.tsv" ] || exit 3
    mark=0; case "$sql" in *"CASE WHEN u.email !~ '^[ -~]*\$' THEN '!'"*) mark=1 ;; esac
    awk -F '\t' -v mark="$mark" 'FILENAME == ARGV[1] { p[$1] = $2; next }
      $6 == "-" {
        e = ($3 == "-") ? "" : tolower($3); gsub(/^ +| +$/, "", e); if (e == "") e = "-"
        if (mark && $3 != "-" && $3 ~ /[^ -~]/) e = "!"
        st = (($4 in p) && $5 <= p[$4]) ? "stamped" : "unproven"
        print $1 " | " st " | " e
      }' "$FBI_BOX/prov.tsv" "$FBI_BOX/tokens.tsv" | sort ;;
  *) v "unexpected query" ;;
esac
SEOF
chmod +x "$FBI/cpbin/"* "$FBI/boxbin/"*
# tok DIR ID OWNER EMAIL WORKSPACE INSERTED_AT REVOKED_AT — one token row.
tok() { local d=$1; shift; printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@" "$CANARY_LABEL" >> "$d/tokens.tsv"; }
WS1=33333333-0000-4000-8000-000000000001   # stamped
WS2=33333333-0000-4000-8000-000000000002   # no stamp
OPID=11111111-0000-4000-8000-000000000001  # the operator user
TNID=11111111-0000-4000-8000-000000000002  # a tenant user
# box HOST MODE — a fixture box; its tree under boxes/HOST/root.
box() { mkdir -p "$FBI/boxes/$1/root/opt/barkpark/.slots" "$FBI/boxes/$1/root/proc"; echo "$2" > "$FBI/boxes/$1/mode"; }
BOOTS=' -1 0123456789abcdef0123456789abcdef Mon 2026-11-02 08:00:00 UTC Thu 2026-11-19 09:00:00 UTC
  0 fedcba9876543210fedcba9876543210 Thu 2026-11-19 09:01:00 UTC Thu 2026-12-10 12:00:00 UTC'
# 1: TRUE — the running slot's environ says yes; .env leaves the key unset.
box 192.0.2.11 ok
B="$FBI/boxes/192.0.2.11"
echo 'barkpark-slot@blue 501' > "$B/units"
mkdir -p "$B/root/proc/501"
printf 'BARKPARK_ALLOW_BUNDLE_IMPORT=yes\0SECRET_KEY_BASE=%s\0DATABASE_URL=postgres://bp:%s@localhost/barkpark_prod\0BARKPARK_OPERATOR_EMAILS= Ops@Example.invalid ,\0' \
  "$CANARY_ENV" "$CANARY_ENV" > "$B/root/proc/501/environ"
# One imported token owned by the operator (email, matched trimmed and
# downcased), one by a tenant (the canary email), one with no owner and an id
# off the list, all in the stamped workspace; an operator token in the
# unstamped one that is REVOKED (left out): 1.
printf '%s\t%s\n' "$WS1" 2026-11-27T10:00:01Z > "$B/prov.tsv"
tok "$B" 22222222-0000-4000-8000-000000000001 "$OPID" ' OPS@example.invalid ' "$WS1" 2026-11-01T00:00:00Z -
tok "$B" "$CANARY_TOKEN_ID" "$TNID" "$CANARY_EMAIL" "$WS1" 2026-11-01T00:00:00Z -
tok "$B" 22222222-0000-4000-8000-000000000009 - - "$WS1" 2026-11-01T00:00:00Z -
tok "$B" 22222222-0000-4000-8000-000000000003 "$OPID" ops@example.invalid "$WS2" 2026-12-01T00:00:00Z 2026-12-02T00:00:00Z
printf '%s\n' "DATABASE_URL=postgres://bp:$CANARY_ENV@localhost/barkpark_prod" > "$B/root/opt/barkpark/.env"
printf '%s\n' 'BARKPARK_PORT_OVERRIDE=4001' > "$B/root/opt/barkpark/.slots/blue.env"
printf '%s\n' "$BOOTS" > "$B/boots.txt"
cat > "$B/journal.txt" <<'JEOF'
2026-11-27T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=AAA1 workspace_slug=fixtureacme [info] POST /api/workspaces/fixtureacme/import
2026-11-27T10:00:00+0000 box start.sh[11]: 10:00:00.001 request_id=AAA1 workspace_slug=fixtureacme [info] Sent 201 in 1ms
2026-11-28T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=BBB2 [info] POST /api/workspaces/fixturebeta/import/
2026-11-28T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=CCC3 [info] POST /api/workspaces/fixtureacme/import
2026-11-28T10:00:00+0000 box start.sh[11]: 10:00:00.002 request_id=CCC3 [info] Sent 403 in 1ms
2026-11-29T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=DDD4 [info] GET /api/workspaces/fixtureacme/import
2026-11-29T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=EEE5 [info] POST /api/workspaces/fixtureacme/import/extra
2026-11-29T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=FFF6 [info] POST /api/playground
2026-11-29T10:00:00+0000 box start.sh[11]: 10:00:00.000 [info] POST /api/workspaces/no-request-id/import
2026-11-29T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=GGG7 [info] POST /api/workspaces/fixtureacme/import trailing
JEOF
# 2: FALSE — environ says TRUE (case-sensitive: false); .env says 0 and wins
# over .slots/blue.env's `on`; the boot list is the wide layout.
box 192.0.2.12 ok
B="$FBI/boxes/192.0.2.12"
echo 'barkpark-slot@blue 502' > "$B/units"
mkdir -p "$B/root/proc/502"
printf 'BARKPARK_ALLOW_BUNDLE_IMPORT=TRUE\0' > "$B/root/proc/502/environ"
printf '%s\n' 'BARKPARK_ALLOW_BUNDLE_IMPORT=0' > "$B/root/opt/barkpark/.env"
printf '%s\n' 'BARKPARK_ALLOW_BUNDLE_IMPORT=on' > "$B/root/opt/barkpark/.slots/blue.env"
printf '%s\n' 'IDX OFFSET BOOT ID FIRST ENTRY LAST ENTRY' \
  ' -1 7 a1b2c3d4e5f60718293a4b5c6d7e8f90 Fri 2026-11-20 08:00:00 UTC Thu 2026-12-10 09:00:00 UTC' > "$B/boots.txt"
# 3: UNREACHABLE.
box box-3.fleet.example.invalid unreachable
# 4: UNPARSEABLE ENV — .env is a directory grep cannot read; the running
# unit leaves the key unset; one import call.
box 192.0.2.14 ok
B="$FBI/boxes/192.0.2.14"
echo 'barkpark 504' > "$B/units"
mkdir -p "$B/root/proc/504" "$B/root/opt/barkpark/.env"
printf 'PORT=4000\0' > "$B/root/proc/504/environ"
printf '%s\n' "$BOOTS" > "$B/boots.txt"
printf '%s\n' '2026-12-01T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=HHH8 [info] POST /api/workspaces/fixtureacme/import' > "$B/journal.txt"
# 5: GARBAGE — an answer of five lines, one carrying its own address.
box 192.0.2.15 garbage
# 6: a BAD ID, and nothing running (next boot says false): unknown.
box 192.0.2.16 ok
B="$FBI/boxes/192.0.2.16"
: > "$B/units"
printf '%s\n' 'BARKPARK_ALLOW_BUNDLE_IMPORT=false' > "$B/root/opt/barkpark/.env"
printf '%s\n' "$BOOTS" > "$B/boots.txt"
# 7: a HOST that is an ssh option (never dialled). 8: HANGS (timeout's 124).
box 192.0.2.18 hang
# 9: FALSE now, but an import was answered 200 in the window (a sign): the
# counts run; provenance exists, no imported token is operator-owned: 0.
# Its email allowlist is armed and BARKPARK_SIGNUP is off.
box 192.0.2.19 ok
B="$FBI/boxes/192.0.2.19"
echo 'barkpark-slot@green 509' > "$B/units"
mkdir -p "$B/root/proc/509"
printf 'DATABASE_URL=postgres://bp:%s@localhost/barkpark_prod\0BARKPARK_OPERATOR_EMAILS=ops@example.invalid\0BARKPARK_SIGNUP=off\0' "$CANARY_ENV" > "$B/root/proc/509/environ"
printf '%s\n' 'BARKPARK_ALLOW_BUNDLE_IMPORT=off' > "$B/root/opt/barkpark/.env"
printf '%s\n' "$BOOTS" > "$B/boots.txt"
printf '%s\n' '2026-12-02T10:00:00+0000 box start.sh[11]: 10:00:00.000 request_id=JJJ1 [info] POST /api/workspaces/fixtureacme/import' \
  '2026-12-02T10:00:01+0000 box start.sh[11]: 10:00:01.000 request_id=JJJ1 [info] Sent 200 in 900ms' > "$B/journal.txt"
printf '%s\t%s\n' "$WS1" 2026-12-02T10:00:01Z > "$B/prov.tsv"
tok "$B" "$CANARY_TOKEN_ID" "$TNID" "$CANARY_EMAIL" "$WS1" 2026-11-01T00:00:00Z -
tok "$B" 22222222-0000-4000-8000-000000000009 - - "$WS2" 2026-11-01T00:00:00Z -
# 10: TRUE (.env), no import in the window (0), and NO workspace carries a
# pull_provenance stamp while an operator token exists: its provenance is
# unknown -> unknown, never 0.
box 192.0.2.20 ok
B="$FBI/boxes/192.0.2.20"
echo 'barkpark-slot@blue 510' > "$B/units"
mkdir -p "$B/root/proc/510"
printf 'DATABASE_URL=postgres://bp:%s@localhost/barkpark_prod\0BARKPARK_ALLOW_BUNDLE_IMPORT=1\0BARKPARK_OPERATOR_EMAILS=ops@example.invalid\0' "$CANARY_ENV" > "$B/root/proc/510/environ"
printf '%s\n' 'BARKPARK_ALLOW_BUNDLE_IMPORT=1' > "$B/root/opt/barkpark/.env"
printf '%s\n' "$BOOTS" > "$B/boots.txt"
: > "$B/prov.tsv"
tok "$B" 22222222-0000-4000-8000-000000000001 "$OPID" ops@example.invalid "$WS1" 2026-11-01T00:00:00Z -
# Host turn fixtures cover counts, absent tables and a failed query.
B="$FBI/boxes/192.0.2.11"
printf 'BARKPARK_OPERATOR_TOKEN_IDS= , %s ,\0' "fixture-token-ids-canary" >> "$B/root/proc/501/environ"
echo attributed > "$B/chat.schema"
echo 2 > "$B/chat.count"
echo 3 > "$B/chat.total"
B="$FBI/boxes/192.0.2.19"
printf 'BARKPARK_OPERATOR_TOKEN_IDS= , , \0' >> "$B/root/proc/509/environ"
echo attributed > "$B/chat.schema"
echo 0 > "$B/chat.count"
echo 0 > "$B/chat.total"
B="$FBI/boxes/192.0.2.20"
echo n/a > "$B/chat.schema"
echo present > "$FBI/boxes/192.0.2.14/chat.schema"
cat > "$FBI/registry.all" <<'REOF'
cp-ops-box aaaaaaaa-0000-4000-8000-000000000001 192.0.2.11
cp-ops-box aaaaaaaa-0000-4000-8000-000000000002 192.0.2.12
cp-ops-box aaaaaaaa-0000-4000-8000-000000000003 box-3.fleet.example.invalid
cp-ops-box aaaaaaaa-0000-4000-8000-000000000004 192.0.2.14
cp-ops-box aaaaaaaa-0000-4000-8000-000000000005 192.0.2.15
cp-ops-box BAD_ID;rm 192.0.2.16
cp-ops-box aaaaaaaa-0000-4000-8000-000000000007 -oProxyCommand=id
cp-ops-box aaaaaaaa-0000-4000-8000-000000000008 192.0.2.18
cp-ops-box aaaaaaaa-0000-4000-8000-000000000009 192.0.2.19
cp-ops-box aaaaaaaa-0000-4000-8000-000000000010 192.0.2.20
cp-ops-box-count 10
REOF
# fbi_run [VAR=value ...] — the CP body (FBI_BODY, else FBI_REMOTE) on the
# fixture fleet; output + exit.
fbi_run() {
  rm -f "$FBI/ssh.log" "$FBI/timeout.log"
  (cd "$WORK" && env -i PATH="$FBI/cpbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" \
    CP_OPS_FBI_ROOT="$FBI/cproot" "$@" bash -c "$(cat "${FBI_BODY:-$FBI_REMOTE}")" fleet-bundle-import-inventory 2>&1)
}
: > "$FBI/violations"
cp "$FBI/registry.all" "$FBI/registry.txt"
f_rc=0; f_out=$(fbi_run) || f_rc=$?
U3='operator_email_arm=unknown operator_email_nonprintable=unknown signup_open=unknown operator_token_ids_armed=unknown host_turns_app_tokens_14d=unknown host_turns_14d=unknown'
U6="imports_with_api_tokens_14d=unknown imported_operator_owned_tokens=unknown $U3"
FBI_WANT="instance=aaaaaaaa-0000-4000-8000-000000000001 allow_bundle_import=true import_calls_14d=3 journal_oldest=2026-11-02 imports_with_api_tokens_14d=unlogged imported_operator_owned_tokens=1 operator_email_arm=yes operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=yes host_turns_app_tokens_14d=2 host_turns_14d=3
instance=aaaaaaaa-0000-4000-8000-000000000002 allow_bundle_import=false import_calls_14d=0 journal_oldest=2026-11-20 imports_with_api_tokens_14d=n/a imported_operator_owned_tokens=n/a operator_email_arm=no operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=no host_turns_app_tokens_14d=unknown host_turns_14d=unknown
instance=aaaaaaaa-0000-4000-8000-000000000003 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
instance=aaaaaaaa-0000-4000-8000-000000000004 allow_bundle_import=unknown import_calls_14d=1 journal_oldest=2026-11-02 imports_with_api_tokens_14d=unlogged imported_operator_owned_tokens=unknown operator_email_arm=no operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=no host_turns_app_tokens_14d=unknown host_turns_14d=unknown
instance=aaaaaaaa-0000-4000-8000-000000000005 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
instance=? allow_bundle_import=unknown import_calls_14d=0 journal_oldest=2026-11-02 imports_with_api_tokens_14d=0 imported_operator_owned_tokens=unknown $U3
instance=aaaaaaaa-0000-4000-8000-000000000007 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
instance=aaaaaaaa-0000-4000-8000-000000000008 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
instance=aaaaaaaa-0000-4000-8000-000000000009 allow_bundle_import=false import_calls_14d=1 journal_oldest=2026-11-02 imports_with_api_tokens_14d=unlogged imported_operator_owned_tokens=0 operator_email_arm=yes operator_email_nonprintable=0 signup_open=no operator_token_ids_armed=no host_turns_app_tokens_14d=0 host_turns_14d=0
instance=aaaaaaaa-0000-4000-8000-000000000010 allow_bundle_import=true import_calls_14d=0 journal_oldest=2026-11-02 imports_with_api_tokens_14d=0 imported_operator_owned_tokens=unknown operator_email_arm=yes operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=no host_turns_app_tokens_14d=n/a host_turns_14d=n/a
instances=10 true=2 unknown=6 email_arm=3 email_arm_and_signup=2 token_ids_armed=1 host_turns_app_tokens=2 host_turns=3"
if [ "$f_rc" = 0 ] && [ "$f_out" = "$FBI_WANT" ]; then
  pass "F1 10 live rows -> 10 golden rows (true, false, unreachable, unparseable .env, garbage answer, bad id, ssh-option host, hang, false-with-a-200 and signup off, true-with-an-unstamped-operator-token) + summary, exit 0"
else
  fail "F1 fleet on fixtures: exit $f_rc, output differs"
  diff -u <(printf '%s\n' "$FBI_WANT") <(printf '%s\n' "$f_out") | head -30 || true
fi
ROW_RE='^instance=([a-z0-9-]{1,63}|\?) allow_bundle_import=(true|false|unknown) import_calls_14d=([0-9]+|unknown) journal_oldest=([0-9]{4}-[0-9]{2}-[0-9]{2}|unknown) imports_with_api_tokens_14d=([0-9]+|unlogged|unknown|n/a) imported_operator_owned_tokens=([0-9]+|unknown|n/a) operator_email_arm=(yes|no|unknown) operator_email_nonprintable=([0-9]+|unknown) signup_open=(yes|no|unknown) operator_token_ids_armed=(yes|no|unknown) host_turns_app_tokens_14d=([0-9]+|unknown|n/a) host_turns_14d=([0-9]+|unknown|n/a)$'
if [ "$(grep -Ecvx "$ROW_RE|instances=[0-9]+ true=[0-9]+ unknown=[0-9]+ email_arm=[0-9]+ email_arm_and_signup=[0-9]+ token_ids_armed=[0-9]+ host_turns_app_tokens=[0-9]+ host_turns=[0-9]+" <<< "$f_out")" = 0 ]; then
  pass "F1 every line is the fixed row shape or the summary"
else
  fail "F1 a line is neither the row shape nor the summary"
fi
if grep -q '^instance=aaaaaaaa-0000-4000-8000-000000000001 allow_bundle_import=true import_calls_14d=3 ' <<< "$f_out"; then
  pass "F1 the stub journal counts 3 import requests (a trailing slash included; GET, /import/extra, playground, no request_id and a trailing word not)"
else
  fail "F1 the import count from the stub journal is not 3"
fi
leak=""
for s in fixture-token-ids-canary "$CANARY_ENV" "$CANARY_EMAIL" "$CANARY_TOKEN_ID" "$CANARY_LABEL" cafecafe example.invalid Ops 192.0.2 box-3 ProxyCommand /opt/barkpark /root barkpark_indx fixtureacme AAA1 \
         a1b2c3d4e5f6 0123456789abcdef postgres 11111111-0000 22222222-0000 33333333-0000; do
  case "$f_out" in *"$s"*) leak="$leak $s" ;; esac
done
if [ -z "$leak" ]; then
  pass "F2 no canary env value, email, token id or label, operator email, IP, hostname, path, key name, slug, request/boot id, user, workspace or token id in the output"
else
  fail "F2 output leaked:$leak"
fi
if [ ! -s "$FBI/violations" ]; then
  pass "F3 read-only: docker ps + the one rpc, systemctl is-active/show, journalctl reads, psql only in a read-only session inside BEGIN READ ONLY … COMMIT with no write verb"
else
  fail "F3 a non-read call reached a stub: $(head -3 "$FBI/violations" | tr '\n' ' ')"
fi
nd=$(wc -l < "$FBI/ssh.log" | tr -d ' ')
if [ "$nd" = 9 ] && ! grep -q 'ProxyCommand' "$FBI/ssh.log" \
   && [ "$(grep -c -- '-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/[^ ]*/known_hosts '"$FBI"'/cproot/root/.ssh/known_hosts -o LogLevel=ERROR root@' "$FBI/ssh.log")" = 9 ] \
   && ! grep -q "UserKnownHostsFile=$FBI/cproot" "$FBI/ssh.log" \
   && [ "$(grep -cx '45 ssh' "$FBI/timeout.log")" = 9 ]; then
  pass "F3 9 boxes dialled (the ssh-option host never), each BatchMode under timeout 45, new host keys to a temp file before the CP's known_hosts"
else
  fail "F3 box ssh: $nd dialled; $(head -2 "$FBI/ssh.log" | tr '\n' ' ')"
fi
sed -n '/^# ── the box body/,/^# ── the CP side/p' "$FBI_REMOTE" > "$WORK/fbi-box.sh"
# A FILE into a FILE, counted (no grep -q on a pipe: under pipefail its early
# exit SIGPIPEs the producer and the 141 would read as "no match"). sudo/psql
# are allowed in fbi_ro_sql ALONE, which must pin both read-only switches; a
# `>` that is not >/dev/null, >&2 or SQL's json -> / ->> is a write.
FBI_WRITE_RE='(^|[^a-z_])(rm|mv|cp|tee|dd|install|mkdir|touch|chmod|chown|kill|psql|sudo|docker|curl|sed -i)( |$)|systemctl (start|stop|restart|reload|enable|disable|kill)|(^|[^A-Za-z_])(INSERT|UPDATE|DELETE|ALTER|DROP|CREATE|TRUNCATE|GRANT|COPY)([^A-Za-z_]|$)'
fbi_writes() { # fbi_writes FILE — hit count over FILE's code, fbi_ro_sql excluded
  grep -v '^ *#' "$1" | sed '/^fbi_ro_sql() {$/,/^}$/d' \
    | sed -e 's#[0-9]*>/dev/null##g' -e 's#>&2##g' -e 's#->>##g' -e 's#->##g' > "$1.code" || true
  grep -Ec "$FBI_WRITE_RE|>" "$1.code" || true
}
nw=$(fbi_writes "$WORK/fbi-box.sh")
printf '%s\n' 'fbi_x() {' '  systemctl restart barkpark' '  echo x > "$R/opt/barkpark/.env"' "  echo 'UPDATE api_tokens SET x = 1;' | fbi_ro_sql db" '}' > "$WORK/fbi-box.planted"
np=$(fbi_writes "$WORK/fbi-box.planted")
sed -n '/^fbi_ro_sql() {$/,/^}$/p' "$WORK/fbi-box.sh" > "$WORK/fbi-ro.sh"
if [ "$(grep -c '^fbi_box() {$' "$WORK/fbi-box.sh.code")" = 1 ] && [ "$nw" = 0 ] && [ "$np" = 3 ] \
   && grep -q 'BEGIN READ ONLY;' "$WORK/fbi-ro.sh" && grep -q 'default_transaction_read_only=on' "$WORK/fbi-ro.sh"; then
  pass "F3 the box functions carry no write verb, no SQL write and no file redirect; fbi_ro_sql pins BEGIN READ ONLY + a read-only session (control: 3 of 3 planted writes caught)"
else
  fail "F3 the box-function write scan: $nw hit(s) in the box body, $np of 3 in the planted control"
fi
# F4 — the box body alone on a tree, against the inventory's section 4.
fbi_box_on() { # fbi_box_on BOXDIR [ROOT]
  (cd "$WORK" && env -i PATH="$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$1" \
    CP_OPS_INV_ROOT="${2:-$1/root}" bash -c "set -uo pipefail
$(cat "$WORK/fbi-box.sh")
fbi_box" 2>&1)
}
# The section-4 lines of an inventory run, folded by the box body's rule. A
# slot with no .slots/<slot>.env is not a source (its unit cannot boot without
# its EnvironmentFile=): section 4 prints it unknown, the box body skips it.
sec4_verdict() {
  sed -n '/^== 4\. /,$p' <<< "$1" | grep '^allow_bundle_import\[' | grep -v 'slot not installed)$' | awk '
    / *=true / || /=true$/ { t = 1 } /=unknown/ { u = 1 } END { print (t ? "true" : (u ? "unknown" : "false")) }'
}
mkdir -p "$FBI/d2box"
echo 'barkpark-slot@blue 4242' > "$FBI/d2box/units"
for spec in "192.0.2.11|$FBI/boxes/192.0.2.11|" "192.0.2.12|$FBI/boxes/192.0.2.12|" "192.0.2.16|$FBI/boxes/192.0.2.16|" \
            "D2 root|$FBI/d2box|$FX/root" "D2 root4|$FBI/d2box|$FX/root4"; do
  IFS='|' read -r label bdir broot <<< "$spec"
  mine=$(fbi_box_on "$bdir" "${broot:-$bdir/root}" | sed -n 's/^fbi-flag=//p')
  theirs=$(cd "$WORK" && env -i PATH="$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$bdir" \
    CP_OPS_INV_ROOT="${broot:-$bdir/root}" bash -c "$(cat "$ROOT/$INV_REMOTE")" guerrilla-operator-inventory 2>&1) || true
  theirs=$(sec4_verdict "$theirs")
  if [ -n "$mine" ] && [ "$mine" = "$theirs" ]; then
    pass "F4 $label: box body says $mine, the inventory's section 4 folds to $theirs"
  else
    fail "F4 $label: box body '$mine', section 4 '$theirs'"
  fi
done
: > "$FBI/violations"   # the inventory's own psql/sudo reads hit the refusing stubs above; not this arm's
# F4 control: the inventory reads a directory .env as "key unset" (false); the
# box body says unknown — the one deliberate difference, fail-closed.
mkdir -p "$FBI/dirbox/root/opt/barkpark/.env" "$FBI/dirbox/root/proc/9"
echo 'barkpark 9' > "$FBI/dirbox/units"; printf 'PORT=1\0' > "$FBI/dirbox/root/proc/9/environ"
d_inv=$(cd "$WORK" && env -i PATH="$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$FBI/dirbox" \
  CP_OPS_INV_ROOT="$FBI/dirbox/root" bash -c "$(cat "$ROOT/$INV_REMOTE")" guerrilla-operator-inventory 2>&1) || true
: > "$FBI/violations"
if [ "$(fbi_box_on "$FBI/dirbox" | sed -n 's/^fbi-flag=//p')" = unknown ] \
   && grep -qx 'allow_bundle_import\[next boot, barkpark.service\]=false (from .env)' <<< "$d_inv"; then
  pass "F4 a .env grep cannot read is unknown in the box body; the inventory's dotenv_of reads the same tree as unset (false)"
else
  fail "F4 a .env grep cannot read did not come out unknown"
fi
# A .env that IS a regular file but grep cannot read (exit 2, an I/O error):
# unknown too, not "key unset". The false box's tree, a grep that fails on .env.
mkdir -p "$FBI/grep2"
REAL_GREP=$(command -v grep)
printf '#!/usr/bin/env bash\ncase "${*: -1}" in */.env) echo "grep: simulated I/O error" >&2; exit 2 ;; esac\nexec "%s" "$@"\n' "$REAL_GREP" > "$FBI/grep2/grep"
chmod +x "$FBI/grep2/grep"
g_flag=$(cd "$WORK" && env -i PATH="$FBI/grep2:$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$FBI/boxes/192.0.2.12" \
  CP_OPS_INV_ROOT="$FBI/boxes/192.0.2.12/root" bash -c "set -uo pipefail
$(cat "$WORK/fbi-box.sh")
fbi_box" 2>&1 | sed -n 's/^fbi-flag=//p')
if [ "$g_flag" = unknown ] && [ "$(fbi_box_on "$FBI/boxes/192.0.2.12" | sed -n 's/^fbi-flag=//p')" = false ]; then
  pass "F4 grep exit 2 on a regular .env: unknown (the same tree reads false when grep can read it)"
else
  fail "F4 grep exit 2 on a regular .env gave '$g_flag', want unknown"
fi
# F8 — imported_operator_owned_tokens, the box body alone on variants of box 1.
# A number only when every operator-matching token's provenance is known.
opown_on() { fbi_box_on "$1" | tee -a "$FBI/e8.out" | sed -n 's/^fbi-opown=//p'; }
E8V="mixed tokid tokoff zero newer nows unset hostile ascii emsp nbsp listuc listnbsp idnbsp nlafter nlbefore nlnone"
for v in $E8V; do
  rm -rf "$FBI/v-$v"; cp -R "$FBI/boxes/192.0.2.11" "$FBI/v-$v"; : > "$FBI/v-$v/tokens.tsv"
done
# env_of V [KEY=VALUE ...] — box variant V's running environ: the flag, the DB, then these.
env_of() { local d="$FBI/v-$1/root/proc/501/environ"; shift
  printf '%s\0' BARKPARK_ALLOW_BUNDLE_IMPORT=yes DATABASE_URL=postgres://bp:x@localhost/barkpark_prod "$@" > "$d"; }
# mixed: one stamped and one UNSTAMPED workspace (an import that stamped
# nothing: no dataset in its manifest, or a failed stamp write), an operator
# token in each -> unknown, never 1.
tok "$FBI/v-mixed" 22222222-0000-4000-8000-000000000001 "$OPID" ops@example.invalid "$WS1" 2026-11-01T00:00:00Z -
tok "$FBI/v-mixed" 22222222-0000-4000-8000-000000000004 "$OPID" ops@example.invalid "$WS2" 2026-11-01T00:00:00Z -
tok "$FBI/v-mixed" "$CANARY_TOKEN_ID" "$TNID" "$CANARY_EMAIL" "$WS1" 2026-11-01T00:00:00Z -
# tokid: an OWNERLESS token whose own id is on BARKPARK_OPERATOR_TOKEN_IDS
# (listed upper-case, beside a junk entry), in the stamped workspace with
# inserted_at <= pulled_at -> counted: 1. tokoff: the same token, the list
# naming another id -> 0.
for v in tokid tokoff; do
  tok "$FBI/v-$v" 22222222-0000-4000-8000-00000000000f - - "$WS1" 2026-11-27T10:00:00Z -
  tok "$FBI/v-$v" "$CANARY_TOKEN_ID" "$TNID" "$CANARY_EMAIL" "$WS2" 2026-11-01T00:00:00Z -
done
env_of tokid "BARKPARK_OPERATOR_TOKEN_IDS= 22222222-0000-4000-8000-00000000000F ,junk'id"
env_of tokoff BARKPARK_OPERATOR_TOKEN_IDS=22222222-0000-4000-8000-0000000000aa
# zero: no workspace stamped anywhere and NO operator-matching token (a tenant
# token, an ownerless one off the id list) -> 0, a true zero.
: > "$FBI/v-zero/prov.tsv"
tok "$FBI/v-zero" "$CANARY_TOKEN_ID" "$TNID" "$CANARY_EMAIL" "$WS2" 2026-11-01T00:00:00Z -
tok "$FBI/v-zero" 22222222-0000-4000-8000-000000000009 - - "$WS2" 2026-11-01T00:00:00Z -
env_of zero BARKPARK_OPERATOR_EMAILS=ops@example.invalid BARKPARK_OPERATOR_TOKEN_IDS=22222222-0000-4000-8000-0000000000aa
# newer: an operator token in the stamped workspace but NEWER than its latest
# stamp (a later import may have stamped nothing) -> unknown. nows: an
# operator token in no workspace -> unknown.
tok "$FBI/v-newer" 22222222-0000-4000-8000-000000000001 "$OPID" ops@example.invalid "$WS1" 2026-11-28T00:00:00Z -
tok "$FBI/v-nows" 22222222-0000-4000-8000-000000000001 "$OPID" ops@example.invalid - 2026-11-01T00:00:00Z -
for v in mixed newer nows; do env_of "$v" BARKPARK_OPERATOR_EMAILS=ops@example.invalid; done
# unset: both allowlists unset (legacy "admin suffices"): no operator set -> unknown.
env_of unset
cp "$FBI/boxes/192.0.2.11/tokens.tsv" "$FBI/v-unset/tokens.tsv"
# hostile: a row whose email carried a newline (psql -A prints it raw):
# unknown, not a guess.
printf '%s\n' "22222222-0000-4000-8000-000000000001 | stamped | ops@example" \
  ".invalid" > "$FBI/v-hostile/rows.txt"
# Fail closed on non-ASCII: an owner email or an allowlist entry with any byte
# outside printable ASCII -> unknown. ascii is the control: the same operator
# token, plain ASCII email, counted: 1.
EMSP=$'\xe2\x80\x83'; NBSP=$'\xc2\xa0'; AUC=$'\xc3\x85'; ALC=$'\xc3\xa5'
tok "$FBI/v-ascii" 22222222-0000-4000-8000-000000000001 "$OPID" ops@example.invalid "$WS1" 2026-11-01T00:00:00Z -
tok "$FBI/v-emsp" 22222222-0000-4000-8000-000000000001 "$OPID" "ops@example.invalid$EMSP" "$WS1" 2026-11-01T00:00:00Z -
tok "$FBI/v-nbsp" 22222222-0000-4000-8000-000000000001 "$OPID" "ops@example.invalid$NBSP" "$WS1" 2026-11-01T00:00:00Z -
tok "$FBI/v-listuc" 22222222-0000-4000-8000-000000000001 "$OPID" "${ALC}se@example.invalid" "$WS1" 2026-11-01T00:00:00Z -
tok "$FBI/v-listnbsp" 22222222-0000-4000-8000-000000000001 "$OPID" ops@example.invalid "$WS1" 2026-11-01T00:00:00Z -
tok "$FBI/v-idnbsp" 22222222-0000-4000-8000-00000000000f - - "$WS1" 2026-11-27T10:00:00Z -
for v in ascii emsp nbsp; do env_of "$v" BARKPARK_OPERATOR_EMAILS=ops@example.invalid; done
env_of listuc "BARKPARK_OPERATOR_EMAILS=${AUC}SE@example.invalid"
env_of listnbsp "BARKPARK_OPERATOR_EMAILS=ops@example.invalid$NBSP"
env_of idnbsp "BARKPARK_OPERATOR_TOKEN_IDS=22222222-0000-4000-8000-00000000000f$NBSP"
# An environ value holding a newline is read whole (runtime.exs splits it on
# "," and trims each entry, so boss is listed): boss owns an UNPROVEN token, so
# nlafter (`ops@…,⏎boss@…`) and nlbefore (`ops@…⏎,boss@…`) are unknown, never
# 0 from a value cut at its newline. nlnone is the control: the same list with
# no newline and no boss, the same tokens -> 0.
BOSS=11111111-0000-4000-8000-000000000003
for v in nlafter nlbefore nlnone; do
  tok "$FBI/v-$v" 22222222-0000-4000-8000-000000000005 "$BOSS" boss@example.invalid "$WS2" 2026-11-01T00:00:00Z -
done
env_of nlafter "BARKPARK_OPERATOR_EMAILS=ops@example.invalid,"$'\n'"boss@example.invalid"
env_of nlbefore "BARKPARK_OPERATOR_EMAILS=ops@example.invalid"$'\n'",boss@example.invalid"
env_of nlnone BARKPARK_OPERATOR_EMAILS=ops@example.invalid
rm -f "$FBI/sql.log" "$FBI/e8.out"
for spec in "v-mixed|unknown" "v-tokid|1" "v-tokoff|0" "v-zero|0" "v-newer|unknown" "v-nows|unknown" \
            "v-unset|unknown" "v-hostile|unknown" "v-ascii|1" "v-emsp|unknown" "v-nbsp|unknown" \
            "v-listuc|unknown" "v-listnbsp|unknown" "v-idnbsp|unknown" \
            "v-nlafter|unknown" "v-nlbefore|unknown" "v-nlnone|0" "boxes/192.0.2.11|1" "boxes/192.0.2.19|0" "boxes/192.0.2.20|unknown"; do
  got=$(opown_on "$FBI/${spec%%|*}")
  if [ -d "$FBI/${spec%%|*}/root" ] && [ "$got" = "${spec#*|}" ]; then
    pass "F8 imported_operator_owned_tokens on ${spec%%|*}: ${spec#*|}"
  else
    fail "F8 imported_operator_owned_tokens on ${spec%%|*}: got '$got', want ${spec#*|}"
  fi
done
e8_leaks() { # e8_leaks FILE — the canaries and ids found in FILE, and any line off the answer shape
  local s
  for s in fixture-token-ids-canary "$CANARY_EMAIL" "$CANARY_TOKEN_ID" "$CANARY_LABEL" cafecafe example.invalid 11111111-0000 22222222-0000 33333333-0000 junk; do
    grep -qF -- "$s" "$1" && printf ' %s' "$s"
  done
  [ "$(grep -Ecv '^fbi-(flag|calls|oldest|withtok|opown|arm|np|signup|ids|host-turns(-all)?)=[a-z0-9/-]+$|^fbi-end$' "$1")" = 0 ] || printf ' off-shape'
}
leak=$(e8_leaks "$FBI/e8.out")
{ cat "$FBI/e8.out"; echo "fbi-opown=$CANARY_TOKEN_ID"; } > "$FBI/e8.planted"
if [ -s "$FBI/e8.out" ] && [ -z "$leak" ] && [ "$(e8_leaks "$FBI/e8.planted")" = " $CANARY_TOKEN_ID cafecafe" ]; then
  pass "F8 no canary email, token id or label, operator email, user, workspace or token id in any box answer (control: a planted canary id is caught)"
else
  fail "F8 a box answer leaked:$leak"
fi
if [ -s "$FBI/sql.log" ] && ! grep -Eq "22222222|junk|example\.invalid|'[0-9a-f-]{36}'" "$FBI/sql.log" \
   && [ ! -s "$FBI/violations" ]; then
  pass "F8 no operator id, email or list entry ever reaches the SQL; every batch read-only"
else
  fail "F8 SQL inlining/read-only: $(head -2 "$FBI/violations" 2>/dev/null | tr '\n' ' ')"
fi
# F10 — operator_email_arm, operator_email_nonprintable, signup_open: the box
# body alone on variants of box 1, one running unit each (blue, pid 501).
F10V="open off oidc none blank np nponly unread flagnl"
for v in $F10V; do
  rm -rf "$FBI/a-$v"; cp -R "$FBI/boxes/192.0.2.11" "$FBI/a-$v"
done
# envf V [KEY=VALUE ...] — box variant V's running environ: these keys only.
envf() { local d="$FBI/a-$1/root/proc/501/environ"; shift; : > "$d"; [ "$#" = 0 ] || printf '%s\0' "$@" > "$d"; }
envf open BARKPARK_OPERATOR_EMAILS=ops@example.invalid
envf off BARKPARK_OPERATOR_EMAILS=ops@example.invalid BARKPARK_SIGNUP=off
envf oidc BARKPARK_OPERATOR_EMAILS=ops@example.invalid BARKPARK_SIGNUP=0 BARKPARK_OIDC_BOOTSTRAP_ORG=fixtureorg
envf none BARKPARK_SIGNUP=false
envf blank "BARKPARK_OPERATOR_EMAILS= , ," BARKPARK_SIGNUP=Off
# np: two entries of three hold a byte outside printable ASCII (a control
# byte, a high byte); the third is plain, so the list is armed.
envf np "BARKPARK_OPERATOR_EMAILS=ops@example.invalid,x"$'\x7f'"@example.invalid, y"$'\xff'"@example.invalid "
# nponly: the only entry holds a newline: armed or not cannot be told.
envf nponly "BARKPARK_OPERATOR_EMAILS="$'\n'
# unread: the unit runs but its environ is not a readable file.
rm -f "$FBI/a-unread/root/proc/501/environ"; mkdir -p "$FBI/a-unread/root/proc/501/environ"
# flagnl: a flag value holding a newline is not one of 1|true|yes|on (false,
# as runtime.exs reads it), where a read cut at the newline would say true.
envf flagnl "BARKPARK_ALLOW_BUNDLE_IMPORT=yes"$'\n'"1"
auth_on() { fbi_box_on "$1" | sed -n -e 's/^fbi-arm=/arm=/p' -e 's/^fbi-np=/np=/p' -e 's/^fbi-signup=/signup=/p' | tr '\n' ' '; }
for spec in "open|arm=yes np=0 signup=yes" "off|arm=yes np=0 signup=no" "oidc|arm=yes np=0 signup=yes" \
            "none|arm=no np=0 signup=no" "blank|arm=no np=0 signup=yes" "np|arm=yes np=2 signup=yes" \
            "nponly|arm=unknown np=1 signup=yes" "unread|arm=unknown np=unknown signup=unknown"; do
  got=$(auth_on "$FBI/a-${spec%%|*}")
  if [ "$got" = "${spec#*|} " ]; then
    pass "F10 ${spec%%|*}: ${spec#*|}"
  else
    fail "F10 ${spec%%|*}: got '$got', want '${spec#*|}'"
  fi
done
got=$(fbi_box_on "$FBI/a-flagnl" | sed -n 's/^fbi-flag=//p')
if [ "$got" = false ] && [ "$(fbi_box_on "$FBI/a-open" | sed -n 's/^fbi-flag=//p')" = false ] \
   && [ "$(fbi_box_on "$FBI/boxes/192.0.2.11" | sed -n 's/^fbi-flag=//p')" = true ]; then
  pass "F10 a flag value holding a newline reads false (control: box 1's yes reads true)"
else
  fail "F10 a flag value holding a newline gave '$got', want false"
fi
# F9 — the CP's answer parser, one field at a time: a box answer where ONLY
# fbi-calls is malformed (7x; every other line valid) must not be taken. The
# control loosens that one field's pattern in a copy of the CP body and shows
# the same answer then prints 7x — so a loosened single-field parser reds F9.
box 192.0.2.21 badcalls
printf '%s\n' 'cp-ops-box aaaaaaaa-0000-4000-8000-000000000021 192.0.2.21' 'cp-ops-box-count 1' > "$FBI/registry.txt"
E9_ROW="instance=aaaaaaaa-0000-4000-8000-000000000021 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6"
m_rc=0; m_out=$(fbi_run) || m_rc=$?
sed 's/fbi-calls=(\[0-9\]{1,9}|unknown)\$/fbi-calls=([^ ]+)$/' "$FBI_REMOTE" > "$WORK/fbi-loose.sh"
l_out=$(FBI_BODY="$WORK/fbi-loose.sh" fbi_run) || true
if [ "$m_rc" = 0 ] && [ "$m_out" = "$E9_ROW
instances=1 true=0 unknown=1 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0" ] && ! cmp -s "$FBI_REMOTE" "$WORK/fbi-loose.sh" \
   && grep -q ' import_calls_14d=7x ' <<< "$l_out"; then
  pass "F9 only fbi-calls malformed (7x): import_calls_14d=unknown, the answer not taken (control: a loosened calls pattern prints 7x)"
else
  fail "F9 a malformed fbi-calls: got '$(head -1 <<< "$m_out")'; loosened control '$(head -1 <<< "$l_out")'"
fi
cp "$FBI/registry.all" "$FBI/registry.txt"
# F11 — the token-id list in the running environ.
envf open "BARKPARK_OPERATOR_TOKEN_IDS= , fixture-token-ids-canary , "
envf blank "BARKPARK_OPERATOR_TOKEN_IDS= , , "
envf np "BARKPARK_OPERATOR_TOKEN_IDS=fixture-token-ids-canary,"$'\n'
for spec in "open|yes" "blank|no" "none|no" "np|unknown" "unread|unknown"; do
  answer=$(fbi_box_on "$FBI/a-${spec%%|*}")
  if grep -qx "fbi-ids=${spec#*|}" <<< "$answer" && ! grep -q 'fixture-token-ids-canary' <<< "$answer"; then
    pass "F11 token-id list on ${spec%%|*}: ${spec#*|}"
  else
    fail "F11 token-id list on ${spec%%|*}: expected ${spec#*|} and no canary"
  fi
done

# F12 — the host turn count from the box database.
for spec in "11|2" "19|0" "20|n/a" "14|unknown"; do
  answer=$(fbi_box_on "$FBI/boxes/192.0.2.${spec%%|*}")
  if grep -qx "fbi-host-turns=${spec#*|}" <<< "$answer"; then
    pass "F12 host app-token turns on fixture ${spec%%|*}: ${spec#*|}"
  else
    fail "F12 host app-token turns on fixture ${spec%%|*}: expected ${spec#*|}"
  fi
done
for spec in "11|3" "19|0" "20|n/a" "14|unknown"; do
  answer=$(fbi_box_on "$FBI/boxes/192.0.2.${spec%%|*}")
  if grep -qx "fbi-host-turns-all=${spec#*|}" <<< "$answer"; then
    pass "F13 registered-host turns on fixture ${spec%%|*}: ${spec#*|}"
  else
    fail "F13 registered-host turns on fixture ${spec%%|*}: expected ${spec#*|}"
  fi
done
B="$FBI/boxes/192.0.2.19"
echo present > "$B/chat.schema"
answer=$(fbi_box_on "$B")
echo attributed > "$B/chat.schema"
if grep -qx 'fbi-host-turns-all=0' <<< "$answer" && grep -qx 'fbi-host-turns=unknown' <<< "$answer"; then
  pass "F13 registered-host turns on a lease schema without token attribution: 0"
else
  fail "F13 registered-host turns on a lease schema without token attribution: expected 0"
fi
if grep -qx 'instances=10 true=2 unknown=6 email_arm=3 email_arm_and_signup=2 token_ids_armed=1 host_turns_app_tokens=2 host_turns=3' <<< "$f_out"; then
  pass "F13 fleet summary counts one armed token-id list, two app-token turns and three registered-host turns"
else
  fail "F13 fleet summary counts"
fi

# F5 — the budget: every row still prints (unknown), nothing is dialled, red.
b_rc=0; b_out=$(fbi_run CP_OPS_FBI_BUDGET=3) || b_rc=$?
if [ "$b_rc" = 1 ] && [ "$(grep -c '^instance=.* allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown imports_with_api_tokens_14d=unknown imported_operator_owned_tokens=unknown '"$U3"'$' <<< "$b_out")" = 10 ] \
   && grep -qx 'fleet-bundle-import-inventory: BUDGET-SPENT (3s; the rows after it print unknown)' <<< "$b_out" \
   && [ "$(tail -1 <<< "$b_out")" = 'instances=10 true=0 unknown=10 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0' ] && [ ! -s "$FBI/ssh.log" ]; then
  pass "F5 budget spent: all 10 rows print unknown (none skipped), BUDGET-SPENT, summary, exit 1"
else
  fail "F5 budget (exit $b_rc): $(tail -3 <<< "$b_out" | tr '\n' ' ')"
fi
# F6 — registry failures: one line, no summary of zero, exit 1.
for spec in "no-container|fleet-bundle-import-inventory: NO-CONTROL-PLANE-CONTAINER" \
            "no-key|fleet-bundle-import-inventory: WARM-POOL-KEY-MISSING (the CP has no barkpark_indx)" \
            "no-count|fleet-bundle-import-inventory: REGISTRY-UNPARSED (no row count)"; do
  cp "$FBI/registry.all" "$FBI/registry.txt"; rm -f "$FBI/no-container"
  case "${spec%%|*}" in
    no-container) : > "$FBI/no-container" ;;
    no-key) mv "$FBI/cproot/root/.ssh/barkpark_indx" "$FBI/indx.away" ;;
    no-count) grep -v '^cp-ops-box-count' "$FBI/registry.all" > "$FBI/registry.txt" ;;
  esac
  e_rc=0; e_out=$(fbi_run) || e_rc=$?
  [ ! -f "$FBI/indx.away" ] || mv "$FBI/indx.away" "$FBI/cproot/root/.ssh/barkpark_indx"
  if [ "$e_rc" = 1 ] && [ "$e_out" = "${spec#*|}" ]; then
    pass "F6 ${spec%%|*}: '${spec#*|}', no rows, no summary, exit 1"
  else
    fail "F6 ${spec%%|*} (exit $e_rc): $e_out"
  fi
done
rm -f "$FBI/no-container"
sed 's/^cp-ops-box-count 10$/cp-ops-box-count 11/' "$FBI/registry.all" > "$FBI/registry.txt"
e_rc=0; e_out=$(fbi_run) || e_rc=$?
if [ "$e_rc" = 1 ] && [ "$(grep -c '^instance=' <<< "$e_out")" = 10 ] \
   && grep -qx 'fleet-bundle-import-inventory: REGISTRY-INCOMPLETE (rows read 10, row count says 11)' <<< "$e_out"; then
  pass "F6 a row count above the rows read: every row read still prints, REGISTRY-INCOMPLETE, exit 1"
else
  fail "F6 row count mismatch (exit $e_rc): $(tail -2 <<< "$e_out" | tr '\n' ' ')"
fi
echo 'cp-ops-box-count 0' > "$FBI/registry.txt"
e_rc=0; e_out=$(fbi_run) || e_rc=$?
if [ "$e_rc" = 1 ] && [ "$e_out" = 'fleet-bundle-import-inventory: NO-LIVE-INSTANCES (nothing to check)
instances=0 true=0 unknown=0 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0' ]; then
  pass "F6 zero live rows is red (nothing to check is not a pass)"
else
  fail "F6 zero live rows (exit $e_rc): $e_out"
fi
# F7 — the real arm: F1's report passes the guard verbatim; a canary does not.
fleet_emit() {
  env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 \
    DEPLOY_SSH_KEY=dummy-key CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    CP_OPS_STUB_EMIT="$1" CP_OPS_STUB_EMIT_ERR="${2:-}" \
    bash "$RUNNER" fleet-bundle-import-inventory < /dev/null 2>&1
}
FPRE=$(fleet_emit '') || true
rc=0; out=$(fleet_emit "$f_out") || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$FPRE
$f_out" ] && grep -q '^--- stdin: scripts/cp-ops-fleet-bundle-import.remote.sh (byte-identical)$' <<< "$FPRE"; then
  pass "F7 the arm streams the CP body byte-identical; F1's report passes the real guard verbatim, exit 0"
else
  fail "F7 F1's report through the arm (exit $rc)"; grep '^SECRET-GUARD' <<< "$out" | head -3 || true
fi
FCANARY='instance=KMQVWXYZgjqvyzKMQVWXYZgjqvyzKMQVWXYZgjqvyz allow_bundle_import=true'
rc=0; out=$(fleet_emit "$FCANARY" "stderr $CANARY") || rc=$?
if [ "$rc" = 1 ] && [[ "$out" != *KMQV* ]] && shapes_ok "$out" \
   && grep -Eq '^SECRET-GUARD: 2 line\(s\) withheld \(stdout 1 of [0-9]+, stderr 1 of 1\); remote exit 0$' <<< "$out"; then
  pass "F7 a 32+ run on stdout and on stderr: both withheld by the shared guard, no canary byte, exit 1"
else
  fail "F7 canary through the arm (exit $rc): $(grep 'SECRET-GUARD' <<< "$out" | tail -1)"
fi
# F11 the running token-id list. F12 the host turn counts and schema states.

# ── G: cp-set-platform-admin-ids ────────────────────────────────────────────
# The real arm, end to end, through an EXECUTING ssh (the remote body runs
# under bash with stdin passed through) on a fixture control plane:
# $CP_OPS_PAI_ROOT/opt/barkpark/cloud/.env. Stub docker/systemctl/service/
# docker-compose log any call (none may happen: the arm restarts nothing) and a
# stub date pins the backup's timestamp. A CANARY id is the secret; it must
# appear in no output, no stub log and not in the golden.
#   G1 added: a fresh line; every original byte kept; a backup equal to before.
#   G2 the same value again: unchanged, no backup, the file not rewritten.
#   G3 replaced: a different value, the line in the middle among CRLF, tab,
#      quote and non-ASCII lines; the rest byte-identical; a backup.
#   G4 an invalid or empty secret: refused at the runner, ssh never called.
#   G5 refusals on the control plane leave the file and the directory alone.
#   G6 the guard: ssh failure, an inconsistent answer, an id or a 32+ run on
#      stderr; the body re-checks the value itself.
#   G7 the canary is nowhere: outputs (bash -x and remote xtrace included),
#      stub logs, the golden; nothing restarted; the output shape is fixed.
PAI="$WORK/pai"
mkdir -p "$PAI/bin" "$PAI/root/opt/barkpark/cloud"
PAI_ENV="$PAI/root/opt/barkpark/cloud/.env"
PAI_CANARY=c4a11a7e-5e1f-4d1d-9c0d-ca7a12ee0001
PAI_OTHER1=0f0e0d0c-0b0a-4909-8807-060504030201
PAI_OTHER2=AABBCCDD-EEFF-4011-8022-334455667788
PAI_STAMP=20261210T120000Z
cat > "$PAI/bin/ssh" <<'SEOF'
#!/usr/bin/env bash
# Executing ssh: runs the remote command under bash, stdin passed through.
{ printf 'ssh'; printf ' %q' "$@"; echo; } >> "$PAI_LOG/argv"
env >> "$PAI_LOG/env"
[ ! -f "$PAI_FX/ssh-fail" ] || { echo "ssh: connect to host cp.example.invalid port 22: refused" >&2; exit 255; }
if [ "${PAI_REMOTE_XTRACE:-}" = 1 ]; then exec bash -x -c "${!#}"; fi
exec bash -c "${!#}"
SEOF
for b in docker docker-compose systemctl service; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$PAI_LOG/restart"\nexit 0\n' "$b" > "$PAI/bin/$b"
done
cat > "$PAI/bin/date" <<'SEOF'
#!/usr/bin/env bash
[ "$*" = "-u +%Y%m%dT%H%M%SZ" ] || { echo "STUB-DATE-UNEXPECTED $*"; exit 9; }
cat "$PAI_FX/stamp"
SEOF
chmod +x "$PAI/bin/"*
mkdir -p "$PAI/fx"
printf '%s\n' "$PAI_STAMP" > "$PAI/fx/stamp"
# The fixture env file's lines that are NOT ours: a comment naming the key, a
# quoted value, a tab, a CRLF line, non-ASCII, a blank line — and no line feed
# after the last one.
printf '%s\n' '# control plane env (fixture)' '# PLATFORM_ADMIN_USER_IDS=11111111-1111-1111-1111-111111111111' \
  'DATABASE_URL="ecto://u:fixturepw@db/cp"' 'PLATFORM_ADMIN_EMAILS=' > "$PAI/pre.txt"
printf 'X_TAB=a\tb\r\nX_UTF8=bl\303\245b\303\246r\n\nPORT_BLUE=4101' > "$PAI/post.txt"
pai_fresh() {
  rm -rf "${PAI:?}/log" "${PAI:?}/tmp" "${PAI:?}/home"
  mkdir -p "$PAI/log" "$PAI/tmp" "$PAI/home"
  rm -f "$PAI/fx/ssh-fail"
}
ALL_PAI_OUT="$WORK/pai-all-out.txt"; : > "$ALL_PAI_OUT"
ALL_PAI_LOG="$WORK/pai-all-log.txt"; : > "$ALL_PAI_LOG"
# pai_run [VAR=value ...] — the real arm through the executing stubs.
pai_run() {
  local rc=0 out
  pai_fresh
  # shellcheck disable=SC2086 # PAI_BASH_FLAGS is a flag list, split on purpose
  out=$(env -i PATH="$PAI/bin:$PATH" HOME="$PAI/home" TMPDIR="$PAI/tmp" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    PAI_FX="$PAI/fx" PAI_LOG="$PAI/log" CP_OPS_PAI_ROOT="$PAI/root" "$@" \
    bash ${PAI_BASH_FLAGS:-} "$RUNNER" cp-set-platform-admin-ids < /dev/null 2>&1) || rc=$?
  printf '%s\n' "$out" >> "$ALL_PAI_OUT"
  cat "$PAI/log/"* >> "$ALL_PAI_LOG" 2>/dev/null || true
  printf '%s\n=== exit %d' "$out" "$rc"
}
pai_want() { printf 'ids=%s\nenv_line=%s\nbackup=%s\nresult=%s\n=== exit %s' "$@"; }
# pai_backups — the backup files beside the env file, one per line.
pai_backups() { (cd "$PAI/root/opt/barkpark/cloud" && for f in .env.pre-admin-ids.*; do [ -e "$f" ] && echo "$f"; done; true); }
pai_clear_backups() { rm -f "$PAI/root/opt/barkpark/cloud/.env.pre-admin-ids."*; }
# pai_dir — every name in the env file's directory, one per line (dotfiles too).
pai_dir() { (cd "$PAI/root/opt/barkpark/cloud" && for f in .[!.]* *; do [ -e "$f" ] || [ -L "$f" ] && echo "$f"; done; true); }
# pai_mode FILE — the permission bits, octal (GNU stat, else BSD stat).
pai_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# G1 — added.
cat "$PAI/pre.txt" "$PAI/post.txt" > "$PAI_ENV"; chmod 640 "$PAI_ENV"
cp "$PAI_ENV" "$PAI/orig1"
{ cat "$PAI/orig1"; printf '\nPLATFORM_ADMIN_USER_IDS=%s\n' "$PAI_CANARY"; } > "$PAI/want1"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" = "$(pai_want 1 added yes ok 0)" ] && cmp -s "$PAI_ENV" "$PAI/want1" \
   && [ "$(pai_backups)" = ".env.pre-admin-ids.$PAI_STAMP" ] \
   && cmp -s "$PAI_ENV.pre-admin-ids.$PAI_STAMP" "$PAI/orig1"; then
  pass "G1 one valid id -> env_line=added, the line appended after a line feed for the unterminated last line, a backup equal to before"
else
  fail "G1 added: $(tr '\n' ' ' <<< "$out") backups=[$(pai_backups | tr '\n' ' ')]"
  diff <(od -c "$PAI/want1") <(od -c "$PAI_ENV") | head -10 || true
fi
if [ "$(head -c "$(wc -c < "$PAI/orig1")" "$PAI_ENV" | cksum)" = "$(cksum < "$PAI/orig1")" ]; then
  pass "G1 every original byte kept, in place (CRLF, tab, quotes, non-ASCII)"
else
  fail "G1 an original byte changed"
fi
m1=$(pai_mode "$PAI_ENV"); mb=$(pai_mode "$PAI_ENV.pre-admin-ids.$PAI_STAMP")
if [ "$m1" = 640 ] && [ "$mb" = 640 ]; then
  pass "G1 the env file and its backup keep the file's mode ($m1)"
else
  fail "G1 modes: env $m1, backup $mb (want 640)"
fi
g1_dir=$(pai_dir)
if grep -qv -E '^\.env(\.pre-admin-ids\.[0-9TZ]+)?$' <<< "$g1_dir"; then
  fail "G1 left a stray file beside the env file: $(pai_dir | tr '\n' ' ')"
else
  pass "G1 no temp file left beside the env file"
fi

# G2 — the same value again: unchanged, nothing written, no backup.
pai_clear_backups
cp -p "$PAI_ENV" "$PAI/after1"
touch -t 202001010000 "$PAI_ENV"; touch -t 202001010001 "$PAI/mtime-ref"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" = "$(pai_want 1 unchanged no ok 0)" ] && cmp -s "$PAI_ENV" "$PAI/after1" \
   && [ -z "$(pai_backups)" ] && [ -z "$(find "$PAI_ENV" -newer "$PAI/mtime-ref")" ] \
   && [ "$(pai_mode "$PAI_ENV")" = 640 ]; then
  pass "G2 the same id again -> env_line=unchanged, backup=no, the file not rewritten (mtime kept)"
else
  fail "G2 unchanged: $(tr '\n' ' ' <<< "$out") backups=[$(pai_backups | tr '\n' ' ')]"
fi

# G3 — replaced, the line in the middle.
pai_clear_backups
{ cat "$PAI/pre.txt"; printf 'PLATFORM_ADMIN_USER_IDS=%s\n' "$PAI_CANARY"; cat "$PAI/post.txt"; } > "$PAI_ENV"
cp "$PAI_ENV" "$PAI/orig3"
{ cat "$PAI/pre.txt"; printf 'PLATFORM_ADMIN_USER_IDS=%s,%s\n' "$PAI_OTHER1" "$PAI_OTHER2"; cat "$PAI/post.txt"; } > "$PAI/want3"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_OTHER1,$PAI_OTHER2")
if [ "$out" = "$(pai_want 2 replaced yes ok 0)" ] && cmp -s "$PAI_ENV" "$PAI/want3" \
   && [ "$(pai_backups)" = ".env.pre-admin-ids.$PAI_STAMP" ] \
   && cmp -s "$PAI_ENV.pre-admin-ids.$PAI_STAMP" "$PAI/orig3"; then
  pass "G3 a different value (2 ids, mixed case) -> env_line=replaced; every other line byte-identical; a backup equal to before"
else
  fail "G3 replaced: $(tr '\n' ' ' <<< "$out")"
  diff <(od -c "$PAI/want3") <(od -c "$PAI_ENV") | head -10 || true
fi
# And back to the canary: the line replaced again, the old value gone.
pai_clear_backups
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" = "$(pai_want 1 replaced yes ok 0)" ] && cmp -s "$PAI_ENV" "$PAI/orig3"; then
  pass "G3 replaced back -> the file equals its first state byte for byte"
else
  fail "G3 replaced back: $(tr '\n' ' ' <<< "$out")"
fi
pai_clear_backups

# G4 — invalid secrets: refused at the runner, ssh never called.
cp -p "$PAI_ENV" "$PAI/before4"
g4_bad=0
for spec in "empty|" "word|admin" "trailing-comma|$PAI_CANARY," "leading-comma|,$PAI_CANARY" \
            "double-comma|$PAI_CANARY,,$PAI_OTHER1" "space|$PAI_CANARY, $PAI_OTHER1" \
            "padded| $PAI_CANARY" "no-hyphens|c4a11a7e5e1f4d1d9c0dca7a12ee0001" \
            "braces|{$PAI_CANARY}" "short|c4a11a7e-5e1f-4d1d-9c0d-ca7a12ee000" \
            "long|${PAI_CANARY}0" "not-hex|g4a11a7e-5e1f-4d1d-9c0d-ca7a12ee0001" \
            "inject|$PAI_CANARY;id" "subst|\$(id)" "newline|$PAI_CANARY
$PAI_OTHER1" "trailing-newline|$PAI_CANARY
" "semicolon-list|$PAI_CANARY;$PAI_OTHER1"; do
  out=$(pai_run "PLATFORM_ADMIN_USER_IDS=${spec#*|}")
  if [ "$out" != "$(pai_want 0 unchanged no refused:invalid-secret 1)" ] || [ -e "$PAI/log/argv" ] \
     || ! cmp -s "$PAI_ENV" "$PAI/before4" || [ -n "$(pai_backups)" ]; then
    fail "G4 ${spec%%|*}: $(tr '\n' ' ' <<< "$out") ssh-called=$([ -e "$PAI/log/argv" ] && echo yes || echo no)"
    g4_bad=1
  fi
done
out=$(pai_fresh; env -i PATH="$PAI/bin:$PATH" HOME="$PAI/home" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid PAI_FX="$PAI/fx" PAI_LOG="$PAI/log" CP_OPS_PAI_ROOT="$PAI/root" \
  bash "$RUNNER" cp-set-platform-admin-ids < /dev/null 2>&1; echo "=== exit $?")
if [ "$out" != "$(pai_want 0 unchanged no refused:invalid-secret 1)" ] || [ -e "$PAI/log/argv" ]; then
  fail "G4 unset (not in the env at all): $(tr '\n' ' ' <<< "$out")"; g4_bad=1
fi
[ "$g4_bad" = 1 ] || pass "G4 18 invalid/empty/unset secrets -> ids=0 env_line=unchanged backup=no result=refused:invalid-secret, exit 1, ssh never called, file untouched"

# G5 — refusals on the control plane: the file and its directory untouched.
g5_bad=0 TAB=$'\t'
for spec in "duplicate-lines|PLATFORM_ADMIN_USER_IDS=$PAI_OTHER1
PLATFORM_ADMIN_USER_IDS=$PAI_OTHER2" \
            "nonstandard-line|export PLATFORM_ADMIN_USER_IDS=$PAI_OTHER1" \
            "nonstandard-line|PLATFORM_ADMIN_USER_IDS=$PAI_OTHER1
  PLATFORM_ADMIN_USER_IDS = $PAI_OTHER2" \
            "nonstandard-line|${TAB}export PLATFORM_ADMIN_USER_IDS=x"; do
  { cat "$PAI/pre.txt"; printf '%s\n' "${spec#*|}"; cat "$PAI/post.txt"; } > "$PAI_ENV"
  cp -p "$PAI_ENV" "$PAI/before5"
  out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
  if [ "$out" != "$(pai_want 1 unchanged no "refused:${spec%%|*}" 1)" ] || ! cmp -s "$PAI_ENV" "$PAI/before5" \
     || [ -n "$(pai_backups)" ] || [ "$(pai_dir)" != .env ]; then
    fail "G5 ${spec%%|*}: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
  fi
done
cp "$PAI/orig1" "$PAI_ENV"
: > "$PAI_ENV.pre-admin-ids.$PAI_STAMP"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" != "$(pai_want 1 unchanged no refused:backup-exists 1)" ] || ! cmp -s "$PAI_ENV" "$PAI/orig1" \
   || [ -s "$PAI_ENV.pre-admin-ids.$PAI_STAMP" ] || [ "$(pai_dir | wc -l | tr -d ' ')" != 2 ]; then
  fail "G5 backup-exists: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
fi
pai_clear_backups
mv "$PAI_ENV" "$PAI/real.env"; ln -s "$PAI/real.env" "$PAI_ENV"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" != "$(pai_want 1 unchanged no refused:env-file-is-symlink 1)" ] || ! cmp -s "$PAI/real.env" "$PAI/orig1" || [ ! -L "$PAI_ENV" ]; then
  fail "G5 env-file-is-symlink: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
fi
rm -f "$PAI_ENV"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" != "$(pai_want 1 unchanged no refused:no-env-file 1)" ] || [ -e "$PAI_ENV" ] || [ -n "$(pai_dir)" ]; then
  fail "G5 no-env-file: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
fi
mv "$PAI/real.env" "$PAI_ENV"
[ "$g5_bad" = 1 ] || pass "G5 duplicate, export, spaced, indented, backup-exists, symlink, missing -> refused:<word>, exit 1, nothing written or created"

# G6 — the hop and the guard.
pai_fresh; touch "$PAI/fx/ssh-fail"
rc=0; out=$(env -i PATH="$PAI/bin:$PATH" HOME="$PAI/home" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid PAI_FX="$PAI/fx" PAI_LOG="$PAI/log" CP_OPS_PAI_ROOT="$PAI/root" \
  PLATFORM_ADMIN_USER_IDS="$PAI_CANARY" bash "$RUNNER" cp-set-platform-admin-ids < /dev/null 2>&1) || rc=$?
rm -f "$PAI/fx/ssh-fail"
printf '%s\n' "$out" >> "$ALL_PAI_OUT"; cat "$PAI/log/"* >> "$ALL_PAI_LOG"
out=$(printf '%s\n=== exit %d' "$out" "$rc")
want="$(printf 'ids=1\nenv_line=unknown\nbackup=unknown\nresult=refused:cp-hop-failed\n== stderr (ssh and the remote body; line numbers count from 1 again) ==\nssh: connect to host cp.example.invalid port 22: refused\n=== exit 1')"
if [ "$out" = "$want" ] && cmp -s "$PAI_ENV" "$PAI/orig1"; then
  pass "G6 ssh fails -> env_line=unknown backup=unknown result=refused:cp-hop-failed, ssh's stderr under its own heading, exit 1"
else
  fail "G6 ssh failure: $(tr '\n' ' ' <<< "$out")"
fi
# The report stub (the golden's ssh) answers what a test asks for.
pai_stub() {
  local rc=0 out
  out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid CP_OPS_STUB_SIDE="$WORK/side.txt" PLATFORM_ADMIN_USER_IDS="$PAI_CANARY,$PAI_OTHER1" "$@" \
    bash "$RUNNER" cp-set-platform-admin-ids < /dev/null 2>&1) || rc=$?
  printf '%s\n' "$out" >> "$ALL_PAI_OUT"
  printf '%s\n=== exit %d' "$out" "$rc"
}
g6_bad=0
for spec in "added-without-backup|env_line=added\nbackup=no\nresult=ok|0|cp-answer-inconsistent" \
            "ok-with-nonzero-exit|env_line=added\nbackup=yes\nresult=ok|1|cp-answer-inconsistent" \
            "refused-with-zero-exit|env_line=unchanged\nbackup=no\nresult=refused:no-env-file|0|cp-answer-inconsistent" \
            "refused-claiming-a-change|env_line=added\nbackup=yes\nresult=refused:write-failed|1|cp-answer-inconsistent" \
            "extra-line|env_line=added\nbackup=yes\nresult=ok\n$PAI_CANARY|0|cp-hop-failed" \
            "value-echoed|$PAI_CANARY|0|cp-hop-failed"; do
  IFS='|' read -r name ans arc word <<< "$spec"
  out=$(pai_stub CP_OPS_STUB_PAI_OUT="$ans" CP_OPS_STUB_PAI_RC="$arc")
  [ "$out" = "$(pai_want 2 unknown unknown "refused:$word" 1)" ] || { fail "G6 $name: $(tr '\n' ' ' <<< "$out")"; g6_bad=1; }
done
out=$(pai_stub CP_OPS_STUB_PAI_OUT='env_line=unchanged\nbackup=yes\nresult=refused:write-failed' CP_OPS_STUB_PAI_RC=1)
[ "$out" = "$(pai_want 2 unchanged yes refused:write-failed 1)" ] || { fail "G6 refused after the backup: $(tr '\n' ' ' <<< "$out")"; g6_bad=1; }
[ "$g6_bad" = 1 ] || pass "G6 an answer that disagrees with itself or the exit status, an extra or echoed line -> refused, the CP's stdout never printed"
UPPER_CANARY=$(printf '%s' "$PAI_CANARY" | tr 'a-f' 'A-F')
for e in "warning: $PAI_CANARY" "warning: $UPPER_CANARY"; do
  out=$(pai_stub CP_OPS_STUB_EMIT_ERR="$e")
  if [ "$out" = "$(pai_want 2 added yes refused:stderr-withheld 1)" ]; then
    pass "G6 an id on stderr ($( [ "$e" = "warning: $PAI_CANARY" ] && echo lower || echo upper) case) -> stderr dropped whole, result=refused:stderr-withheld, exit 1"
  else
    fail "G6 id on stderr: $(tr '\n' ' ' <<< "$out")"
  fi
done
# An id on stderr AND an answer that is refused before the stderr-withheld
# step (a motd on stdout; an answer that disagrees with itself): the early
# report must not print the stderr either.
for spec in "unexpected stdout|garbage|0|cp-hop-failed" \
            "an answer that does not match|env_line=added\nbackup=no\nresult=ok|0|cp-answer-inconsistent"; do
  IFS='|' read -r name ans arc word <<< "$spec"
  out=$(pai_stub CP_OPS_STUB_PAI_OUT="$ans" CP_OPS_STUB_PAI_RC="$arc" CP_OPS_STUB_EMIT_ERR="warning: $PAI_CANARY")
  if [ "$out" = "$(pai_want 2 unknown unknown "refused:$word" 1)" ] && [[ "$out" != *"$PAI_CANARY"* ]]; then
    pass "G6 an id on stderr with $name -> stderr dropped before the early report, result=refused:$word, exit 1"
  else
    fail "G6 id on stderr with $name: the early report printed stderr or the wrong lines: $(grep -c . <<< "$out") lines, canary $([[ "$out" == *"$PAI_CANARY"* ]] && echo PRINTED || echo absent)"
  fi
done
out=$(pai_stub CP_OPS_STUB_EMIT_ERR='token KMQVWXYZgjqvyzKMQVWXYZgjqvyzKMQVWXYZgjqvyz')
if grep -Eq '^SECRET-GUARD: line 1 withheld \(stderr; len [0-9]+; ctrl 0; reasons: b64url32,b64std40\)$' <<< "$out" \
   && grep -Eq '^SECRET-GUARD: 1 line\(s\) withheld \(stdout 0 of 4, stderr 1 of 1\); remote exit 0$' <<< "$out" \
   && [[ "$out" != *KMQV* ]] && [[ "$out" == *"=== exit 1" ]] && shapes_ok "$out"; then
  pass "G6 a 32+ run on stderr -> withheld by the shared per-line guard (stderr kept apart), exit 1"
else
  fail "G6 guard on stderr: $(tr '\n' ' ' <<< "$out")"
fi
out=$(pai_stub CP_OPS_STUB_EMIT_ERR='Warning: Permanently added the host key.')
if [ "$out" = "$(printf 'ids=2\nenv_line=added\nbackup=yes\nresult=ok\n== stderr (ssh and the remote body; line numbers count from 1 again) ==\nWarning: Permanently added the host key.\n=== exit 0')" ]; then
  pass "G6 a clean stderr line prints under its own heading, after the four lines"
else
  fail "G6 clean stderr: $(tr '\n' ' ' <<< "$out")"
fi
# The body alone re-checks the value it reads.
PAI_BODY="$WORK/pai-body.sh"
awk '/^  cp-set-platform-admin-ids\)$/ {a=1} a && /# cp-set-platform-admin-ids: control-plane hop/ {b=1} b && /^    . 2> "\$PAI_DIR\/err"\) \|\| pai_rc=\$\?$/ {exit} b {print}' "$SCRIPT" > "$PAI_BODY"
g6b_bad=0
[ "$(wc -l < "$PAI_BODY" | tr -d ' ')" -gt 40 ] || { fail "G6 could not extract the CP body ($(wc -l < "$PAI_BODY") lines)"; g6b_bad=1; }
cp "$PAI/orig1" "$PAI_ENV"
for v in "" "x" "$PAI_CANARY," "$PAI_CANARY;id"; do
  out=$(printf '%s\n' "$v" | env -i PATH="$PAI/bin:$PATH" PAI_FX="$PAI/fx" PAI_LOG="$PAI/log" CP_OPS_PAI_ROOT="$PAI/root" bash -c "$(cat "$PAI_BODY")"; echo "=== exit $?")
  if [ "$out" != "$(printf 'env_line=unchanged\nbackup=no\nresult=refused:cp-invalid-value\n=== exit 1')" ] || ! cmp -s "$PAI_ENV" "$PAI/orig1"; then
    fail "G6 body fed [$v]: $(tr '\n' ' ' <<< "$out")"; g6b_bad=1
  fi
done
[ "$g6b_bad" = 1 ] || pass "G6 the CP body alone refuses an empty or malformed line 1 (cp-invalid-value), file untouched"

# G7 — nowhere: the canary, restarts; and the output's shape.
for flags in "-x" ""; do
  cp "$PAI/orig1" "$PAI_ENV"; pai_clear_backups
  if [ -n "$flags" ]; then out=$(PAI_BASH_FLAGS=-x pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
  else out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY" SHELLOPTS=xtrace PAI_REMOTE_XTRACE=1); fi
  if [[ "$out" == *"result=ok"* ]] && [[ "$out" != *"$PAI_CANARY"* ]] && cmp -s "$PAI_ENV" "$PAI/want1"; then
    pass "G7 under ${flags:-SHELLOPTS=xtrace + remote bash -x}: result=ok, the canary in no trace line"
  else
    fail "G7 trace (${flags:-SHELLOPTS}): canary or result missing: $(grep -c . <<< "$out") lines"
  fi
done
pai_clear_backups
leak=""
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$ALL_PAI_OUT" && leak="$leak outputs"
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$ALL_PAI_LOG" && leak="$leak stub-logs(argv/env)"
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$GOLDEN" && leak="$leak golden"
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$WORK/actual.txt" && leak="$leak this-run's-golden-cases"
if [ -z "$leak" ] && [ -s "$ALL_PAI_OUT" ] && [ -s "$ALL_PAI_LOG" ]; then
  pass "G7 the canary id is in no output, no ssh argv or env log, not in the golden"
else
  fail "G7 the canary id leaked into:${leak:- (nothing captured: the check measured nothing)}"
fi
# The control for the line above: the env log DOES hold the runner's env, so
# grep would see a value that reached it.
if LC_ALL=C grep -aqF -- "CP_OPS_PAI_ROOT=$PAI/root" "$ALL_PAI_LOG"; then
  pass "G7 control: the stub env log carries the run's env (a leaked value would be found)"
else
  fail "G7 control: the stub env log is empty of the run's env"
fi
if [ ! -e "$PAI/log/restart" ] && ! LC_ALL=C grep -aqE '^(docker|docker-compose|systemctl|service) ' "$ALL_PAI_LOG"; then
  pass "G7 nothing restarted: no docker, docker-compose, systemctl or service call in any run"
else
  fail "G7 a restart-class command was called"
fi
if grep -v '^ *#' "$PAI_BODY" | LC_ALL=C grep -nwE '(docker|systemctl|service|compose|kill|reboot)' > /dev/null; then
  fail "G7 the CP body names a restart-class command"
else
  pass "G7 the CP body names no docker/systemctl/service/compose/kill/reboot"
fi
bad_lines=$(grep -vE '^(ids=[0-9]+|env_line=(added|replaced|unchanged|unknown)|backup=(yes|no|unknown)|result=(ok|refused:[a-z][a-z-]*))$' "$ALL_PAI_OUT" \
  | grep -vE '^(== stderr \(ssh and the remote body; line numbers count from 1 again\) ==|ssh: connect to host cp\.example\.invalid port 22: refused|Warning: Permanently added the host key\.|SECRET-GUARD: .*)$' \
  | grep -vE '^\+' || true)
if [ -z "$bad_lines" ]; then
  pass "G7 every output line of every run is one of the fixed shapes (or a stderr/guard line a test planted)"
else
  fail "G7 unexpected output lines: $(head -3 <<< "$bad_lines" | tr '\n' ' ')"
fi

if [ "$FAILS" -gt 0 ]; then
  echo "cp-ops.test.sh: $FAILS FAILED"; exit 1
fi
echo "cp-ops.test.sh: all green"
