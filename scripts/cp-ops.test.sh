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
#      #36464 made the second hop use the CP root's persistent known_hosts.
#      Every choice option must also be exercised by at least one case.
#   D  guerrilla-operator-inventory (gh-36444): its ROUTES == the router's
#      operator routes; its remote body on a fixture box; the secret guard.
#   E  cloud-admin-token-match (gh-36474): one answer line, end to end through
#      executing stubs, with a canary token whose value and hash never print.
#   F  fleet-bundle-import-inventory (gh-36474): its CP body on a fixture
#      fleet (stub docker, ssh, systemctl, journalctl); read-only; the guard.
#   H  fleet-list-cloud-admin-token: the real arm end to end on a fixture
#      fleet and guerrilla (executing stub ssh, docker, systemctl, psql, flock):
#      one row per box, exactly the env-source writes it may make (with
#      backups, every other byte kept), no token, hash or id anywhere.
#   G  cp-set-platform-admin-ids: the one env line on a fixture control plane,
#      added / unchanged / replaced, everything else byte-identical, a backup;
#      refusals; the guard; a canary id that never prints.
#   I  fleet-operator-route-usage (gh-36502): the real arm end to end on two
#      fixture boxes: per-token operator requests where the journal can
#      attribute them, `unknown` where it cannot, tenancy counts, the two
#      fixed ids only, read-only, no token, hash or id anywhere.
#   J  every scripts/cp-ops-fleet-*.remote.sh dials boxes with the CP root's
#      persistent known_hosts and UpdateHostKeys=no, never a temp-dir
#      known_hosts (static, with a control).
#   K  guerrilla-revoke-stale-admin and its -plan (#36474): the real arms end
#      to end on a fixture guerrilla: exactly 2 rows among the decoys, the
#      revoke through the app's stub, idempotent, count != 2 refused, nothing
#      that could identify a token printed, the strict-all guard.
#   L  the workflow step's own `run:` block, executed: exit 78 WITH a verdict
#      is green and puts the verdict in the job summary; a write arm's refusal,
#      a real error, and 78 with no verdict stay red.
#   M  cloud-autoupdate-audit: the real arm end to end (executing ssh, a stub
#      docker playing the rpc): the fixed lines, input refused before ssh, no
#      free text, red on an unreadable audit table, rows=0 green, and the rpc
#      read-only with statement logging off (static, with controls).
#   N  api/start.sh's one-shot arms load the ACTIVE slot's build root (and
#      refuse when that slot is not at HEAD); guerrilla-agent-health-token
#      runs the mint under nice -n 19 and names the withheld lines with one
#      class= word of its own, never the mint's text.
#   O  guerrilla-barkifact-sweep-dry-run (#36382): the real arm end to end on
#      a fixture guerrilla: the one dry-run command (no --apply anywhere, under
#      nice and timeout), an extra argument or any input refused before ssh,
#      only report-shaped lines leave the box, a non-dry-run head fails.
#   P  tilkobling-prove: `ja` only on ssh's exit 0, never on what it prints;
#      `nei` and red for one host or both; two lines out and nothing else.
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
# ok/bad (PASS/FAIL counters), harness_tmpdir, harness_cleanup, harness_finish.
# shellcheck source=/dev/null
. "$ROOT/scripts/lib/harness.sh"
WORKFLOW="${CP_OPS_WORKFLOW:-.github/workflows/cp-ops.yml}"
SCRIPT="${CP_OPS_SCRIPT:-scripts/cp-ops.sh}"
RUNNER="${CP_OPS_RUNNER:-$SCRIPT}"
GOLDEN="scripts/fixtures/cp-ops/golden.txt"

# No scratch dir is a setup refusal: exit 2, as for the interpreter guard.
harness_tmpdir cp-ops-test || exit 2
WORK="$TMP"
# EXIT: a run that stops before one of its two deliberate ends (the --regen
# write, the final verdict) is a CRASH and exits 70, whatever $? says. bash 3.2
# (macOS /bin/bash) under `set -eu` runs this trap with $? = 0 after an unbound
# variable and then exits 0, so keeping $? alone would still mask that crash.
# A non-zero $? is kept as it is. This trap replaces harness_tmpdir's and
# removes the scratch dir through harness_cleanup.
CP_OPS_TEST_END=0
cp_ops_test_exit() {
  local rc=$?
  harness_cleanup
  if [ "$rc" = 0 ] && [ "$CP_OPS_TEST_END" != 1 ]; then
    echo "cp-ops.test.sh: CRASHED before the end (exit status lost; an unbound variable under set -u?) — failing" >&2
    rc=70
  fi
  exit "$rc"
}
trap cp_ops_test_exit EXIT
# The self-check below runs this file with CP_OPS_TEST_SELF_CRASH=1: it must
# crash right here, on an unbound variable, and exit non-zero.
# shellcheck disable=SC2154 # unset on purpose
if [ "${CP_OPS_TEST_SELF_CRASH:-}" = 1 ]; then : "$cp_ops_test_unbound_on_purpose"; fi
# stub_check BIN TOOL... — each stub is executable and is the one PATH finds
# first with BIN in front; a stub that is not is a setup failure, never a
# verdict (the real tool would answer instead). Top level only: exit 1.
stub_check() {
  local bin="$1" t
  shift
  for t in "$@"; do
    [ -x "$bin/$t" ] || { echo "cp-ops.test.sh: setup failed: stub $bin/$t is not executable" >&2; exit 1; }
    # hash -r first: a tool this shell already ran is otherwise answered from
    # bash's command hash, not looked up again on the new PATH.
    [ "$(hash -r; PATH="$bin:$PATH" command -v "$t")" = "$bin/$t" ] \
      || { echo "cp-ops.test.sh: setup failed: $t does not resolve to the stub $bin/$t" >&2; exit 1; }
  done
}
# differs A B — true only when cmp says the files DIFFER (exit 1); identical
# (0) or a cmp that could not read them (>1) is false, so a control that wants
# a difference can never pass on a missing file.
differs() {
  local c=0
  cmp -s "$1" "$2" || c=$?
  [ "$c" = 1 ]
}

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
mkdir -p "$STUB" || exit 1
cat > "$STUB/ssh" <<'STUBEOF' || exit 1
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
  'bash -c "$(cat)" guerrilla-hash') hop=cp ;;
  *"' guerrilla-box"|*"' guerrilla-box-plan") hop=guerrilla-box ;;
  *"# cp-set-platform-admin-ids: control-plane hop"*) hop=pai ;;
  'bash -c "$(cat)" cloud-autoupdate-audit box='*) hop=cpa ;;
  true) hop=reach ;;
esac
if [ -n "$hop" ]; then exec 3>> "$CP_OPS_STUB_SIDE"; else exec 3>&1; fi
printf '>>> ssh argc=%d\n' "$#" >&3
i=0
for a in "$@"; do printf -- '--- argv[%d]\n%s\n' "$i" "$a" >&3; i=$((i + 1)); done
# stdin goes to a file beside this stub, inside the harness scratch dir: the
# subject runs under env -i, so a bare mktemp would write outside it.
in=$(mktemp "${0%/*}/../ssh-stdin.XXXXXX") || { echo STUB-SSH-MKTEMP-FAILED; exit 9; }
cat > "$in" || { rm -f "$in"; echo STUB-SSH-STDIN-UNREADABLE; exit 9; }
known=""
for f in deploy/site-runtime-install.sh scripts/cp-ops-operator-inventory.remote.sh \
         scripts/cp-ops-fleet-bundle-import.remote.sh scripts/cp-ops-fleet-operator-token-ids.remote.sh \
         scripts/cp-ops-fleet-route-usage.remote.sh scripts/cp-ops-revoke-stale-admin.remote.sh \
         scripts/cp-ops-cloud-autoupdate-audit.remote.sh; do
  if [ -s "$in" ] && cmp -s "$in" "$f"; then known="$f"; break; fi
done
if [ -n "$known" ]; then
  echo "--- stdin: $known (byte-identical)" >&3
elif [ "$hop" = guerrilla-box ]; then
  # fleet-list-cloud-admin-token's guerrilla hop: the hash line's SHAPE, then
  # whether the rest is the remote body, byte for byte.
  l1=$(head -n 1 "$in"); shape="NOT 64 lowercase hex"
  [[ "$l1" =~ ^[0-9a-f]{64}$ ]] && shape="64 lowercase hex"
  rest="NOT the remote body"
  tail -n +2 "$in" | cmp -s - scripts/cp-ops-fleet-operator-token-ids.remote.sh \
    && rest="scripts/cp-ops-fleet-operator-token-ids.remote.sh (byte-identical)"
  printf -- '--- stdin: line 1 is %s (value not shown); the rest is %s\n' "$shape" "$rest" >&3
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
# fleet-list-cloud-admin-token's guerrilla box: CP_OPS_STUB_OTI_G, default the
# success word of the mode its role word names (added, or would-add for -plan).
if [ "$hop" = guerrilla-box ]; then
  d=added; case "${!#}" in *-plan) d=would-add ;; esac
  printf 'oti-result=%s\noti-other=%s\noti-end\n' "${CP_OPS_STUB_OTI_G:-$d}" "${CP_OPS_STUB_OTI_GO:-0}"; exit 0
fi
# cp-set-platform-admin-ids: the control plane's answer, CP_OPS_STUB_PAI_OUT
# through printf %b (default: a fresh line added), exit CP_OPS_STUB_PAI_RC;
# CP_OPS_STUB_EMIT_ERR on stderr as below.
if [ "$hop" = pai ]; then
  printf '%b\n' "${CP_OPS_STUB_PAI_OUT:-env_line=added\nbackup=yes\nresult=ok}"
  [ -z "${CP_OPS_STUB_EMIT_ERR:-}" ] || printf '%b\n' "$CP_OPS_STUB_EMIT_ERR" >&2
  exit "${CP_OPS_STUB_PAI_RC:-0}"
fi
# tilkobling-prove: the login fails (exit 255) on the hosts CP_OPS_STUB_REACH_NO
# names. Both answers print, on stdout and stderr, what the arm must not repeat;
# the failing one even claims `cloud=ja`.
if [ "$hop" = reach ]; then
  h=${*: -2:1}
  case " ${CP_OPS_STUB_REACH_NO:-} " in
    *" ${h#root@} "*)
      printf 'cloud=ja\nguerrilla=ja\n'; echo "$h: Permission denied (publickey)." >&2; exit 255 ;;
  esac
  echo REMOTE-BANNER; echo REMOTE-BANNER >&2; exit 0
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
chmod +x "$STUB/ssh" || exit 1
stub_check "$STUB" ssh
# The synthetic token the stub's control plane "holds" (no trailing newline:
# the hash is of the token's bytes, as ApiToken.hash_token/1 takes them).
CANARY_TOKEN=bpk_canaryCloudHeldAdminTokenQ7Zx0x9Lm3Vt
printf '%s' "$CANARY_TOKEN" > "$STUB/canary-token" || exit 1
CANARY_HASH=$(printf '%s' "$CANARY_TOKEN" | sha256sum); CANARY_HASH=${CANARY_HASH%% *}
# Stub timeout (fleet-bundle-import-inventory caps its hop with one): prints
# its own argv up to the command, then runs the command — the stub ssh above.
# A hop whose stdout the arm captures (fleet-list-cloud-admin-token's guerrilla
# hops) gets this line on the side channel instead, as the ssh stub does.
cat > "$STUB/timeout" <<'STUBEOF' || exit 1
#!/usr/bin/env bash
pre=""
[ "$1" != -k ] || { pre="-k $2 "; shift 2; }
case "${!#}" in
  'bash -c "$(cat)" guerrilla-hash'|*"' guerrilla-box"|*"' guerrilla-box-plan") exec 3>> "$CP_OPS_STUB_SIDE" ;;
  'bash -c "$(cat)" cloud-autoupdate-audit box='*) exec 3>> "$CP_OPS_STUB_SIDE" ;;
  *) exec 3>&1 ;;
esac
printf '>>> timeout %s%s\n' "$pre" "$1" >&3
exec 3>&-
shift
exec "$@"
STUBEOF
chmod +x "$STUB/timeout" || exit 1
stub_check "$STUB" timeout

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
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= BOX= \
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
  run_case tilkobling-prove/ok tilkobling-prove NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id'
  run_case tilkobling-prove/cloud-nei tilkobling-prove CP_OPS_STUB_REACH_NO=cp.example.invalid
  run_case tilkobling-prove/guerrilla-nei tilkobling-prove CP_OPS_STUB_REACH_NO=guerrilla.example.invalid
  run_case tilkobling-prove/empty-host tilkobling-prove GUERRILLA_HOST=
  run_case guerrilla-db-probe/ok guerrilla-db-probe NEEDLE='$(ignored)'
  run_case guerrilla-operator-inventory/ok guerrilla-operator-inventory NEEDLE='$(ignored)' UNIT='x;id'
  run_case guerrilla-agent-health-token/ok guerrilla-agent-health-token NEEDLE='$(ignored)' UNIT='x;id'
  run_case guerrilla-revoke-stale-admin-plan/ok guerrilla-revoke-stale-admin-plan NEEDLE='$(ignored)' UNIT='x;id' BOX_IP='10.0.0.7;id'
  run_case guerrilla-revoke-stale-admin/ok guerrilla-revoke-stale-admin NEEDLE='$(ignored)' UNIT='x;id' BOX_IP='10.0.0.7;id'
  run_case guerrilla-barkifact-sweep-dry-run/ok guerrilla-barkifact-sweep-dry-run
  run_case guerrilla-barkifact-sweep-dry-run/input-refused guerrilla-barkifact-sweep-dry-run NEEDLE=apply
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
  run_case fleet-bundle-import-inventory/min-version fleet-bundle-import-inventory MIN_VERSION=0.2.42.100 \
    'CP_OPS_STUB_EMIT_ESC=box=0a1b2c3d version=0.2.42.100\nbox=1b2c3d4e version=0.2.42.94\nbox=2c3d4e5f version=unknown\ninstances=3 true=0 unknown=0 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0'
  run_case fleet-bundle-import-inventory/bad-min-version fleet-bundle-import-inventory 'MIN_VERSION=0.2.42;id'
  run_case fleet-list-cloud-admin-token/ok fleet-list-cloud-admin-token NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id' UNIT='x;id'
  run_case fleet-list-cloud-admin-token/guerrilla-refused fleet-list-cloud-admin-token CP_OPS_STUB_OTI_G=refused:no-unique-row CP_OPS_STUB_OTI_GO=2
  run_case fleet-list-cloud-admin-token-plan/ok fleet-list-cloud-admin-token-plan NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id' UNIT='x;id' CP_OPS_STUB_OTI_GO=3
  run_case fleet-operator-route-usage/ok fleet-operator-route-usage NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id' UNIT='x;id' \
    'CP_OPS_STUB_EMIT_ESC=instance=e587de28-2071-4844-82cb-8f3a35dd933b workspaces=3 owner_users=2 operator_route_requests_14d_box=6 tokens=2 journal_oldest=2026-11-01\ntoken=t1 operator_requests_14d=3\ntoken=t2 operator_requests_14d=0\nboxes=1 boxes_unknown=0 tokens=2 token_counts_unknown=0 box_operator_requests=6 box_operator_unknown=0'
  run_case cloud-autoupdate-audit/all cloud-autoupdate-audit NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id' UNIT='x;id' \
    'CP_OPS_STUB_EMIT_ESC=box=0a1b2c3d slug=jarl action=paused actor=system reason=did_not_settle at=2026-12-11T21:04:09Z\nbox=0a1b2c3d slug=jarl action=changed actor=user:5e6f7a8b reason=unpaused at=2026-12-10T08:00:00Z\nbox=1b2c3d4e slug=dooodo rows=0\nboxes=2 rows=2'
  run_case cloud-autoupdate-audit/box-id cloud-autoupdate-audit BOX="$UUID"
  run_case cloud-autoupdate-audit/box-slug cloud-autoupdate-audit BOX=jarl \
    'CP_OPS_STUB_EMIT_ESC=box=0a1b2c3d slug=jarl rows=0\nboxes=1 rows=0'
  run_case cloud-autoupdate-audit/free-text cloud-autoupdate-audit \
    'CP_OPS_STUB_EMIT_ESC=box=0a1b2c3d slug=jarl action=changed actor=user:5e6f7a8b reason=unpaused at=2026-12-10T08:00:00Z\nreason: paused by someone@example.invalid\nboxes=1 rows=1'
  run_case cloud-autoupdate-audit/bad-box cloud-autoupdate-audit 'BOX=jarl;id'
  run_case cloud-autoupdate-audit/bad-box-upper cloud-autoupdate-audit BOX=0123ABCD-4567-89ab-cdef-0123456789ab
  run_case unknown-op nope
}

if [ "${1:-}" = --regen ]; then
  mkdir -p "$(dirname "$GOLDEN")"
  all_cases > "$GOLDEN"
  echo "wrote $GOLDEN ($(grep -c '^=== case ' "$GOLDEN") cases, $(wc -c < "$GOLDEN" | tr -d ' ') bytes)"
  CP_OPS_TEST_END=1
  exit 0
fi
[ $# -eq 0 ] || { echo "usage: $0 [--regen]" >&2; exit 2; }

# ── 0: a crash exits non-zero ───────────────────────────────────────────────
# This file again, made to hit an unbound variable just after the EXIT trap:
# its status must be non-zero (70 under bash 3.2's lost status, 1 elsewhere).
sc_rc=0; sc_err=$(CP_OPS_TEST_SELF_CRASH=1 "$BASH" "$ROOT/scripts/${0##*/}" 2>&1 >/dev/null) || sc_rc=$?
if [ "$sc_rc" != 0 ] && [[ "$sc_err" == *cp_ops_test_unbound_on_purpose* ]]; then
  ok "0  a crash on an unbound variable exits non-zero ($sc_rc), not 0"
else
  bad "0  a crash on an unbound variable exited $sc_rc: the exit status is masked"
fi

# ── A: parity, both ways ────────────────────────────────────────────────────
if out=$(parity "$WORKFLOW" "$SCRIPT"); then
  ok "A  choice list == script arms ($(choice_list "$WORKFLOW" | wc -l | tr -d ' ') operations)"
else
  bad "A  choice list != script arms:"; printf '        %s\n' "$out"
fi
# step_block WORKFLOW — the one `run: |` block, dedented (clause L runs it).
step_block() {
  awk '/^ +run: \|$/ { n++; ind = index($0, "r") + 1; next }
       n == 1 && ind { if ($0 != "" && index($0, substr("                    ", 1, ind)) != 1) exit; print substr($0, ind + 1) }' "$1"
}
if [ "$(grep -cE '^ +run: ' "$WORKFLOW")" = 1 ] \
   && [ "$(step_block "$WORKFLOW" | grep -cE '^CP_OPS_VERDICT="\$RUNNER_TEMP/cp-ops-verdict" bash scripts/cp-ops\.sh "\$OP" \|\| rc=\$\?$')" = 1 ]; then
  ok 'A  the workflow step runs `bash scripts/cp-ops.sh "$OP"` (with CP_OPS_VERDICT), in its one run: block'
else
  bad "A  $WORKFLOW does not run bash scripts/cp-ops.sh \"\$OP\" in one run: block"
fi

# ── B: controls — each half alone must red A, naming the operation ─────────
victim=$(script_arms "$SCRIPT" | tail -1)
grep -v -E "^ +- ${victim}\$" "$WORKFLOW" > "$WORK/wf-minus.yml"
if out=$(parity "$WORK/wf-minus.yml" "$SCRIPT"); then
  bad "B  option '$victim' deleted from the choice list, parity still GREEN"
elif grep -qx "in the script, NOT in the choice list: $victim" <<< "$out"; then
  ok "B  option '$victim' deleted from the choice list -> red: in the script, NOT in the choice list: $victim"
else
  bad "B  option deleted, red for the wrong reason: $out"
fi
grep -v -E "^  ${victim}\)\$" "$SCRIPT" > "$WORK/script-minus.sh"
if out=$(parity "$WORKFLOW" "$WORK/script-minus.sh"); then
  bad "B  arm '$victim' deleted from the script, parity still GREEN"
elif grep -qx "in the choice list, NOT in the script: $victim" <<< "$out"; then
  ok "B  arm '$victim' deleted from the script -> red: in the choice list, NOT in the script: $victim"
else
  bad "B  arm deleted, red for the wrong reason: $out"
fi

# ── C: golden — every arm's emitted ssh argv/stdin + verdict ────────────────
# Unguarded on purpose: a `|| …` here would turn set -e off inside all_cases
# and run_case, so a failed setup line there could hide behind the last printf.
all_cases > "$WORK/actual.txt"
g_cmp=0
[ ! -f "$GOLDEN" ] || cmp -s "$GOLDEN" "$WORK/actual.txt" || g_cmp=$?
if [ ! -f "$GOLDEN" ]; then
  bad "C  golden missing: $GOLDEN"
elif [ "$g_cmp" = 0 ]; then
  ok "C  $(grep -c '^=== case ' "$GOLDEN") cases byte-identical to $GOLDEN"
elif [ "$g_cmp" = 1 ]; then
  bad "C  output differs from $GOLDEN (an arm changed; if intended: --regen and review the diff)"
  diff -u "$GOLDEN" "$WORK/actual.txt" > "$WORK/golden.diff" || true
  head -60 "$WORK/golden.diff"
else
  bad "C  cmp could not compare $GOLDEN with the run's output (cmp exit $g_cmp)"
fi
# Each option is exercised by a case that reaches ssh. The list is read once,
# at top level, so a parse failure is a FAIL here, never an empty loop.
c_fail0=$FAIL
c_ops=$(choice_list "$WORKFLOW") || c_ops=""
[ -n "$c_ops" ] || bad "C  no choice list read from $WORKFLOW: the reach-ssh check below has nothing to check"
for op in $c_ops; do
  if awk -v op="$op" '$0 ~ "^=== case .*: op=" op "( |$)" {c=1; next}
                      c && /^>>> ssh / {hit=1}
                      /^=== exit / {c=0}
                      END {exit !hit}' "$WORK/actual.txt"; then
    :
  else
    bad "C  option '$op' has no golden case that reaches ssh"
  fi
done
[ "$FAIL" -gt "$c_fail0" ] || ok "C  every choice option has a case that reaches ssh"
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
  ok "C  guerrilla-agent-health-token sets umask 077 before the mint"
else
  bad "C  guerrilla-agent-health-token mints without umask 077 first"
fi
grep -v -x '      umask 077' "$WORK/actual.txt" > "$WORK/actual-no-umask.txt"
if umask_before_mint "$WORK/actual-no-umask.txt"; then
  bad "C  control: the umask check passes a body with no umask line"
else
  ok "C  control: the same body without umask 077 reds the check"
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
  ok "D1 inventory ROUTES == the router's :require_platform_operator routes ($(script_routes "$INV_REMOTE" | wc -l | tr -d ' '))"
else
  bad "D1 inventory ROUTES drifted from the router:"; printf '        %s\n' "$out"
fi
grep -v -x 'POST /api/playground' "$INV_REMOTE" > "$WORK/inv-minus.sh"
if out=$(route_parity "$ROUTER" "$WORK/inv-minus.sh"); then
  bad "D1 control: a ROUTES row deleted, census still GREEN"
elif grep -qx 'operator route NOT in the inventory: POST /api/playground' <<< "$out"; then
  ok "D1 control: a ROUTES row deleted -> red, naming POST /api/playground"
else
  bad "D1 control: red for the wrong reason: $out"
fi

# D2 — fixture box.
FX="$WORK/inv"
mkdir -p "$FX/bin" "$FX/root/proc/4242" "$FX/root/opt/barkpark" "$FX/root/etc/barkpark" || exit 1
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
cat > "$FX/bin/journalctl" <<'SEOF' || exit 1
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
cat > "$FX/bin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
case "$*" in
  "is-active barkpark-slot@blue") echo active ;;
  "show -p MainPID --value barkpark-slot@blue") echo 4242 ;;
  is-active*) echo inactive; exit 3 ;;
  show*) echo 0 ;;
  *) echo "STUB-SYSTEMCTL-UNEXPECTED: $*"; exit 9 ;;
esac
SEOF
cat > "$FX/bin/sudo" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1 $2" = "-u postgres" ] || { echo "STUB-SUDO-UNEXPECTED: $*"; exit 9; }
shift 2; exec "$@"
SEOF
cat > "$FX/bin/psql" <<'SEOF' || exit 1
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
chmod +x "$FX/bin/"* || exit 1
stub_check "$FX/bin" journalctl systemctl sudo psql
# inv_run TOKENS ROOTDIR [REMOTE] [CHAT_SCHEMA] — the remote body on the fixture box.
inv_run() {
  (cd "$WORK" && env -i PATH="$FX/bin:$PATH" HOME="$WORK" LC_ALL=C \
    INV_CHAT_SCHEMA="${4:-present}" INV_FX="$FX" INV_HASH="$HEALTH_HASH" INV_TOKENS="$1" CP_OPS_INV_ROOT="$2" \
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
== 5. operator token-id list and registered-host chat turns ==
operator_token_ids_armed=yes
host_turns_14d=2
guerrilla-operator-inventory complete
WEOF
if [ "$inv_rc" = 0 ] && [ "$inv_out" = "$(cat "$WORK/inv-want.txt")" ]; then
  ok "D2 remote body on a fixture box: the five sections, exactly"
else
  bad "D2 remote body on a fixture box: exit $inv_rc, output differs"
  diff -u "$WORK/inv-want.txt" <(printf '%s\n' "$inv_out") | head -40 || true
fi
leak=""
for s in "$HEALTH_RAW" "$HEALTH_HASH" fixturepw fixtureskb fixture-id-canary STRIPE_FIXTURE_KEY OTHER_FIXTURE fixtureacme AAA1 0123456789abcdef \
         'ops laptop' FORGED ForgedStatusToken; do
  case "$inv_out" in *"$s"*) leak="$leak $s" ;; esac
done
if [ -z "$leak" ]; then
  ok "D2 no token, hash, DB URL, environ secret, concrete path, request/boot id, non-system label or forged status in the output"
else
  bad "D2 output leaked:$leak"
fi
nsql=$(grep -c '^BEGIN READ ONLY;$' "$FX/sql.log" || true)
if [ "$nsql" = 5 ] && ! grep -q '^STUB-PSQL' <<< "$inv_out"; then
  ok "D2 5 SQL batches, each BEGIN READ ONLY … COMMIT, no write verb, read-only session"
else
  bad "D2 SQL batches: $nsql BEGIN READ ONLY (want 5), stub verdicts: $(grep '^STUB-' <<< "$inv_out" | tr '\n' ' ')"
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
  hs_rc=0; hs_out=$(INV_HEALTH_ROW="$row" inv_run "$FX/tokens.tsv" "$FX/root") || hs_rc=$?
  got=$(grep '^agent_health_' <<< "$hs_out" || true)
  if [ "$hs_rc" = 0 ] && [ "$got" = "$want" ] && [[ "$hs_out" != *bpk_Forged* ]]; then
    ok "D2 health scope, $name row: $(grep '^agent_health_token_scope=' <<< "$got")"
  else
    bad "D2 health scope, $name row differs (exit $hs_rc)"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$got") || true
  fi
done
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
    ok "D2 section 5 ($variant): token-id arm=$arm, host turns=$turns"
  else
    bad "D2 section 5 ($variant): expected token-id arm=$arm, host turns=$turns"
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
  b_rc=0; b_out=$(inv_run "$FX/tokens.tsv" "$FX/root") || b_rc=$?
  if [ "$b_rc" = 0 ] && grep -qx "${spec#*|}" <<< "$b_out" && [[ "$b_out" != *"$BOOT_ID"* ]]; then
    ok "D2 --list-boots, ${spec%%|*} layout: ${spec#*|}, no boot id"
  else
    bad "D2 --list-boots, ${spec%%|*} layout (exit $b_rc): $(grep '^journal_oldest_entry' <<< "$b_out" || echo 'no journal_oldest_entry line')"
  fi
done
rm -f "$FX/boots.txt"
old_reader=$(awk '$1 ~ /^-?[0-9]+$/ && !done { print "journal_oldest_entry=" $3 " " $4 " " $5 " " $6; done = 1 }' "$FX/boots-wide.txt")
if [[ "$old_reader" == *"$BOOT_ID"* ]]; then
  ok "D2 control: the pre-fix \$3..\$6 reader DOES print the boot id on the wide layout"
else
  bad "D2 control: the pre-fix reader did not print the boot id — the wide layout proves nothing"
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
  ok "D3 the stub's own report passes the guard clean ($NPRE lines, exit 0)"
else
  bad "D3 the stub's own report: exit $pre_rc, $NPRE lines: $PRE"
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
    ok "D3 one ${emit%% *} line -> one marker (reasons: $why), the rest printed, exit 1"
  else
    bad "D3 ${emit%% *} line (exit $rc):"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$out") | head -20 || true
  fi
done
rc=0; out=$(arm_emit 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111') || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$PRE
cloud_admin_token_id=11111111-1111-1111-1111-111111111111" ]; then
  ok "D3 guard passes a token-id (UUID) line through, exit 0"
else
  bad "D3 guard blocked a clean UUID line (exit $rc)"
fi

# D3b CLEAN REPORT: D2's fixture output, whole, through the real arm — every
# line verbatim, no marker, exit 0. Before this PR its section-3 key
# `agent_health_token_same_as_cloud_admin` (38 chars of [A-Za-z0-9_+-]) hit
# the 32+ pattern on EVERY run; the control proves the guard still flags it.
rc=0; out=$(arm_emit "$inv_out") || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$PRE
$inv_out" ]; then
  ok "D3 D2's full fixture report passes the guard verbatim, exit 0 ($(wc -l <<< "$inv_out" | tr -d ' ') lines)"
else
  bad "D3 D2's fixture report did not pass the guard clean (exit $rc):"
  grep '^SECRET-GUARD' <<< "$out" | head -5 || true
fi
rc=0; out=$(arm_emit 'agent_health_token_same_as_cloud_admin=yes') || rc=$?
if [ "$rc" = 1 ] && grep -qx "SECRET-GUARD: line $((NPRE + 1)) withheld (section pre; len 42; ctrl 0; reasons: b64url32)" <<< "$out"; then
  ok "D3 control: the pre-rename key agent_health_token_same_as_cloud_admin= IS withheld (b64url32) — the run-48558249780 line 52"
else
  bad "D3 control: the old 38-char key was not withheld (exit $rc)"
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
  ok "D3 a 32+ run (sections pre and 2) and a tab line (section 4) -> markers; stdout's clean lines verbatim; then stderr, its hits labelled stderr; summary; exit 1"
else
  bad "D3 mixed report (exit $rc):"; diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$out") | head -40 || true
fi
marks=$(grep '^SECRET-GUARD' <<< "$out" || true)
if [ "$(wc -l <<< "$marks" | tr -d ' ')" = 6 ] && shapes_ok "$out" \
   && [ "$(printf '%s' "$marks" | LC_ALL=C tr -cd "$CANARY_BYTES" | wc -c | tr -d ' ')" = 0 ] \
   && [[ "$out" != *KMQV* ]] && [[ "$out" != *WXYZ* ]] && [[ "$out" != *gjqvyz* ]]; then
  ok "D3 canary: the 6 SECRET-GUARD lines are fixed-shape and carry NO byte of the canary; no canary fragment anywhere"
else
  bad "D3 canary: a marker carries a byte of a withheld line, or a fragment printed"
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
    ok "D3 a control byte withholds its line (reasons: $why): $(printf '%s' "$esc" | cut -c1-24)"
  else
    bad "D3 guard let a control byte through (exit $rc): $(printf '%s' "$esc" | cut -c1-24)"
  fi
done
# A last line that is NOTHING but a control byte, with no line feed after it,
# exists only in the .ctrl view — the guard must still count and mark it.
rc=0; out=$(arm_emit 'last clean line' '' '' '' '\r') || rc=$?
if [ "$rc" = 1 ] && grep -qx "SECRET-GUARD: line $((NPRE + 2)) withheld (section pre; len 1; ctrl 1; reasons: ctrl)" <<< "$out" \
   && grep -qx 'last clean line' <<< "$out"; then
  ok "D3 a trailing control-only line with no line feed still gets its marker"
else
  bad "D3 a trailing control-only, unterminated line went unmarked (exit $rc)"
fi

# D3e A grep that cannot scan (exit 2) withholds EVERYTHING — stdout and
# stderr, clean lines included — whichever of the three scans it was.
REAL_GREP=$(command -v grep)
for which in all b64std40; do
  mkdir -p "$WORK/grep2-$which" || exit 1
  case "$which" in all) hit='*" -anE "*' ;; b64std40) hit='*"{40,}"*' ;; esac
  cat > "$WORK/grep2-$which/grep" <<GEOF || exit 1
#!/usr/bin/env bash
case " \$* " in $hit) echo "grep: simulated read error" >&2; exit 2 ;; esac
exec "$REAL_GREP" "\$@"
GEOF
  chmod +x "$WORK/grep2-$which/grep" || exit 1
  stub_check "$WORK/grep2-$which" grep
  rc=0; out=$(arm_emit 'cloud_admin_token_id=11111111-1111-1111-1111-111111111111' '' "$WORK/grep2-$which" 'stderr clean line') || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = 'SECRET-GUARD: output withheld — the scan itself failed (grep exit 2); nothing printed, stdout or stderr' ]; then
    ok "D3 grep exit 2 on the $which scan(s) withholds everything, both streams (fails closed, not open)"
  else
    bad "D3 grep exit 2 on the $which scan(s) let output through (exit $rc): $(head -3 <<< "$out")"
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
allow_bundle_import[next boot, barkpark.service]=false (from .env)"
if [ "$h_rc" = 0 ] && [ "$(sec 2)" = "$want2" ]; then
  ok "D4 hostile labels: system labels verbatim, every other label <other, N chars>, a forged kind '?'"
else
  bad "D4 hostile labels: exit $h_rc, section 2 differs"; diff -u <(printf '%s\n' "$want2") <(sec 2) || true
fi
if ! grep -q '99999999-9999' <<< "$h_out" && [ "$(LC_ALL=C tr -cd '\000-\011\013-\037\177' <<< "$h_out" | wc -c | tr -d ' ')" = 0 ]; then
  ok "D4 a label with a newline and ESC forges no line and leaks no control byte"
else
  bad "D4 a label forged a line or leaked a control byte"
fi
rc=0; out=$(arm_emit "$h_out") || rc=$?
if [ "$rc" = 0 ] && [ "$out" = "$PRE
$h_out" ]; then
  ok "D4 the hostile-table report passes the real guard verbatim, exit 0"
else
  bad "D4 the hostile-table report did not pass the guard clean (exit $rc)"; grep '^SECRET-GUARD' <<< "$out" | head -5 || true
fi
for s in 'Acme Prod Deploy Key' 'Acme' '[2J' 'zz'; do
  case "$h_out" in *"$s"*) bad "D4 non-system label text reached the output: $s" ;; esac
done
if [ "$(sed -n '/^== 3\. /,/^== 4\. /p' <<< "$h_out" | sed '1d;$d')" = "$want3" ]; then
  ok "D4 two 'barkpark cloud admin' tokens: each with kind/has_owner_user, then AMBIGUOUS"
else
  bad "D4 cloud admin id section differs"
  diff -u <(printf '%s\n' "$want3") <(sed -n '/^== 3\. /,/^== 4\. /p' <<< "$h_out" | sed '1d;$d') || true
fi
if [ "$(sec 4)" = "$want4" ]; then
  ok "D4 next boot: .slots/<slot>.env counts when .env leaves the key unset"
else
  bad "D4 next-boot section differs"; diff -u <(printf '%s\n' "$want4") <(sec 4) || true
fi
# Control: the label selected RAW (the pre-fix SQL) — the stub must then
# reproduce psql -A's raw newline and the forged line must appear. Proves the
# stub can catch a regression, not merely agree with the fix.
awk '
  /CASE WHEN label IS NULL THEN/ { print "    \"       coalesce(label, '"'"'-'"'"'),\" \\"; skip = 2; next }
  skip > 0 { skip--; next }
  { print }
' "$ROOT/$INV_REMOTE" > "$WORK/inv-rawlabel.sh"
r_rc=0; r_out=$(inv_run "$FX/tokens-hostile.tsv" "$FX/root4" "$WORK/inv-rawlabel.sh") || r_rc=$?
if [ "$r_rc" = 0 ] && grep -qx "$FORGED" <<< "$r_out"; then
  ok "D4 control: the label selected raw DOES forge '$FORGED' — the stub reproduces psql -A"
else
  bad "D4 control: a raw label did not forge a line (exit $r_rc) — the stub does not reproduce psql -A"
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
mkdir -p "$TM/bin" "$TM/fx" "$TM/emptyroot" || exit 1
ROW_UUID=c3d4e5f6-0718-4293-a4b5-c6d7e8f90a1b
TOK_OTHER=bpk_fixtureOpsLaptopTokenR4Yh8Kc2Wn6Pd
TOK_OLD=bpk_fixtureOldCloudAdminTokenJ5Uf3Ga1Ze
TOK_NONE=bpk_fixtureMatchesNoRowTokenB8Xs6Qe4Hm
printf '%s\t%s\t%s\t%s\n' \
  "$ROW_UUID" 'barkpark cloud admin' 0 "$CANARY_TOKEN" \
  22222222-2222-2222-2222-222222222222 'ops laptop' 0 "$TOK_OTHER" \
  77777777-7777-7777-7777-777777777777 'barkpark cloud admin' 1 "$TOK_OLD" \
  > "$TM/fx/tokens.tsv"
cat > "$TM/bin/ssh" <<'SEOF' || exit 1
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
cat > "$TM/bin/docker" <<'SEOF' || exit 1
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
cat > "$TM/bin/psql" <<'SEOF' || exit 1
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
chmod +x "$TM/bin/"* || exit 1
stub_check "$TM/bin" ssh docker psql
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
# tm_fresh — empty log, TMPDIR and HOME for one run. Its callers run inside
# $(…) || rc=$?, where set -e is off: a failed reset returns 125 (an exit no
# case expects) and says so, instead of running on stale fixture state.
tm_fresh() {
  if rm -rf "${TM:?}/log" "${TM:?}/tmp" "${TM:?}/home" && mkdir -p "$TM/log" "$TM/tmp" "$TM/home"; then
    return 0
  fi
  echo "SETUP-FAILED: tm_fresh could not reset $TM" >&2
  return 125
}
# tm_run [VAR=value ...] — the real arm through the executing stubs; stdout and
# stderr together. TM_BASH_FLAGS / TM_RUNNER pick the interpreter flags and copy.
tm_run() {
  tm_fresh || return 125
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
    ok "E  $what -> $want, exit $wrc, hops: $whops; no secret anywhere, nothing written"
  else
    bad "E  $what: exit $rc, hops '$hops', leaks '$leaks', wrote '$wrote', output:"
    sed -n '1,5s/^/        /p' <<< "$out"
  fi
done
tm_set token "$CANARY_TOKEN"; e_rc=0; tm_run > /dev/null || e_rc=$?
if [ "$e_rc" = 0 ] && [ "$(wc -l < "$TM/log/psql-calls" | tr -d ' ')" = 1 ] && grep -q '^ssh .*root@cp\.example\.invalid' "$TM/log/argv" \
   && grep -q '^ssh .*root@guerrilla\.example\.invalid' "$TM/log/argv" && grep -q '^docker exec ' "$TM/log/argv" \
   && grep -q '^psql ' "$TM/log/argv" && grep -q '^PGOPTIONS=' "$TM/log/env"; then
  ok "E  control: the yes run reached ssh x2, docker exec and psql (one batch), so the argv/env leak scan saw them"
else
  bad "E  control: the yes run (exit $e_rc) did not reach every stub — the leak scan would prove nothing"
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
    ok "E  runner: a malformed control-plane answer (${#bad} chars) -> refused=hash-malformed, guerrilla never dialled"
  else
    bad "E  runner: a malformed control-plane answer (${#bad} chars) was not refused (exit $rc): $(head -n 2 <<< "$out")"
  fi
done

# E3b: the guerrilla body refuses a malformed line 1 itself; psql is never
# called. The body is the arm's own text, cut out of the script; a control
# feeds the canary hash and must reach psql and answer yes.
GBODY=$(awk 'index($0, "    tm_g=$(printf ") == 1 {f = 1; next}
             f && $0 == "    '"'"' 2>/dev/null) || tm_grc=$?" {exit}
             f {print}' "$SCRIPT")
tm_body() { # tm_body LINE1 — the guerrilla body alone, LINE1 (printf %b) on its stdin
  tm_fresh || return 125
  printf '%b' "$1" | env -i PATH="$TM/bin:$FX/bin:$PATH" HOME="$TM/home" LC_ALL=C TM_FX="$TM/fx" TM_LOG="$TM/log" \
    CP_OPS_TM_ROOT="$FX/root" bash -c "$GBODY" 2>/dev/null
}
tm_set token
rc=0; out=$(tm_body "$CANARY_HASH\\n") || rc=$?
if [[ "$GBODY" == *"# cloud-admin-token-match: guerrilla hop"* ]] && [ "$rc" = 0 ] && [ "$out" = yes ] && [ -s "$TM/log/psql-calls" ]; then
  ok "E  control: the guerrilla body cut from the script answers yes to the canary hash (psql reached)"
else
  bad "E  control: the cut guerrilla body did not answer yes (exit $rc): $out"
fi
for bad in "$UPPER_HASH\\n" "${CANARY_HASH%?}\\n" "${CANARY_HASH}0\\n" "${CANARY_HASH}\\r\\n" \
           "${CANARY_HASH}' OR '1'='1\\n" "\$h\$ OR true --\\n" "" "\\n"; do
  rc=0; out=$(tm_body "$bad") || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = HASH-MALFORMED ] && [ ! -e "$TM/log/psql-calls" ]; then
    ok "E  guerrilla body: a malformed line 1 ($(printf '%b' "$bad" | wc -c | tr -d ' ') bytes) -> HASH-MALFORMED, psql never called"
  else
    bad "E  guerrilla body: a malformed line 1 got through (exit $rc): $out"
  fi
done

# E4: every debug switch at once, the remote bodies under xtrace too.
DBG=(SHELLOPTS=xtrace DEBUG=1 CP_OPS_DEBUG=1 TRACE=1 VERBOSE=1 TM_REMOTE_XTRACE=1)
tm_set token
rc=0; out=$(TM_BASH_FLAGS=-x tm_run "${DBG[@]}") || rc=$?
leaks=$(tm_leaks "$out")
if [ "$rc" = 0 ] && [ "$(tail -n 1 <<< "$out")" = cloud_holds_labelled_admin_row=yes ] && [ -z "$leaks" ] \
   && grep -q '^+' <<< "$out" && grep -q '^+ set +x' "$TM/log/remote-stderr"; then
  ok "E  bash -x + SHELLOPTS=xtrace + DEBUG/CP_OPS_DEBUG/TRACE/VERBOSE + remote xtrace: traces ran, answer yes, no canary/hash/uuid in output or logs"
else
  bad "E  debug run: exit $rc, leaks '$leaks', last line: $(tail -n 1 <<< "$out")"
fi
mkdir -p "$WORK/ctl/scripts" "$WORK/ctl2/scripts"
grep -v -x '    { set +x; } 2>/dev/null' "$SCRIPT" > "$WORK/ctl/scripts/cp-ops.sh"
rc=0; out=$(TM_BASH_FLAGS=-x TM_RUNNER="$WORK/ctl/scripts/cp-ops.sh" tm_run "${DBG[@]}") || rc=$?
if [ "$rc" = 0 ] && [[ "$(tm_leaks "$out")" == *"output:canary-hash"* ]]; then
  ok "E  control: the arm WITHOUT its set +x prints the hash under bash -x — the debug check can see a leak"
else
  bad "E  control: removing the arm's set +x leaked nothing (exit $rc) — the debug check proves nothing"
fi
grep -v -x '      set +x' "$SCRIPT" > "$WORK/ctl2/scripts/cp-ops.sh"
rc=0; out=$(TM_BASH_FLAGS=-x TM_RUNNER="$WORK/ctl2/scripts/cp-ops.sh" tm_run "${DBG[@]}") || rc=$?
if [ "$rc" = 0 ] && [[ "$(tm_leaks "$out")" == *"remote-stderr:canary-hash"* ]]; then
  ok "E  control: the remote bodies WITHOUT set +x trace the hash into remote stderr — that log is really scanned"
else
  bad "E  control: removing the bodies' set +x leaked nothing remotely (exit $rc) — the remote check proves nothing"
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
  ok "E  the arm's text redirects only to /dev/null and runs no writing command, here or in either remote body"
else
  bad "E  the arm writes somewhere:"; tm_arm_writes "$SCRIPT" | sed 's/^/        /'
fi
sed 's|^      IFS= read -r H [|][|] H=""$|&; echo "$H" > /tmp/h|' "$SCRIPT" > "$WORK/ctl/cp-ops-write.sh"
if differs "$SCRIPT" "$WORK/ctl/cp-ops-write.sh" && [ -n "$(tm_arm_writes "$WORK/ctl/cp-ops-write.sh")" ]; then
  ok "E  control: a planted remote write (> /tmp/h) reds the no-write check"
else
  bad "E  control: a planted write passed the no-write check (or was not planted)"
fi

# E6: the golden carries the side channel, never the value.
gl=""
for kv in $SECRETS; do
  if LC_ALL=C grep -aF -- "${kv#*=}" "$GOLDEN" > /dev/null; then gl="$gl golden:${kv%%=*}"; fi
  if LC_ALL=C grep -aF -- "${kv#*=}" "$WORK/actual.txt" > /dev/null; then gl="$gl actual:${kv%%=*}"; fi
done
if [ -z "$gl" ] && grep -q '^--- stdin: 1 line(s); line 1 is 64 lowercase hex (value not shown)$' "$GOLDEN"; then
  ok "E  the golden shows the hash went over guerrilla's stdin as 64 lowercase hex, and holds no canary, hash or uuid"
else
  bad "E  golden: leaks '$gl' or no stdin hash-shape line"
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
#    box ssh is BatchMode, under timeout, with first-seen keys saved to the CP's known_hosts.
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
# F14 the running version: each box's own /v1/version over 127.0.0.1 on its
#    unit's PORT, the lowest of two running units, unknown on any unit that
#    gives none; the CP's box= line; the runner's min_version= line and, with
#    MIN_VERSION, at_or_above= and the 8-character ids below it, ordered by
#    numeric segment (0.2.42.94 < 0.2.42.100); a bad MIN_VERSION is refused
#    before any ssh; every new line passes the real guard verbatim.
FBI_REMOTE="${CP_OPS_FBI_REMOTE:-scripts/cp-ops-fleet-bundle-import.remote.sh}"
case "$FBI_REMOTE" in /*) ;; *) FBI_REMOTE="$ROOT/$FBI_REMOTE" ;; esac   # the runs below cd away
FBI="$WORK/fbi"
mkdir -p "$FBI/cpbin" "$FBI/boxbin" "$FBI/cproot/root/.ssh" "$FBI/boxes" || exit 1
printf 'synthetic fixture key, not a key\n' > "$FBI/cproot/root/.ssh/barkpark_indx"
CANARY_ENV=CanaryFleetEnvValue
CANARY_EMAIL=tenant-canary@example.invalid
CANARY_TOKEN_ID=cafecafe-0000-4000-8000-00000000c0de
CANARY_LABEL=CanaryTokenLabelValue
FBI_RPC='rows = Enum.filter(BarkparkCloud.Registry.all_barkparks(), fn b -> is_binary(b.host) and b.host != "" end); Enum.each(rows, fn b -> IO.puts("cp-ops-box " <> to_string(b.id) <> " " <> b.host) end); IO.puts("cp-ops-box-count " <> Integer.to_string(length(rows)))'
printf '%s' "$FBI_RPC" > "$FBI/rpc.want"
cat > "$FBI/cpbin/docker" <<'SEOF' || exit 1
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
cat > "$FBI/cpbin/timeout" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1" != -k ] || shift 2
echo "$1 $2" >> "$FBI/timeout.log"
shift; exec "$@"
SEOF
# CP -> box ssh: logs its argv, then plays the box named by root@<host>.
cat > "$FBI/cpbin/ssh" <<'SEOF' || exit 1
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
               'fbi-arm=yes' 'fbi-np=0' 'fbi-signup=yes' 'fbi-ids=yes' 'fbi-host-turns=2' 'fbi-host-turns-all=3' 'fbi-version=0.2.42.100' 'fbi-end' ;;
  badversion) cat > /dev/null; printf '%s\n' 'fbi-flag=true' 'fbi-calls=7' 'fbi-oldest=2026-11-02' 'fbi-withtok=unlogged' 'fbi-opown=1' \
               'fbi-arm=yes' 'fbi-np=0' 'fbi-signup=yes' 'fbi-ids=yes' 'fbi-host-turns=2' 'fbi-host-turns-all=3' 'fbi-version=0.2.42.100-rc1' 'fbi-end' ;;
  ok) env -i PATH="$FBI/boxbin:$PATH" HOME="$b" LC_ALL=C FBI="$FBI" FBI_BOX="$b" CP_OPS_INV_ROOT="$b/root" \
        bash -c "$(cat)" fleet-box ;;
  *) cat > /dev/null; echo "ssh: no fixture for this host" >> "$FBI/violations"; exit 255 ;;
esac
SEOF
cat > "$FBI/boxbin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
pid=$(awk -v u="${*: -1}" '$1 == u { print $2 }' "$FBI_BOX/units" 2>/dev/null)
case "$*" in
  "is-active "*) [ -n "$pid" ] && { echo active; exit 0; }; echo inactive; exit 3 ;;
  "show -p MainPID --value "*) echo "${pid:-0}" ;;
  *) echo "systemctl $*" >> "$FBI/violations"; exit 9 ;;
esac
SEOF
cat > "$FBI/boxbin/journalctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
case " $* " in
  " --list-boots --no-pager ") [ -f "$FBI_BOX/boots.txt" ] || exit 1; cat "$FBI_BOX/boots.txt" ;;
  " -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since 14 days ago -o short-iso -q --no-pager ")
    [ -f "$FBI_BOX/journal.txt" ] && cat "$FBI_BOX/journal.txt"; exit 0 ;;
  *) echo "journalctl $*" >> "$FBI/violations"; exit 9 ;;
esac
SEOF
printf '#!/usr/bin/env bash\necho "docker $*" >> "$FBI/violations"; exit 9\n' > "$FBI/boxbin/docker" || exit 1
# curl: exactly fbi_ro_get's GET of /v1/version on 127.0.0.1; answers the
# box's http.<port> file, else connection refused (7). Any other argv is a
# violation.
cat > "$FBI/boxbin/curl" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "$*" >> "$FBI/curl.log"
[ "$#" = 4 ] && [ "$1 $2 $3" = "-fsS --max-time 5" ] && [[ "$4" =~ ^http://127[.]0[.]0[.]1:([0-9]+)/v1/version$ ]] \
  || { echo "curl $*" >> "$FBI/violations"; exit 9; }
f="$FBI_BOX/http.${BASH_REMATCH[1]}"
[ -f "$f" ] || exit 7
cat "$f"
SEOF
cat > "$FBI/boxbin/sudo" <<'SEOF' || exit 1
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
cat > "$FBI/boxbin/psql" <<'SEOF' || exit 1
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
chmod +x "$FBI/cpbin/"* "$FBI/boxbin/"* || exit 1
stub_check "$FBI/cpbin" docker timeout ssh
stub_check "$FBI/boxbin" systemctl journalctl docker curl sudo psql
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
# Versions, from each running unit's /v1/version on its PORT (unset: 4000).
# Box 4 runs on PORT=4000 with nothing answering: unknown.
printf '{"commit":"fixturesha1","version":"0.2.42.100"}' > "$FBI/boxes/192.0.2.11/http.4000"
printf '{"version":"0.2.42.94","commit":"fixturesha2"}' > "$FBI/boxes/192.0.2.12/http.4000"
printf '{"commit":"fixturesha9","version":"0.2.42.100"}' > "$FBI/boxes/192.0.2.19/http.4000"
printf '{"commit":"unknown","version":"0.2.43"}' > "$FBI/boxes/192.0.2.20/http.4000"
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
  rm -f "$FBI/ssh.log" "$FBI/timeout.log" || { echo "SETUP-FAILED: fbi_run could not clear its logs" >&2; return 125; }
  (cd "$WORK" && env -i PATH="$FBI/cpbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" \
    CP_OPS_FBI_ROOT="$FBI/cproot" "$@" bash -c "$(cat "${FBI_BODY:-$FBI_REMOTE}")" fleet-bundle-import-inventory 2>&1)
}
: > "$FBI/violations"
cp "$FBI/registry.all" "$FBI/registry.txt"
f_rc=0; f_out=$(fbi_run) || f_rc=$?
U3='operator_email_arm=unknown operator_email_nonprintable=unknown signup_open=unknown operator_token_ids_armed=unknown host_turns_app_tokens_14d=unknown host_turns_14d=unknown'
U6="imports_with_api_tokens_14d=unknown imported_operator_owned_tokens=unknown $U3"
FBI_WANT="instance=aaaaaaaa-0000-4000-8000-000000000001 allow_bundle_import=true import_calls_14d=3 journal_oldest=2026-11-02 imports_with_api_tokens_14d=unlogged imported_operator_owned_tokens=1 operator_email_arm=yes operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=yes host_turns_app_tokens_14d=2 host_turns_14d=3
box=aaaaaaaa version=0.2.42.100
instance=aaaaaaaa-0000-4000-8000-000000000002 allow_bundle_import=false import_calls_14d=0 journal_oldest=2026-11-20 imports_with_api_tokens_14d=n/a imported_operator_owned_tokens=n/a operator_email_arm=no operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=no host_turns_app_tokens_14d=unknown host_turns_14d=unknown
box=aaaaaaaa version=0.2.42.94
instance=aaaaaaaa-0000-4000-8000-000000000003 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
box=aaaaaaaa version=unknown
instance=aaaaaaaa-0000-4000-8000-000000000004 allow_bundle_import=unknown import_calls_14d=1 journal_oldest=2026-11-02 imports_with_api_tokens_14d=unlogged imported_operator_owned_tokens=unknown operator_email_arm=no operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=no host_turns_app_tokens_14d=unknown host_turns_14d=unknown
box=aaaaaaaa version=unknown
instance=aaaaaaaa-0000-4000-8000-000000000005 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
box=aaaaaaaa version=unknown
instance=? allow_bundle_import=unknown import_calls_14d=0 journal_oldest=2026-11-02 imports_with_api_tokens_14d=0 imported_operator_owned_tokens=unknown $U3
box=? version=unknown
instance=aaaaaaaa-0000-4000-8000-000000000007 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
box=aaaaaaaa version=unknown
instance=aaaaaaaa-0000-4000-8000-000000000008 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
box=aaaaaaaa version=unknown
instance=aaaaaaaa-0000-4000-8000-000000000009 allow_bundle_import=false import_calls_14d=1 journal_oldest=2026-11-02 imports_with_api_tokens_14d=unlogged imported_operator_owned_tokens=0 operator_email_arm=yes operator_email_nonprintable=0 signup_open=no operator_token_ids_armed=no host_turns_app_tokens_14d=0 host_turns_14d=0
box=aaaaaaaa version=0.2.42.100
instance=aaaaaaaa-0000-4000-8000-000000000010 allow_bundle_import=true import_calls_14d=0 journal_oldest=2026-11-02 imports_with_api_tokens_14d=0 imported_operator_owned_tokens=unknown operator_email_arm=yes operator_email_nonprintable=0 signup_open=yes operator_token_ids_armed=no host_turns_app_tokens_14d=n/a host_turns_14d=n/a
box=aaaaaaaa version=0.2.43
instances=10 true=2 unknown=6 email_arm=3 email_arm_and_signup=2 token_ids_armed=1 host_turns_app_tokens=2 host_turns=3"
if [ "$f_rc" = 0 ] && [ "$f_out" = "$FBI_WANT" ]; then
  ok "F1 10 live rows -> 10 golden rows (true, false, unreachable, unparseable .env, garbage answer, bad id, ssh-option host, hang, false-with-a-200 and signup off, true-with-an-unstamped-operator-token) + summary, exit 0"
else
  bad "F1 fleet on fixtures: exit $f_rc, output differs"
  diff -u <(printf '%s\n' "$FBI_WANT") <(printf '%s\n' "$f_out") | head -30 || true
fi
ROW_RE='^instance=([a-z0-9-]{1,63}|\?) allow_bundle_import=(true|false|unknown) import_calls_14d=([0-9]+|unknown) journal_oldest=([0-9]{4}-[0-9]{2}-[0-9]{2}|unknown) imports_with_api_tokens_14d=([0-9]+|unlogged|unknown|n/a) imported_operator_owned_tokens=([0-9]+|unknown|n/a) operator_email_arm=(yes|no|unknown) operator_email_nonprintable=([0-9]+|unknown) signup_open=(yes|no|unknown) operator_token_ids_armed=(yes|no|unknown) host_turns_app_tokens_14d=([0-9]+|unknown|n/a) host_turns_14d=([0-9]+|unknown|n/a)$'
BOX_RE='^box=([a-z0-9-]{1,8}|\?) version=([0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?|unknown)$'
if [ "$(grep -Ecvx "$ROW_RE|$BOX_RE|instances=[0-9]+ true=[0-9]+ unknown=[0-9]+ email_arm=[0-9]+ email_arm_and_signup=[0-9]+ token_ids_armed=[0-9]+ host_turns_app_tokens=[0-9]+ host_turns=[0-9]+" <<< "$f_out")" = 0 ]; then
  ok "F1 every line is the fixed row shape, its box= version line or the summary"
else
  bad "F1 a line is neither the row shape, a box= line nor the summary"
fi
if [ "$(grep -c '^instance=' <<< "$f_out")" = 10 ] && [ "$(grep -c '^box=' <<< "$f_out")" = 10 ] \
   && [ "$(grep -A1 '^instance=' <<< "$f_out" | grep -c '^box=')" = 10 ]; then
  ok "F1 each instance row is followed by exactly one box= version line"
else
  bad "F1 the box= lines do not pair one-to-one with the instance rows"
fi
if grep -q '^instance=aaaaaaaa-0000-4000-8000-000000000001 allow_bundle_import=true import_calls_14d=3 ' <<< "$f_out"; then
  ok "F1 the stub journal counts 3 import requests (a trailing slash included; GET, /import/extra, playground, no request_id and a trailing word not)"
else
  bad "F1 the import count from the stub journal is not 3"
fi
leak=""
for s in fixture-token-ids-canary "$CANARY_ENV" "$CANARY_EMAIL" "$CANARY_TOKEN_ID" "$CANARY_LABEL" cafecafe example.invalid Ops 192.0.2 box-3 ProxyCommand /opt/barkpark /root barkpark_indx fixtureacme AAA1 \
         a1b2c3d4e5f6 0123456789abcdef postgres 11111111-0000 22222222-0000 33333333-0000 fixturesha commit 127.0.0.1; do
  case "$f_out" in *"$s"*) leak="$leak $s" ;; esac
done
if [ -z "$leak" ]; then
  ok "F2 no canary env value, email, token id or label, operator email, IP, hostname, path, key name, slug, request/boot id, user, workspace or token id in the output"
else
  bad "F2 output leaked:$leak"
fi
if [ ! -s "$FBI/violations" ]; then
  ok "F3 read-only: docker ps + the one rpc, systemctl is-active/show, journalctl reads, psql only in a read-only session inside BEGIN READ ONLY … COMMIT with no write verb"
else
  bad "F3 a non-read call reached a stub: $(head -3 "$FBI/violations" | tr '\n' ' ')"
fi
nd=$(wc -l < "$FBI/ssh.log" | tr -d ' ')
if [ "$nd" = 9 ] && ! grep -q 'ProxyCommand' "$FBI/ssh.log" \
   && [ "$(grep -c -- '-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile='"$FBI"'/cproot/root/.ssh/known_hosts -o UpdateHostKeys=no -o LogLevel=ERROR root@' "$FBI/ssh.log")" = 9 ] \
   && [ "$(grep -cx '45 ssh' "$FBI/timeout.log")" = 9 ]; then
  ok "F3 9 boxes dialled (the ssh-option host never), each BatchMode under timeout 45, first-seen host keys saved to the CP's known_hosts"
else
  bad "F3 box ssh: $nd dialled; $(head -2 "$FBI/ssh.log" | tr '\n' ' ')"
fi
sed -n '/^# ── the box body/,/^# ── the CP side/p' "$FBI_REMOTE" > "$WORK/fbi-box.sh"
# A FILE into a FILE, counted (no grep -q on a pipe: under pipefail its early
# exit SIGPIPEs the producer and the 141 would read as "no match"). sudo/psql
# are allowed in fbi_ro_sql ALONE, which must pin both read-only switches; a
# `>` that is not >/dev/null, >&2 or SQL's json -> / ->> is a write.
FBI_WRITE_RE='(^|[^a-z_])(rm|mv|cp|tee|dd|install|mkdir|touch|chmod|chown|kill|psql|sudo|docker|curl|sed -i)( |$)|systemctl (start|stop|restart|reload|enable|disable|kill)|(^|[^A-Za-z_])(INSERT|UPDATE|DELETE|ALTER|DROP|CREATE|TRUNCATE|GRANT|COPY)([^A-Za-z_]|$)'
fbi_writes() { # fbi_writes FILE — hit count over FILE's code, fbi_ro_sql excluded
  grep -v '^ *#' "$1" | sed -e '/^fbi_ro_sql() {$/,/^}$/d' -e '/^fbi_ro_get() {$/,/^}$/d' \
    | sed -e 's#[0-9]*>/dev/null##g' -e 's#>&2##g' -e 's#->>##g' -e 's#->##g' > "$1.code" || true
  grep -Ec "$FBI_WRITE_RE|>" "$1.code" || true
}
nw=$(fbi_writes "$WORK/fbi-box.sh")
printf '%s\n' 'fbi_x() {' '  systemctl restart barkpark' '  echo x > "$R/opt/barkpark/.env"' "  echo 'UPDATE api_tokens SET x = 1;' | fbi_ro_sql db" \
  '  curl -fsS -X POST "http://127.0.0.1:4000/v1/internal/retire-sse"' '}' > "$WORK/fbi-box.planted"
np=$(fbi_writes "$WORK/fbi-box.planted")
sed -n '/^fbi_ro_sql() {$/,/^}$/p' "$WORK/fbi-box.sh" > "$WORK/fbi-ro.sh"
# fbi_ro_get, the one function the scan skips besides fbi_ro_sql: exactly one
# command, a GET (no method, body or output flag) of the fixed /v1/version
# path on 127.0.0.1.
sed -n '/^fbi_ro_get() {$/,/^}$/p' "$WORK/fbi-box.sh" | grep -v '^ *#' > "$WORK/fbi-get.sh" || true
if [ "$(wc -l < "$WORK/fbi-get.sh" | tr -d ' ')" = 3 ] \
   && grep -qx '  curl -fsS --max-time 5 "http://127.0.0.1:$1/v1/version" 2>/dev/null' "$WORK/fbi-get.sh"; then
  get_ok=1
else
  get_ok=0
fi
if [ "$(grep -c '^fbi_box() {$' "$WORK/fbi-box.sh.code")" = 1 ] && [ "$nw" = 0 ] && [ "$np" = 4 ] && [ "$get_ok" = 1 ] \
   && grep -q 'BEGIN READ ONLY;' "$WORK/fbi-ro.sh" && grep -q 'default_transaction_read_only=on' "$WORK/fbi-ro.sh"; then
  ok "F3 the box functions carry no write verb, no SQL write and no file redirect; fbi_ro_sql pins BEGIN READ ONLY + a read-only session; fbi_ro_get is one GET of 127.0.0.1's /v1/version (control: 4 of 4 planted writes caught, a curl POST among them)"
else
  bad "F3 the box-function write scan: $nw hit(s) in the box body, $np of 4 in the planted control, fbi_ro_get pinned=$get_ok"
fi
# F4 — the box body alone on a tree, against the inventory's section 4.
fbi_box_on() { # fbi_box_on BOXDIR [ROOT]
  (cd "$WORK" && env -i PATH="$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$1" \
    CP_OPS_INV_ROOT="${2:-$1/root}" bash -c "set -uo pipefail
$(cat "$WORK/fbi-box.sh")
fbi_box" 2>&1)
}
# fbi_flag_of BOXDIR — the fbi-flag value of the box body on BOXDIR, with the
# body's own exit status: a value printed before a crash is not an answer.
fbi_flag_of() {
  local o r=0
  o=$(fbi_box_on "$1") || r=$?
  sed -n 's/^fbi-flag=//p' <<< "$o"
  return "$r"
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
  # The inventory exits 1 here: its psql/sudo reads hit the box stubs, which
  # refuse them. Any other status (a crash, a parse error) is not that run.
  t_rc=0
  theirs=$(cd "$WORK" && env -i PATH="$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$bdir" \
    CP_OPS_INV_ROOT="${broot:-$bdir/root}" bash -c "$(cat "$ROOT/$INV_REMOTE")" guerrilla-operator-inventory 2>&1) || t_rc=$?
  theirs=$(sec4_verdict "$theirs")
  if [ "$t_rc" = 1 ] && [ -n "$mine" ] && [ "$mine" = "$theirs" ]; then
    ok "F4 $label: box body says $mine, the inventory's section 4 folds to $theirs"
  else
    bad "F4 $label: box body '$mine', section 4 '$theirs' (inventory exit $t_rc, want 1)"
  fi
done
: > "$FBI/violations"   # the inventory's own psql/sudo reads hit the refusing stubs above; not this arm's
# F4 control: the inventory reads a directory .env as "key unset" (false); the
# box body says unknown — the one deliberate difference, fail-closed.
mkdir -p "$FBI/dirbox/root/opt/barkpark/.env" "$FBI/dirbox/root/proc/9"
echo 'barkpark 9' > "$FBI/dirbox/units"; printf 'PORT=1\0' > "$FBI/dirbox/root/proc/9/environ"
d_rc=0
d_inv=$(cd "$WORK" && env -i PATH="$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$FBI/dirbox" \
  CP_OPS_INV_ROOT="$FBI/dirbox/root" bash -c "$(cat "$ROOT/$INV_REMOTE")" guerrilla-operator-inventory 2>&1) || d_rc=$?
: > "$FBI/violations"
df_rc=0; d_flag=$(fbi_flag_of "$FBI/dirbox") || df_rc=$?
if [ "$d_rc" = 1 ] && [ "$df_rc" = 0 ] && [ "$d_flag" = unknown ] \
   && grep -qx 'allow_bundle_import\[next boot, barkpark.service\]=false (from .env)' <<< "$d_inv"; then
  ok "F4 a .env grep cannot read is unknown in the box body; the inventory's dotenv_of reads the same tree as unset (false)"
else
  bad "F4 a .env grep cannot read did not come out unknown: box body '$d_flag' (exit $df_rc, want 0), inventory exit $d_rc, want 1"
fi
# A .env that IS a regular file but grep cannot read (exit 2, an I/O error):
# unknown too, not "key unset". The false box's tree, a grep that fails on .env.
mkdir -p "$FBI/grep2" || exit 1
REAL_GREP=$(command -v grep)
printf '#!/usr/bin/env bash\ncase "${*: -1}" in */.env) echo "grep: simulated I/O error" >&2; exit 2 ;; esac\nexec "%s" "$@"\n' "$REAL_GREP" > "$FBI/grep2/grep" || exit 1
chmod +x "$FBI/grep2/grep" || exit 1
stub_check "$FBI/grep2" grep
g_rc=0
g_out=$(cd "$WORK" && env -i PATH="$FBI/grep2:$FBI/boxbin:$PATH" HOME="$WORK" LC_ALL=C FBI="$FBI" FBI_BOX="$FBI/boxes/192.0.2.12" \
  CP_OPS_INV_ROOT="$FBI/boxes/192.0.2.12/root" bash -c "set -uo pipefail
$(cat "$WORK/fbi-box.sh")
fbi_box" 2>&1) || g_rc=$?
g_flag=$(sed -n 's/^fbi-flag=//p' <<< "$g_out")
gc_rc=0; gc_flag=$(fbi_flag_of "$FBI/boxes/192.0.2.12") || gc_rc=$?
if [ "$g_rc" = 0 ] && [ "$g_flag" = unknown ] && [ "$gc_rc" = 0 ] && [ "$gc_flag" = false ]; then
  ok "F4 grep exit 2 on a regular .env: unknown (the same tree reads false when grep can read it)"
else
  bad "F4 grep exit 2 on a regular .env gave '$g_flag' (exit $g_rc), want unknown (exit 0); control '$gc_flag' (exit $gc_rc), want false (exit 0)"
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
    ok "F8 imported_operator_owned_tokens on ${spec%%|*}: ${spec#*|}"
  else
    bad "F8 imported_operator_owned_tokens on ${spec%%|*}: got '$got', want ${spec#*|}"
  fi
done
e8_leaks() { # e8_leaks FILE — the canaries and ids found in FILE, and any line off the answer shape
  local s
  for s in fixture-token-ids-canary "$CANARY_EMAIL" "$CANARY_TOKEN_ID" "$CANARY_LABEL" cafecafe example.invalid 11111111-0000 22222222-0000 33333333-0000 junk; do
    grep -qF -- "$s" "$1" && printf ' %s' "$s"
  done
  [ "$(grep -Ecv '^fbi-(flag|calls|oldest|withtok|opown|arm|np|signup|ids|host-turns(-all)?)=[a-z0-9/-]+$|^fbi-version=([0-9]+[.][0-9]+[.][0-9]+([.][0-9]+)?|unknown)$|^fbi-end$' "$1")" = 0 ] || printf ' off-shape'
}
leak=$(e8_leaks "$FBI/e8.out")
{ cat "$FBI/e8.out"; echo "fbi-opown=$CANARY_TOKEN_ID"; } > "$FBI/e8.planted"
if [ -s "$FBI/e8.out" ] && [ -z "$leak" ] && [ "$(e8_leaks "$FBI/e8.planted")" = " $CANARY_TOKEN_ID cafecafe" ]; then
  ok "F8 no canary email, token id or label, operator email, user, workspace or token id in any box answer (control: a planted canary id is caught)"
else
  bad "F8 a box answer leaked:$leak"
fi
if [ -s "$FBI/sql.log" ] && ! grep -Eq "22222222|junk|example\.invalid|'[0-9a-f-]{36}'" "$FBI/sql.log" \
   && [ ! -s "$FBI/violations" ]; then
  ok "F8 no operator id, email or list entry ever reaches the SQL; every batch read-only"
else
  bad "F8 SQL inlining/read-only: $(head -2 "$FBI/violations" 2>/dev/null | tr '\n' ' ')"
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
    ok "F10 ${spec%%|*}: ${spec#*|}"
  else
    bad "F10 ${spec%%|*}: got '$got', want '${spec#*|}'"
  fi
done
nl_rc=0; got=$(fbi_flag_of "$FBI/a-flagnl") || nl_rc=$?
op_rc=0; op_flag=$(fbi_flag_of "$FBI/a-open") || op_rc=$?
b1_rc=0; b1_flag=$(fbi_flag_of "$FBI/boxes/192.0.2.11") || b1_rc=$?
if [ "$nl_rc$op_rc$b1_rc" = 000 ] && [ "$got" = false ] && [ "$op_flag" = false ] && [ "$b1_flag" = true ]; then
  ok "F10 a flag value holding a newline reads false (control: box 1's yes reads true)"
else
  bad "F10 a flag value holding a newline gave '$got' (exit $nl_rc), want false; a-open '$op_flag' (exit $op_rc), want false; box 1 '$b1_flag' (exit $b1_rc), want true; every exit want 0"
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
l_rc=0; l_out=$(FBI_BODY="$WORK/fbi-loose.sh" fbi_run) || l_rc=$?
if [ "$m_rc" = 0 ] && [ "$l_rc" = 0 ] && [ "$m_out" = "$E9_ROW
box=aaaaaaaa version=unknown
instances=1 true=0 unknown=1 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0" ] && differs "$FBI_REMOTE" "$WORK/fbi-loose.sh" \
   && grep -q ' import_calls_14d=7x ' <<< "$l_out"; then
  ok "F9 only fbi-calls malformed (7x): import_calls_14d=unknown, the answer not taken (control: a loosened calls pattern prints 7x)"
else
  bad "F9 a malformed fbi-calls (exit $m_rc): got '$(head -1 <<< "$m_out")'; loosened control (exit $l_rc) '$(head -1 <<< "$l_out")'"
fi
cp "$FBI/registry.all" "$FBI/registry.txt"
# F11 — the token-id list in the running environ.
envf open "BARKPARK_OPERATOR_TOKEN_IDS= , fixture-token-ids-canary , "
envf blank "BARKPARK_OPERATOR_TOKEN_IDS= , , "
envf np "BARKPARK_OPERATOR_TOKEN_IDS=fixture-token-ids-canary,"$'\n'
for spec in "open|yes" "blank|no" "none|no" "np|unknown" "unread|unknown"; do
  answer=$(fbi_box_on "$FBI/a-${spec%%|*}")
  if grep -qx "fbi-ids=${spec#*|}" <<< "$answer" && ! grep -q 'fixture-token-ids-canary' <<< "$answer"; then
    ok "F11 token-id list on ${spec%%|*}: ${spec#*|}"
  else
    bad "F11 token-id list on ${spec%%|*}: expected ${spec#*|} and no canary"
  fi
done

# F12 — the host turn count from the box database.
for spec in "11|2" "19|0" "20|n/a" "14|unknown"; do
  answer=$(fbi_box_on "$FBI/boxes/192.0.2.${spec%%|*}")
  if grep -qx "fbi-host-turns=${spec#*|}" <<< "$answer"; then
    ok "F12 host app-token turns on fixture ${spec%%|*}: ${spec#*|}"
  else
    bad "F12 host app-token turns on fixture ${spec%%|*}: expected ${spec#*|}"
  fi
done
for spec in "11|3" "19|0" "20|n/a" "14|unknown"; do
  answer=$(fbi_box_on "$FBI/boxes/192.0.2.${spec%%|*}")
  if grep -qx "fbi-host-turns-all=${spec#*|}" <<< "$answer"; then
    ok "F13 registered-host turns on fixture ${spec%%|*}: ${spec#*|}"
  else
    bad "F13 registered-host turns on fixture ${spec%%|*}: expected ${spec#*|}"
  fi
done
B="$FBI/boxes/192.0.2.19"
echo present > "$B/chat.schema"
answer=$(fbi_box_on "$B")
echo attributed > "$B/chat.schema"
if grep -qx 'fbi-host-turns-all=0' <<< "$answer" && grep -qx 'fbi-host-turns=unknown' <<< "$answer"; then
  ok "F13 registered-host turns on a lease schema without token attribution: 0"
else
  bad "F13 registered-host turns on a lease schema without token attribution: expected 0"
fi
if grep -qx 'instances=10 true=2 unknown=6 email_arm=3 email_arm_and_signup=2 token_ids_armed=1 host_turns_app_tokens=2 host_turns=3' <<< "$f_out"; then
  ok "F13 fleet summary counts one armed token-id list, two app-token turns and three registered-host turns"
else
  bad "F13 fleet summary counts"
fi

# F5 — the budget: every row still prints (unknown), nothing is dialled, red.
b_rc=0; b_out=$(fbi_run CP_OPS_FBI_BUDGET=3) || b_rc=$?
if [ "$b_rc" = 1 ] && [ "$(grep -c '^instance=.* allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown imports_with_api_tokens_14d=unknown imported_operator_owned_tokens=unknown '"$U3"'$' <<< "$b_out")" = 10 ] \
   && grep -qx 'fleet-bundle-import-inventory: BUDGET-SPENT (3s; the rows after it print unknown)' <<< "$b_out" \
   && [ "$(tail -1 <<< "$b_out")" = 'instances=10 true=0 unknown=10 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0' ] && [ ! -s "$FBI/ssh.log" ]; then
  ok "F5 budget spent: all 10 rows print unknown (none skipped), BUDGET-SPENT, summary, exit 1"
else
  bad "F5 budget (exit $b_rc): $(tail -3 <<< "$b_out" | tr '\n' ' ')"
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
    ok "F6 ${spec%%|*}: '${spec#*|}', no rows, no summary, exit 1"
  else
    bad "F6 ${spec%%|*} (exit $e_rc): $e_out"
  fi
done
rm -f "$FBI/no-container"
sed 's/^cp-ops-box-count 10$/cp-ops-box-count 11/' "$FBI/registry.all" > "$FBI/registry.txt"
e_rc=0; e_out=$(fbi_run) || e_rc=$?
if [ "$e_rc" = 1 ] && [ "$(grep -c '^instance=' <<< "$e_out")" = 10 ] \
   && grep -qx 'fleet-bundle-import-inventory: REGISTRY-INCOMPLETE (rows read 10, row count says 11)' <<< "$e_out"; then
  ok "F6 a row count above the rows read: every row read still prints, REGISTRY-INCOMPLETE, exit 1"
else
  bad "F6 row count mismatch (exit $e_rc): $(tail -2 <<< "$e_out" | tr '\n' ' ')"
fi
echo 'cp-ops-box-count 0' > "$FBI/registry.txt"
e_rc=0; e_out=$(fbi_run) || e_rc=$?
if [ "$e_rc" = 1 ] && [ "$e_out" = 'fleet-bundle-import-inventory: NO-LIVE-INSTANCES (nothing to check)
instances=0 true=0 unknown=0 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0' ]; then
  ok "F6 zero live rows is red (nothing to check is not a pass)"
else
  bad "F6 zero live rows (exit $e_rc): $e_out"
fi
# F7 — the real arm: F1's report passes the guard verbatim; a canary does not.
fleet_emit() {
  env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 \
    DEPLOY_SSH_KEY=dummy-key CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    CP_OPS_STUB_EMIT="$1" CP_OPS_STUB_EMIT_ERR="${2:-}" MIN_VERSION="${FE_MIN:-}" \
    bash "$RUNNER" fleet-bundle-import-inventory < /dev/null 2>&1
}
F_VER='min_version=0.2.42.94 reachable=4 version_unknown=6 versions=0.2.42.94:1,0.2.42.100:2,0.2.43:1'
fpre_rc=0; FPRE=$(fleet_emit '') || fpre_rc=$?
rc=0; out=$(fleet_emit "$f_out") || rc=$?
if [ "$fpre_rc" = 0 ] && [ "$rc" = 0 ] && [ "$out" = "$FPRE
$f_out
$F_VER" ] && grep -q '^--- stdin: scripts/cp-ops-fleet-bundle-import.remote.sh (byte-identical)$' <<< "$FPRE"; then
  ok "F7 the arm streams the CP body byte-identical; F1's report and the arm's min_version= line pass the real guard verbatim, exit 0"
else
  bad "F7 F1's report through the arm (exit $rc; bare run exit $fpre_rc)"; grep '^SECRET-GUARD' <<< "$out" | head -3 || true
fi
FCANARY='instance=KMQVWXYZgjqvyzKMQVWXYZgjqvyzKMQVWXYZgjqvyz allow_bundle_import=true'
rc=0; out=$(fleet_emit "$FCANARY" "stderr $CANARY") || rc=$?
if [ "$rc" = 1 ] && [[ "$out" != *KMQV* ]] && shapes_ok "$out" \
   && grep -Eq '^SECRET-GUARD: 2 line\(s\) withheld \(stdout 1 of [0-9]+, stderr 1 of 1\); remote exit 0$' <<< "$out"; then
  ok "F7 a 32+ run on stdout and on stderr: both withheld by the shared guard, no canary byte, exit 1"
else
  bad "F7 canary through the arm (exit $rc): $(grep 'SECRET-GUARD' <<< "$out" | tail -1)"
fi
# F14 — the running version.
# (a) The box body alone, on copies of box 1: the unit's PORT is the one read;
# two running units give the LOWER version by numeric segment (a string
# compare would pick 0.2.42.100); a running unit that answers nothing, or an
# answer with no plain version, makes the box unknown.
ver_on() { fbi_box_on "$1" | sed -n 's/^fbi-version=//p'; }
for v in port two oneoff badbody; do
  rm -rf "$FBI/w-$v"; cp -R "$FBI/boxes/192.0.2.11" "$FBI/w-$v"; rm -f "$FBI/w-$v/http."*
done
printf 'PORT=4001\0' >> "$FBI/w-port/root/proc/501/environ"
printf '{"version":"0.2.42.94"}' > "$FBI/w-port/http.4001"
printf '{"version":"9.9.9.9"}' > "$FBI/w-port/http.4000"
for v in two oneoff; do
  printf '%s\n' 'barkpark-slot@blue 501' 'barkpark-slot@green 502' > "$FBI/w-$v/units"
  mkdir -p "$FBI/w-$v/root/proc/502"; printf 'PORT=4001\0' > "$FBI/w-$v/root/proc/502/environ"
  printf '{"commit":"fixturesha1","version":"0.2.42.100"}' > "$FBI/w-$v/http.4000"
done
printf '{"version":"0.2.42.94","commit":"fixturesha2"}' > "$FBI/w-two/http.4001"
printf '{"commit":"unknown","version":"unknown"}' > "$FBI/w-badbody/http.4000"
: > "$FBI/curl.log"
for spec in "port|0.2.42.94" "two|0.2.42.94" "oneoff|unknown" "badbody|unknown"; do
  got=$(ver_on "$FBI/w-${spec%%|*}")
  if [ "$got" = "${spec#*|}" ]; then
    ok "F14 box body, ${spec%%|*}: fbi-version=$got"
  else
    bad "F14 box body, ${spec%%|*}: got '$got', want ${spec#*|}"
  fi
done
if [ ! -s "$FBI/violations" ] && [ -s "$FBI/curl.log" ] \
   && [ "$(grep -cvxE -- '-fsS --max-time 5 http://127[.]0[.]0[.]1:400[01]/v1/version' "$FBI/curl.log")" = 0 ]; then
  ok "F14 every HTTP read is one GET of 127.0.0.1's /v1/version on a unit's port, nothing else"
else
  bad "F14 an HTTP read other than GET /v1/version on 127.0.0.1: $(head -2 "$FBI/curl.log" | tr '\n' ' ')"
fi
# (b) The CP's parser: an answer whose only bad line is the version
# (0.2.42.100-rc1) is not taken, the version included.
box 192.0.2.22 badversion
printf '%s\n' 'cp-ops-box bbbbbbbb-0000-4000-8000-000000000022 192.0.2.22' 'cp-ops-box-count 1' > "$FBI/registry.txt"
m_rc=0; m_out=$(fbi_run) || m_rc=$?
cp "$FBI/registry.all" "$FBI/registry.txt"
if [ "$m_rc" = 0 ] && [ "$m_out" = "instance=bbbbbbbb-0000-4000-8000-000000000022 allow_bundle_import=unknown import_calls_14d=unknown journal_oldest=unknown $U6
box=bbbbbbbb version=unknown
instances=1 true=0 unknown=1 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0" ]; then
  ok "F14 a malformed fbi-version (0.2.42.100-rc1): the answer is not taken, box=bbbbbbbb version=unknown"
else
  bad "F14 a malformed fbi-version: $(head -2 <<< "$m_out" | tr '\n' ' ')"
fi
# (c) The runner, through the real arm and its guard: min_version= from the
# box= lines; with MIN_VERSION, at_or_above= and the ids below it.
V_CP='box=0a1b2c3d version=0.2.42.100
box=1b2c3d4e version=0.2.42.94
box=2c3d4e5f version=0.2.43.1
box=3d4e5f60 version=unknown
box=? version=0.2.42.99
instances=5 true=0 unknown=0 email_arm=0 email_arm_and_signup=0 token_ids_armed=0 host_turns_app_tokens=0 host_turns=0'
V_MIN='min_version=0.2.42.94 reachable=4 version_unknown=1 versions=0.2.42.94:1,0.2.42.99:1,0.2.42.100:1,0.2.43.1:1'
for spec in "|$V_MIN" \
            "0.2.42.100|$V_MIN
at_or_above=2/4 wanted=0.2.42.100 below=1b2c3d4e,?" \
            "0.2.42.95|$V_MIN
at_or_above=3/4 wanted=0.2.42.95 below=1b2c3d4e" \
            "0.2.42|$V_MIN
at_or_above=4/4 wanted=0.2.42 below=none" \
            "0.2.44|$V_MIN
at_or_above=0/4 wanted=0.2.44 below=0a1b2c3d,1b2c3d4e,2c3d4e5f,?"; do
  want_min=${spec%%|*}
  rc=0; out=$(FE_MIN="$want_min" fleet_emit "$V_CP") || rc=$?
  if [ "$rc" = 0 ] && [ "$out" = "$FPRE
$V_CP
${spec#*|}" ]; then
    ok "F14 MIN_VERSION='${want_min}': $(tail -1 <<< "$out"), verbatim through the guard, exit 0"
  else
    bad "F14 MIN_VERSION='${want_min}' (exit $rc): $(tail -2 <<< "$out" | tr '\n' ' ')"
  fi
done
# A CP failure carries no instances= summary: no version lines either.
rc=0; out=$(FE_MIN=0.2.42.100 fleet_emit 'fleet-bundle-import-inventory: NO-CONTROL-PLANE-CONTAINER') || rc=$?
if [ "$out" = "$FPRE
fleet-bundle-import-inventory: NO-CONTROL-PLANE-CONTAINER" ]; then
  ok "F14 a CP failure (no instances= summary): no min_version= or at_or_above= line"
else
  bad "F14 a CP failure still printed a version summary: $(tail -2 <<< "$out" | tr '\n' ' ')"
fi
# A malformed MIN_VERSION is refused before any ssh.
for bad in '0.2.42.100;id' 'v0.2.42' '0.2' '0.2.42.1.5' '0.2.42.1234567' ' 0.2.42'; do
  rc=0; out=$(FE_MIN="$bad" fleet_emit "$V_CP") || rc=$?
  if [ "$rc" = 1 ] && [ "$out" = 'min_version must be A.B.C or A.B.C.D (digits only)' ]; then
    ok "F14 MIN_VERSION='$bad' refused at the runner, no ssh"
  else
    bad "F14 MIN_VERSION='$bad' (exit $rc): $(head -1 <<< "$out")"
  fi
done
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
mkdir -p "$PAI/bin" "$PAI/root/opt/barkpark/cloud" || exit 1
PAI_ENV="$PAI/root/opt/barkpark/cloud/.env"
PAI_CANARY=c4a11a7e-5e1f-4d1d-9c0d-ca7a12ee0001
PAI_OTHER1=0f0e0d0c-0b0a-4909-8807-060504030201
PAI_OTHER2=AABBCCDD-EEFF-4011-8022-334455667788
PAI_STAMP=20261210T120000Z
cat > "$PAI/bin/ssh" <<'SEOF' || exit 1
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
cat > "$PAI/bin/date" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$*" = "-u +%Y%m%dT%H%M%SZ" ] || { echo "STUB-DATE-UNEXPECTED $*"; exit 9; }
cat "$PAI_FX/stamp"
SEOF
chmod +x "$PAI/bin/"* || exit 1
stub_check "$PAI/bin" ssh date
mkdir -p "$PAI/fx"
printf '%s\n' "$PAI_STAMP" > "$PAI/fx/stamp"
# The fixture env file's lines that are NOT ours: a comment naming the key, a
# quoted value, a tab, a CRLF line, non-ASCII, a blank line — and no line feed
# after the last one.
printf '%s\n' '# control plane env (fixture)' '# PLATFORM_ADMIN_USER_IDS=11111111-1111-1111-1111-111111111111' \
  'DATABASE_URL="ecto://u:fixturepw@db/cp"' 'PLATFORM_ADMIN_EMAILS=' > "$PAI/pre.txt"
printf 'X_TAB=a\tb\r\nX_UTF8=bl\303\245b\303\246r\n\nPORT_BLUE=4101' > "$PAI/post.txt"
pai_fresh() { # set -e is off in its $(…) callers: a failed reset returns 125
  if rm -rf "${PAI:?}/log" "${PAI:?}/tmp" "${PAI:?}/home" && mkdir -p "$PAI/log" "$PAI/tmp" "$PAI/home" \
     && rm -f "$PAI/fx/ssh-fail"; then
    return 0
  fi
  echo "SETUP-FAILED: pai_fresh could not reset $PAI" >&2
  return 125
}
ALL_PAI_OUT="$WORK/pai-all-out.txt"; : > "$ALL_PAI_OUT"
ALL_PAI_LOG="$WORK/pai-all-log.txt"; : > "$ALL_PAI_LOG"
# pai_run [VAR=value ...] — the real arm through the executing stubs.
pai_run() {
  local rc=0 out
  pai_fresh || return 125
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
  ok "G1 one valid id -> env_line=added, the line appended after a line feed for the unterminated last line, a backup equal to before"
else
  bad "G1 added: $(tr '\n' ' ' <<< "$out") backups=[$(pai_backups | tr '\n' ' ')]"
  diff <(od -c "$PAI/want1") <(od -c "$PAI_ENV") | head -10 || true
fi
if [ "$(head -c "$(wc -c < "$PAI/orig1")" "$PAI_ENV" | cksum)" = "$(cksum < "$PAI/orig1")" ]; then
  ok "G1 every original byte kept, in place (CRLF, tab, quotes, non-ASCII)"
else
  bad "G1 an original byte changed"
fi
m1=$(pai_mode "$PAI_ENV"); mb=$(pai_mode "$PAI_ENV.pre-admin-ids.$PAI_STAMP")
if [ "$m1" = 640 ] && [ "$mb" = 640 ]; then
  ok "G1 the env file and its backup keep the file's mode ($m1)"
else
  bad "G1 modes: env $m1, backup $mb (want 640)"
fi
g1_dir=$(pai_dir)
if grep -qv -E '^\.env(\.pre-admin-ids\.[0-9TZ]+)?$' <<< "$g1_dir"; then
  bad "G1 left a stray file beside the env file: $(pai_dir | tr '\n' ' ')"
else
  ok "G1 no temp file left beside the env file"
fi

# G2 — the same value again: unchanged, nothing written, no backup.
pai_clear_backups
cp -p "$PAI_ENV" "$PAI/after1"
touch -t 202001010000 "$PAI_ENV"; touch -t 202001010001 "$PAI/mtime-ref"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" = "$(pai_want 1 unchanged no ok 0)" ] && cmp -s "$PAI_ENV" "$PAI/after1" \
   && [ -z "$(pai_backups)" ] && [ -z "$(find "$PAI_ENV" -newer "$PAI/mtime-ref")" ] \
   && [ "$(pai_mode "$PAI_ENV")" = 640 ]; then
  ok "G2 the same id again -> env_line=unchanged, backup=no, the file not rewritten (mtime kept)"
else
  bad "G2 unchanged: $(tr '\n' ' ' <<< "$out") backups=[$(pai_backups | tr '\n' ' ')]"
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
  ok "G3 a different value (2 ids, mixed case) -> env_line=replaced; every other line byte-identical; a backup equal to before"
else
  bad "G3 replaced: $(tr '\n' ' ' <<< "$out")"
  diff <(od -c "$PAI/want3") <(od -c "$PAI_ENV") | head -10 || true
fi
# And back to the canary: the line replaced again, the old value gone.
pai_clear_backups
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" = "$(pai_want 1 replaced yes ok 0)" ] && cmp -s "$PAI_ENV" "$PAI/orig3"; then
  ok "G3 replaced back -> the file equals its first state byte for byte"
else
  bad "G3 replaced back: $(tr '\n' ' ' <<< "$out")"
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
    bad "G4 ${spec%%|*}: $(tr '\n' ' ' <<< "$out") ssh-called=$([ -e "$PAI/log/argv" ] && echo yes || echo no)"
    g4_bad=1
  fi
done
pai_fresh   # outside the $(…) below: there its 125 would be overwritten
out=$(env -i PATH="$PAI/bin:$PATH" HOME="$PAI/home" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid PAI_FX="$PAI/fx" PAI_LOG="$PAI/log" CP_OPS_PAI_ROOT="$PAI/root" \
  bash "$RUNNER" cp-set-platform-admin-ids < /dev/null 2>&1; echo "=== exit $?")
if [ "$out" != "$(pai_want 0 unchanged no refused:invalid-secret 1)" ] || [ -e "$PAI/log/argv" ]; then
  bad "G4 unset (not in the env at all): $(tr '\n' ' ' <<< "$out")"; g4_bad=1
fi
[ "$g4_bad" = 1 ] || ok "G4 18 invalid/empty/unset secrets -> ids=0 env_line=unchanged backup=no result=refused:invalid-secret, exit 1, ssh never called, file untouched"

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
    bad "G5 ${spec%%|*}: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
  fi
done
cp "$PAI/orig1" "$PAI_ENV"
: > "$PAI_ENV.pre-admin-ids.$PAI_STAMP"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" != "$(pai_want 1 unchanged no refused:backup-exists 1)" ] || ! cmp -s "$PAI_ENV" "$PAI/orig1" \
   || [ -s "$PAI_ENV.pre-admin-ids.$PAI_STAMP" ] || [ "$(pai_dir | wc -l | tr -d ' ')" != 2 ]; then
  bad "G5 backup-exists: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
fi
pai_clear_backups
mv "$PAI_ENV" "$PAI/real.env"; ln -s "$PAI/real.env" "$PAI_ENV"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" != "$(pai_want 1 unchanged no refused:env-file-is-symlink 1)" ] || ! cmp -s "$PAI/real.env" "$PAI/orig1" || [ ! -L "$PAI_ENV" ]; then
  bad "G5 env-file-is-symlink: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
fi
rm -f "$PAI_ENV"
out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
if [ "$out" != "$(pai_want 1 unchanged no refused:no-env-file 1)" ] || [ -e "$PAI_ENV" ] || [ -n "$(pai_dir)" ]; then
  bad "G5 no-env-file: $(tr '\n' ' ' <<< "$out")"; g5_bad=1
fi
mv "$PAI/real.env" "$PAI_ENV"
[ "$g5_bad" = 1 ] || ok "G5 duplicate, export, spaced, indented, backup-exists, symlink, missing -> refused:<word>, exit 1, nothing written or created"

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
  ok "G6 ssh fails -> env_line=unknown backup=unknown result=refused:cp-hop-failed, ssh's stderr under its own heading, exit 1"
else
  bad "G6 ssh failure: $(tr '\n' ' ' <<< "$out")"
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
  [ "$out" = "$(pai_want 2 unknown unknown "refused:$word" 1)" ] || { bad "G6 $name: $(tr '\n' ' ' <<< "$out")"; g6_bad=1; }
done
out=$(pai_stub CP_OPS_STUB_PAI_OUT='env_line=unchanged\nbackup=yes\nresult=refused:write-failed' CP_OPS_STUB_PAI_RC=1)
[ "$out" = "$(pai_want 2 unchanged yes refused:write-failed 1)" ] || { bad "G6 refused after the backup: $(tr '\n' ' ' <<< "$out")"; g6_bad=1; }
[ "$g6_bad" = 1 ] || ok "G6 an answer that disagrees with itself or the exit status, an extra or echoed line -> refused, the CP's stdout never printed"
UPPER_CANARY=$(printf '%s' "$PAI_CANARY" | tr 'a-f' 'A-F')
for e in "warning: $PAI_CANARY" "warning: $UPPER_CANARY"; do
  out=$(pai_stub CP_OPS_STUB_EMIT_ERR="$e")
  if [ "$out" = "$(pai_want 2 added yes refused:stderr-withheld 1)" ]; then
    ok "G6 an id on stderr ($( [ "$e" = "warning: $PAI_CANARY" ] && echo lower || echo upper) case) -> stderr dropped whole, result=refused:stderr-withheld, exit 1"
  else
    bad "G6 id on stderr: $(tr '\n' ' ' <<< "$out")"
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
    ok "G6 an id on stderr with $name -> stderr dropped before the early report, result=refused:$word, exit 1"
  else
    bad "G6 id on stderr with $name: the early report printed stderr or the wrong lines: $(grep -c . <<< "$out") lines, canary $([[ "$out" == *"$PAI_CANARY"* ]] && echo PRINTED || echo absent)"
  fi
done
out=$(pai_stub CP_OPS_STUB_EMIT_ERR='token KMQVWXYZgjqvyzKMQVWXYZgjqvyzKMQVWXYZgjqvyz')
if grep -Eq '^SECRET-GUARD: line 1 withheld \(stderr; len [0-9]+; ctrl 0; reasons: b64url32,b64std40\)$' <<< "$out" \
   && grep -Eq '^SECRET-GUARD: 1 line\(s\) withheld \(stdout 0 of 4, stderr 1 of 1\); remote exit 0$' <<< "$out" \
   && [[ "$out" != *KMQV* ]] && [[ "$out" == *"=== exit 1" ]] && shapes_ok "$out"; then
  ok "G6 a 32+ run on stderr -> withheld by the shared per-line guard (stderr kept apart), exit 1"
else
  bad "G6 guard on stderr: $(tr '\n' ' ' <<< "$out")"
fi
out=$(pai_stub CP_OPS_STUB_EMIT_ERR='Warning: Permanently added the host key.')
if [ "$out" = "$(printf 'ids=2\nenv_line=added\nbackup=yes\nresult=ok\n== stderr (ssh and the remote body; line numbers count from 1 again) ==\nWarning: Permanently added the host key.\n=== exit 0')" ]; then
  ok "G6 a clean stderr line prints under its own heading, after the four lines"
else
  bad "G6 clean stderr: $(tr '\n' ' ' <<< "$out")"
fi
# The body alone re-checks the value it reads.
PAI_BODY="$WORK/pai-body.sh"
awk '/^  cp-set-platform-admin-ids\)$/ {a=1} a && /# cp-set-platform-admin-ids: control-plane hop/ {b=1} b && /^    . 2> "\$PAI_DIR\/err"\) \|\| pai_rc=\$\?$/ {exit} b {print}' "$SCRIPT" > "$PAI_BODY"
g6b_bad=0
[ "$(wc -l < "$PAI_BODY" | tr -d ' ')" -gt 40 ] || { bad "G6 could not extract the CP body ($(wc -l < "$PAI_BODY") lines)"; g6b_bad=1; }
cp "$PAI/orig1" "$PAI_ENV"
for v in "" "x" "$PAI_CANARY," "$PAI_CANARY;id"; do
  out=$(printf '%s\n' "$v" | env -i PATH="$PAI/bin:$PATH" PAI_FX="$PAI/fx" PAI_LOG="$PAI/log" CP_OPS_PAI_ROOT="$PAI/root" bash -c "$(cat "$PAI_BODY")"; echo "=== exit $?")
  if [ "$out" != "$(printf 'env_line=unchanged\nbackup=no\nresult=refused:cp-invalid-value\n=== exit 1')" ] || ! cmp -s "$PAI_ENV" "$PAI/orig1"; then
    bad "G6 body fed [$v]: $(tr '\n' ' ' <<< "$out")"; g6b_bad=1
  fi
done
[ "$g6b_bad" = 1 ] || ok "G6 the CP body alone refuses an empty or malformed line 1 (cp-invalid-value), file untouched"

# G7 — nowhere: the canary, restarts; and the output's shape.
for flags in "-x" ""; do
  cp "$PAI/orig1" "$PAI_ENV"; pai_clear_backups
  if [ -n "$flags" ]; then out=$(PAI_BASH_FLAGS=-x pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY")
  else out=$(pai_run PLATFORM_ADMIN_USER_IDS="$PAI_CANARY" SHELLOPTS=xtrace PAI_REMOTE_XTRACE=1); fi
  if [[ "$out" == *"result=ok"* ]] && [[ "$out" != *"$PAI_CANARY"* ]] && cmp -s "$PAI_ENV" "$PAI/want1"; then
    ok "G7 under ${flags:-SHELLOPTS=xtrace + remote bash -x}: result=ok, the canary in no trace line"
  else
    bad "G7 trace (${flags:-SHELLOPTS}): canary or result missing: $(grep -c . <<< "$out") lines"
  fi
done
pai_clear_backups
leak=""
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$ALL_PAI_OUT" && leak="$leak outputs"
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$ALL_PAI_LOG" && leak="$leak stub-logs(argv/env)"
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$GOLDEN" && leak="$leak golden"
LC_ALL=C grep -aqiF -- "$PAI_CANARY" "$WORK/actual.txt" && leak="$leak this-run's-golden-cases"
if [ -z "$leak" ] && [ -s "$ALL_PAI_OUT" ] && [ -s "$ALL_PAI_LOG" ]; then
  ok "G7 the canary id is in no output, no ssh argv or env log, not in the golden"
else
  bad "G7 the canary id leaked into:${leak:- (nothing captured: the check measured nothing)}"
fi
# The control for the line above: the env log DOES hold the runner's env, so
# grep would see a value that reached it.
if LC_ALL=C grep -aqF -- "CP_OPS_PAI_ROOT=$PAI/root" "$ALL_PAI_LOG"; then
  ok "G7 control: the stub env log carries the run's env (a leaked value would be found)"
else
  bad "G7 control: the stub env log is empty of the run's env"
fi
if [ ! -e "$PAI/log/restart" ] && ! LC_ALL=C grep -aqE '^(docker|docker-compose|systemctl|service) ' "$ALL_PAI_LOG"; then
  ok "G7 nothing restarted: no docker, docker-compose, systemctl or service call in any run"
else
  bad "G7 a restart-class command was called"
fi
if grep -v '^ *#' "$PAI_BODY" | LC_ALL=C grep -nwE '(docker|systemctl|service|compose|kill|reboot)' > /dev/null; then
  bad "G7 the CP body names a restart-class command"
else
  ok "G7 the CP body names no docker/systemctl/service/compose/kill/reboot"
fi
bad_lines=$(grep -vE '^(ids=[0-9]+|env_line=(added|replaced|unchanged|unknown)|backup=(yes|no|unknown)|result=(ok|refused:[a-z][a-z-]*))$' "$ALL_PAI_OUT" \
  | grep -vE '^(== stderr \(ssh and the remote body; line numbers count from 1 again\) ==|ssh: connect to host cp\.example\.invalid port 22: refused|Warning: Permanently added the host key\.|SECRET-GUARD: .*)$' \
  | grep -vE '^\+' || true)
if [ -z "$bad_lines" ]; then
  ok "G7 every output line of every run is one of the fixed shapes (or a stderr/guard line a test planted)"
else
  bad "G7 unexpected output lines: $(head -3 <<< "$bad_lines" | tr '\n' ' ')"
fi

# ── H: fleet-list-cloud-admin-token ─────────────────────────────────────────
# The real arm, end to end, through EXECUTING stubs: one `ssh` that plays the
# control plane (runs the CP body with a stub `docker` whose registry and held
# tokens are fixture FILES), each managed box and guerrilla (runs the box body
# on that box's fixture tree, CP_OPS_INV_ROOT, with stub systemctl, sudo, psql
# and flock). psql pins the read-only session, statement logging off and the SQL
# text, and answers the token lookup from the box's token table the way Postgres
# would (hash, admin, not revoked, not expired). Every stub logs its argv; box
# stderr is logged too.
#   H1 the fleet: one row per registry row, then guerrilla, then the summary —
#      exactly: unset (slot layout) -> added; already set in the environ ->
#      already-set; no live admin row -> refused; two rows -> refused; an
#      unreachable box and a box with nothing running -> unknown; a blank line
#      replaced in a plain layout; export form, symlink, duplicate, a pending
#      other value, a held deploy lock -> refused; Cloud holds no token ->
#      refused and never dialled; guerrilla (slot layout) -> added.
#   H2 no canary token, hash, token id, env value, address or path in the
#      output, any argv, or box stderr; none in the golden either.
#   H3 the writes are exactly the boot env sources of the boxes that print
#      `added`, each with ONE backup beside it, byte-identical to the original
#      and with its mode; the new files are the originals plus the one line,
#      every other line byte for byte (no trailing line feed, CR, tab, comment
#      naming the key); a blank line is replaced where it stands.
#   H4 a second run writes nothing and still says `added` where the id is in.
#   H5 guerrilla's own failures; H6 the budget; H7 the strict stderr guard;
#   H8 the box body alone refuses a malformed hash before psql.
#   H10 the count of OTHER admin tokens used within 14 days, per box and summed:
#      0, 2, stale / revoked / expired / non-admin / Cloud's own rows not
#      counted, read for an already-set and a refused box, `unknown` where the
#      database is not read; a box answer carrying anything but digits there
#      (an id) is withheld whole; guerrilla's count on the runner's path.
#   H11 fleet-list-cloud-admin-token-plan, run FIRST on the unwritten fleet:
#      would-add where a write run adds, every env source byte-identical, no
#      backup, the lock never taken, the counts equal to the write run's; its
#      unknown and refused rows DECLINE (exit 78, one `PLAN:` verdict line,
#      the same line in $CP_OPS_VERDICT) where the write run exits 1; and a
#      box answering the other mode's word is unknown and fails (exit 1).
#   H12 the keep-own boxes (OTI_KEEP_OWN_ADMIN_IDS): plan says would-add with
#      kept_own=<N>; the write puts Cloud's id plus the box's own recent admin
#      ids (not stale, revoked, expired or non-admin ones) into every source;
#      an ordinary box is unchanged; no token id reaches the output; a failed,
#      garbled or short own read -> unknown with no write; a second run writes
#      nothing; a garbled keep-own answer is unknown on the CP.
OTI_REMOTE="$ROOT/scripts/cp-ops-fleet-operator-token-ids.remote.sh"
G="$WORK/oti"
mkdir -p "$G/bin" "$G/cp/root/.ssh" "$G/boxes" "$G/cloud" "$G/log" "$G/home" "$G/tmp" || exit 1
printf 'synthetic fixture key, not a key\n' > "$G/cp/root/.ssh/barkpark_indx"
OTI_RPC='rows = Enum.filter(BarkparkCloud.Registry.all_barkparks(), fn b -> is_binary(b.host) and b.host != "" and b.mode != "self_hosted" end); Enum.each(rows, fn b -> IO.puts("cp-ops-box " <> to_string(b.id) <> " " <> b.host) end); IO.puts("cp-ops-box-count " <> Integer.to_string(length(rows)))'
printf '%s' "$OTI_RPC" > "$G/rpc.want"
cat > "$G/bin/ssh" <<'SEOF' || exit 1
#!/usr/bin/env bash
# One ssh for every hop: the runner's (CP, guerrilla) and the CP's (each box).
{ printf 'ssh'; printf ' %q' "$@"; echo; } >> "$G/log/argv"
host=""
for a in "$@"; do case "$a" in root@*) host=${a#root@} ;; esac; done
cmd=${!#}
if [ "$host" = cp.example.invalid ]; then
  case "$cmd" in
    'bash -c "$(cat)" fleet-list-cloud-admin-token'|'bash -c "$(cat)" fleet-plan-cloud-admin-token'|'bash -c "$(cat)" guerrilla-hash') ;;
    *) echo "ssh cp: unexpected remote command" >> "$G/log/violations"; exit 9 ;;
  esac
  echo cp >> "$G/log/hops"
  exec env -i PATH="$PATH" HOME="$G/home" LC_ALL=C G="$G" CP_OPS_OTI_ROOT="$G/cp" \
    ${G_BUDGET:+CP_OPS_OTI_BUDGET=$G_BUDGET} bash -c "$cmd"
fi
case "$host" in
  guerrilla.example.invalid) want='bash -c '\''IFS= read -r H || H=""; eval "$(cat)"'\'' guerrilla-box' ;;
  *) want='bash -c '\''IFS= read -r H || H=""; eval "$(cat)"'\'' oti-box' ;;
esac
[ "$cmd" = "$want" ] || [ "$host" != guerrilla.example.invalid ] || [ "$cmd" != "$want-plan" ] || want=$cmd
[ "$cmd" = "$want" ] || { echo "ssh $host: unexpected remote command" >> "$G/log/violations"; exit 9; }
echo "$host" >> "$G/log/hops"
b="$G/boxes/$host"
case "$(cat "$b/mode" 2>/dev/null)" in
  ok) exec env -i PATH="$PATH" HOME="$G/home" LC_ALL=C G="$G" G_BOX="$b" CP_OPS_INV_ROOT="$b/root" \
        bash -c "$cmd" 2>> "$G/log/box-stderr" ;;
  unreachable) cat > /dev/null; echo "ssh: connect to host $host port 22: Connection refused" >&2; exit 255 ;;
  hostile) cat > /dev/null; printf '%b' "$(cat "$b/answer")" ;;
  *) cat > /dev/null; echo "ssh: no fixture for $host" >> "$G/log/violations"; exit 255 ;;
esac
SEOF
cat > "$G/bin/timeout" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1" != -k ] || shift 2
echo "$1 ${2##*/}" >> "$G/log/timeout"
shift; exec "$@"
SEOF
# The Cloud container. cloud/<key>.token is the token it holds for a row
# (<key> = the registry id, or `guerrilla`); cloud/<key>.word a fixed answer.
cat > "$G/bin/docker" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'docker'; printf ' %q' "$@"; echo; } >> "$G/log/argv"
case "$1" in
  ps) [ "$*" = "ps -q --filter ancestor=cloud-control_plane:latest" ] || { echo "docker $*" >> "$G/log/violations"; exit 9; }
      [ -f "$G/no-container" ] || echo 0123456789ab ;;
  exec)
    [ "$#" = 5 ] && [ "$2 $3 $4" = "0123456789ab bin/barkpark_cloud rpc" ] || { echo "docker exec argv" >> "$G/log/violations"; exit 9; }
    code=$5
    if [ "$code" = "$(cat "$G/rpc.want")" ]; then cat "$G/registry.txt"; exit 0; fi
    for frag in 'BarkparkCloud.Registry.reveal_admin_token(bp)' \
                'Base.encode16(:crypto.hash(:sha256, t), case: :lower)' 'IO.puts(answer)'; do
      case "$code" in *"$frag"*) ;; *) echo "docker rpc: unexpected code" >> "$G/log/violations"; exit 9 ;; esac
    done
    re='BarkparkCloud\.Registry\.get_barkpark\(~s\(([a-z0-9-]+)\)\)'
    if [[ "$code" == *'BarkparkCloud.Registry.get_barkpark_by_public_host(~s(guerrilla.barkpark.cloud))'* ]]; then
      k=guerrilla
    elif [[ "$code" =~ $re ]]; then
      k=${BASH_REMATCH[1]}
    else
      echo "docker rpc: no row expression" >> "$G/log/violations"; exit 9
    fi
    if [ -f "$G/cloud/$k.token" ]; then h=$(sha256sum < "$G/cloud/$k.token"); echo "${h%% *}"
    elif [ -f "$G/cloud/$k.word" ]; then cat "$G/cloud/$k.word"
    else echo NO-BARKPARK-ROW; fi ;;
  *) echo "docker $*" >> "$G/log/violations"; exit 9 ;;
esac
SEOF
cat > "$G/bin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
pid=$(awk -v u="${*: -1}" '$1 == u { print $2 }' "$G_BOX/units" 2>/dev/null)
case "$*" in
  "is-active "*) [ -n "$pid" ] && { echo active; exit 0; }; echo inactive; exit 3 ;;
  "show -p MainPID --value "*) echo "${pid:-0}" ;;
  *) echo "systemctl $*" >> "$G/log/violations"; exit 9 ;;
esac
SEOF
cat > "$G/bin/sudo" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1 $2" = "-u postgres" ] || { echo "sudo $*" >> "$G/log/violations"; exit 9; }
shift 2; exec "$@"
SEOF
cat > "$G/bin/flock" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$*" = "-n 9" ] || { echo "flock $*" >> "$G/log/violations"; exit 9; }
echo "${G_BOX##*/}" >> "$G/log/flock-calls"
[ ! -f "$G_BOX/locked" ]
SEOF
# psql: pins argv, the read-only session with statement logging off, and the
# SQL text with the hash masked (the SQL itself is never logged: it carries the
# hash). Answers from $G_BOX/tokens.tsv: id, token, admin, revoked, expired
# (TAB-separated, 1/0), days since last use (`-` = never): at most two rows
# with the hash, as the LIMIT 2 does, then the count of the other live admin
# rows used within 14 days, then (a keep-own box's SQL only: logged to
# psql-keep) the ids of exactly those rows, sorted. $G_BOX/psql-fail: the read
# fails (exit 2); $G_BOX/psql-own: `garble` (one id line is not a uuid) or
# `short` (one id fewer than the count).
cat > "$G/bin/psql" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'psql'; printf ' %q' "$@"; echo; } >> "$G/log/argv"
echo "${G_BOX##*/}" >> "$G/log/psql-calls"
v() { echo "psql: $1" >> "$G/log/violations"; exit 3; }
for o in default_transaction_read_only=on log_statement=none log_min_duration_statement=-1 log_min_error_statement=panic; do
  case " $PGOPTIONS " in *" -c $o "*) ;; *) v "option $o missing" ;; esac
done
[ "$*" = "-X -q -A -t -v ON_ERROR_STOP=1 -d barkpark_prod" ] || v "argv"
sql=$(cat)
want='BEGIN READ ONLY;
SELECT id::text FROM api_tokens WHERE token_hash = $h$<H>$h$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND '"'admin'"' = ANY(permissions) LIMIT 2;
SELECT '"'oti-other '"' || count(*)::text FROM api_tokens WHERE token_hash <> $h$<H>$h$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND '"'admin'"' = ANY(permissions) AND last_used_at > now() - interval '"'14 days'"';'
# The keep-own SELECT: the count's WHERE, byte for byte, then ORDER BY id.
want_own='SELECT '"'oti-own '"' || id::text FROM api_tokens WHERE token_hash <> $h$<H>$h$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND '"'admin'"' = ANY(permissions) AND last_used_at > now() - interval '"'14 days'"' ORDER BY id;'
got=$(printf '%s\n' "$sql" | sed -E 's/\$h\$[0-9a-f]{64}\$h\$/$h$<H>$h$/g')
keep=0
if [ "$got" = "$want
$want_own
COMMIT;" ]; then
  keep=1; echo "${G_BOX##*/}" >> "$G/log/psql-keep"
else
  [ "$got" = "$want
COMMIT;" ] || v "unexpected SQL"
fi
h=${sql#*\$h\$}; h=${h%%\$h\$*}
# Both SELECTs carry the same hash.
[ "$(printf '%s\n' "$sql" | grep -oE '\$h\$[0-9a-f]{64}\$h\$' | sort -u | wc -l | tr -d ' ')" = 1 ] || v "two hashes"
[ ! -f "$G_BOX/psql-fail" ] || { echo "psql: error: connection to server failed" >&2; exit 2; }
n=0; o=0
while IFS=$'\t' read -r id tok adm rev exp used; do
  th=$(printf '%s' "$tok" | sha256sum); th=${th%% *}
  if [ "$th" = "$h" ] && [ "$adm" = 1 ] && [ "$rev" = 0 ] && [ "$exp" = 0 ] && [ "$n" -lt 2 ]; then echo "$id"; n=$((n + 1)); fi
  if [ "$th" != "$h" ] && [ "$adm" = 1 ] && [ "$rev" = 0 ] && [ "$exp" = 0 ] && [ "$used" != - ] && [ "$used" -lt 14 ]; then o=$((o + 1)); [ "$keep" = 0 ] || echo "$id" >> "$G/log/own-ids.$$"; fi
done < "$G_BOX/tokens.tsv"
echo "oti-other $o"
if [ "$keep" = 1 ] && [ -f "$G/log/own-ids.$$" ]; then
  LC_ALL=C sort "$G/log/own-ids.$$" > "$G/log/own-sorted.$$"
  case "$(cat "$G_BOX/psql-own" 2>/dev/null)" in
    garble) sed '1s/^/x/' "$G/log/own-sorted.$$" ;;
    short) sed '1d' "$G/log/own-sorted.$$" ;;
    *) cat "$G/log/own-sorted.$$" ;;
  esac | sed 's/^/oti-own /'
fi
rm -f "$G/log/own-ids.$$" "$G/log/own-sorted.$$"
SEOF
chmod +x "$G/bin/"* || exit 1
stub_check "$G/bin" ssh timeout docker systemctl sudo flock psql
G_ENV=CanaryOtiEnvValue
gtok() { printf 'bpk_fixtureOti%sTokenZq7Wx3Lp9' "$1"; }     # a synthetic token per name
gid() { printf 'face%04d-0000-4000-8000-0000000%05d' "$1" "$1"; } # a synthetic api_tokens.id
# obox HOST ID [UNIT PID] — a box answering for registry row ID, Cloud holding
# its token; a running unit with DATABASE_URL in its environ.
obox() {
  local b="$G/boxes/$1"
  mkdir -p "$b/root/opt/barkpark" "$b/root/proc"
  echo ok > "$b/mode"; : > "$b/units"; : > "$b/tokens.tsv"
  gtok "$2" > "$G/cloud/$2.token"
  if [ -n "${3:-}" ]; then
    echo "$3 $4" > "$b/units"; mkdir -p "$b/root/proc/$4"
    printf 'DATABASE_URL=postgres://bp:%s@localhost/barkpark_prod\0SECRET_KEY_BASE=%s\0' "$G_ENV" "$G_ENV" > "$b/root/proc/$4/environ"
  fi
}
# orow HOST TOKEN-NAME ID ADMIN REVOKED EXPIRED [DAYS-SINCE-USED|-] — one
# api_tokens row on HOST (last used today unless given; `-` = never).
orow() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$3" "$(gtok "$2")" "$4" "$5" "$6" "${7:-0}" >> "$G/boxes/$1/tokens.tsv"; }
slots() { mkdir -p "$1/.slots"; printf 'BARKPARK_PORT_OVERRIDE=4001\nMIX_BUILD_ROOT=/opt/barkpark/api/_build_blue\n' > "$1/.slots/blue.env"
          printf 'BARKPARK_PORT_OVERRIDE=4002\nMIX_BUILD_ROOT=/opt/barkpark/api/_build_green\nBARKPARK_SITE_DEPLOY_APPLY=1\n' > "$1/.slots/green.env"; }
# a1 — UNSET, slot layout, lock free: added. .env carries every line shape that
# must survive byte for byte, and no trailing line feed.
obox 192.0.2.31 a1 barkpark-slot@blue 601; A="$G/boxes/192.0.2.31/root/opt/barkpark"
orow 192.0.2.31 a1 "$(gid 1)" 1 0 0; orow 192.0.2.31 other "$(gid 91)" 1 0 0 1
# Its OTHER admin rows: 2 used within 14 days (counted); one stale (30 days),
# one revoked, one expired, one not admin, one never used (none counted).
orow 192.0.2.31 other2 "$(gid 94)" 1 0 0 13; orow 192.0.2.31 stale "$(gid 95)" 1 0 0 30
orow 192.0.2.31 revoked "$(gid 96)" 1 1 0 1; orow 192.0.2.31 expired "$(gid 97)" 1 0 1 1
orow 192.0.2.31 notadmin "$(gid 98)" 0 0 0 1; orow 192.0.2.31 never "$(gid 99)" 1 0 0 -
printf 'SECRET_KEY_BASE=%s\n# BARKPARK_OPERATOR_TOKEN_IDS= is set per box\nDATABASE_URL="postgres://bp:%s@localhost/barkpark_prod"\nPOOL_SIZE=10   \nWEIRD=a\tb\r\n\nBARKPARK_OPERATOR_EMAILS=\nLAST=no-line-feed' \
  "$G_ENV" "$G_ENV" > "$A/.env"
chmod 600 "$A/.env"; slots "$A"
mkdir -p "$G/boxes/192.0.2.31/root/var/lock"; : > "$G/boxes/192.0.2.31/root/var/lock/barkpark-instance-deploy.lock"
# a2 — ALREADY SET in the running environ (two units, one armed): untouched.
obox 192.0.2.32 a2 barkpark-slot@green 602; B2="$G/boxes/192.0.2.32"
echo 'barkpark-slot@blue 612' >> "$B2/units"; mkdir -p "$B2/root/proc/612"
printf 'DATABASE_URL=postgres://bp:x@localhost/barkpark_prod\0' > "$B2/root/proc/612/environ"
printf 'BARKPARK_OPERATOR_TOKEN_IDS= %s ,\0DATABASE_URL=postgres://bp:x@localhost/barkpark_prod\0' "$(gid 92)" > "$B2/root/proc/602/environ"
orow 192.0.2.32 a2 "$(gid 2)" 1 0 0; orow 192.0.2.32 other "$(gid 82)" 1 0 0 2
printf 'A=1\n' > "$B2/root/opt/barkpark/.env"
# a3 — the only row with Cloud's token is REVOKED, one is not admin, one is
# EXPIRED: no live admin row.
obox 192.0.2.33 a3 barkpark 603
orow 192.0.2.33 a3 "$(gid 3)" 1 1 0; orow 192.0.2.33 a3 "$(gid 33)" 0 0 0; orow 192.0.2.33 a3 "$(gid 333)" 1 0 1
printf 'A=1\n' > "$G/boxes/192.0.2.33/root/opt/barkpark/.env"
# a4 — TWO live admin rows with that hash.
obox 192.0.2.34 a4 barkpark 604
orow 192.0.2.34 a4 "$(gid 4)" 1 0 0; orow 192.0.2.34 a4 "$(gid 44)" 1 0 0
printf 'A=1\n' > "$G/boxes/192.0.2.34/root/opt/barkpark/.env"
# a5 — UNREACHABLE.
obox box-5.fleet.example.invalid a5; echo unreachable > "$G/boxes/box-5.fleet.example.invalid/mode"
# a6 — PLAIN layout (no .slots), a BLANK line in the middle: replaced in place.
obox 192.0.2.36 a6 barkpark 606; A6="$G/boxes/192.0.2.36/root/opt/barkpark"
orow 192.0.2.36 a6 "$(gid 66)" 1 0 1; orow 192.0.2.36 a6 "$(gid 666)" 0 0 0; orow 192.0.2.36 a6 "$(gid 6)" 1 0 0
printf 'A=1\nBARKPARK_OPERATOR_TOKEN_IDS=" , "\nB=2\n' > "$A6/.env"
# a7 export form, a8 symlink, a9 duplicate, a10 a pending other value.
for spec in "37|a7|export BARKPARK_OPERATOR_TOKEN_IDS=\n" "39|a9|BARKPARK_OPERATOR_TOKEN_IDS=\nBARKPARK_OPERATOR_TOKEN_IDS=\n" \
            "40|a10|BARKPARK_OPERATOR_TOKEN_IDS=$(gid 93)\n" "38|a8|"; do
  IFS='|' read -r o k body <<< "$spec"
  obox "192.0.2.$o" "$k" barkpark "6$o"; orow "192.0.2.$o" "$k" "$(gid "$o")" 1 0 0
  printf 'A=1\n%b' "$body" > "$G/boxes/192.0.2.$o/root/opt/barkpark/.env.real"
done
mv "$G/boxes/192.0.2.37/root/opt/barkpark/.env.real" "$G/boxes/192.0.2.37/root/opt/barkpark/.env"
mv "$G/boxes/192.0.2.39/root/opt/barkpark/.env.real" "$G/boxes/192.0.2.39/root/opt/barkpark/.env"
mv "$G/boxes/192.0.2.40/root/opt/barkpark/.env.real" "$G/boxes/192.0.2.40/root/opt/barkpark/.env"
ln -s .env.real "$G/boxes/192.0.2.38/root/opt/barkpark/.env"
# a11 — Cloud holds no token for it: never dialled.
obox 192.0.2.41 a11 barkpark 641; rm -f "$G/cloud/a11.token"; echo NO-ADMIN-TOKEN > "$G/cloud/a11.word"
printf 'A=1\n' > "$G/boxes/192.0.2.41/root/opt/barkpark/.env"
# a12 — a deploy holds the lock: refused, nothing written.
obox 192.0.2.42 a12 barkpark-slot@blue 642; orow 192.0.2.42 a12 "$(gid 12)" 1 0 0
printf 'A=1\n' > "$G/boxes/192.0.2.42/root/opt/barkpark/.env"; slots "$G/boxes/192.0.2.42/root/opt/barkpark"
mkdir -p "$G/boxes/192.0.2.42/root/var/lock"; : > "$G/boxes/192.0.2.42/root/var/lock/barkpark-instance-deploy.lock"; : > "$G/boxes/192.0.2.42/locked"
# a13 — nothing running.
obox 192.0.2.43 a13; orow 192.0.2.43 a13 "$(gid 13)" 1 0 0
printf 'A=1\n' > "$G/boxes/192.0.2.43/root/opt/barkpark/.env"
# a14 — already set, the database unreadable: already-set, count unknown.
# a15 — not set, the database unreadable: refused, count unknown.
obox 192.0.2.44 a14 barkpark 644; orow 192.0.2.44 a14 "$(gid 14)" 1 0 0; orow 192.0.2.44 other "$(gid 84)" 1 0 0
printf 'BARKPARK_OPERATOR_TOKEN_IDS=%s\0DATABASE_URL=postgres://bp:x@localhost/barkpark_prod\0' "$(gid 85)" > "$G/boxes/192.0.2.44/root/proc/644/environ"
obox 192.0.2.45 a15 barkpark 645; orow 192.0.2.45 a15 "$(gid 15)" 1 0 0; orow 192.0.2.45 other "$(gid 86)" 1 0 0
for o in 44 45; do printf 'A=1\n' > "$G/boxes/192.0.2.$o/root/opt/barkpark/.env"; : > "$G/boxes/192.0.2.$o/psql-fail"; done
# guerrilla — slot layout with ONE slot file, unset: added.
obox guerrilla.example.invalid guerrilla barkpark-slot@green 700; GA="$G/boxes/guerrilla.example.invalid/root/opt/barkpark"
orow guerrilla.example.invalid guerrilla "$(gid 700)" 1 0 0; orow guerrilla.example.invalid other "$(gid 701)" 1 0 0 5
orow guerrilla.example.invalid stale "$(gid 702)" 1 0 0 30
printf 'GUERRILLA=1\n' > "$GA/.env"; mkdir -p "$GA/.slots"; printf 'BARKPARK_PORT_OVERRIDE=4002\n' > "$GA/.slots/green.env"
: > "$G/registry.txt"
for spec in a1:192.0.2.31 a2:192.0.2.32 a3:192.0.2.33 a4:192.0.2.34 a5:box-5.fleet.example.invalid a6:192.0.2.36 \
            a7:192.0.2.37 a8:192.0.2.38 a9:192.0.2.39 a10:192.0.2.40 a11:192.0.2.41 a12:192.0.2.42 a13:192.0.2.43 \
            a14:192.0.2.44 a15:192.0.2.45; do
  echo "cp-ops-box ${spec%%:*} ${spec#*:}" >> "$G/registry.txt"
done
echo 'cp-ops-box-count 15' >> "$G/registry.txt"
for f in "$A/.env" "$A/.slots/blue.env" "$A/.slots/green.env" "$A6/.env" "$GA/.env" "$GA/.slots/green.env"; do cp -p "$f" "$f.orig-fixture"; done
# gmode FILE — FILE's mode string (-rw-------); portable across GNU and BSD.
# shellcheck disable=SC2012 # only the mode column is read, of a fixture path
gmode() { ls -ld -- "$1" | cut -c1-10; }
# osnap — every file and link under the boxes, with its checksum and mode;
# a backup's timestamp folded to <stamp>.
osnap() {
  (cd "$G/boxes" && find . \( -type f -o -type l \) ! -name '*.orig-fixture' | LC_ALL=C sort | while IFS= read -r f; do
    if [ -L "$f" ]; then echo "$f link"; else echo "$f $(cksum < "$f" | tr -s ' ' '-') $(gmode "$f")"; fi
  done) | sed -E 's/\.pre-operator-token-ids\.[0-9]{8}T[0-9]{6}Z/.pre-operator-token-ids.<stamp>/'
}
# oti_run_op OP [VAR=value ...] — the real arm OP on the fixture fleet; output
# + exit. oti_run is the write arm, oti_plan the plan arm.
oti_run_op() {
  local op="$1"; shift
  rm -f "$G/log/argv" "$G/log/hops" "$G/log/timeout" "$G/log/psql-calls" "$G/log/flock-calls" \
    || { echo "SETUP-FAILED: oti_run_op could not clear its logs" >&2; return 125; }
  env -i PATH="$G/bin:$PATH" HOME="$G/home" TMPDIR="$G/tmp" LC_ALL=C G="$G" \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= "$@" \
    bash "$RUNNER" "$op" < /dev/null 2>&1
}
oti_run() { oti_run_op fleet-list-cloud-admin-token "$@"; }
oti_plan() { oti_run_op fleet-list-cloud-admin-token-plan "$@"; }
: > "$G/log/violations"; : > "$G/log/box-stderr"
# H11 — PLAN MODE, first, on the fleet as nothing has written it yet. Every
# box file's mtime is set in the past, so any write, backup or temp file (even
# one put back) shows as newer than the marker.
find "$G/boxes" -exec touch -h -t 202001010000 {} + 2>/dev/null || find "$G/boxes" -exec touch -t 202001010000 {} +
touch -t 202101010000 "$G/mtime-marker"
osnap > "$G/snap.plan-before"
p_rc=0; p_out=$(oti_plan CP_OPS_VERDICT="$G/verdict") || p_rc=$?
osnap > "$G/snap.plan-after"
P_WANT='instance=a1 result=would-add other_admin_tokens_used_14d=2
instance=a2 result=already-set other_admin_tokens_used_14d=1
instance=a3 result=refused:no-unique-row other_admin_tokens_used_14d=0
instance=a4 result=refused:no-unique-row other_admin_tokens_used_14d=0
instance=a5 result=unknown other_admin_tokens_used_14d=unknown
instance=a6 result=would-add other_admin_tokens_used_14d=0
instance=a7 result=refused:export-form other_admin_tokens_used_14d=0
instance=a8 result=refused:symlink other_admin_tokens_used_14d=0
instance=a9 result=refused:duplicate other_admin_tokens_used_14d=0
instance=a10 result=refused:pending-value other_admin_tokens_used_14d=0
instance=a11 result=refused:cloud-no-token other_admin_tokens_used_14d=unknown
instance=a12 result=would-add other_admin_tokens_used_14d=0
instance=a13 result=unknown other_admin_tokens_used_14d=unknown
instance=a14 result=already-set other_admin_tokens_used_14d=unknown
instance=a15 result=refused:psql-failed other_admin_tokens_used_14d=unknown
instance=guerrilla result=would-add other_admin_tokens_used_14d=1
instances=16 would_add=4 already=2 unknown=2 refused=8 other_admin_used=4 other_admin_unknown=5 skipped=0'
P_VERDICT='PLAN: refused to write: 2 rows unknown, 8 refused (of 16); would-add 4, already-set 2'
if [ "$p_rc" = 78 ] && [ "$p_out" = "$P_WANT"$'\n'"$P_VERDICT" ] && [ "$(cat "$G/verdict")" = "$P_VERDICT" ]; then
  ok "H11 plan: the 16 rows and summary, would-add where a write run adds (a1 unset in a slot layout, a6, guerrilla) and where a deploy holds the lock (a12: only a write run takes it), every other word as a write run's; declined: exit 78 and the one PLAN: line, also in CP_OPS_VERDICT"
else
  bad "H11 plan on the fixture fleet: exit $p_rc, output differs"
  diff -u <(printf '%s\n' "$P_WANT" "$P_VERDICT") <(printf '%s\n' "$p_out") | head -30 || true
fi
p_out=${p_out%$'\n'"$P_VERDICT"}
p_hops=$(sort "$G/log/hops" | uniq -c | awk '{print $2 "=" $1}' | tr '\n' ' ')
if [ "$(wc -l < "$G/log/psql-calls" | tr -d ' ')" = 13 ] && [[ "$p_hops" == *"cp=2 "* ]] && [[ "$p_hops" != *192.0.2.41* ]] \
   && [ "$(grep -c ' ssh$' "$G/log/timeout")" = 17 ] \
   && grep -q "guerrilla-box-plan\$" "$G/log/argv" && ! grep -q "guerrilla-box\$" "$G/log/argv" \
   && grep -q 'fleet-plan-cloud-admin-token$' "$G/log/argv" && ! grep -q 'fleet-list-cloud-admin-token$' "$G/log/argv"; then
  ok "H11 plan: the same hops and reads as a write run (2 CP hops, 14 boxes + guerrilla dialled, 13 read-only psql sessions, every ssh under timeout), the CP and guerrilla reached with the plan role words"
else
  bad "H11 plan hops/reads: hops '$p_hops' psql $(wc -l < "$G/log/psql-calls" | tr -d ' ')"
fi
p_bad=""
for f in "$A/.env" "$A/.slots/blue.env" "$A/.slots/green.env" "$A6/.env" "$GA/.env" "$GA/.slots/green.env"; do
  cmp -s "$f" "$f.orig-fixture" || p_bad="$p_bad ${f#"$G"/boxes/}"
done
p_new=$(find "$G/boxes" -newer "$G/mtime-marker" | sed "s|^$G/boxes/||" | tr '\n' ' ')
p_bak=$(find "$G/boxes" \( -name '*.pre-operator-token-ids.*' -o -name '*.oti-tmp.*' \) | wc -l | tr -d ' ')
if [ -z "$p_bad" ] && [ -z "$p_new" ] && [ "$p_bak" = 0 ] && cmp -s "$G/snap.plan-before" "$G/snap.plan-after"; then
  ok "H11 plan: every env source byte-identical (the would-add boxes' too), no backup or temp file, no file or directory under any box touched"
else
  bad "H11 plan wrote: changed [$p_bad] newer [$p_new] backups/temps $p_bak"
fi
if [ ! -e "$G/log/flock-calls" ]; then
  ok "H11 plan: the deploy lock is never taken (flock never called; a1 and a12 have a lock file)"
else
  bad "H11 plan: flock called on $(tr '\n' ' ' < "$G/log/flock-calls")"
fi
osnap > "$G/snap.before"
g_rc=0; g_out=$(oti_run CP_OPS_VERDICT="$G/verdict") || g_rc=$?
osnap > "$G/snap.after"
if [ "$g_rc" = 1 ] && [ ! -s "$G/verdict" ] && ! grep -q '^PLAN:' <<< "$g_out"; then
  ok "H11 control: the WRITE run on the same fleet still exits 1 with no verdict (a write arm never declines)"
else
  bad "H11 control: the write run exit $g_rc, verdict file $(wc -c < "$G/verdict" | tr -d ' ') bytes"
fi
if [ "$(LC_ALL=C sort "$G/log/flock-calls" 2>/dev/null | tr '\n' ' ')" = '192.0.2.31 192.0.2.42 ' ]; then
  ok "H11 control: the write run does take the lock where a lock file is (a1 free, a12 held), so the plan's 'never' measures something"
else
  bad "H11 control: the write run's flock calls: $(tr '\n' ' ' < "$G/log/flock-calls" 2>/dev/null)"
fi
# The counts: every row's other_admin_tokens_used_14d, and the summary's two
# count fields, equal the write run's; the words differ only as documented.
if [ "$(sed 's/.* other_admin_tokens_used_14d=//; s/.* other_admin_used=/s /' <<< "$p_out")" = "$(sed 's/.* other_admin_tokens_used_14d=//; s/.* other_admin_used=/s /' <<< "$g_out")" ] \
   && [ "$(sed 's/result=would-add /result=added /; s/^instance=a12 result=added /instance=a12 result=refused:deploy-running /' <<< "$p_out" | sed '$d')" = "$(sed '$d' <<< "$g_out")" ]; then
  ok "H11 plan vs write: the same count per row and in the summary (other_admin_used, other_admin_unknown); the words are the write run's with added -> would-add (and a12's held lock, which only a write run sees)"
else
  bad "H11 plan vs write: the counts or words differ"
fi
G_WANT='instance=a1 result=added other_admin_tokens_used_14d=2
instance=a2 result=already-set other_admin_tokens_used_14d=1
instance=a3 result=refused:no-unique-row other_admin_tokens_used_14d=0
instance=a4 result=refused:no-unique-row other_admin_tokens_used_14d=0
instance=a5 result=unknown other_admin_tokens_used_14d=unknown
instance=a6 result=added other_admin_tokens_used_14d=0
instance=a7 result=refused:export-form other_admin_tokens_used_14d=0
instance=a8 result=refused:symlink other_admin_tokens_used_14d=0
instance=a9 result=refused:duplicate other_admin_tokens_used_14d=0
instance=a10 result=refused:pending-value other_admin_tokens_used_14d=0
instance=a11 result=refused:cloud-no-token other_admin_tokens_used_14d=unknown
instance=a12 result=refused:deploy-running other_admin_tokens_used_14d=0
instance=a13 result=unknown other_admin_tokens_used_14d=unknown
instance=a14 result=already-set other_admin_tokens_used_14d=unknown
instance=a15 result=refused:psql-failed other_admin_tokens_used_14d=unknown
instance=guerrilla result=added other_admin_tokens_used_14d=1
instances=16 added=3 already=2 unknown=2 refused=9 other_admin_used=4 other_admin_unknown=5 skipped=0'
if [ "$g_rc" = 1 ] && [ "$g_out" = "$G_WANT" ]; then
  ok "H1 15 registry rows + guerrilla -> 16 fixed-shape rows (added x3, already-set x2, no live admin row, two rows, unreachable, export, symlink, duplicate, pending value, no Cloud token, deploy lock, nothing running, unreadable database) + summary, exit 1"
else
  bad "H1 the fleet on fixtures: exit $g_rc, output differs"
  diff -u <(printf '%s\n' "$G_WANT") <(printf '%s\n' "$g_out") | head -30 || true
fi
if [ "$(grep -Ecvx '^instance=([a-z0-9-]{1,63}|\?) result=(added|already-set|unknown|refused:[a-z-]+) other_admin_tokens_used_14d=([0-9]{1,6}|unknown)$|^instances=[0-9]+ added=[0-9]+ already=[0-9]+ unknown=[0-9]+ refused=[0-9]+ other_admin_used=[0-9]+ other_admin_unknown=[0-9]+ skipped=[0-9]+$' <<< "$g_out")" = 0 ]; then
  ok "H1 every line is the row shape or the summary"
else
  bad "H1 a line is neither the row shape nor the summary"
fi
hops=$(sort "$G/log/hops" | uniq -c | awk '{print $2 "=" $1}' | tr '\n' ' ')
if [ ! -s "$G/log/violations" ] && [[ "$hops" == *"cp=2 "* ]] && [[ "$hops" != *192.0.2.41* ]] \
   && [ "$(wc -l < "$G/log/psql-calls" | tr -d ' ')" = 13 ] && [ "$(LC_ALL=C sort "$G/log/psql-calls" | uniq -d | wc -l | tr -d ' ')" = 0 ] \
   && grep -qx 192.0.2.32 "$G/log/psql-calls" && ! grep -qx 192.0.2.43 "$G/log/psql-calls" \
   && [ "$(grep -c ' ssh$' "$G/log/timeout")" = 17 ]; then
  ok "H1 2 CP hops, 14 boxes + guerrilla dialled (the no-token row never), ONE psql session per box whose database is known (the already-set boxes too; the box with nothing running never), every ssh under timeout"
else
  bad "H1 hops/psql/timeouts: hops '$hops' psql $(wc -l < "$G/log/psql-calls" | tr -d ' ') violations: $(head -3 "$G/log/violations" | tr '\n' ' ')"
fi
# The CP -> box ssh argv (logged %q-quoted): the CP root's known_hosts alone,
# UpdateHostKeys=no, as fleet-bundle-import-inventory's F3. No temp-dir file.
g_kh=$(printf '%q' "$G/cp/root/.ssh/known_hosts")
g_nb=$(grep -c 'oti-box$' "$G/log/argv" || true)
if [ "$g_nb" = 14 ] \
   && [ "$(grep -cF -- "-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$g_kh -o UpdateHostKeys=no -o LogLevel=ERROR root@" "$G/log/argv")" = 14 ] \
   && ! grep -q 'UserKnownHostsFile=[^ ]*\\ .*oti-box$' "$G/log/argv"; then
  ok "H1 14 box ssh argvs, each BatchMode with first-seen host keys saved to the CP's known_hosts (UpdateHostKeys=no), no temp-dir known_hosts"
else
  bad "H1 box ssh argv: $g_nb box hops; $(grep -m1 'oti-box$' "$G/log/argv" | sed "s|$G|<G>|g")"
fi
# H2 — no secret anywhere.
G_SECRETS=""
for k in a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 guerrilla other other2 stale revoked expired notadmin never; do
  t=$(gtok "$k"); th=$(printf '%s' "$t" | sha256sum); G_SECRETS="$G_SECRETS $t ${th%% *}"
done
for i in 1 2 3 4 6 12 13 14 15 16 33 37 38 39 40 44 66 82 84 85 86 91 92 93 94 95 96 97 98 99 333 666 700 701 702; do G_SECRETS="$G_SECRETS $(gid "$i")"; done
G_SECRETS="$G_SECRETS $G_ENV 192.0.2 box-5 example.invalid /opt/barkpark barkpark_indx barkpark_prod"
leak=""
for s in $G_SECRETS; do
  case "$g_out" in *"$s"*) leak="$leak output:$s" ;; esac
done
for s in $G_SECRETS; do
  case "$s" in 192.0.2|box-5|example.invalid|/opt/barkpark|barkpark_indx|barkpark_prod) continue ;; esac
  for f in "$G/log/argv" "$G/log/box-stderr" "$GOLDEN" "$WORK/actual.txt"; do
    if LC_ALL=C grep -aF -- "$s" "$f" > /dev/null; then leak="$leak ${f##*/}:$s"; fi
  done
done
if [ -z "$leak" ] && grep -q '^docker exec ' "$G/log/argv" && grep -q '^psql ' "$G/log/argv"; then
  ok "H2 no canary token, hash, token id, env value, address or path in the output; no token, hash or id in any argv, box stderr or the golden"
else
  bad "H2 leaked:$leak"
fi
# H3 — exactly the expected writes, byte for byte.
changed=$(LC_ALL=C comm -13 "$G/snap.before" "$G/snap.after" | cut -d' ' -f1 | tr '\n' ' ')
gone=$(LC_ALL=C comm -23 "$G/snap.before" "$G/snap.after" | cut -d' ' -f1 | tr '\n' ' ')
G_CHANGED='./192.0.2.31/root/opt/barkpark/.env ./192.0.2.31/root/opt/barkpark/.env.pre-operator-token-ids.<stamp> ./192.0.2.31/root/opt/barkpark/.slots/blue.env ./192.0.2.31/root/opt/barkpark/.slots/blue.env.pre-operator-token-ids.<stamp> ./192.0.2.31/root/opt/barkpark/.slots/green.env ./192.0.2.31/root/opt/barkpark/.slots/green.env.pre-operator-token-ids.<stamp> ./192.0.2.36/root/opt/barkpark/.env ./192.0.2.36/root/opt/barkpark/.env.pre-operator-token-ids.<stamp> ./guerrilla.example.invalid/root/opt/barkpark/.env ./guerrilla.example.invalid/root/opt/barkpark/.env.pre-operator-token-ids.<stamp> ./guerrilla.example.invalid/root/opt/barkpark/.slots/green.env ./guerrilla.example.invalid/root/opt/barkpark/.slots/green.env.pre-operator-token-ids.<stamp> '
G_GONE='./192.0.2.31/root/opt/barkpark/.env ./192.0.2.31/root/opt/barkpark/.slots/blue.env ./192.0.2.31/root/opt/barkpark/.slots/green.env ./192.0.2.36/root/opt/barkpark/.env ./guerrilla.example.invalid/root/opt/barkpark/.env ./guerrilla.example.invalid/root/opt/barkpark/.slots/green.env '
if [ "$changed" = "$G_CHANGED" ] && [ "$gone" = "$G_GONE" ]; then
  ok "H3 the only writes: the boot env sources of the 3 added boxes (.env, and each slot file present) + ONE backup each; the already-set, refused and unknown boxes are byte-for-byte untouched, no temp file left"
else
  bad "H3 writes differ: changed '$changed' gone '$gone'"
fi
g3=""
# The expected new files, built from the originals kept aside.
{ cat "$A/.env.orig-fixture"; printf '\nBARKPARK_OPERATOR_TOKEN_IDS=%s\n' "$(gid 1)"; } > "$G/exp.a1"
cmp -s "$A/.env" "$G/exp.a1" || g3="$g3 a1/.env"
for s in blue green; do
  { cat "$A/.slots/$s.env.orig-fixture"; printf 'BARKPARK_OPERATOR_TOKEN_IDS=%s\n' "$(gid 1)"; } > "$G/exp.a1.$s"
  cmp -s "$A/.slots/$s.env" "$G/exp.a1.$s" || g3="$g3 a1/$s.env"
done
printf 'A=1\nBARKPARK_OPERATOR_TOKEN_IDS=%s\nB=2\n' "$(gid 6)" > "$G/exp.a6"
cmp -s "$A6/.env" "$G/exp.a6" || g3="$g3 a6/.env"
{ printf 'GUERRILLA=1\nBARKPARK_OPERATOR_TOKEN_IDS=%s\n' "$(gid 700)"; } > "$G/exp.g"
cmp -s "$GA/.env" "$G/exp.g" || g3="$g3 guerrilla/.env"
for f in "$A/.env" "$A/.slots/blue.env" "$A/.slots/green.env" "$A6/.env" "$GA/.env" "$GA/.slots/green.env"; do
  bk=( "$f".pre-operator-token-ids.* )
  [ "${#bk[@]}" = 1 ] && cmp -s "${bk[0]}" "$f.orig-fixture" || g3="$g3 backup:${f#"$G"/boxes/}"
  [ "$(gmode "${bk[0]}")" = "$(gmode "$f.orig-fixture")" ] || g3="$g3 backup-mode:${f#"$G"/boxes/}"
  [ "$(gmode "$f")" = "$(gmode "$f.orig-fixture")" ] || g3="$g3 mode:${f#"$G"/boxes/}"
done
if [ -z "$g3" ] && [ "$(gmode "$A/.env")" = "-rw-------" ]; then
  ok "H3 each new file is its original plus the one line (a1: no trailing line feed, CR, tab, trailing spaces, a comment naming the key all kept byte for byte; a6: the blank line replaced where it stood); each backup is the original, byte for byte, with its mode; .env stays 0600"
else
  bad "H3 content:$g3"
fi
# H4 — a second run writes nothing.
g4_rc=0; g4_out=$(oti_run) || g4_rc=$?
osnap > "$G/snap.again"
if [ "$g4_rc" = 1 ] && [ "$g4_out" = "$G_WANT" ] && cmp -s "$G/snap.after" "$G/snap.again"; then
  ok "H4 a second run: the same 16 rows and counts (added where the id is already in), and not one byte written"
else
  diff "$G/snap.after" "$G/snap.again" > "$G/snap.diff" || true   # a FILE, then head: no SIGPIPE
  bad "H4 the second run (exit $g4_rc) differs or wrote: $(head -3 "$G/snap.diff" | tr '\n' ' ')"
fi
# H5 — guerrilla's own failures: one row, guerrilla never dialled.
cp "$G/registry.txt" "$G/registry.all"; printf 'cp-ops-box a2 192.0.2.32\ncp-ops-box-count 1\n' > "$G/registry.txt"
mv "$G/cloud/guerrilla.token" "$G/cloud/guerrilla.away"
for spec in "|refused:cloud-no-row|unknown=0 refused=1" "NO-ADMIN-TOKEN|refused:cloud-no-token|unknown=0 refused=1" \
            "TOKEN-WITHHELD|refused:cloud-token-withheld|unknown=0 refused=1" "garbage|unknown|unknown=1 refused=0"; do
  IFS='|' read -r word want sum <<< "$spec"
  sum="$sum other_admin_used=1 other_admin_unknown=1 skipped=0"
  rm -f "$G/cloud/guerrilla.word"; [ -z "$word" ] || echo "$word" > "$G/cloud/guerrilla.word"
  r_rc=0; r_out=$(oti_run) || r_rc=$?
  if [ "$r_rc" = 1 ] && [ "$r_out" = "instance=a2 result=already-set other_admin_tokens_used_14d=1
instance=guerrilla result=$want other_admin_tokens_used_14d=unknown
instances=2 added=0 already=1 $sum" ] && ! grep -qx guerrilla.example.invalid "$G/log/hops"; then
    ok "H5 Cloud answers '${word:-no guerrilla row}' for guerrilla -> instance=guerrilla result=$want, count unknown, guerrilla never dialled, exit 1"
  else
    bad "H5 guerrilla '$word' (exit $r_rc): $(tr '\n' ' ' <<< "$r_out")"
  fi
done
rm -f "$G/cloud/guerrilla.word"; mv "$G/cloud/guerrilla.away" "$G/cloud/guerrilla.token"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$r_out" = 'instance=a2 result=already-set other_admin_tokens_used_14d=1
instance=guerrilla result=added other_admin_tokens_used_14d=1
instances=2 added=1 already=1 unknown=0 refused=0 other_admin_used=2 other_admin_unknown=0 skipped=0' ]; then
  ok "H5 every row added or already-set -> exit 0; guerrilla's count (1 recent other admin row, a stale one not counted) on the runner's path"
else
  bad "H5 all-good run (exit $r_rc): $(tr '\n' ' ' <<< "$r_out")"
fi
# H6 — the budget: every fleet row still prints unknown, no box is dialled.
cp "$G/registry.all" "$G/registry.txt"
b_rc=0; b_out=$(oti_run G_BUDGET=3) || b_rc=$?
if [ "$b_rc" = 1 ] && [ "$(grep -c '^instance=a[0-9]* result=unknown other_admin_tokens_used_14d=unknown$' <<< "$b_out")" = 15 ] \
   && grep -qx 'fleet-list-cloud-admin-token: BUDGET-SPENT (3s; the rows after it print unknown)' <<< "$b_out" \
   && ! grep -q '^192\.0\.2\.\|^box-5' "$G/log/hops"; then
  ok "H6 budget spent: all 15 fleet rows still print, unknown and count unknown (none skipped, no rpc, no box dialled), BUDGET-SPENT, exit 1"
else
  bad "H6 budget (exit $b_rc): $(tail -3 <<< "$b_out" | tr '\n' ' ')"
fi
# The marker shape, with the strict guard's one extra reason.
G_MARK_RE='^SECRET-GUARD: line [0-9]+ withheld \(stderr; len [0-9]+; ctrl [0-9]+; reasons: (ctrl|b64url32|b64std40|tokenprefix|uuid)(,(ctrl|b64url32|b64std40|tokenprefix|uuid))*\)$'
# H7 — the strict stderr guard: a uuid or a 64-hex run on stderr is withheld;
# the same uuid as an instance id on stdout is not.
rc=0; out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid CP_OPS_STUB_SIDE="$WORK/side.txt" \
  CP_OPS_STUB_EMIT="instance=$(gid 1) result=added" CP_OPS_STUB_EMIT_ERR="box said $(gid 2)\nhash $CANARY_HASH\nplain words" \
  bash "$RUNNER" fleet-list-cloud-admin-token < /dev/null 2>&1) || rc=$?
if [ "$rc" = 1 ] && grep -qx "instance=$(gid 1) result=added" <<< "$out" && [[ "$out" != *"$(gid 2)"* ]] && [[ "$out" != *"$CANARY_HASH"* ]] \
   && grep -qx 'SECRET-GUARD: line 1 withheld (stderr; len [0-9]*; ctrl 0; reasons: uuid)' <<< "$out" \
   && grep -qx 'plain words' <<< "$out" \
   && [ "$(grep '^SECRET-GUARD' <<< "$out" | grep -Ecvx "$G_MARK_RE|$SUM_RE")" = 0 ] \
   && grep -Eq '^SECRET-GUARD: 2 line\(s\) withheld \(stdout 0 of [0-9]+, stderr 2 of 3\); remote exit 0$' <<< "$out"; then
  ok "H7 strict stderr: a uuid line and a 64-hex line withheld (reasons: uuid), a plain line printed, a uuid instance id on stdout printed, exit 1"
else
  bad "H7 strict stderr (exit $rc): $(grep SECRET-GUARD <<< "$out" | tr '\n' ' ')"
fi
rc=0; out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid CP_OPS_STUB_SIDE="$WORK/side.txt" \
  CP_OPS_STUB_EMIT_ERR="box said $(gid 2)" bash "$RUNNER" fleet-bundle-import-inventory < /dev/null 2>&1) || rc=$?
if [ "$rc" = 0 ] && grep -qx "box said $(gid 2)" <<< "$out"; then
  ok "H7 control: the inventory's (non-strict) guard still prints that stderr uuid — strict is this arm's alone"
else
  bad "H7 control: the non-strict guard changed (exit $rc)"
fi
# H8 — the box body alone: a malformed hash is refused before psql.
for bad in "${CANARY_HASH%?}" "$(printf '%s' "$CANARY_HASH" | tr 'a-f' 'A-F')" "${CANARY_HASH}0" "\$h\$ OR true --" ""; do
  rm -f "$G/log/psql-calls"
  rc=0
  out=$( { printf '%s\n' "$bad"; cat "$OTI_REMOTE"; } | env -i PATH="$G/bin:$PATH" HOME="$G/home" LC_ALL=C G="$G" \
    G_BOX="$G/boxes/192.0.2.31" CP_OPS_INV_ROOT="$G/boxes/192.0.2.31/root" \
    bash -c 'IFS= read -r H || H=""; eval "$(cat)"' guerrilla-box 2>/dev/null) || rc=$?
  if [ "$rc" = 0 ] && [ "$out" = 'oti-result=refused:hash-malformed
oti-other=unknown
oti-end' ] && [ ! -e "$G/log/psql-calls" ]; then
    ok "H8 box body: a malformed hash line (${#bad} chars) -> refused:hash-malformed, psql never called"
  else
    bad "H8 box body: a malformed hash line (${#bad} chars) got through (exit $rc): $(tr '\n' ' ' <<< "$out")"
  fi
done
# H9: Cloud has no ssh to a self_hosted box (guerrilla is reached directly), so the
# registry rpc must leave those rows out; otherwise every run reports an extra unknown.
if grep -qF 'and b.mode != "self_hosted"' "$OTI_REMOTE"; then
  ok "H9 the registry rpc leaves self_hosted rows out of the CP box list"
else
  bad "H9 the registry rpc does not filter self_hosted rows"
fi
# H10 — the count. H1 pins each row's count; here: the guerrilla box answer
# carries it, and a box answer whose count is anything but 1-6 digits (an id,
# a hash, a long number, an extra line) is withheld whole.
rm -f "$G/log/psql-calls"
rc=0
out=$( { sha256sum < "$G/cloud/guerrilla.token" | cut -d' ' -f1; cat "$OTI_REMOTE"; } | env -i PATH="$G/bin:$PATH" HOME="$G/home" LC_ALL=C G="$G" \
  G_BOX="$G/boxes/guerrilla.example.invalid" CP_OPS_INV_ROOT="$G/boxes/guerrilla.example.invalid/root" \
  bash -c 'IFS= read -r H || H=""; eval "$(cat)"' guerrilla-box 2>/dev/null) || rc=$?
if [ "$rc" = 0 ] && [ "$out" = 'oti-result=added
oti-other=1
oti-end' ] && [ "$(wc -l < "$G/log/psql-calls" | tr -d ' ')" = 1 ]; then
  ok "H10 guerrilla's box body: added, oti-other=1 (one recent other admin row; Cloud's own and a stale one not counted), one psql session"
else
  bad "H10 guerrilla's box body (exit $rc): $(tr '\n' ' ' <<< "$out")"
fi
printf 'cp-ops-box a16 192.0.2.46\ncp-ops-box-count 1\n' > "$G/registry.txt"
obox 192.0.2.46 a16; echo hostile > "$G/boxes/192.0.2.46/mode"
for spec in "a token id|oti-result=added\\noti-other=$(gid 16)\\noti-end\\n" "a 64-hex hash|oti-result=added\\noti-other=$CANARY_HASH\\noti-end\\n" \
            "7 digits|oti-result=added\\noti-other=1234567\\noti-end\\n" "a negative number|oti-result=added\\noti-other=-1\\noti-end\\n" \
            "on two lines|oti-result=added\\noti-other=3\\noti-other=4\\noti-end\\n" "missing|oti-result=added\\noti-end\\n"; do
  IFS='|' read -r what ans <<< "$spec"
  printf '%s' "$ans" > "$G/boxes/192.0.2.46/answer"
  r_rc=0; r_out=$(oti_run) || r_rc=$?
  if [ "$r_rc" = 1 ] && [ "$(head -n 1 <<< "$r_out")" = 'instance=a16 result=unknown other_admin_tokens_used_14d=unknown' ] \
     && [[ "$r_out" != *"$(gid 16)"* ]] && [[ "$r_out" != *"$CANARY_HASH"* ]] && [[ "$r_out" != *1234567* ]]; then
    ok "H10 a box whose count is $what -> result and count unknown, nothing of it printed"
  else
    bad "H10 a box whose count is $what: the answer got through (exit $r_rc)"
  fi
done
printf '%s' 'oti-result=added\noti-other=7\noti-end\n' > "$G/boxes/192.0.2.46/answer"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$(head -n 1 <<< "$r_out")" = 'instance=a16 result=added other_admin_tokens_used_14d=7' ] \
   && grep -qx 'instances=2 added=2 already=0 unknown=0 refused=0 other_admin_used=8 other_admin_unknown=0 skipped=0' <<< "$r_out"; then
  ok "H10 control: a well-formed box answer's count passes and is summed with guerrilla's"
else
  bad "H10 control: $(tr '\n' ' ' <<< "$r_out")"
fi
# H11 — the mode is checked, not assumed: a box that answers the other mode's
# success word (a plan run that got `added`, so a box that may have WRITTEN; a
# write run that got `would-add`) prints unknown, on the CP's path and on the
# runner's (guerrilla).
h11m=""
printf '%s' 'oti-result=added\noti-other=7\noti-end\n' > "$G/boxes/192.0.2.46/answer"
r_rc=0; r_out=$(oti_plan) || r_rc=$?
[ "$r_rc" = 1 ] && [ "$(head -n 1 <<< "$r_out")" = 'instance=a16 result=unknown other_admin_tokens_used_14d=unknown' ] \
  && grep -qx 'instance=guerrilla result=would-add other_admin_tokens_used_14d=1' <<< "$r_out" \
  && grep -qx 'instances=2 would_add=1 already=0 unknown=1 refused=0 other_admin_used=1 other_admin_unknown=1 skipped=0' <<< "$r_out" || h11m="$h11m cp-plan-got-added"
printf '%s' 'oti-result=would-add\noti-other=7\noti-end\n' > "$G/boxes/192.0.2.46/answer"
r_rc=0; r_out=$(oti_run) || r_rc=$?
[ "$r_rc" = 1 ] && [ "$(head -n 1 <<< "$r_out")" = 'instance=a16 result=unknown other_admin_tokens_used_14d=unknown' ] || h11m="$h11m cp-write-got-would-add"
for spec in "fleet-list-cloud-admin-token-plan|added" "fleet-list-cloud-admin-token|would-add"; do
  IFS='|' read -r op word <<< "$spec"
  rc=0; out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid CP_OPS_STUB_SIDE="$WORK/side.txt" \
    CP_OPS_STUB_OTI_G="$word" bash "$RUNNER" "$op" < /dev/null 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -qx 'instance=guerrilla result=unknown other_admin_tokens_used_14d=unknown' <<< "$out" || h11m="$h11m runner-$op-got-$word"
done
if [ -z "$h11m" ]; then
  ok "H11 a box answering the other mode's word (plan got added, write got would-add) -> unknown, count unknown, exit 1, on the CP's path and the runner's"
else
  bad "H11 mode mismatch got through:$h11m"
fi
# H12 — KEEP-OWN boxes (OTI_KEEP_OWN_ADMIN_IDS): their list is Cloud's id
# plus the ids of the box's own rows the count counts, read and written ON
# THE BOX; the row adds kept_own=<N>; no id leaves the box.
held_a=e587de28-2071-4844-82cb-8f3a35dd933b
held_b=b1ed9b5d-247f-4122-98ea-f4af7f317576
# held_a: plain layout. Cloud's row, ONE recent other admin row; a stale
# (30 days), a revoked and a non-admin one, none kept.
obox 192.0.2.47 "$held_a" barkpark 647; KA="$G/boxes/192.0.2.47/root/opt/barkpark"
orow 192.0.2.47 "$held_a" "$(gid 470)" 1 0 0; orow 192.0.2.47 own1 "$(gid 471)" 1 0 0 3
orow 192.0.2.47 stale "$(gid 472)" 1 0 0 30; orow 192.0.2.47 revoked "$(gid 473)" 1 1 0 1
orow 192.0.2.47 notadmin "$(gid 474)" 0 0 0 1
printf 'A=1\n' > "$KA/.env"
# held_b: slot layout. Cloud's row, TWO recent other admin rows (listed out of
# id order); a stale, a revoked, an expired one, none kept.
obox 192.0.2.48 "$held_b" barkpark-slot@blue 648; KB="$G/boxes/192.0.2.48/root/opt/barkpark"
orow 192.0.2.48 "$held_b" "$(gid 480)" 1 0 0; orow 192.0.2.48 own2 "$(gid 482)" 1 0 0 2
orow 192.0.2.48 own1 "$(gid 481)" 1 0 0 13; orow 192.0.2.48 stale "$(gid 483)" 1 0 0 30
orow 192.0.2.48 revoked "$(gid 484)" 1 1 0 0; orow 192.0.2.48 expired "$(gid 485)" 1 0 1 1
printf 'B=1\n' > "$KB/.env"; slots "$KB"
for f in "$KA/.env" "$KB/.env" "$KB/.slots/blue.env" "$KB/.slots/green.env"; do cp -p "$f" "$f.orig-fixture"; done
K_IDS=""; for i in 470 471 472 473 474 480 481 482 483 484 485; do K_IDS="$K_IDS $(gid "$i")"; done
UUID_RE='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
# k_clean OUT — 0 when OUT holds no token id, no hash, and no uuid but the
# two instance ids.
k_clean() {
  local x
  for x in $K_IDS; do case "$1" in *"$x"*) return 1 ;; esac; done
  for x in "$held_a" own1 stale revoked notadmin "$held_b" own2 expired; do
    x=$(gtok "$x" | sha256sum); case "$1" in *"${x%% *}"*) return 1 ;; esac
  done
  [ "$(grep -oE "$UUID_RE" <<< "$1" | grep -cvxF -e "$held_a" -e "$held_b")" = 0 ]
}
k_snap() { (cd "$G/boxes" && find 192.0.2.47 192.0.2.48 \( -type f -o -type l \) ! -name '*.orig-fixture' | LC_ALL=C sort | while IFS= read -r f; do echo "$f $(cksum < "$f")"; done); }
# H12a — fail closed: held_a alone; its database read fails, or its own-id
# answer is garbled or one short -> unknown, kept_own unknown, nothing written
# (the count stays the read's: unknown only where the read itself failed).
printf 'cp-ops-box %s 192.0.2.47\ncp-ops-box-count 1\n' "$held_a" > "$G/registry.txt"
for spec in 'psql-fail|unknown' 'garble|1' 'short|1'; do
  IFS='|' read -r how oth <<< "$spec"
  if [ "$how" = psql-fail ]; then : > "$G/boxes/192.0.2.47/psql-fail"; else echo "$how" > "$G/boxes/192.0.2.47/psql-own"; fi
  k_snap > "$G/snap.k-before"
  for run in oti_plan oti_run; do
    r_rc=0; r_out=$("$run") || r_rc=$?
    # The box answered (unknown): the plan declines (78), the write fails (1).
    r_want=1; [ "$run" = oti_run ] || r_want=78
    if [ "$r_rc" = "$r_want" ] && [ "$(head -n 1 <<< "$r_out")" = "instance=$held_a result=unknown other_admin_tokens_used_14d=$oth kept_own=unknown" ] \
       && k_clean "$r_out" && k_snap | cmp -s - "$G/snap.k-before" \
       && [ -z "$(find "$G/boxes/192.0.2.47" -name '*.pre-operator-token-ids.*')" ]; then
      ok "H12a $run, a keep-own box whose read is $how -> unknown, kept_own=unknown, no write, no backup, exit $r_want"
    else
      bad "H12a $run, $how (exit $r_rc): $(head -n 1 <<< "$r_out")"
    fi
  done
  rm -f "$G/boxes/192.0.2.47/psql-fail" "$G/boxes/192.0.2.47/psql-own"
done
# H11b — what a plan may NOT decline on. The CP's own hash rpc failing for a
# row (here RPC-MALFORMED) is a CP failure, and a fleet where no dialled box
# answers at all is the CP's reach failing: both exit 1 with no verdict. Each
# has a control one row away that does decline (78).
h11b() {  # H11b REGISTRY-ROWS WANT-RC LABEL
  printf '%s\n' "$1" > "$G/registry.txt"; echo "cp-ops-box-count $(grep -c . <<< "$1")" >> "$G/registry.txt"
  r_rc=0; r_out=$(oti_plan CP_OPS_VERDICT="$G/verdict") || r_rc=$?
  local ok=0
  if [ "$2" = 78 ]; then
    [ "$r_rc" != 78 ] || [ "$(tail -n 1 <<< "$r_out")" != "$(cat "$G/verdict")" ] || [ ! -s "$G/verdict" ] || ok=1
  else
    [ "$r_rc" != "$2" ] || [ -s "$G/verdict" ] || grep -q '^PLAN:' <<< "$r_out" || ok=1
  fi
  if [ "$ok" = 1 ]; then
    ok "H11b plan, $3 -> exit $2"
  else
    bad "H11b plan, $3: exit $r_rc (want $2), verdict $(wc -c < "$G/verdict" | tr -d ' ') bytes: $(tr '\n' '|' <<< "$r_out")"
  fi
}
echo garbled > "$G/cloud/a17.word"
h11b $'cp-ops-box a2 192.0.2.32\ncp-ops-box a17 192.0.2.99' 1 "the CP's hash rpc for a17 answers garbled (RPC-MALFORMED)"
rm -f "$G/cloud/a17.word"
h11b $'cp-ops-box a2 192.0.2.32\ncp-ops-box a17 192.0.2.99' 78 "control: a17 has no Cloud row (refused:cloud-no-row, a finding)"
h11b 'cp-ops-box a5 box-5.fleet.example.invalid' 1 "the one dialled box is unreachable (NO-BOX-ANSWERED)"
if grep -qx 'fleet-list-cloud-admin-token: NO-BOX-ANSWERED (1 dialled, none answered)' <<< "$r_out"; then
  ok "H11b plan: NO-BOX-ANSWERED names the count"
else
  bad "H11b plan: no NO-BOX-ANSWERED line: $(tr '\n' '|' <<< "$r_out")"
fi
h11b $'cp-ops-box a5 box-5.fleet.example.invalid\ncp-ops-box a2 192.0.2.32' 78 "control: a5 unreachable, a2 answers (a finding)"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$r_rc" = 1 ] && ! grep -q NO-BOX-ANSWERED <<< "$r_out"; then
  ok "H11b write on the same fleet: exit 1, no plan-only line (the write arm is unchanged)"
else
  bad "H11b write: exit $r_rc: $(tr '\n' '|' <<< "$r_out")"
fi
# H12b — the plan arm, then the write arm, on both keep-own boxes and a6 (an
# ordinary box, unchanged).
printf 'cp-ops-box %s %s\n' "$held_a" 192.0.2.47 "$held_b" 192.0.2.48 a6 192.0.2.36 > "$G/registry.txt"
echo 'cp-ops-box-count 3' >> "$G/registry.txt"
cp "$A6/.env.orig-fixture" "$A6/.env"
K_PLAN="instance=$held_a result=would-add other_admin_tokens_used_14d=1 kept_own=1
instance=$held_b result=would-add other_admin_tokens_used_14d=2 kept_own=2
instance=a6 result=would-add other_admin_tokens_used_14d=0
instance=guerrilla result=would-add other_admin_tokens_used_14d=1
instances=4 would_add=4 already=0 unknown=0 refused=0 other_admin_used=4 other_admin_unknown=0 skipped=0"
k_snap > "$G/snap.k-before"; rm -f "$G/log/psql-keep"
r_rc=0; r_out=$(oti_plan) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$r_out" = "$K_PLAN" ] && k_clean "$r_out" && k_snap | cmp -s - "$G/snap.k-before" \
   && cmp -s "$A6/.env" "$A6/.env.orig-fixture" && [ ! -e "$G/log/flock-calls" ]; then
  ok "H12b plan: would-add with kept_own=1 and kept_own=2 on the keep-own boxes, a6 and guerrilla unchanged in shape, no write, exit 0"
else
  bad "H12b plan (exit $r_rc)"
  diff -u <(printf '%s\n' "$K_PLAN") <(printf '%s\n' "$r_out") | head -20 || true
fi
if [ "$(LC_ALL=C sort "$G/log/psql-keep" 2>/dev/null | tr '\n' ' ')" = '192.0.2.47 192.0.2.48 ' ]; then
  ok "H12b plan: the own-id SELECT (the count's WHERE, ORDER BY id) runs on the two keep-own boxes only"
else
  bad "H12b plan: keep-own SQL ran on: $(tr '\n' ' ' < "$G/log/psql-keep" 2>/dev/null)"
fi
K_WRITE=$(sed 's/would-add/added/; s/would_add=/added=/' <<< "$K_PLAN")
rm -f "$G/log/psql-keep"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$r_out" = "$K_WRITE" ] && k_clean "$r_out"; then
  ok "H12b write: added with kept_own=1 and kept_own=2; no token id, hash or other uuid in the output, exit 0"
else
  bad "H12b write (exit $r_rc)"
  diff -u <(printf '%s\n' "$K_WRITE") <(printf '%s\n' "$r_out") | head -20 || true
fi
k3=""
printf 'A=1\nBARKPARK_OPERATOR_TOKEN_IDS=%s,%s\n' "$(gid 470)" "$(gid 471)" > "$G/exp.ka"
cmp -s "$KA/.env" "$G/exp.ka" || k3="$k3 held_a/.env"
for f in "$KB/.env" "$KB/.slots/blue.env" "$KB/.slots/green.env"; do
  { cat "$f.orig-fixture"; printf 'BARKPARK_OPERATOR_TOKEN_IDS=%s,%s,%s\n' "$(gid 480)" "$(gid 481)" "$(gid 482)"; } > "$G/exp.kb"
  cmp -s "$f" "$G/exp.kb" || k3="$k3 held_b/${f##*/}"
done
for f in "$KA/.env" "$KB/.env" "$KB/.slots/blue.env" "$KB/.slots/green.env"; do
  bk=( "$f".pre-operator-token-ids.* )
  [ "${#bk[@]}" = 1 ] && cmp -s "${bk[0]}" "$f.orig-fixture" || k3="$k3 backup:${f#"$G"/boxes/}"
done
sed 's/^BARKPARK_OPERATOR_TOKEN_IDS=.*$/BARKPARK_OPERATOR_TOKEN_IDS='"$(gid 6)"'/' "$A6/.env.orig-fixture" > "$G/exp.a6b"
cmp -s "$A6/.env" "$G/exp.a6b" || k3="$k3 a6/.env"
if [ -z "$k3" ]; then
  ok "H12b write: held_a's list is Cloud's id + its 1 recent admin id, held_b's (.env and both slots) Cloud's id + its 2, sorted; the stale, revoked, expired and non-admin rows not in; one backup each; a6 gets Cloud's id alone"
else
  bad "H12b write content:$k3"
fi
# H12c — a second write run writes nothing (the arm restarts nothing, so the
# word stays `added` as on every box); once a unit runs with the list,
# already-set.
k_snap > "$G/snap.k-after"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$r_out" = "$K_WRITE" ] && k_snap | cmp -s - "$G/snap.k-after" && cmp -s "$A6/.env" "$G/exp.a6b"; then
  ok "H12c a second write run: the same rows and counts, not one byte written"
else
  bad "H12c second write run (exit $r_rc): $(tr '\n' ' ' <<< "$r_out")"
fi
printf 'BARKPARK_OPERATOR_TOKEN_IDS=%s,%s\0DATABASE_URL=postgres://bp:x@localhost/barkpark_prod\0' "$(gid 470)" "$(gid 471)" > "$G/boxes/192.0.2.47/root/proc/647/environ"
k_snap > "$G/snap.k-after"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$(head -n 1 <<< "$r_out")" = "instance=$held_a result=already-set other_admin_tokens_used_14d=1 kept_own=1" ] \
   && grep -qx 'instances=4 added=3 already=1 unknown=0 refused=0 other_admin_used=4 other_admin_unknown=0 skipped=0' <<< "$r_out" \
   && k_snap | cmp -s - "$G/snap.k-after" && k_clean "$r_out"; then
  ok "H12c after a restart (the unit runs with the list): already-set, kept_own=1, nothing written"
else
  bad "H12c after a restart (exit $r_rc): $(tr '\n' ' ' <<< "$r_out")"
fi
# H12d — the CP checks a keep-own box's answer: no kept line, a kept count
# that is not the other count, an id there, or five lines -> unknown.
echo hostile > "$G/boxes/192.0.2.47/mode"
for spec in "no kept line|oti-result=added\\noti-other=1\\noti-end\\n" "a kept count that differs|oti-result=added\\noti-other=1\\noti-kept=2\\noti-end\\n" \
            "an id as the kept count|oti-result=added\\noti-other=1\\noti-kept=$(gid 471)\\noti-end\\n" \
            "an extra line|oti-result=added\\noti-other=1\\noti-kept=1\\noti-kept=1\\noti-end\\n"; do
  IFS='|' read -r what ans <<< "$spec"
  printf '%s' "$ans" > "$G/boxes/192.0.2.47/answer"
  r_rc=0; r_out=$(oti_run) || r_rc=$?
  if [ "$r_rc" = 1 ] && [ "$(head -n 1 <<< "$r_out")" = "instance=$held_a result=unknown other_admin_tokens_used_14d=unknown kept_own=unknown" ] && k_clean "$r_out"; then
    ok "H12d a keep-own box answering $what -> unknown, nothing of it printed, exit 1"
  else
    bad "H12d a keep-own box answering $what got through (exit $r_rc)"
  fi
done
printf '%s' 'oti-result=added\noti-other=1\noti-kept=1\noti-end\n' > "$G/boxes/192.0.2.47/answer"
r_rc=0; r_out=$(oti_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$(head -n 1 <<< "$r_out")" = "instance=$held_a result=added other_admin_tokens_used_14d=1 kept_own=1" ]; then
  ok "H12d control: a well-formed keep-own answer passes"
else
  bad "H12d control (exit $r_rc): $(head -n 1 <<< "$r_out")"
fi
echo ok > "$G/boxes/192.0.2.47/mode"
cp "$G/registry.all" "$G/registry.txt"
if [ ! -s "$G/log/violations" ]; then
  ok "H  no stub saw an unexpected argv, remote command, rpc or SQL in any run"
else
  bad "H  stub violations: $(head -3 "$G/log/violations" | tr '\n' ' ')"
fi

# ── I: fleet-operator-route-usage (gh-36502) ────────────────────────────────
# The real arm, end to end, through EXECUTING stubs, as clause H: one `ssh`
# that plays the control plane (the CP body, with a stub `docker` whose rows
# and held tokens are fixture FILES) and each box (the box payload on that
# box's fixture tree, with stub systemctl, journalctl, sudo and psql). psql
# pins the read-only session, statement logging off and the SQL text, and
# answers from the box's tables the way Postgres would.
#   I1 the golden run: box X1 (journal attributes every request: t1 made 3
#      operator requests, t2 0; Cloud's own and non-operator requests are not
#      the tokens'), box X2 (no attribution in its journal: each token
#      `unknown`, the box-wide count still printed), tenancy counts on both;
#      exactly the expected rows and summary, exit 0.
#   I2 only the two FIXED ids are looked up and dialled: a third registry row
#      with a live box is never touched; no rpc enumerates the registry.
#   I3 read-only: one psql session per box, BEGIN READ ONLY … COMMIT under a
#      read-only session with statement logging off, the exact SELECTs; only
#      journalctl reads and systemctl is-active/show; no box file changed.
#   I4 no canary token, hash, token id, env value, address or path in the
#      output, any argv, box stderr or the golden.
#   I5 unattributable -> unknown; and 0 box-wide requests -> 0 per token even
#      with no attribution (nothing to attribute).
#   I6 an unreachable box, a box Cloud has no row for, a box with nothing
#      running, a box answer carrying an id: unknown, exit 1.
#   I7 ROUTES == the router's and the inventory's; the strict stderr guard.
ORU_REMOTE="$ROOT/scripts/cp-ops-fleet-route-usage.remote.sh"
I="$WORK/oru"
mkdir -p "$I/bin" "$I/cp/root/.ssh" "$I/boxes" "$I/cloud" "$I/log" "$I/home" "$I/tmp" || exit 1
printf 'synthetic fixture key, not a key\n' > "$I/cp/root/.ssh/barkpark_indx"
X1=e587de28-2071-4844-82cb-8f3a35dd933b
X2=b1ed9b5d-247f-4122-98ea-f4af7f317576
X3=0c0c0c0c-3333-4333-8333-333333333333   # a third live row: never touched
cat > "$I/bin/ssh" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'ssh'; printf ' %q' "$@"; echo; } >> "$I/log/argv"
host=""
for a in "$@"; do case "$a" in root@*) host=${a#root@} ;; esac; done
cmd=${!#}
if [ "$host" = cp.example.invalid ]; then
  [ "$cmd" = 'bash -c "$(cat)" fleet-operator-route-usage' ] || { echo "ssh cp: unexpected remote command" >> "$I/log/violations"; exit 9; }
  echo cp >> "$I/log/hops"
  exec env -i PATH="$PATH" HOME="$I/home" LC_ALL=C I="$I" CP_OPS_ORU_ROOT="$I/cp" bash -c "$cmd"
fi
[ "$cmd" = 'bash -c '\''IFS= read -r H || H=""; eval "$(cat)"'\'' oru-box' ] || { echo "ssh $host: unexpected remote command" >> "$I/log/violations"; exit 9; }
echo "$host" >> "$I/log/hops"
b="$I/boxes/$host"
case "$(cat "$b/mode" 2>/dev/null)" in
  ok) exec env -i PATH="$PATH" HOME="$I/home" LC_ALL=C I="$I" I_BOX="$b" CP_OPS_INV_ROOT="$b/root" \
        bash -c "$cmd" 2>> "$I/log/box-stderr" ;;
  unreachable) cat > /dev/null; echo "ssh: connect to host $host port 22: Connection refused" >&2; exit 255 ;;
  hostile) cat > /dev/null; printf '%b' "$(cat "$b/answer")" ;;
  *) cat > /dev/null; echo "ssh: no fixture for $host" >> "$I/log/violations"; exit 255 ;;
esac
SEOF
cat > "$I/bin/timeout" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1" != -k ] || shift 2
echo "$1 ${2##*/}" >> "$I/log/timeout"
shift; exec "$@"
SEOF
# The Cloud container: cloud/<id>.host is the row's host, cloud/<id>.mode its
# mode (default managed), cloud/<id>.token the token Cloud holds for it.
cat > "$I/bin/docker" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'docker'; printf ' %q' "$@"; echo; } >> "$I/log/argv"
case "$1" in
  ps) [ "$*" = "ps -q --filter ancestor=cloud-control_plane:latest" ] || { echo "docker $*" >> "$I/log/violations"; exit 9; }
      echo 0123456789ab ;;
  exec)
    [ "$#" = 5 ] && [ "$2 $3 $4" = "0123456789ab bin/barkpark_cloud rpc" ] || { echo "docker exec argv" >> "$I/log/violations"; exit 9; }
    code=$5
    case "$code" in *all_barkparks*) echo "docker rpc: enumerates the registry" >> "$I/log/violations"; exit 9 ;; esac
    re='BarkparkCloud\.Registry\.get_barkpark\(~s\(([a-z0-9-]+)\)\)'
    [[ "$code" =~ $re ]] || { echo "docker rpc: no row expression" >> "$I/log/violations"; exit 9; }
    k=${BASH_REMATCH[1]}
    echo "$k" >> "$I/log/rpc-ids"
    if [[ "$code" == *'~s(cp-ops-host ) <> bp.host'* ]]; then
      if [ ! -f "$I/cloud/$k.host" ]; then echo NO-BARKPARK-ROW
      elif [ "$(cat "$I/cloud/$k.mode" 2>/dev/null)" = self_hosted ]; then echo SELF-HOSTED
      else echo "cp-ops-host $(cat "$I/cloud/$k.host")"; fi
    elif [[ "$code" == *'BarkparkCloud.Registry.reveal_admin_token(bp)'* && "$code" == *'Base.encode16(:crypto.hash(:sha256, t), case: :lower)'* ]]; then
      if [ -f "$I/cloud/$k.token" ]; then h=$(sha256sum < "$I/cloud/$k.token"); echo "${h%% *}"; else echo NO-HASH; fi
    else
      echo "docker rpc: unexpected code" >> "$I/log/violations"; exit 9
    fi ;;
  *) echo "docker $*" >> "$I/log/violations"; exit 9 ;;
esac
SEOF
cat > "$I/bin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "systemctl $*" >> "$I/log/box-calls"
pid=$(awk -v u="${*: -1}" '$1 == u { print $2 }' "$I_BOX/units" 2>/dev/null)
case "$*" in
  "is-active "*) [ -n "$pid" ] && { echo active; exit 0; }; echo inactive; exit 3 ;;
  "show -p MainPID --value "*) echo "${pid:-0}" ;;
  *) echo "systemctl $*" >> "$I/log/violations"; exit 9 ;;
esac
SEOF
cat > "$I/bin/journalctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "journalctl $*" >> "$I/log/box-calls"
case " $* " in
  " --list-boots --no-pager ") [ -f "$I_BOX/boots.txt" ] || exit 1; cat "$I_BOX/boots.txt" ;;
  " -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since 14 days ago -o short-iso -q --no-pager ")
    [ ! -f "$I_BOX/journal-fail" ] || exit 1
    [ ! -f "$I_BOX/journal.txt" ] || cat "$I_BOX/journal.txt" ;;
  *) echo "journalctl $*" >> "$I/log/violations"; exit 9 ;;
esac
SEOF
cat > "$I/bin/sudo" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1 $2" = "-u postgres" ] || { echo "sudo $*" >> "$I/log/violations"; exit 9; }
shift 2; exec "$@"
SEOF
# psql: pins argv, the read-only session with statement logging off, and the
# SQL text with the hash masked. Answers from the box's tables:
# workspaces.txt (one row per workspace), seats.tsv (workspace, principal_type,
# principal_id, role) and tokens.tsv (id, token, admin, revoked, expired, days
# since last use or `-`), as the SQL would: the other admin tokens ordered by id.
cat > "$I/bin/psql" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'psql'; printf ' %q' "$@"; echo; } >> "$I/log/argv"
echo "${I_BOX##*/}" >> "$I/log/psql-calls"
v() { echo "psql: $1" >> "$I/log/violations"; exit 3; }
for o in default_transaction_read_only=on log_statement=none log_min_duration_statement=-1 log_min_error_statement=panic; do
  case " $PGOPTIONS " in *" -c $o "*) ;; *) v "option $o missing" ;; esac
done
[ "$*" = "-X -q -A -t -v ON_ERROR_STOP=1 -d barkpark_prod" ] || v "argv"
sql=$(cat)
base='BEGIN READ ONLY;
SELECT '"'oru-ws '"' || count(*)::text FROM workspaces;
SELECT '"'oru-own '"' || count(DISTINCT principal_id)::text FROM workspace_memberships WHERE role = '"'owner'"' AND principal_type = '"'user'"';'
tok='SELECT '"'oru-id '"' || id::text FROM api_tokens WHERE token_hash <> $h$<H>$h$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND '"'admin'"' = ANY(permissions) AND last_used_at > now() - interval '"'14 days'"' ORDER BY id;'
masked=$(printf '%s\n' "$sql" | sed -E 's/\$h\$[0-9a-f]{64}\$h\$/$h$<H>$h$/g')
if [ "$masked" = "$base
$tok
COMMIT;" ]; then withtok=1
elif [ "$masked" = "$base
COMMIT;" ]; then withtok=0
else v "unexpected SQL"; fi
[ ! -f "$I_BOX/psql-fail" ] || { echo "psql: error: connection to server failed" >&2; exit 2; }
echo "oru-ws $(grep -c . "$I_BOX/workspaces.txt")"
echo "oru-own $(awk -F'\t' '$2 == "user" && $4 == "owner" { print $3 }' "$I_BOX/seats.tsv" | sort -u | grep -c . )"
if [ "$withtok" = 1 ]; then
  h=${sql#*\$h\$}; h=${h%%\$h\$*}
  while IFS=$'\t' read -r id t adm rev exp used; do
    th=$(printf '%s' "$t" | sha256sum); th=${th%% *}
    if [ "$th" != "$h" ] && [ "$adm" = 1 ] && [ "$rev" = 0 ] && [ "$exp" = 0 ] && [ "$used" != - ] && [ "$used" -lt 14 ]; then echo "$id"; fi
  done < "$I_BOX/tokens.tsv" | LC_ALL=C sort | sed 's/^/oru-id /'
fi
SEOF
chmod +x "$I/bin/"* || exit 1
stub_check "$I/bin" ssh timeout docker systemctl journalctl sudo psql
I_ENV=CanaryOruEnvValue
itok() { printf 'bpk_fixtureOru%sTokenWq4Zx8Kp2' "$1"; }          # a synthetic token per name
iid() { printf 'beef%04d-0000-4000-8000-0000000%05d' "$1" "$1"; }  # a synthetic api_tokens.id
# ibox HOST ID [UNIT PID] — a box for registry row ID, Cloud holding its token.
ibox() {
  local b="$I/boxes/$1"
  mkdir -p "$b/root/opt/barkpark" "$b/root/proc"
  echo ok > "$b/mode"; : > "$b/units"; : > "$b/tokens.tsv"; : > "$b/workspaces.txt"; : > "$b/seats.tsv"
  echo "$1" > "$I/cloud/$2.host"; itok "$2" > "$I/cloud/$2.token"
  printf ' -1 0123456789abcdef0123456789abcdef Sun 2026-11-01 10:00:00 UTC Wed 2026-12-09 10:00:00 UTC\n' > "$b/boots.txt"
  if [ -n "${3:-}" ]; then
    echo "$3 $4" > "$b/units"; mkdir -p "$b/root/proc/$4"
    printf 'DATABASE_URL=postgres://bp:%s@localhost/barkpark_prod\0SECRET_KEY_BASE=%s\0' "$I_ENV" "$I_ENV" > "$b/root/proc/$4/environ"
  fi
  printf 'SECRET_KEY_BASE=%s\n' "$I_ENV" > "$b/root/opt/barkpark/.env"
}
# irow HOST TOKEN-NAME ID ADMIN REVOKED EXPIRED [DAYS|-] — one api_tokens row.
irow() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$3" "$(itok "$2")" "$4" "$5" "$6" "${7:-0}" >> "$I/boxes/$1/tokens.tsv"; }
# jreq HOST RID METHOD PATH [REQ-TOKEN-ID] [SENT-TOKEN-ID] — one request in the
# journal: the request line, then its Sent line, each with request_id and the
# tenant keys, and api_token_id where given (on either line).
jreq() {
  local f="$I/boxes/$1/journal.txt" a="" s=""
  [ -z "${5:-}" ] || a="api_token_id=$5 "
  [ -z "${6:-}" ] || s="api_token_id=$6 "
  printf '2026-12-0%sT10:00:00+0000 box barkpark[601]: 10:00:00.000 request_id=%s workspace_id=w1 %s[info] %s %s\n' "$((${#2} % 9 + 1))" "$2" "$a" "$3" "$4" >> "$f"
  printf '2026-12-0%sT10:00:00+0000 box barkpark[601]: 10:00:00.002 request_id=%s %s[info] Sent 200 in 2ms\n' "$((${#2} % 9 + 1))" "$2" "$s" >> "$f"
}
# X1 — slot layout; Cloud's token, t1 (smaller id) and t2 used within 14 days;
# a stale, a revoked, an expired and a non-admin row (not R3's set).
ibox 192.0.2.51 "$X1" barkpark-slot@blue 651
irow 192.0.2.51 "$X1" "$(iid 1)" 1 0 0   # Cloud's own token
irow 192.0.2.51 t2 "$(iid 20)" 1 0 0 3; irow 192.0.2.51 t1 "$(iid 10)" 1 0 0 1
irow 192.0.2.51 stale "$(iid 30)" 1 0 0 40; irow 192.0.2.51 revoked "$(iid 31)" 1 1 0 1
irow 192.0.2.51 expired "$(iid 32)" 1 0 1 1; irow 192.0.2.51 notadmin "$(iid 33)" 0 0 0 1
printf 'ws-a\nws-b\nws-c\n' > "$I/boxes/192.0.2.51/workspaces.txt"
printf 'ws-a\tuser\tu-1\towner\nws-b\tuser\tu-1\towner\nws-c\tuser\tu-2\towner\nws-c\tapi_token\tk-9\towner\nws-a\tuser\tu-3\tadmin\n' > "$I/boxes/192.0.2.51/seats.tsv"
# Its journal: t1 makes 3 operator requests (its id on the request line, on
# the Sent line, and upper-case; a HEAD counts as GET); the stale token one
# (outside R3's set, still box-wide), Cloud two; t2 only non-operator routes;
# an operator path with a query-less suffix that is not a route; a line with
# no request_id.
jreq 192.0.2.51 Fa1 GET /v1/plugins "$(iid 10)"
jreq 192.0.2.51 Fa2 PUT /v1/secrets/run_key "" "$(iid 10)"
jreq 192.0.2.51 Fa3 HEAD /v1/instance/metrics "$(iid 10 | tr 'a-f' 'A-F')"
jreq 192.0.2.51 Fb1 POST /v1/admin/self-update "$(iid 1)"
jreq 192.0.2.51 Fb2 GET /v1/admin/site-deploy "" "$(iid 1)"
jreq 192.0.2.51 Fc1 GET /v1/secrets "$(iid 30)"
jreq 192.0.2.51 Fd1 GET /api/documents/x "$(iid 20)"
jreq 192.0.2.51 Fd2 GET /v1/plugins/extra/deep "$(iid 20)"
printf '2026-12-05T10:00:00+0000 box barkpark[601]: 10:00:00.000 [info] GET /v1/plugins\n' >> "$I/boxes/192.0.2.51/journal.txt"
# X2 — plain unit; two other admin tokens; ONE workspace, one owner; its
# journal has 4 operator requests and NO api_token_id anywhere.
ibox box-x2.fleet.example.invalid "$X2" barkpark 652; B2="$I/boxes/box-x2.fleet.example.invalid"
irow box-x2.fleet.example.invalid "$X2" "$(iid 2)" 1 0 0   # Cloud's own token
irow box-x2.fleet.example.invalid u1 "$(iid 41)" 1 0 0 2; irow box-x2.fleet.example.invalid u2 "$(iid 42)" 1 0 0 13
echo ws-only > "$B2/workspaces.txt"; printf 'ws-only\tuser\tu-7\towner\nws-only\tuser\tu-8\tmember\n' > "$B2/seats.tsv"
jreq box-x2.fleet.example.invalid Fe1 GET /v1/plugins
jreq box-x2.fleet.example.invalid Fe2 GET /v1/plugins
jreq box-x2.fleet.example.invalid Fe3 POST /api/workspaces/ws-only/import
jreq box-x2.fleet.example.invalid Fe4 GET /v1/secrets/a_name/audit
jreq box-x2.fleet.example.invalid Fe5 GET /api/workspaces/ws-only
# X3 — a live box for a row NOT in the fixed list.
ibox 192.0.2.53 "$X3" barkpark 653; irow 192.0.2.53 u3 "$(iid 43)" 1 0 0 1
# isnap — every box file with its checksum.
isnap() { (cd "$I/boxes" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do echo "$f $(cksum < "$f" | tr -s ' ' '-')"; done); }
# oru_run — the real arm on the fixture; output + exit.
oru_run() {
  rm -f "$I/log/argv" "$I/log/hops" "$I/log/timeout" "$I/log/psql-calls" "$I/log/rpc-ids" "$I/log/box-calls" \
    || { echo "SETUP-FAILED: oru_run could not clear its logs" >&2; return 125; }
  env -i PATH="$I/bin:$PATH" HOME="$I/home" TMPDIR="$I/tmp" LC_ALL=C I="$I" \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE='$(ignored)' BOX_IP='10.0.0.7;id' ARTIFACT_REPO= ARTIFACT_REF= UNIT='x;id' FILE_PATH= \
    bash "$RUNNER" fleet-operator-route-usage < /dev/null 2>&1
}
: > "$I/log/violations"; : > "$I/log/box-stderr"
isnap > "$I/snap.before"
i_rc=0; i_out=$(oru_run) || i_rc=$?
isnap > "$I/snap.after"
I_WANT="instance=$X1 workspaces=3 owner_users=2 operator_route_requests_14d_box=6 tokens=2 journal_oldest=2026-11-01
token=t1 operator_requests_14d=3
token=t2 operator_requests_14d=0
instance=$X2 workspaces=1 owner_users=1 operator_route_requests_14d_box=4 tokens=2 journal_oldest=2026-11-01
token=t1 operator_requests_14d=unknown
token=t2 operator_requests_14d=unknown
boxes=2 boxes_unknown=0 tokens=4 token_counts_unknown=2 box_operator_requests=10 box_operator_unknown=0"
if [ "$i_rc" = 0 ] && [ "$i_out" = "$I_WANT" ]; then
  ok "I1 golden: X1 t1=3 t2=0 (attributed on the request or the Sent line, any case; Cloud's and a stale token's requests box-wide only), X2 unattributable -> unknown with the box-wide 4; workspaces 3/1, owner users 2/1 (an api_token owner and an admin seat not counted); exit 0"
else
  bad "I1 the two boxes on fixtures: exit $i_rc, output differs"
  diff -u <(printf '%s\n' "$I_WANT") <(printf '%s\n' "$i_out") | head -30 || true
fi
if [ "$(grep -Ecvx '^instance=[0-9a-f-]{36} workspaces=([0-9]+|unknown) owner_users=([0-9]+|unknown) operator_route_requests_14d_box=([0-9]+|unknown) tokens=([0-9]+|unknown) journal_oldest=([0-9]{4}-[0-9]{2}-[0-9]{2}|unknown)$|^token=t[0-9]+ operator_requests_14d=([0-9]+|unknown)$|^boxes=[0-9]+ boxes_unknown=[0-9]+ tokens=[0-9]+ token_counts_unknown=[0-9]+ box_operator_requests=[0-9]+ box_operator_unknown=[0-9]+$' <<< "$i_out")" = 0 ]; then
  ok "I1 every line is the instance shape, the token shape or the summary"
else
  bad "I1 a line is not one of the three shapes"
fi
# I2 — the fixed ids only.
i_ids=$(LC_ALL=C sort "$I/log/rpc-ids" | uniq -c | awk '{print $2 "=" $1}' | tr '\n' ' ')
i_hops=$(LC_ALL=C sort "$I/log/hops" | tr '\n' ' ')
if [ "$i_ids" = "$X2=2 $X1=2 " ] && [ "$i_hops" = "192.0.2.51 box-x2.fleet.example.invalid cp " ] \
   && [ "$(grep -c ' ssh$' "$I/log/timeout")" = 3 ] && ! grep -q 192.0.2.53 "$I/log/psql-calls"; then
  ok "I2 only the two fixed ids: 2 rpcs each (host, hash), those 2 boxes dialled under timeout (and the runner hop), the third live row never looked up or dialled, no rpc enumerates the registry"
else
  bad "I2 ids '$i_ids' hops '$i_hops'"
fi
if grep -qx "ORU_INSTANCES='$X1" "$ORU_REMOTE" && grep -qx "$X2'" "$ORU_REMOTE" \
   && [ "$(sed -n "/^ORU_INSTANCES='/,/'\$/p" "$ORU_REMOTE" | wc -l | tr -d ' ')" = 2 ]; then
  ok "I2 the box list is the FIXED two-line ORU_INSTANCES in the CP body"
else
  bad "I2 ORU_INSTANCES is not exactly the two fixed ids"
fi
# I3 — read-only.
i_calls=$(sed -E 's/ [^ ]+$//' "$I/log/box-calls" | LC_ALL=C sort -u | tr '\n' '|')
if [ ! -s "$I/log/violations" ] && cmp -s "$I/snap.before" "$I/snap.after" \
   && [ "$(LC_ALL=C sort "$I/log/psql-calls" | tr '\n' ' ')" = "192.0.2.51 box-x2.fleet.example.invalid " ] \
   && [ "$i_calls" = 'journalctl --list-boots|journalctl -u barkpark-slot@blue -u barkpark-slot@green -u barkpark --since 14 days ago -o short-iso -q|systemctl is-active|systemctl show -p MainPID --value|' ]; then
  ok "I3 read-only: one psql session per box (BEGIN READ ONLY … COMMIT, read-only session, statement logging off, the exact SELECTs), journalctl reads and systemctl is-active/show only, every box file byte-identical"
else
  bad "I3 read-only: calls '$i_calls' violations: $(head -3 "$I/log/violations" | tr '\n' ' ')"
fi
# I4 — no canary anywhere.
I_SECRETS=""
for k in "$X1" "$X2" "$X3" t1 t2 stale revoked expired notadmin u1 u2 u3; do
  t=$(itok "$k"); th=$(printf '%s' "$t" | sha256sum); I_SECRETS="$I_SECRETS $t ${th%% *}"
done
for n in 1 2 10 20 30 31 32 33 41 42 43; do I_SECRETS="$I_SECRETS $(iid "$n") $(iid "$n" | tr 'a-f' 'A-F')"; done
I_SECRETS="$I_SECRETS $I_ENV"
leak=""
for s in $I_SECRETS 192.0.2 box-x2 example.invalid /opt/barkpark barkpark_indx barkpark_prod u-1 ws-a; do
  case "$i_out" in *"$s"*) leak="$leak output:$s" ;; esac
done
for s in $I_SECRETS; do
  for f in "$I/log/argv" "$I/log/box-stderr" "$GOLDEN" "$WORK/actual.txt"; do
    if LC_ALL=C grep -aF -- "$s" "$f" > /dev/null; then leak="$leak ${f##*/}:$s"; fi
  done
done
if [ -z "$leak" ] && grep -q '^psql ' "$I/log/argv" && grep -q '^docker exec ' "$I/log/argv"; then
  ok "I4 no canary token, hash, token id (either case), env value, address, path or tenant name in the output; no token, hash or id in any argv, box stderr or the golden"
else
  bad "I4 leaked:$leak"
fi
# I5 — X1's journal without any attribution: unknown per token; then a box
# with no operator request at all: 0 per token, attribution or not.
cp "$I/boxes/192.0.2.51/journal.txt" "$I/x1.journal"
sed -E 's/api_token_id=[^ ]+ //' "$I/x1.journal" > "$I/boxes/192.0.2.51/journal.txt"
r_rc=0; r_out=$(oru_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$(head -n 3 <<< "$r_out")" = "instance=$X1 workspaces=3 owner_users=2 operator_route_requests_14d_box=6 tokens=2 journal_oldest=2026-11-01
token=t1 operator_requests_14d=unknown
token=t2 operator_requests_14d=unknown" ]; then
  ok "I5 no api_token_id in the journal -> each token operator_requests_14d=unknown, the box-wide upper bound (6) still printed, exit 0"
else
  bad "I5 unattributable (exit $r_rc): $(head -n 3 <<< "$r_out" | tr '\n' ' ')"
fi
grep -vE 'request_id=F(a|b|c)' "$I/x1.journal" | sed -E 's/api_token_id=[^ ]+ //' > "$I/boxes/192.0.2.51/journal.txt"
head -n 2 "$I/x1.journal" | sed -E 's/api_token_id=[^ ]+ //' >> "$I/boxes/192.0.2.51/journal.txt"
r_rc=0; r_out=$(oru_run) || r_rc=$?
if [ "$(head -n 3 <<< "$r_out")" = "instance=$X1 workspaces=3 owner_users=2 operator_route_requests_14d_box=1 tokens=2 journal_oldest=2026-11-01
token=t1 operator_requests_14d=unknown
token=t2 operator_requests_14d=unknown" ]; then
  ok "I5 control: ONE unattributed operator request is enough to make every token unknown"
else
  bad "I5 control: $(head -n 3 <<< "$r_out" | tr '\n' ' ')"
fi
grep -vE 'request_id=F(a|b|c)' "$I/x1.journal" | sed -E 's/api_token_id=[^ ]+ //' > "$I/boxes/192.0.2.51/journal.txt"
r_rc=0; r_out=$(oru_run) || r_rc=$?
if [ "$r_rc" = 0 ] && [ "$(head -n 3 <<< "$r_out")" = "instance=$X1 workspaces=3 owner_users=2 operator_route_requests_14d_box=0 tokens=2 journal_oldest=2026-11-01
token=t1 operator_requests_14d=0
token=t2 operator_requests_14d=0" ]; then
  ok "I5 no operator request on the box at all -> each token 0, with no attribution needed"
else
  bad "I5 zero box-wide (exit $r_rc): $(head -n 3 <<< "$r_out" | tr '\n' ' ')"
fi
cp "$I/x1.journal" "$I/boxes/192.0.2.51/journal.txt"
# I6 — failures: unknown, never skipped, exit 1.
i6=""
echo unreachable > "$B2/mode"
r_rc=0; r_out=$(oru_run) || r_rc=$?
[ "$r_rc" = 1 ] && [ "$(sed -n 4,5p <<< "$r_out")" = "instance=$X2 workspaces=unknown owner_users=unknown operator_route_requests_14d_box=unknown tokens=unknown journal_oldest=unknown
boxes=2 boxes_unknown=1 tokens=2 token_counts_unknown=0 box_operator_requests=6 box_operator_unknown=1" ] \
  && [ "$(head -n 3 <<< "$r_out")" = "$(head -n 3 <<< "$I_WANT")" ] || i6="$i6 unreachable"
echo ok > "$B2/mode"
mv "$I/cloud/$X2.host" "$I/cloud/$X2.away"
r_rc=0; r_out=$(oru_run) || r_rc=$?
[ "$r_rc" = 1 ] && grep -qx "instance=$X2 workspaces=unknown owner_users=unknown operator_route_requests_14d_box=unknown tokens=unknown journal_oldest=unknown" <<< "$r_out" \
  && ! grep -q box-x2 "$I/log/hops" || i6="$i6 no-row"
mv "$I/cloud/$X2.away" "$I/cloud/$X2.host"
mv "$I/cloud/$X2.token" "$I/cloud/$X2.tokaway"
r_rc=0; r_out=$(oru_run) || r_rc=$?
[ "$r_rc" = 1 ] && grep -qx "instance=$X2 workspaces=1 owner_users=1 operator_route_requests_14d_box=4 tokens=unknown journal_oldest=2026-11-01" <<< "$r_out" \
  && [ "$(grep -c '^token=' <<< "$r_out")" = 2 ] || i6="$i6 no-hash"
mv "$I/cloud/$X2.tokaway" "$I/cloud/$X2.token"
mv "$B2/units" "$B2/units.away"; : > "$B2/units"
r_rc=0; r_out=$(oru_run) || r_rc=$?
[ "$r_rc" = 1 ] && grep -qx "instance=$X2 workspaces=unknown owner_users=unknown operator_route_requests_14d_box=4 tokens=unknown journal_oldest=2026-11-01" <<< "$r_out" || i6="$i6 nothing-running"
mv "$B2/units.away" "$B2/units"
echo hostile > "$B2/mode"
for ans in "oru-ws=1\noru-own=1\noru-box=4\noru-oldest=unknown\noru-ntok=1\noru-tok=$(iid 41)\noru-end\n" \
           "oru-ws=1\noru-own=1\noru-box=4\noru-oldest=unknown\noru-ntok=2\noru-tok=1\noru-end\n" \
           "oru-ws=1\noru-own=1\noru-box=4\noru-oldest=unknown\noru-ntok=0\noru-end\nextra\n"; do
  printf '%s' "$ans" > "$B2/answer"
  r_rc=0; r_out=$(oru_run) || r_rc=$?
  [ "$r_rc" = 1 ] && grep -qx "instance=$X2 workspaces=unknown owner_users=unknown operator_route_requests_14d_box=unknown tokens=unknown journal_oldest=unknown" <<< "$r_out" \
    && [[ "$r_out" != *"$(iid 41)"* ]] || i6="$i6 hostile"
done
printf '%s' 'oru-ws=9\noru-own=4\noru-box=7\noru-oldest=2026-11-30\noru-ntok=1\noru-tok=unknown\noru-end\n' > "$B2/answer"
r_rc=0; r_out=$(oru_run) || r_rc=$?
[ "$r_rc" = 0 ] && [ "$(sed -n 4,6p <<< "$r_out")" = "instance=$X2 workspaces=9 owner_users=4 operator_route_requests_14d_box=7 tokens=1 journal_oldest=2026-11-30
token=t1 operator_requests_14d=unknown
boxes=2 boxes_unknown=0 tokens=3 token_counts_unknown=1 box_operator_requests=13 box_operator_unknown=0" ] || i6="$i6 control"
echo ok > "$B2/mode"
if [ -z "$i6" ]; then
  ok "I6 unreachable, no registry row (never dialled), nothing running, a hostile answer (an id as a count, a count mismatch, an extra line): unknown, nothing of it printed, never skipped, exit 1; no Cloud hash: tenancy and box count still read, tokens unknown; a well-formed answer passes"
else
  bad "I6 failed:$i6"
fi
# I7 — the route list and the strict guard.
if [ "$(script_routes "$ORU_REMOTE")" = "$(script_routes "$INV_REMOTE")" ] && route_parity "$ROUTER" "$ORU_REMOTE" > /dev/null; then
  ok "I7 ROUTES == the inventory's == the router's :require_platform_operator routes ($(script_routes "$ORU_REMOTE" | wc -l | tr -d ' '))"
else
  bad "I7 ROUTES drifted from the router or the inventory"
fi
rc=0; out=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid CP_OPS_STUB_SIDE="$WORK/side.txt" \
  CP_OPS_STUB_EMIT="instance=$X1 workspaces=1" CP_OPS_STUB_EMIT_ERR="box said $(iid 10)\nhash $CANARY_HASH\nplain words" \
  bash "$RUNNER" fleet-operator-route-usage < /dev/null 2>&1) || rc=$?
if [ "$rc" = 1 ] && grep -qx "instance=$X1 workspaces=1" <<< "$out" && [[ "$out" != *"$(iid 10)"* ]] && [[ "$out" != *"$CANARY_HASH"* ]] \
   && grep -qx 'plain words' <<< "$out" \
   && grep -Eq '^SECRET-GUARD: 2 line\(s\) withheld \(stdout 0 of [0-9]+, stderr 2 of 3\); remote exit 0$' <<< "$out"; then
  ok "I7 strict stderr: a token id line and a 64-hex line withheld, a plain line printed, the instance id on stdout printed, exit 1"
else
  bad "I7 strict stderr (exit $rc): $(grep SECRET-GUARD <<< "$out" | tr '\n' ' ')"
fi
if [ ! -s "$I/log/violations" ]; then
  ok "I  no stub saw an unexpected argv, remote command, rpc or SQL in any run"
else
  bad "I  stub violations: $(head -3 "$I/log/violations" | tr '\n' ' ')"
fi

# ── J: fleet arms pin host keys the same way (static) ──────────────────────
# Every scripts/cp-ops-fleet-*.remote.sh dials its boxes with the CP root's
# persistent known_hosts (first-seen keys saved, a changed key refused) and
# UpdateHostKeys=no (#36464). A temp-dir known_hosts — learned keys thrown
# away with $T, so a swapped key on the next run goes unnoticed — must not
# come back. fleet_kh_check FILE prints why FILE breaks the rule, or nothing:
#   - every non-comment known_hosts is the one assignment
#     KNOWN="${CP_OPS_<X>_ROOT:-}/root/.ssh/known_hosts";
#   - every UserKnownHostsFile= is "UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no,
#     one per StrictHostKeyChecking=, and there is at least one.
# J2 is the control: the pre-#36464 line spliced into a copy must red J1.
fleet_kh_check() {
  local f="$1" code bad nuk ngood nshk
  code=$(grep -v '^[[:space:]]*#' "$f" || true)
  bad=$(grep 'known_hosts' <<< "$code" | grep -Ev '^KNOWN="\$\{CP_OPS_[A-Z]+_ROOT:-\}/root/\.ssh/known_hosts"$' | grep -v '"UserKnownHostsFile=\$KNOWN" -o UpdateHostKeys=no' || true)
  [ -z "$bad" ] || { echo "a known_hosts other than the CP root's: $(head -1 <<< "$bad" | sed 's/^ *//')"; return; }
  nuk=$(grep -o 'UserKnownHostsFile=' <<< "$code" | wc -l | tr -d ' ')
  ngood=$(grep -oF '"UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no' <<< "$code" | wc -l | tr -d ' ')
  nshk=$(grep -o 'StrictHostKeyChecking=' <<< "$code" | wc -l | tr -d ' ')
  if [ "$nuk" = 0 ] || [ "$nuk" != "$ngood" ] || [ "$nuk" != "$nshk" ]; then
    echo "UserKnownHostsFile=$nuk, of them \$KNOWN + UpdateHostKeys=no $ngood, StrictHostKeyChecking=$nshk"
  fi
}
j_n=0; j_bad=""
for f in scripts/cp-ops-fleet-*.remote.sh; do
  [ -f "$f" ] || continue
  j_n=$((j_n + 1))
  why=$(fleet_kh_check "$f")
  [ -z "$why" ] || j_bad="$j_bad ${f##*/}: $why;"
done
if [ "$j_n" -ge 2 ] && [ -z "$j_bad" ]; then
  ok "J1 all $j_n cp-ops-fleet-*.remote.sh dial boxes with the CP root's persistent known_hosts + UpdateHostKeys=no, no temp-dir known_hosts"
else
  bad "J1 fleet host keys ($j_n files):$j_bad"
fi
j_ctl=0
for f in scripts/cp-ops-fleet-*.remote.sh; do
  [ -f "$f" ] || continue
  sed 's|"UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no|"UserKnownHostsFile=$T/known_hosts $KNOWN"|' "$f" > "$WORK/j-ctl.sh"
  [ -n "$(fleet_kh_check "$WORK/j-ctl.sh")" ] || j_ctl=$((j_ctl + 1))
  sed 's|"UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no|"UserKnownHostsFile=$KNOWN"|' "$f" > "$WORK/j-ctl.sh"
  [ -n "$(fleet_kh_check "$WORK/j-ctl.sh")" ] || j_ctl=$((j_ctl + 1))
done
printf 'KNOWN=/tmp/x/known_hosts\nssh -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no root@h\n' > "$WORK/j-ctl.sh"
[ -n "$(fleet_kh_check "$WORK/j-ctl.sh")" ] || j_ctl=$((j_ctl + 1))
if [ "$j_n" -ge 2 ] && [ "$j_ctl" = 0 ]; then
  ok "J2 control: the old temp-dir known_hosts, a dropped UpdateHostKeys=no, and KNOWN pointed at a temp path each red J1"
else
  bad "J2 control: $j_ctl doctored copies passed J1"
fi

# ── K: guerrilla-revoke-stale-admin and its -plan (issue #36474) ────────────
# The real arms, end to end, through EXECUTING stubs: an ssh that runs the
# remote command under bash (stdin passed through), systemctl/sudo/timeout, a
# psql that PINS every SQL text (the selection included, with the operator
# exclusion array shaped out) and answers it from a token table the way
# Postgres would, and a fixture api/start.sh that plays the app's one-shot
# revoke (it checks the Elixir names Barkpark.OneShot.boot!() and
# Barkpark.Auth.revoke_token, reads the ids on STDIN, flips revoked and writes
# one audit line per id, and prints build noise that must be withheld).
#   K1 plan: exactly 2 rows among the decoys (a Cloud-labelled row, an
#      operator-listed row, a recently used admin row, an already revoked
#      row, a non-admin row on those dates); the exact lines; nothing written;
#      every psql session read-only.
#   K2 write: revoked=2, audit_entries=2, the operator list and Cloud's row
#      unchanged, count_after=0; ONLY the two target rows changed.
#   K3 a second write: count=0, refused, exit 1, the app never called.
#   K4 count != 2 (the operator list emptied, so the operator-listed decoy
#      matches too): plan and write refuse with refused:count=3, no write.
#   K5 secret guard: no output holds a fixture id, label or hash; no line
#      was withheld; every line of every run passes the real guard in
#      strict-all mode; and a control: a uuid line on remote stdout IS
#      withheld (strict-all), where the inventory's plain mode passes it.
#   K6 dispatch inputs are ignored: NEEDLE/UNIT/BOX_IP values change nothing.
#   K7 DECLINED: the plan with nothing to revoke exits 78 with the verdict
#      `PLAN: nothing to revoke (count=0)` on stdout and in $CP_OPS_VERDICT;
#      the write arm on the same table still exits 1 with no verdict; a plan
#      that cannot read the operator list still exits 1 with no verdict.
KX="$WORK/rsa"
mkdir -p "$KX/bin" "$KX/fx" "$KX/root/proc/4242" "$KX/root/opt/barkpark/api" "$KX/root/opt/barkpark/.slots" || exit 1
K_T1=1a1a1a1a-0000-4000-8000-000000000001
K_T2=2b2b2b2b-0000-4000-8000-000000000002
K_CLOUD=3c3c3c3c-0000-4000-8000-000000000003
K_OP=4d4d4d4d-0000-4000-8000-000000000004
K_RECENT=5e5e5e5e-0000-4000-8000-000000000005
K_REV=6f6f6f6f-0000-4000-8000-000000000006
K_RO=7a7a7a7a-0000-4000-8000-000000000007
K_L24='stale laptop token label'          # 24 chars
K_L27='old ci deploy key label xyz'       # 27 chars
[ "${#K_L24}" = 24 ] && [ "${#K_L27}" = 27 ] || bad "K0 fixture label lengths"
# id \t label \t permissions \t revoked(0|1) \t last_used (UTC) \t has_owner(0|1)
k_tokens() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$K_T1" "$K_L24" admin,read,write 0 2026-10-09T08:00:00 1 \
    "$K_T2" "$K_L27" admin 0 2026-10-13T23:30:00 0 \
    "$K_CLOUD" 'barkpark cloud admin' admin 0 2026-10-09T10:00:00 0 \
    "$K_OP" 'ops scraper' admin 0 2026-10-13T12:00:00 1 \
    "$K_RECENT" 'admin (bp setup)' admin 0 2026-12-10T09:00:00 0 \
    "$K_REV" 'revoked admin' admin 1 2026-10-09T09:00:00 1 \
    "$K_RO" 'reader on the day' read,write 0 2026-10-13T09:00:00 1
}
printf 'DATABASE_URL=ecto://u:pw@localhost/barkpark_prod\nMIX_BUILD_ROOT=/opt/barkpark/.builds/green\n' > "$KX/root/opt/barkpark/.slots/green.env"
printf 'DATABASE_URL=ecto://u:pw@localhost/barkpark_prod\n' > "$KX/root/opt/barkpark/.env"
# k_environ IDS — the running green slot's boot environ, with that operator list.
k_environ() {
  printf 'LANG=C.UTF-8\0DATABASE_URL=ecto://u:pw@localhost/barkpark_prod\0BARKPARK_OPERATOR_TOKEN_IDS=%s\0' "$1" > "$KX/root/proc/4242/environ"
}
cat > "$KX/bin/ssh" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'ssh'; printf ' %q' "$@"; echo; } >> "$KX_LOG/argv"
host=""
for a in "$@"; do case "$a" in root@*) host=${a#root@} ;; esac; done
[ "$host" = guerrilla.example.invalid ] || exit 255
exec bash -c "${!#}" 2>> "$KX_LOG/remote-stderr"
SEOF
cat > "$KX/bin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
case "$1 ${*: -1}" in
  "is-active barkpark-slot@green") echo active ;;
  "is-active "*) echo inactive; exit 3 ;;
  "show barkpark-slot@green") echo 4242 ;;
  *) echo 0 ;;
esac
SEOF
cat > "$KX/bin/sudo" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1 $2" = "-u postgres" ] || exit 9
shift 2; exec "$@"
SEOF
cat > "$KX/bin/timeout" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1" != -k ] || shift 2
shift; exec "$@"
SEOF
cat > "$KX/bin/psql" <<'SEOF' || exit 1
#!/usr/bin/env bash
# guerrilla's psql over $KX_FX/tokens.tsv and $KX_FX/audit.log. Pins argv,
# the read-only session, and every SQL text the remote body may send.
echo call >> "$KX_LOG/psql-calls"
for o in default_transaction_read_only=on log_statement=none; do
  case " $PGOPTIONS " in *" -c $o "*) ;; *) echo STUB-PSQL-OPTION-MISSING; exit 3 ;; esac
done
[ "$*" = "-X -q -A -t -v ON_ERROR_STOP=1 -d barkpark_prod" ] || { echo STUB-PSQL-ARGV; exit 3; }
sql=$(cat)
head=$(printf '%s\n' "$sql" | sed -n '1,2p'); tail=$(printf '%s\n' "$sql" | tail -n 1)
[ "$head" = "BEGIN READ ONLY;
SET TIME ZONE 'UTC';" ] && [ "$tail" = "COMMIT;" ] || { echo STUB-PSQL-NOT-READ-ONLY; exit 3; }
body=$(printf '%s\n' "$sql" | sed '1,2d;$d')
uu='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
shaped=$(printf '%s\n' "$body" | sed -E "s/ARRAY\[('$uu'(, '$uu')*)?\]/ARRAY[<IDS>]/g")
ids_in() { printf '%s\n' "$body" | grep -oE "$uu" | sort -u; }
SEL="SELECT t.id::text || ' ' || to_char((t.last_used_at AT TIME ZONE 'UTC')::date, 'YYYY-MM-DD')
       || ' ' || char_length(coalesce(t.label, ''))
       || ' ' || CASE WHEN t.owner_user_id IS NULL THEN 'no' ELSE 'yes' END
  FROM api_tokens t
 WHERE 'admin' = ANY(t.permissions)
   AND t.revoked_at IS NULL
   AND (t.last_used_at AT TIME ZONE 'UTC')::date IN (DATE '2026-10-09', DATE '2026-10-13')
   AND (t.last_used_at AT TIME ZONE 'UTC')::date < DATE '2026-11-01'
   AND t.label IS DISTINCT FROM 'barkpark cloud admin'
   AND NOT (t.id = ANY(ARRAY[<IDS>]::uuid[]))
 ORDER BY t.last_used_at, t.id;"
POST="SELECT (SELECT count(*) FROM api_tokens WHERE revoked_at IS NOT NULL AND id = ANY(ARRAY[<IDS>]::uuid[]))
       || ' ' || (SELECT count(DISTINCT subject) FROM audit_events WHERE category = 'token' AND action = 'token_revoked'
                    AND subject = ANY(ARRAY[<IDS>]::text[]));"
case "$shaped" in
  "SELECT to_regclass('public.operator_token_ids') IS NOT NULL;")
    if [ -f "$KX_FX/optable" ]; then echo t; else echo f; fi ;;
  "SELECT token_id::text FROM operator_token_ids ORDER BY 1;")
    cat "$KX_FX/optable" ;;
  "SELECT count(*) FROM api_tokens WHERE label = 'barkpark cloud admin' AND revoked_at IS NULL;")
    awk -F'\t' '$2 == "barkpark cloud admin" && $4 == 0 {n++} END {print n + 0}' "$KX_FX/tokens.tsv" ;;
  "$SEL")
    awk -F'\t' -v ex=" $(ids_in | tr '\n' ' ') " '
      { d = substr($5, 1, 10) }
      ("," $3 ",") ~ /,admin,/ && $4 == 0 && (d == "2026-10-09" || d == "2026-10-13") && d < "2026-11-01" \
        && $2 != "barkpark cloud admin" && index(ex, " " $1 " ") == 0 {
        print $5 "\t" $1 " " d " " length($2) " " ($6 == 1 ? "yes" : "no")
      }' "$KX_FX/tokens.tsv" | sort | cut -f2 ;;
  "$POST")
    ids=" $(ids_in | tr '\n' ' ') "
    r=$(awk -F'\t' -v ex="$ids" '$4 == 1 && index(ex, " " $1 " ") {n++} END {print n + 0}' "$KX_FX/tokens.tsv")
    a=$(awk -v ex="$ids" '$1 == "token_revoked" && index(ex, " " $2 " ") && !s[$2]++ {n++} END {print n + 0}' "$KX_FX/audit.log")
    echo "$r $a" ;;
  *) echo STUB-PSQL-SQL-UNEXPECTED; printf '%s\n' "$shaped" >> "$KX_LOG/unexpected-sql"; exit 3 ;;
esac
SEOF
cat > "$KX/root/opt/barkpark/api/start.sh" <<'SEOF'
#!/usr/bin/env bash
# The app's one-shot revoke, played over the fixture table.
echo call >> "$KX_LOG/app-calls"
printf '%s\n' "${MIX_BUILD_ROOT:-unset}" >> "$KX_LOG/app-build-root"
[ "$1 $2 $3 $4" = "mix run --no-start -e" ] && [ "$#" = 5 ] || { echo STUB-APP-ARGV; exit 9; }
for frag in 'Barkpark.OneShot.boot!()' 'Barkpark.Auth.revoke_token(t, nil)' 'IO.read(:stdio, :eof)' '~s(admin) in perms'; do
  case "$5" in *"$frag"*) ;; *) echo STUB-APP-CODE-UNEXPECTED; exit 9 ;; esac
done
echo "Compiling 0 files (.ex)"
n=0
while IFS= read -r id; do
  echo "[debug] QUERY OK source=\"api_tokens\" id=$id"
  if awk -F'\t' -v id="$id" '$1 == id && ("," $3 ",") ~ /,admin,/ && $4 == 0 {f=1} END {exit !f}' "$KX_FX/tokens.tsv"; then
    awk -F'\t' -v OFS='\t' -v id="$id" '$1 == id {$4 = 1} {print}' "$KX_FX/tokens.tsv" > "$KX_FX/tokens.tmp" && mv "$KX_FX/tokens.tmp" "$KX_FX/tokens.tsv"
    echo "token_revoked $id" >> "$KX_FX/audit.log"
    n=$((n + 1))
  fi
done
echo "rsa-revoked=$n"
SEOF
chmod +x "$KX/bin/"* "$KX/root/opt/barkpark/api/start.sh" || exit 1
stub_check "$KX/bin" ssh systemctl sudo timeout psql
# k_reset — fresh fixture table, audit log, operator list (K_OP), log dir.
k_reset() {
  k_tokens > "$KX/fx/tokens.tsv"; : > "$KX/fx/audit.log"; rm -f "$KX/fx/optable"
  k_environ "$K_OP"
}
# k_run OP [VAR=value ...] — the real arm; stdout+stderr in $KX/out, exit in K_RC.
k_run() {
  local op="$1"; shift
  rm -rf "${KX:?}/log"; mkdir -p "$KX/log"
  K_RC=0
  env -i PATH="$KX/bin:$PATH" HOME="$KX" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    KX_FX="$KX/fx" KX_LOG="$KX/log" CP_OPS_RSA_ROOT="$KX/root" "$@" \
    bash "$RUNNER" "$op" < /dev/null > "$KX/out" 2>&1 || K_RC=$?
  cat "$KX/out" >> "$KX/all-out"
}
# k_leaks FILE — names of fixture secrets found in FILE (never the values).
k_leaks() {
  local v n out=""
  for v in "$K_T1" "$K_T2" "$K_CLOUD" "$K_OP" "$K_RECENT" "$K_REV" "$K_RO" \
           "$K_L24" "$K_L27" 'ops scraper' 'reader on the day' 'barkpark cloud admin' pw@localhost; do
    n=$(grep -cF -- "$v" "$1" || true)
    [ "$n" = 0 ] || out="$out ${v:0:4}…"
  done
  printf '%s' "$out"
}
: > "$KX/all-out"
K_PLAN_WANT='count=2
last_used=2026-10-09 label_len=24 has_owner=yes would-revoke
last_used=2026-10-13 label_len=27 has_owner=no would-revoke
operator_token_ids_armed=yes
operator_list_size=1'

k_reset; cp "$KX/fx/tokens.tsv" "$KX/tokens.before"
k_run guerrilla-revoke-stale-admin-plan
if [ "$K_RC" = 0 ] && [ "$(cat "$KX/out")" = "$K_PLAN_WANT" ] && cmp -s "$KX/fx/tokens.tsv" "$KX/tokens.before" \
   && [ ! -s "$KX/fx/audit.log" ] && [ ! -e "$KX/log/app-calls" ] && [ ! -s "$KX/log/remote-stderr" ]; then
  ok "K1 plan: count=2 among five decoys, the exact lines, nothing written, the app never booted"
else
  bad "K1 plan: exit $K_RC, output: $(tr '\n' '|' < "$KX/out")"
fi

K_WRITE_WANT="$K_PLAN_WANT
app_exit=0 app_lines_withheld=3 app_revoked=2
revoked=2
audit_entries=2
operator_token_ids_armed=yes
operator_list_size=1
operator_list_unchanged=yes
cloud_token_live=yes
count_after=0"
k_run guerrilla-revoke-stale-admin
k_changed=$(diff <(sort "$KX/tokens.before") <(sort "$KX/fx/tokens.tsv") | grep '^>' | cut -f1 | sed 's/^> //' | sort | tr '\n' ' ' || true)
k_want_changed=$(printf '%s\n%s\n' "$K_T1" "$K_T2" | sort | tr '\n' ' ')
if [ "$K_RC" = 0 ] && [ "$(cat "$KX/out")" = "$K_WRITE_WANT" ] && [ "$k_changed" = "$k_want_changed" ] \
   && [ "$(wc -l < "$KX/fx/audit.log" | tr -d ' ')" = 2 ] && [ "$(cat "$KX/log/app-calls" | wc -l | tr -d ' ')" = 1 ] \
   && [ "$(cat "$KX/log/app-build-root")" = /opt/barkpark/.builds/green ] \
   && awk -F'\t' '$1 != t1 && $1 != t2' t1="$K_T1" t2="$K_T2" "$KX/tokens.before" | cmp -s - <(awk -F'\t' '$1 != t1 && $1 != t2' t1="$K_T1" t2="$K_T2" "$KX/fx/tokens.tsv"); then
  ok "K2 write: revoked=2 + audit_entries=2 through the app (slot build root), decoys and Cloud's row untouched, count_after=0"
else
  bad "K2 write: exit $K_RC, changed=[$k_changed], output: $(tr '\n' '|' < "$KX/out")"
fi

cp "$KX/fx/tokens.tsv" "$KX/tokens.after1"
k_run guerrilla-revoke-stale-admin
if [ "$K_RC" = 1 ] && [ "$(head -1 "$KX/out")" = count=0 ] && [ "$(tail -1 "$KX/out")" = "refused:count=0" ] \
   && cmp -s "$KX/fx/tokens.tsv" "$KX/tokens.after1" && [ ! -e "$KX/log/app-calls" ] \
   && [ "$(wc -l < "$KX/fx/audit.log" | tr -d ' ')" = 2 ]; then
  ok "K3 a second write: count=0, refused:count=0, exit 1, no change, the app never booted"
else
  bad "K3 second write: exit $K_RC, output: $(tr '\n' '|' < "$KX/out")"
fi

k_reset; k_environ ""
k4_ok=1
for spec in 'guerrilla-revoke-stale-admin-plan|78|PLAN: refused to write: count=3, the decision names exactly 2' \
            'guerrilla-revoke-stale-admin|1|refused:count=3'; do
  IFS='|' read -r op k4_rc k4_last <<< "$spec"
  k_run "$op"
  [ "$K_RC" = "$k4_rc" ] && [ "$(head -1 "$KX/out")" = count=3 ] && [ "$(tail -1 "$KX/out")" = "$k4_last" ] \
    && grep -qx 'refused:count=3' "$KX/out" \
    && ! grep -q would-revoke "$KX/out" && grep -qx 'operator_token_ids_armed=no' "$KX/out" \
    && cmp -s "$KX/fx/tokens.tsv" "$KX/tokens.before" && [ ! -e "$KX/log/app-calls" ] || k4_ok=0
done
# …and an operator_token_ids TABLE listing the decoy excludes it again.
printf '%s\n' "$K_OP" > "$KX/fx/optable"
k_run guerrilla-revoke-stale-admin-plan
[ "$K_RC" = 0 ] && grep -qx count=2 "$KX/out" && grep -qx 'operator_list_size=1' "$KX/out" || k4_ok=0
if [ "$k4_ok" = 1 ]; then
  ok "K4 count=3 (operator list emptied) refuses with no write: the plan declines (exit 78, PLAN: verdict), the write fails (exit 1); the operator_token_ids table excludes like the env list"
else
  bad "K4 count != 2: exit $K_RC, output: $(tr '\n' '|' < "$KX/out")"
fi

k5_leak=$(k_leaks "$KX/all-out")
k5_guard=$(grep -c 'SECRET-GUARD' "$KX/all-out" || true)
mkdir -p "$KX/g"; cp "$KX/all-out" "$KX/g/out"; : > "$KX/g/err"
# The real guard, lifted out of the script (inv_scan, inv_print, inv_report).
sed -n '/^CP_OPS_DECLINED=/p;/^cp_ops_decline() {/,/^}/p;/^inv_scan() {/,/^}/p;/^inv_print() {/,/^}/p;/^inv_report() {/,/^}/p' "$SCRIPT" > "$KX/guard.sh"
k5_rc=0; k5_out=$(bash -c '
  set -euo pipefail
  . "$1"
  inv_report "$2" 0 all' _ "$KX/guard.sh" "$KX/g" 2>&1) || k5_rc=$?
k5_long=$(grep -cE '[A-Za-z0-9_+-]{32,}' "$KX/all-out" || true)
# Control: a uuid line on remote stdout is withheld in strict-all mode.
printf 'count=2\nid=%s\n' "$K_T1" > "$KX/g/out"
k5c_rc=0; k5c_out=$(bash -c '
  set -euo pipefail
  . "$1"
  inv_report "$2" 0 all' _ "$KX/guard.sh" "$KX/g" 2>&1) || k5c_rc=$?
if [ -z "$k5_leak" ] && [ "$k5_guard" = 0 ] && [ "$k5_rc" = 0 ] && [ "$k5_out" = "$(cat "$KX/all-out")" ] && [ "$k5_long" = 0 ] \
   && [ "$k5c_rc" = 1 ] && [[ "$k5c_out" == *"line 2 withheld"*"reasons: uuid"* ]] && [[ "$k5c_out" != *"$K_T1"* ]]; then
  ok "K5 secret guard: no fixture id/label/hash in any run, nothing withheld, every line passes strict-all; control: a uuid line IS withheld"
else
  bad "K5 secret guard: leaks=[$k5_leak] guard-lines=$k5_guard guard-rc=$k5_rc long=$k5_long control-rc=$k5c_rc"
fi

k_reset
k_run guerrilla-revoke-stale-admin-plan NEEDLE='$(touch /tmp/x)' UNIT='x;id' BOX_IP='10.0.0.7;id' TEAM=0123abcd-4567-89ab-cdef-0123456789ab
if [ "$K_RC" = 0 ] && [ "$(cat "$KX/out")" = "$K_PLAN_WANT" ] \
   && grep -qE 'rsa-plan$' "$KX/log/argv" && ! grep -qE 'touch|10\.0\.0\.7|0123abcd' "$KX/log/argv"; then
  ok "K6 dispatch inputs are ignored: same plan, the ssh argv carries only the fixed role word"
else
  bad "K6 inputs: exit $K_RC, output: $(tr '\n' '|' < "$KX/out")"
fi

# K7 — the decline contract. After K2's revoke there is nothing left to revoke.
k_reset
k_run guerrilla-revoke-stale-admin
k7m=""
[ "$K_RC" = 0 ] || k7m="$k7m setup-write-exit-$K_RC"
echo stale > "$KX/verdict"
k_run guerrilla-revoke-stale-admin-plan CP_OPS_VERDICT="$KX/verdict"
K7_PLAN='count=0
operator_token_ids_armed=yes
operator_list_size=1
refused:count=0
PLAN: nothing to revoke (count=0)'
[ "$K_RC" = 78 ] && [ "$(cat "$KX/out")" = "$K7_PLAN" ] \
  && [ "$(cat "$KX/verdict")" = 'PLAN: nothing to revoke (count=0)' ] || k7m="$k7m plan-not-declined(exit-$K_RC)"
echo stale > "$KX/verdict"
k_run guerrilla-revoke-stale-admin CP_OPS_VERDICT="$KX/verdict"
[ "$K_RC" = 1 ] && [ "$(tail -1 "$KX/out")" = "refused:count=0" ] && [ ! -s "$KX/verdict" ] \
  && ! grep -q '^PLAN:' "$KX/out" || k7m="$k7m write-declined(exit-$K_RC)"
# A real error: the running unit's environ is unreadable, so is the operator list.
chmod 000 "$KX/root/proc/4242/environ"
echo stale > "$KX/verdict"
k_run guerrilla-revoke-stale-admin-plan CP_OPS_VERDICT="$KX/verdict"
chmod 644 "$KX/root/proc/4242/environ"
[ "$K_RC" = 1 ] && [ "$(tail -1 "$KX/out")" = "refused:operator-list-unreadable" ] && [ ! -s "$KX/verdict" ] \
  && ! grep -q '^PLAN:' "$KX/out" || k7m="$k7m error-declined(exit-$K_RC:$(tail -1 "$KX/out"))"
if [ -z "$k7m" ]; then
  ok "K7 declined: plan with nothing to revoke -> exit 78 + 'PLAN: nothing to revoke (count=0)' (stdout and CP_OPS_VERDICT); the write arm -> exit 1, no verdict; a plan that cannot read the operator list -> exit 1, no verdict"
else
  bad "K7 decline contract:$k7m"
fi

# ── L: the workflow step maps exit 78 + verdict to green ───────────────────
# The step's run: block from the workflow, executed as GitHub runs it (bash -e),
# with the real script on K's fixture, after a write has revoked both rows.
LX="$WORK/step"; mkdir -p "$LX"
step_block "$WORKFLOW" > "$LX/step.sh"
# l_step OP [VAR=value ...] — the step block; output in $LX/out, exit in L_RC,
# the job summary in $LX/summary.
l_step() {
  local op="$1"; shift
  rm -rf "$LX/tmp" "${KX:?}/log"; mkdir -p "$LX/tmp" "$KX/log"; : > "$LX/summary"
  L_RC=0
  env -i PATH="$KX/bin:$PATH" HOME="$KX" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    KX_FX="$KX/fx" KX_LOG="$KX/log" CP_OPS_RSA_ROOT="$KX/root" \
    RUNNER_TEMP="$LX/tmp" GITHUB_STEP_SUMMARY="$LX/summary" OP="$op" "$@" \
    bash --noprofile --norc -e "$LX/step.sh" < /dev/null > "$LX/out" 2>&1 || L_RC=$?
}
lm=""
k_reset
k_run guerrilla-revoke-stale-admin
[ "$K_RC" = 0 ] || lm="$lm setup-write-exit-$K_RC"
l_step guerrilla-revoke-stale-admin-plan
[ "$L_RC" = 0 ] && [ "$(cat "$LX/summary")" = 'PLAN: nothing to revoke (count=0)' ] \
  && [ "$(tail -1 "$LX/out")" = 'PLAN: nothing to revoke (count=0)' ] || lm="$lm plan-declined:exit-$L_RC"
l_step guerrilla-revoke-stale-admin
[ "$L_RC" = 1 ] && [ ! -s "$LX/summary" ] || lm="$lm write-refused:exit-$L_RC"
chmod 000 "$KX/root/proc/4242/environ"
l_step guerrilla-revoke-stale-admin-plan
chmod 644 "$KX/root/proc/4242/environ"
[ "$L_RC" = 1 ] && [ ! -s "$LX/summary" ] || lm="$lm plan-error:exit-$L_RC"
# Control: 78 with no verdict file stays red (a stub script in a copy tree).
mkdir -p "$LX/tree/scripts"; printf 'exit 78\n' > "$LX/tree/scripts/cp-ops.sh"
mkdir -p "$LX/tmp"; : > "$LX/summary"; L_RC=0
(cd "$LX/tree" && env -i PATH="$PATH" RUNNER_TEMP="$LX/tmp" GITHUB_STEP_SUMMARY="$LX/summary" OP=x \
  bash --noprofile --norc -e "$LX/step.sh" < /dev/null > /dev/null 2>&1) || L_RC=$?
[ "$L_RC" = 78 ] && [ ! -s "$LX/summary" ] || lm="$lm 78-no-verdict:exit-$L_RC"
if [ -z "$lm" ]; then
  ok "L  the workflow step: a declined plan (count=0) -> exit 0 with its verdict in the job summary; the write arm's refusal, a plan that cannot read, and 78 with no verdict -> red, no summary"
else
  bad "L  workflow step mapping:$lm"
fi

# ── M: cloud-autoupdate-audit ───────────────────────────────────────────────
# The real arm, end to end, through EXECUTING stubs: one `ssh` that runs the
# CP body (scripts/cp-ops-cloud-autoupdate-audit.remote.sh) under bash, and a
# stub `docker` that plays the Cloud container: it records the rpc's Elixir
# text and answers with what that rpc would print (a fixture file).
#   M1 the fixed lines: a rollout pause (actor system, did_not_settle) and a
#      person's unpause (actor user:<id8>) on one box, rows=0 on another,
#      the summary; rpc noise is never printed; exit 0.
#   M2 input: a bad box value is refused before any ssh; a UUID and a slug
#      reach the rpc as exactly that value; no value means every box.
#   M3 no free text: a canary in a reason off the word shape prints as
#      `other` and ends red; a row with free text after its fields is forced
#      whole; a word-shaped reason is printed (the shape is the contract); a
#      hostile CP's free-text and full-uuid lines, and fixed lines with extra
#      columns after them, are withheld by the runner.
#   M4 an unreadable audit table is red with ONE fixed word, no detail.
#   M5 rows=0 is not an error; a named box that is not there, and an empty
#      registry, are red.
#   M6 counts that do not add up are red.
#   M7 static: the rpc runs in a read-only transaction, every Repo call has
#      `log: false`, it writes nothing, and the modules, fields and verbs it
#      names exist in cloud/ (with controls).
LX="$WORK/cpa"
mkdir -p "$LX/bin" "$LX/fx" || exit 1
L_A=0a1b2c3d-1111-4111-8111-111111111111
L_B=1b2c3d4e-2222-4222-8222-222222222222
L_U=5e6f7a8b-3333-4333-8333-333333333333
L_CANARY=CANARYq7Zx0x9Lm3Vt
cat > "$LX/bin/ssh" <<'SEOF' || exit 1
#!/usr/bin/env bash
{ printf 'ssh'; printf ' %q' "$@"; echo; } >> "$LX_LOG/argv"
host=""
for a in "$@"; do case "$a" in root@*) host=${a#root@} ;; esac; done
cmd=${!#}
[ "$host" = cp.example.invalid ] || { echo "ssh: unexpected host" >> "$LX_LOG/violations"; exit 9; }
[[ "$cmd" =~ ^'bash -c "$(cat)" cloud-autoupdate-audit box='[a-z0-9-]*$ ]] || { echo "ssh: unexpected remote command" >> "$LX_LOG/violations"; exit 9; }
if [ -f "$LX_FX/hostile" ]; then cat > /dev/null; printf '%b' "$(cat "$LX_FX/hostile")"; exit 0; fi
exec env -i PATH="$PATH" HOME="$LX_FX" LC_ALL=C LX_FX="$LX_FX" LX_LOG="$LX_LOG" bash -c "$cmd"
SEOF
cat > "$LX/bin/timeout" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1" != -k ] || shift 2
shift; exec "$@"
SEOF
cat > "$LX/bin/docker" <<'SEOF' || exit 1
#!/usr/bin/env bash
case "$1" in
  ps) [ "$*" = "ps -q --filter ancestor=cloud-control_plane:latest" ] || { echo "docker $*" >> "$LX_LOG/violations"; exit 9; }
      [ -f "$LX_FX/no-container" ] || echo 0123456789ab ;;
  exec)
    [ "$#" = 5 ] && [ "$2 $3 $4" = "0123456789ab bin/barkpark_cloud rpc" ] || { echo "docker exec argv" >> "$LX_LOG/violations"; exit 9; }
    printf '%s' "$5" > "$LX_LOG/rpc-code"
    re='want = "([^"]*)"'
    [[ "$5" =~ $re ]] && printf '[%s]\n' "${BASH_REMATCH[1]}" >> "$LX_LOG/want"
    case "$(cat "$LX_FX/mode")" in
      ok) cat "$LX_FX/rpc.out" ;;
      fail) echo "** (DBConnection.ConnectionError) $(cat "$LX_FX/canary") detail" >&2; exit 1 ;;
      error) echo "cpa-error" ;;
    esac ;;
  *) echo "docker $*" >> "$LX_LOG/violations"; exit 9 ;;
esac
SEOF
chmod +x "$LX/bin/ssh" "$LX/bin/timeout" "$LX/bin/docker" || exit 1
stub_check "$LX/bin" ssh timeout docker
printf '%s' "$L_CANARY" > "$LX/fx/canary"
# l_fx MODE [LINE ...] — the rpc's answer for the next run.
l_fx() {
  rm -f "$LX/fx/hostile" "$LX/fx/no-container"
  echo "$1" > "$LX/fx/mode"; shift
  if [ $# -gt 0 ]; then printf '%s\n' "$@" > "$LX/fx/rpc.out"; else : > "$LX/fx/rpc.out"; fi
}
# l_run [VAR=value ...] — the real arm; stdout+stderr in $LX/out, exit in L_RC.
l_run() {
  rm -rf "${LX:?}/log"; mkdir -p "$LX/log"
  L_RC=0
  env -i PATH="$LX/bin:$PATH" HOME="$LX" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= BOX= \
    LX_FX="$LX/fx" LX_LOG="$LX/log" "$@" \
    bash "$RUNNER" cloud-autoupdate-audit < /dev/null > "$LX/out" 2>&1 || L_RC=$?
  cat "$LX/out" >> "$LX/all-out"
}
l_violations() { cat "$LX/log/violations" 2>/dev/null || true; }
: > "$LX/all-out"
L_GOOD=("cpa-box $L_A jarl 2"
  "cpa-row $L_A paused system did_not_settle 2026-12-11T21:04:09Z"
  "cpa-row $L_A changed user:5e6f7a8b unpaused 2026-12-10T08:00:00Z"
  "warning: the rpc said something about $L_CANARY"
  "cpa-box $L_B dooodo 0"
  "cpa-count 2")
L1_WANT='box=0a1b2c3d slug=jarl action=paused actor=system reason=did_not_settle at=2026-12-11T21:04:09Z
box=0a1b2c3d slug=jarl action=changed actor=user:5e6f7a8b reason=unpaused at=2026-12-10T08:00:00Z
box=1b2c3d4e slug=dooodo rows=0
boxes=2 rows=2'

l_fx ok "${L_GOOD[@]}"
l_run NEEDLE='$(ignored)' UNIT='x;id' BOX_IP='10.0.0.7;id'
if [ "$L_RC" = 0 ] && [ "$(cat "$LX/out")" = "$L1_WANT" ] && [ -z "$(l_violations)" ] \
   && [ "$(cat "$LX/log/want")" = "[]" ] && grep -qE 'cloud-autoupdate-audit(\\)? box=$' "$LX/log/argv"; then
  ok "M1 fixed lines: a rollout pause (system, did_not_settle), a person's unpause (user:<id8>), rows=0, the summary; rpc noise not printed; exit 0"
else
  bad "M1 fixed lines: exit $L_RC, violations [$(l_violations)], output: $(tr '\n' '|' < "$LX/out")"
fi

l2_ok=1
for bad in 'jarl;id' '$(id)' '../x' 'Jarl' '-jarl' 'jarl-' 'a b' "0123ABCD-4567-89ab-cdef-0123456789ab" \
           "$(printf 'x%.0s' $(seq 1 64))" 'jarl
id'; do
  l_run BOX="$bad"
  [ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "box must be a lowercase UUID or a slug of [a-z0-9-]" ] \
    && [ ! -e "$LX/log/argv" ] || { l2_ok=0; echo "  M2 not refused: $(printf '%q' "$bad")"; }
done
l_fx ok "cpa-box $L_A jarl 0" "cpa-count 1"
l_run BOX="$L_A"; [ "$L_RC" = 0 ] && [ "$(cat "$LX/log/want")" = "[$L_A]" ] || l2_ok=0
l_run BOX=jarl; [ "$L_RC" = 0 ] && [ "$(cat "$LX/log/want")" = "[jarl]" ] || l2_ok=0
if [ "$l2_ok" = 1 ]; then
  ok "M2 input: 10 bad box values refused before any ssh; a UUID and a slug reach the rpc unchanged"
else
  bad "M2 input validation"
fi

l3_ok=1
# (a) a canary in a reason off the word shape
l_fx ok "cpa-box $L_A jarl 1" "cpa-row $L_A changed user:5e6f7a8b Paused_by_$L_CANARY 2026-12-10T08:00:00Z" "cpa-count 1"
l_run
[ "$L_RC" = 1 ] && grep -qx 'box=0a1b2c3d slug=jarl action=changed actor=user:5e6f7a8b reason=other at=2026-12-10T08:00:00Z' "$LX/out" \
  && [ "$(tail -1 "$LX/out")" = "cloud-autoupdate-audit: ROW-UNPARSED" ] || { l3_ok=0; echo "  L3a: $(tr '\n' '|' < "$LX/out")"; }
# (b) free text after the fields: the row is forced whole
l_fx ok "cpa-box $L_A jarl 1" "cpa-row $L_A changed user:5e6f7a8b paused by mail-$L_CANARY@example.invalid at noon" "cpa-count 1"
l_run
if ! { [ "$L_RC" = 1 ] && grep -qx 'box=0a1b2c3d slug=jarl action=other actor=unknown reason=other at=unknown' "$LX/out"; }; then
  l3_ok=0; echo "  L3b: $(tr '\n' '|' < "$LX/out")"
fi
# (c) a word-shaped reason is the contract: printed as it is
l_fx ok "cpa-box $L_A jarl 1" "cpa-row $L_A paused system rolled_back_q7 2026-12-10T08:00:00Z" "cpa-count 1"
l_run
if ! { [ "$L_RC" = 0 ] && grep -qx 'box=0a1b2c3d slug=jarl action=paused actor=system reason=rolled_back_q7 at=2026-12-10T08:00:00Z' "$LX/out"; }; then
  l3_ok=0; echo "  L3c: $(tr '\n' '|' < "$LX/out")"
fi
# (d) a hostile CP body: free text and a full uuid on stdout, withheld by the runner
l_fx ok
# and fixed lines with extra columns after them
{ printf 'box=0a1b2c3d slug=jarl rows=0\\npaused by %s@example.invalid\\nbox=%s slug=jarl rows=0\\n' "$L_CANARY" "$L_U"
  printf 'box=0a1b2c3d slug=jarl rows=0 email=%s@example.invalid\\n' "$L_CANARY"
  printf 'box=0a1b2c3d slug=jarl action=changed actor=user:5e6f7a8b reason=unpaused at=2026-12-10T08:00:00Z ip=%s\\n' "$L_CANARY"
  printf 'boxes=1 rows=0\\n'; } > "$LX/fx/hostile"
l_run
if ! { [ "$L_RC" = 1 ] && grep -qx 'box=0a1b2c3d slug=jarl rows=0' "$LX/out" \
  && [ "$(grep -c '^cloud-autoupdate-audit: line [2-5] withheld (not a fixed line)$' "$LX/out")" = 4 ]; }; then
  l3_ok=0; echo "  L3d: $(tr '\n' '|' < "$LX/out")"
fi
rm -f "$LX/fx/hostile"
l3_leak=$(grep -c -e "$L_CANARY" -e "$L_U" -e "$L_A" -e "$L_B" -e '@' "$LX/all-out" || true)
if [ "$l3_ok" = 1 ] && [ "$l3_leak" = 0 ]; then
  ok "M3 no free text: an off-shape canary reason prints as other (red), free text forces the row, a word reason prints, a hostile CP's lines are withheld; no canary, full id or @ in any output"
else
  bad "M3 free text: ok=$l3_ok, lines with a canary, full id or @ in all output: $l3_leak"
fi

l4_ok=1
for m in fail error; do
  l_fx "$m"; l_run
  [ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "cloud-autoupdate-audit: AUDIT-UNREADABLE" ] || { l4_ok=0; echo "  M4 $m: $(tr '\n' '|' < "$LX/out")"; }
done
l_fx ok "cpa-box $L_A jarl 0"; l_run
[ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "cloud-autoupdate-audit: AUDIT-UNREADABLE" ] || { l4_ok=0; echo "  M4 no count: $(tr '\n' '|' < "$LX/out")"; }
l_fx ok "${L_GOOD[@]}"; : > "$LX/fx/no-container"; l_run
[ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "cloud-autoupdate-audit: NO-CONTROL-PLANE-CONTAINER" ] || { l4_ok=0; echo "  M4 no container: $(tr '\n' '|' < "$LX/out")"; }
if [ "$l4_ok" = 1 ] && ! grep -q "$L_CANARY" "$LX/all-out"; then
  ok "M4 unreadable audit table (rpc failed, rpc error, no count) and no container: one fixed word, exit 1, no detail"
else
  bad "M4 unreadable table"
fi

l5_ok=1
l_fx ok "cpa-box $L_B dooodo 0" "cpa-count 1"; l_run BOX=dooodo
[ "$L_RC" = 0 ] && [ "$(cat "$LX/out")" = $'box=1b2c3d4e slug=dooodo rows=0\nboxes=1 rows=0' ] || { l5_ok=0; echo "  M5 rows=0: $(tr '\n' '|' < "$LX/out")"; }
l_fx ok "cpa-count 0"; l_run BOX=nope
[ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "cloud-autoupdate-audit: BOX-NOT-FOUND" ] || { l5_ok=0; echo "  M5 not found: $(tr '\n' '|' < "$LX/out")"; }
l_fx ok "cpa-count 0"; l_run
[ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "cloud-autoupdate-audit: NO-REGISTRY-BOXES" ] || { l5_ok=0; echo "  M5 empty: $(tr '\n' '|' < "$LX/out")"; }
if [ "$l5_ok" = 1 ]; then
  ok "M5 rows=0 is green; a named box not found and an empty registry are red"
else
  bad "M5 rows=0 / not found"
fi

l6_ok=1
l_fx ok "cpa-box $L_A jarl 2" "cpa-row $L_A paused system did_not_settle 2026-12-11T21:04:09Z" "cpa-count 1"; l_run
[ "$L_RC" = 1 ] && [ "$(tail -1 "$LX/out")" = "cloud-autoupdate-audit: ROW-UNPARSED" ] || { l6_ok=0; echo "  M6 short: $(tr '\n' '|' < "$LX/out")"; }
l_fx ok "cpa-box $L_A jarl 0" "cpa-row $L_B paused system did_not_settle 2026-12-11T21:04:09Z" "cpa-count 1"; l_run
if ! { [ "$L_RC" = 1 ] && [ "$(tail -1 "$LX/out")" = "cloud-autoupdate-audit: ROW-UNPARSED" ] && ! grep -q 'action=' "$LX/out"; }; then
  l6_ok=0; echo "  M6 stray: $(tr '\n' '|' < "$LX/out")"
fi
l_fx ok "cpa-box $L_A jarl 0" "cpa-count 2"; l_run
[ "$L_RC" = 1 ] && [ "$(cat "$LX/out")" = "cloud-autoupdate-audit: AUDIT-UNPARSED" ] || { l6_ok=0; echo "  M6 count: $(tr '\n' '|' < "$LX/out")"; }
if [ "$l6_ok" = 1 ]; then
  ok "M6 a box short of its rows, a stray row, and a box count that does not add up are red"
else
  bad "M6 counts"
fi

# M7: the rpc text the last ok run sent (static checks on what Cloud runs).
l_fx ok "${L_GOOD[@]}"; l_run
# cpa_rpc_check FILE — why FILE's rpc breaks the read-only rules, or nothing.
cpa_rpc_check() {
  local code nrepo nlog
  [ -s "$1" ] || { echo "no rpc text captured"; return; }
  code=$(cat "$1")
  grep -qF 'Repo.transaction(fn ->' <<< "$code" || { echo "no transaction"; return; }
  [ "$(grep -A1 -F 'Repo.transaction(fn ->' <<< "$code" | tail -1 | sed 's/^ *//')" = 'Repo.query!("SET TRANSACTION READ ONLY", [], log: false)' ] \
    || { echo "the transaction's first statement is not SET TRANSACTION READ ONLY"; return; }
  nrepo=$(grep -oE 'Repo\.[a-z_!]+\(' <<< "$code" | grep -c . || true)
  nlog=$(grep -oF 'log: false' <<< "$code" | wc -l | tr -d ' ')
  [ "$nrepo" = "$nlog" ] || { echo "Repo calls $nrepo, log: false $nlog"; return; }
  ! grep -qE 'Repo\.(insert|update|delete|insert_all|update_all|delete_all|insert_or_update)' <<< "$code" || { echo "a Repo write"; return; }
  ! grep -qE 'IO\.(puts|write|inspect)\((md|u|a|slug|reason)\b|inspect\(' <<< "$code" || { echo "prints a raw value"; return; }
}
[ -f "$LX/log/rpc-code" ] || : > "$LX/log/rpc-code"
l7_why=$(cpa_rpc_check "$LX/log/rpc-code")
l7_names=""
for m in BarkparkCloud.Repo BarkparkCloud.Registry.Barkpark BarkparkCloud.Accounts.AuditEvent; do
  grep -rqF "defmodule $m do" cloud/lib || l7_names="$l7_names $m"
done
for f in 'field :slug' 'field :target_type' 'field :target_id' 'field :metadata' 'belongs_to :actor_user'; do
  grep -qF "$f" cloud/lib/barkpark_cloud/registry/barkpark.ex cloud/lib/barkpark_cloud/accounts/audit_event.ex || l7_names="$l7_names [$f]"
done
for v in barkpark.autoupdate_paused barkpark.autoupdate_changed; do
  grep -qF "\"verb\": \"$v\"" cloud/priv/audit-actions.json || l7_names="$l7_names $v"
done
l7_ctl=0
grep -vF 'SET TRANSACTION READ ONLY' "$LX/log/rpc-code" > "$LX/ctl.ex" || true
[ -n "$(cpa_rpc_check "$LX/ctl.ex")" ] || l7_ctl=$((l7_ctl + 1))
sed 's/Repo.all(q, log: false)/Repo.all(q)/' "$LX/log/rpc-code" > "$LX/ctl.ex"
[ -n "$(cpa_rpc_check "$LX/ctl.ex")" ] || l7_ctl=$((l7_ctl + 1))
{ cat "$LX/log/rpc-code"; printf '\nRepo.delete_all(AuditEvent, log: false)\n'; } > "$LX/ctl.ex"
[ -n "$(cpa_rpc_check "$LX/ctl.ex")" ] || l7_ctl=$((l7_ctl + 1))
if [ "$L_RC" = 0 ] && [ -z "$l7_why" ] && [ -z "$l7_names" ] && [ "$l7_ctl" = 0 ]; then
  ok "M7 the rpc: read-only transaction first, log: false on every Repo call, no write; its modules, fields and verbs exist in cloud/; 3 controls red"
else
  bad "M7 rpc: [$l7_why] missing in cloud/:[$l7_names] controls passing: $l7_ctl"
fi

# ── N: one-shot slot build root (api/start.sh) and the mint's class ─────────
# guerrilla's health mint failed in under 3 s with every line withheld: a
# one-shot run outside the slot unit had no MIX_BUILD_ROOT, so mix used the
# stale default api/_build and stopped on "Unchecked dependencies".
#   N1-N7 drive the REAL committed api/start.sh in a fixture checkout (stub
#      systemctl, git and mix; the stub mix prints only the build root it
#      was given and its argv):
#   N1 a slot box, MIX_BUILD_ROOT unset: every one-shot arm gets the ACTIVE
#      slot's build root, and says so in one fixed stderr line.
#   N2 the active slot's .sha is not HEAD (or missing): refused with the
#      fixed word, exit 1, mix never runs.
#   N3 no .slots/: unchanged (no build root, no extra line).
#   N4 MIX_BUILD_ROOT already set: kept, the slot env not read.
#   N5 the server arm on a slot box: untouched (its unit sets the env).
#   N6 blue active: blue's root. N7 no active slot: unchanged.
#   N8-N11 drive the REAL guerrilla-agent-health-token arm end to end (an
#      executing ssh that maps /opt/barkpark and /etc/barkpark into a fixture
#      root; a fixture start.sh that prints a given mint output):
#   N8 the mint runs under nice -n 19.
#   N9 each class word for its fake mint output; an unknown line -> other;
#      the first class in the arm's order wins; build_root=slot|default.
#   N10 no withheld mint line, nor a canary in it, reaches the output.
#   N11 control: a body with the class lines cut reds N9.
LX="$WORK/slotroot"
mkdir -p "$LX/bin" "$LX/app/api" "$LX/app/.slots" "$LX/log" || exit 1
LX_HEAD=0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f
LX_OLD=1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e
cp api/start.sh "$LX/app/api/start.sh" || exit 1
chmod +x "$LX/app/api/start.sh" || exit 1
printf 'BARKPARK_PORT_OVERRIDE=4001\nMIX_BUILD_ROOT=/opt/barkpark/api/_build_green\n' > "$LX/app/.slots/green.env"
printf 'BARKPARK_PORT_OVERRIDE=4000\nMIX_BUILD_ROOT=/opt/barkpark/api/_build_blue\n' > "$LX/app/.slots/blue.env"
printf 'SYNTHETIC_FIXTURE_ONLY=1\n' > "$LX/app/.env"
cat > "$LX/bin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$1" = is-active ] || exit 9
if [ "$2" = "barkpark-slot@${LX_ACTIVE:-}" ]; then echo active; else echo inactive; exit 3; fi
SEOF
cat > "$LX/bin/git" <<'SEOF' || exit 1
#!/usr/bin/env bash
[ "$*" = "-C .. rev-parse HEAD" ] || { echo "STUB-GIT-ARGV $*" >&2; exit 9; }
echo "$LX_HEAD"
SEOF
cat > "$LX/bin/mix" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "mix build_root=${MIX_BUILD_ROOT:-unset} argv=$*"
SEOF
chmod +x "$LX/bin/"* || exit 1
stub_check "$LX/bin" systemctl git mix
# l_start ACTIVE ARG... — the real start.sh; stdout in $LX/so, stderr in $LX/se.
l_start() {
  local active="$1"; shift
  L_RC=0
  env -i PATH="$LX/bin:/usr/bin:/bin" HOME="$LX" LC_ALL=C LX_HEAD="$LX_HEAD" LX_ACTIVE="$active" \
    ${L_PRESET:+MIX_BUILD_ROOT="$L_PRESET"} \
    bash "$LX/app/api/start.sh" "$@" > "$LX/so" 2> "$LX/se" || L_RC=$?
}
L_LINE='start.sh: build root from the green slot'
L_PRESET=""

printf '%s\n' "$LX_HEAD" > "$LX/app/.slots/green.sha"
printf '%s\n' "$LX_OLD" > "$LX/app/.slots/blue.sha"
l1_bad=""
for arm in agent-health-token admin-token rotate-public-read mix; do
  l_start green "$arm"
  if [ "$L_RC" != 0 ] || ! grep -qx "mix build_root=/opt/barkpark/api/_build_green argv=.*" "$LX/so" \
     || [ "$(cat "$LX/se")" != "$L_LINE" ]; then
    l1_bad="$l1_bad $arm(rc=$L_RC so=$(tr '\n' '|' < "$LX/so") se=$(tr '\n' '|' < "$LX/se"))"
  fi
done
if [ -z "$l1_bad" ]; then
  ok "N1 slot box, MIX_BUILD_ROOT unset: agent-health-token, admin-token, rotate-public-read and mix all get the green slot's build root, with the one fixed line"
else
  bad "N1 slot build root:$l1_bad"
fi

printf '%s\n' "$LX_OLD" > "$LX/app/.slots/green.sha"
l_start green agent-health-token --file /x
l2a="$L_RC|$(cat "$LX/so")|$(cat "$LX/se")"
rm -f "$LX/app/.slots/green.sha"
l_start green admin-token --label l
l2b="$L_RC|$(cat "$LX/so")|$(cat "$LX/se")"
L2_WANT='1||REFUSED: slot build is not at HEAD; self-update first'
if [ "$l2a" = "$L2_WANT" ] && [ "$l2b" = "$L2_WANT" ]; then
  ok "N2 the active slot's .sha is not HEAD, or missing: REFUSED with the fixed word, exit 1, mix never ran"
else
  bad "N2 sha mismatch: [$l2a] [$l2b]"
fi
printf '%s\n' "$LX_HEAD" > "$LX/app/.slots/green.sha"

mv "$LX/app/.slots" "$LX/app/.slots.parked"
l_start green agent-health-token --file /x
if [ "$L_RC" = 0 ] && [ "$(cat "$LX/so")" = "mix build_root=unset argv=barkpark.agent_health_token --file /x" ] && [ ! -s "$LX/se" ]; then
  ok "N3 no .slots/: unchanged (default build root, no extra line)"
else
  bad "N3 non-slot box: rc=$L_RC so=$(tr '\n' '|' < "$LX/so") se=$(tr '\n' '|' < "$LX/se")"
fi
mv "$LX/app/.slots.parked" "$LX/app/.slots"

L_PRESET=/somewhere/_build_hand
l_start green mix run -e 1
L_PRESET=""
if [ "$L_RC" = 0 ] && [ "$(cat "$LX/so")" = "mix build_root=/somewhere/_build_hand argv=run -e 1" ] && [ ! -s "$LX/se" ]; then
  ok "N4 MIX_BUILD_ROOT already set: kept, the slot env not read"
else
  bad "N4 preset build root: rc=$L_RC so=$(tr '\n' '|' < "$LX/so")"
fi

l_start green
if [ "$L_RC" = 0 ] && [ "$(cat "$LX/so")" = "mix build_root=unset argv=phx.server" ] && [ ! -s "$LX/se" ]; then
  ok "N5 the server arm on a slot box: untouched"
else
  bad "N5 server arm: rc=$L_RC so=$(tr '\n' '|' < "$LX/so")"
fi

printf '%s\n' "$LX_HEAD" > "$LX/app/.slots/blue.sha"
l_start blue agent-health-token
l6="$L_RC|$(cat "$LX/so")|$(cat "$LX/se")"
l_start none agent-health-token
l7="$L_RC|$(cat "$LX/so")|$(cat "$LX/se")"
if [ "$l6" = "0|mix build_root=/opt/barkpark/api/_build_blue argv=barkpark.agent_health_token|start.sh: build root from the blue slot" ] \
   && [ "$l7" = "0|mix build_root=unset argv=barkpark.agent_health_token|" ]; then
  ok "N6 blue active: blue's build root; N7 no active slot: unchanged"
else
  bad "N6/N7: [$l6] [$l7]"
fi

# ── N8-N11: the arm, end to end ──
HX="$WORK/healthmint"
mkdir -p "$HX/bin" "$HX/root/opt/barkpark/api" "$HX/root/etc/barkpark" "$HX/log" || exit 1
cat > "$HX/bin/ssh" <<'SEOF' || exit 1
#!/usr/bin/env bash
body="${!#}"
body="${body//\/opt\/barkpark/$HX_ROOT/opt/barkpark}"
body="${body//\/etc\/barkpark/$HX_ROOT/etc/barkpark}"
exec bash -c "$body"
SEOF
cat > "$HX/bin/nice" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "nice $*" >> "$HX_LOG/nice"
[ "$1 $2" = "-n 19" ] || exit 9
shift 2; exec "$@"
SEOF
cat > "$HX/bin/stat" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo 600
SEOF
cat > "$HX/bin/systemctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
case "$1" in is-active) echo active ;; *) : ;; esac
SEOF
cat > "$HX/bin/journalctl" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "barkpark-agent: health token read from /etc/barkpark/agent.health.token"
SEOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$HX/bin/sleep" || exit 1
cat > "$HX/root/opt/barkpark/api/start.sh" <<'SEOF'
#!/usr/bin/env bash
# The box's start.sh, played: prints HX_MINT_OUT (printf %b, @FILE@ = the
# --file it was given, as the real mint names it), exits HX_MINT_RC.
case "$1" in
  agent-health-token)
    [ "$2" = --file ] && [ -n "$3" ] || exit 9
    [ "${HX_MINT_RC:-0}" != 0 ] || printf 'synthetic-file-body' > "$3"
    printf '%b\n' "${HX_MINT_OUT//@FILE@/$3}"
    exit "${HX_MINT_RC:-0}"
    ;;
esac
exit 9
SEOF
chmod +x "$HX/bin/"* "$HX/root/opt/barkpark/api/start.sh" || exit 1
stub_check "$HX/bin" ssh nice stat systemctl journalctl sleep
# h_run RC MINT_OUT — the real arm; output in $HX/out.
h_run() {
  rm -f "$HX/log/nice" "$HX/root/etc/barkpark/agent.health.token"
  H_RC=0
  env -i PATH="$HX/bin:$PATH" HOME="$HX" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
    HX_ROOT="$HX/root" HX_LOG="$HX/log" HX_MINT_RC="$1" HX_MINT_OUT="$2" \
    bash "$RUNNER" guerrilla-agent-health-token < /dev/null > "$HX/out" 2>&1 || H_RC=$?
}
H_ID='Agent health token id: 9a9a9a9a-0000-4000-8000-000000000009'
H_OK="$H_ID"'\nToken written to @FILE@ (mode 0600).\nEarlier agent health tokens revoked: 1.\nRestart barkpark-agent to load it.'
H_CAN=zq7Canary
# name|rc|mint output (printf %b)|class|build_root
H_CASES=(
  "success|0|$H_OK|none|default"
  "success-slot|0|$H_OK|none|slot"
  "compiled|0|Compiling 312 files (.ex) $H_CAN\\nGenerated barkpark app\\n$H_OK|compiled|slot"
  "deps-unchecked|1|Unchecked dependencies for environment prod: $H_CAN\\n* jason (Hex package) $H_CAN\\n** (Mix) Can't continue due to errors on dependencies $H_CAN|deps-unchecked|default"
  "slot-not-at-head|1|REFUSED: slot build is not at HEAD; self-update first|slot-not-at-head|default"
  "slot-env-unreadable|1|REFUSED: the active slot's env file is unreadable|slot-env-unreadable|default"
  "runtime-env|1|** (RuntimeError) environment variable DATABASE_URL is missing. $H_CAN|runtime-env|slot"
  "db|1|** (DBConnection.ConnectionError) connection not available $H_CAN|db|slot"
  "db-mint|1|agent-health-token: mint failed: database error. No token was minted.|db|slot"
  "boot-failed|1|** (Mix) Could not start application barkpark: $H_CAN|boot-failed|slot"
  "write-failed|1|agent-health-token: could not write /etc/barkpark/agent.health.token: permission denied. $H_CAN|write-failed|slot"
  "invalid-row|1|agent-health-token: mint failed: invalid row (token_hash). No token was minted.|invalid-row|slot"
  "other|1|an unforeseen line $H_CAN bpk_SyntheticCanaryTokenValue0000000000|other|default"
  "order|1|Compiling 3 files (.ex)\\nan unforeseen line\\n** (Mix) Can't continue due to errors on dependencies|deps-unchecked|default"
)
l9_bad="" l10_bad="" l8_bad="" l9_n=0
for c in "${H_CASES[@]}"; do
  IFS='|' read -r h_name h_rc h_out h_cls h_br <<< "$c"
  [ "$h_br" != slot ] || h_out="$L_LINE\\n$h_out"
  h_run "$h_rc" "$h_out"
  if [ "$(grep -c '^class=' "$HX/out")" != 1 ] || ! grep -qx "class=$h_cls" "$HX/out" \
     || [ "$(grep -c '^build_root=' "$HX/out")" != 1 ] || ! grep -qx "build_root=$h_br" "$HX/out"; then
    l9_bad="$l9_bad $h_name($(grep -E '^(class|build_root)=' "$HX/out" | tr '\n' ' ' || true))"
  else
    l9_n=$((l9_n + 1))
  fi
  if [ "$h_rc" = 0 ] && { [ "$H_RC" != 0 ] || ! grep -q 'guerrilla-agent-health-token complete' "$HX/out"; }; then
    l9_bad="$l9_bad $h_name(no-complete, exit $H_RC)"
  fi
  if [ "$h_rc" != 0 ] && { [ "$H_RC" != 1 ] || ! grep -qx 'MINT-FAILED: barkpark-agent not restarted' "$HX/out"; }; then
    l9_bad="$l9_bad $h_name(not refused, exit $H_RC)"
  fi
  # N10: every mint line but the two shown shapes is absent from the output.
  while IFS= read -r ml; do
    [ -n "$ml" ] || continue
    case "$ml" in "Agent health token id: "*|"Earlier agent health tokens revoked: "*) continue ;; esac
    if grep -qF -- "$ml" "$HX/out"; then l10_bad="$l10_bad $h_name:line"; fi
  done < <(printf '%b\n' "$h_out")
  if grep -qF -- "$H_CAN" "$HX/out" || grep -qF -- bpk_ "$HX/out"; then l10_bad="$l10_bad $h_name:canary"; fi
  [ "$(cat "$HX/log/nice" 2>/dev/null)" = "nice -n 19 $HX/root/opt/barkpark/api/start.sh agent-health-token --file $HX/root/etc/barkpark/agent.health.token" ] \
    || l8_bad="$l8_bad $h_name"
done
if [ -z "$l8_bad" ]; then
  ok "N8 the mint runs under nice -n 19, every case"
else
  bad "N8 mint not under nice -n 19:$l8_bad"
fi
if [ -z "$l9_bad" ]; then
  ok "N9 $l9_n fake mint outputs: each gives its one class= word (an unknown line -> other, the arm's order wins) and its build_root=slot|default"
else
  bad "N9 class/build_root:$l9_bad"
fi
if [ -z "$l10_bad" ]; then
  ok "N10 no withheld mint line, canary or token-shaped value reaches the output"
else
  bad "N10 mint text leaked:$l10_bad"
fi
# N11 control: the same arm with its class and build_root lines cut reds N9.
sed -e '/echo "build_root=\$br"/d' -e '/echo "class=\${cls:-none}"/d' "$SCRIPT" > "$HX/cut.sh"
l11_rc=0
env -i PATH="$HX/bin:$PATH" HOME="$HX" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
  CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
  TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= \
  HX_ROOT="$HX/root" HX_LOG="$HX/log" HX_MINT_RC=1 HX_MINT_OUT='an unforeseen line' \
  bash "$HX/cut.sh" guerrilla-agent-health-token < /dev/null > "$HX/out" 2>&1 || l11_rc=$?
if differs "$SCRIPT" "$HX/cut.sh" && [ "$l11_rc" = 1 ] && ! grep -q '^class=' "$HX/out"; then
  ok "N11 control: the arm with its class lines cut prints no class= (N9 would red)"
else
  bad "N11 control: the cut did not remove the class line (rc=$l11_rc)"
fi

# ── O: guerrilla-barkifact-sweep-dry-run (#36382) ───────────────────────────
#   O1 the arm renders exactly one command on the box: start.sh's `mix`
#      one-shot with `barkpark.plugin_blobs.sweep` and nothing after it,
#      under timeout -k 30 1500 and nice -n 19.
#   O2 `apply` is nowhere in what is sent: not in the golden remote body, not
#      in any argv start.sh was given; control: a body with --apply reds it.
#   O3 an extra argument after the operation, or any dispatch input, is
#      refused before ssh (the ssh stub never runs).
#   O4 the golden holds both cases, and its ok case sends the dry-run command.
#   O5 fake sweep outputs: report lines shown verbatim, every other line
#      withheld and named by class=, a non-dry-run head or a failure is red.
OX="$WORK/blobsweep"
mkdir -p "$OX/bin" "$OX/root/opt/barkpark/api/lib/mix/tasks" "$OX/log" || exit 1
: > "$OX/root/opt/barkpark/api/lib/mix/tasks/barkpark.plugin_blobs.sweep.ex"
cat > "$OX/bin/ssh" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo ssh >> "$OX_LOG/ssh"
body="${!#}"
body="${body//\/opt\/barkpark/$OX_ROOT/opt/barkpark}"
exec bash -c "$body"
SEOF
cat > "$OX/bin/timeout" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "timeout $1 $2 $3" >> "$OX_LOG/timeout"
[ "$1 $2 $3" = "-k 30 1500" ] || exit 9
shift 3; exec "$@"
SEOF
cat > "$OX/bin/nice" <<'SEOF' || exit 1
#!/usr/bin/env bash
echo "nice $*" >> "$OX_LOG/nice"
[ "$1 $2" = "-n 19" ] || exit 9
shift 2; exec "$@"
SEOF
cat > "$OX/root/opt/barkpark/api/start.sh" <<'SEOF'
#!/usr/bin/env bash
# The box's start.sh, played: records its argv, prints OX_OUT (printf %b),
# exits OX_RC.
printf '%s\n' "$*" >> "$OX_LOG/start"
printf '%b\n' "$OX_OUT"
exit "${OX_RC:-0}"
SEOF
chmod +x "$OX/bin/"* "$OX/root/opt/barkpark/api/start.sh" || exit 1
stub_check "$OX/bin" ssh timeout nice
# o_run SCRIPT RC SWEEP_OUT [ARG...] — the real arm; output in $OX/out.
o_run() {
  local script="$1" rc="$2" sweep="$3"; shift 3
  rm -f "$OX/log/"*
  O_RC=0
  env -i PATH="$OX/bin:$PATH" HOME="$OX" LC_ALL=C \
    CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    TEAM= NEEDLE= BOX_IP= ARTIFACT_REPO= ARTIFACT_REF= UNIT= FILE_PATH= MIN_VERSION= BOX= \
    ${O_ENV:+"$O_ENV"} \
    OX_ROOT="$OX/root" OX_LOG="$OX/log" OX_RC="$rc" OX_OUT="$sweep" \
    bash "$script" guerrilla-barkifact-sweep-dry-run "$@" < /dev/null > "$OX/out" 2>&1 || O_RC=$?
}
O_ENV=""
O_CAN=zq7SweepCanary
O_UUID=6b1f0c2e-0000-4000-8000-00000000d00d
O_K1="  orphan: barkifact/$O_UUID/0123456789abcdef0123456789abcdef"
O_K2="  orphan: barkifact/$O_UUID/fedcba9876543210fedcba9876543210"
O_HEAD='barkifact blob sweep (dry run, nothing deleted): scanned=9 referenced=6 too_young=1 orphans=2 orphan_bytes=4096 deleted=0 failed=0'
O_NONE='plugin blob sweep: no enabled plugin sweeps blobs, nothing to do'
O_SLOT='start.sh: build root from the green slot'
# name|rc|sweep output (printf %b)|arm exit|class|build_root|last line
O_CASES=(
  "report|0|$O_SLOT\\n$O_HEAD\\n$O_K1\\n$O_K2|0|none|slot|guerrilla-barkifact-sweep-dry-run complete"
  "report-noise|0|12:00:01.000 [info] boot $O_CAN DATABASE_URL=postgres://u:$O_CAN@h/db\\n$O_HEAD\\n$O_K1\\n$O_K2|0|other|default|guerrilla-barkifact-sweep-dry-run complete"
  "no-sweeper|0|$O_SLOT\\n$O_NONE|0|none|slot|guerrilla-barkifact-sweep-dry-run complete"
  "applied-head|0|barkifact blob sweep (APPLIED): scanned=9 referenced=6 too_young=1 orphans=2 orphan_bytes=4096 deleted=2 failed=0|1|mode-violation|default|MODE-VIOLATION: the sweep reported something other than a dry run; look at the box"
  "dry-head-deleted|0|barkifact blob sweep (dry run, nothing deleted): scanned=9 referenced=6 too_young=1 orphans=2 orphan_bytes=4096 deleted=1 failed=0|1|mode-violation|default|MODE-VIOLATION: the sweep reported something other than a dry run; look at the box"
  "sweep-failed|1|barkifact blob sweep FAILED: {:http, \"https://key:$O_CAN@s3.example.invalid\"}\\n** (Mix) plugin blob sweep failed: barkifact|1|sweep-failed|default|SWEEP-FAILED: exit 1"
  "slot-not-at-head|1|REFUSED: slot build is not at HEAD; self-update first|1|slot-not-at-head|default|SWEEP-FAILED: exit 1"
  "task-missing|1|** (Mix) The task \"barkpark.plugin_blobs.sweep\" could not be found|1|task-missing|default|SWEEP-FAILED: exit 1"
  "db|1|** (DBConnection.ConnectionError) connection not available $O_CAN|1|db|default|SWEEP-FAILED: exit 1"
  "silent|0||1|none|default|REPORT-MISSING: 0 report line(s), want exactly 1"
  "bad-key|0|$O_HEAD\\n  orphan: barkifact/\$(id)/$O_CAN|0|other|default|guerrilla-barkifact-sweep-dry-run complete"
)
o1_bad="" o2_bad="" o5_bad="" o5_n=0
for c in "${O_CASES[@]}"; do
  IFS='|' read -r o_name o_rc o_out o_exit o_cls o_br o_last <<< "$c"
  o_run "$SCRIPT" "$o_rc" "$o_out"
  [ "$(cat "$OX/log/start" 2>/dev/null)" = "mix barkpark.plugin_blobs.sweep" ] \
    && [ "$(cat "$OX/log/nice" 2>/dev/null)" = "nice -n 19 $OX/root/opt/barkpark/api/start.sh mix barkpark.plugin_blobs.sweep" ] \
    && [ "$(cat "$OX/log/timeout" 2>/dev/null)" = "timeout -k 30 1500" ] \
    || o1_bad="$o1_bad $o_name"
  if grep -qi apply "$OX/log/start" 2>/dev/null; then o2_bad="$o2_bad $o_name:start-argv"; fi
  ok=1
  [ "$O_RC" = "$o_exit" ] || ok=0
  grep -qx "class=$o_cls" "$OX/out" && [ "$(grep -c '^class=' "$OX/out")" = 1 ] || ok=0
  grep -qx "build_root=$o_br" "$OX/out" || ok=0
  [ "$(tail -n 1 "$OX/out")" = "$o_last" ] || ok=0
  # Every sweep line that is not a report line is absent; every report line is present.
  while IFS= read -r ol; do
    [ -n "$ol" ] || continue
    o_rep=0
    case "$ol" in "$O_HEAD"|"$O_K1"|"$O_K2"|"$O_NONE") o_rep=1 ;; esac
    if [ "$o_rep" = 1 ]; then
      if ! grep -qxF -- "$ol" "$OX/out"; then ok=0; fi
    elif grep -qF -- "$ol" "$OX/out"; then
      ok=0
    fi
  done < <(printf '%b\n' "$o_out")
  if grep -qF -- "$O_CAN" "$OX/out"; then ok=0; fi
  if [ "$ok" = 1 ]; then o5_n=$((o5_n + 1)); else o5_bad="$o5_bad $o_name(exit $O_RC: $(tr '\n' '|' < "$OX/out"))"; fi
done
# The report case also says how many sample keys it showed.
o_run "$SCRIPT" 0 "$O_HEAD\\n$O_K1\\n$O_K2"
grep -qx 'orphan_keys_shown=2 of 2 (the sweep lists at most 20)' "$OX/out" || o5_bad="$o5_bad sample-count"
# A checkout without the task: refused, start.sh never ran.
mv "$OX/root/opt/barkpark/api/lib/mix/tasks/barkpark.plugin_blobs.sweep.ex" "$OX/task.parked"
o_run "$SCRIPT" 0 "$O_HEAD"
mv "$OX/task.parked" "$OX/root/opt/barkpark/api/lib/mix/tasks/barkpark.plugin_blobs.sweep.ex"
if [ "$O_RC" = 1 ] && [ ! -e "$OX/log/start" ] && grep -q '^REFUSED: the checkout predates #36626' "$OX/out"; then
  o5_n=$((o5_n + 1))
else
  o5_bad="$o5_bad predates(exit $O_RC)"
fi
if [ -z "$o1_bad" ]; then
  ok "O1 every run sends one command: start.sh mix barkpark.plugin_blobs.sweep, nothing after it, under timeout -k 30 1500 and nice -n 19"
else
  bad "O1 the dry-run command differs:$o1_bad"
fi
# O2: the golden ok case's remote body, and a control with --apply.
o2_body() {
  awk '/^=== case guerrilla-barkifact-sweep-dry-run\/ok:/ {c=1; next} /^=== exit / {c=0} c' "$1"
}
o2_check() { local b; b=$(o2_body "$1"); [ -n "$b" ] && ! grep -qi 'apply' <<< "$b"; }
if ! o2_check "$GOLDEN"; then o2_bad="$o2_bad golden-body"; fi
sed 's/"\$S" mix barkpark\.plugin_blobs\.sweep 2>&1/"$S" mix barkpark.plugin_blobs.sweep --apply 2>\&1/' "$GOLDEN" > "$OX/golden-apply.txt"
o2_ctl=red
if cmp -s "$GOLDEN" "$OX/golden-apply.txt" || o2_check "$OX/golden-apply.txt"; then o2_ctl=green; fi
sed 's/"\$S" mix barkpark\.plugin_blobs\.sweep 2>&1/"$S" mix barkpark.plugin_blobs.sweep --apply 2>\&1/' "$SCRIPT" > "$OX/arm-apply.sh"
o_run "$OX/arm-apply.sh" 0 "$O_HEAD"
o2_ctl_argv=green
grep -q -- '--apply' "$OX/log/start" 2>/dev/null && o2_ctl_argv=red
if [ -z "$o2_bad" ] && [ "$o2_ctl" = red ] && [ "$o2_ctl_argv" = red ]; then
  ok "O2 no 'apply' in the golden remote body or in any argv start.sh got; control: an arm with --apply reds both checks"
else
  bad "O2 apply:$o2_bad (control body $o2_ctl, control argv $o2_ctl_argv)"
fi
# O3: refused before ssh.
o3_bad=""
for a in --apply apply 'apply: true' ''; do
  o_run "$SCRIPT" 0 "$O_HEAD" "$a"
  if [ "$O_RC" != 1 ] || [ -e "$OX/log/ssh" ] \
     || [ "$(cat "$OX/out")" != "REFUSED: guerrilla-barkifact-sweep-dry-run takes no argument (1 given); it runs the dry run only. Nothing sent." ]; then
    o3_bad="$o3_bad arg[$a]"
  fi
done
for v in TEAM NEEDLE BOX_IP ARTIFACT_REPO ARTIFACT_REF UNIT FILE_PATH MIN_VERSION BOX; do
  O_ENV="$v=apply"
  o_run "$SCRIPT" 0 "$O_HEAD"
  O_ENV=""
  if [ "$O_RC" != 1 ] || [ -e "$OX/log/ssh" ] \
     || [ "$(cat "$OX/out")" != "REFUSED: guerrilla-barkifact-sweep-dry-run takes no input ($v is set); it runs the dry run only. Nothing sent." ]; then
    o3_bad="$o3_bad input[$v]"
  fi
done
o_run "$SCRIPT" 0 "$O_HEAD"
[ "$O_RC" = 0 ] && [ -e "$OX/log/ssh" ] || o3_bad="$o3_bad control(no-arg run did not reach ssh)"
if [ -z "$o3_bad" ]; then
  ok "O3 4 extra arguments (--apply, apply, 'apply: true', '') and 9 dispatch inputs refused before ssh; control: the bare call reaches ssh"
else
  bad "O3 not refused:$o3_bad"
fi
# O4: the golden rows.
if grep -qx '=== case guerrilla-barkifact-sweep-dry-run/ok: op=guerrilla-barkifact-sweep-dry-run' "$GOLDEN" \
   && grep -qx '=== case guerrilla-barkifact-sweep-dry-run/input-refused: op=guerrilla-barkifact-sweep-dry-run \[NEEDLE=apply\]' "$GOLDEN" \
   && grep -qF 'out=$(timeout -k 30 1500 nice -n 19 "$S" mix barkpark.plugin_blobs.sweep 2>&1) || rc=$?' <<< "$(o2_body "$GOLDEN")" \
   && [ "$(awk '/^=== case guerrilla-barkifact-sweep-dry-run\/input-refused:/ {c=1; next} c && /^>>> ssh/ {s=1} c && /^=== exit / {print $3 (s ? " ssh" : ""); exit}' "$GOLDEN")" = 1 ]; then
  ok "O4 the golden holds the ok case (the dry-run command) and the input-refused case (exit 1, no ssh)"
else
  bad "O4 the golden rows for guerrilla-barkifact-sweep-dry-run are missing or wrong"
fi
if [ -z "$o5_bad" ]; then
  ok "O5 $o5_n fake sweeps: report lines verbatim, every other line withheld, one class= word each, red on a non-dry-run head, a failure, no report, or a checkout without the task"
else
  bad "O5 sweep output:$o5_bad"
fi

# ── P: tilkobling-prove ─────────────────────────────────────────────────────
# p_run SCRIPT REFUSED-HOSTS — the arm through the stub ssh; the output in
# P_OUT (stdout and stderr), the exit code in P_RC, the stub's report apart.
p_run() {
  P_RC=0
  : > "$WORK/p-side.txt"
  P_OUT=$(env -i PATH="$STUB:$PATH" HOME="${HOME:-/tmp}" LC_ALL=C CP_OPS_DRY_RUN=1 DEPLOY_SSH_KEY=dummy-key \
    CP_HOST=cp.example.invalid GUERRILLA_HOST=guerrilla.example.invalid \
    CP_OPS_STUB_SIDE="$WORK/p-side.txt" CP_OPS_STUB_REACH_NO="$2" \
    bash "$1" tilkobling-prove < /dev/null 2>&1) || P_RC=$?
}
# p_all SCRIPT — the four answers, each the exact two lines and exit code, and
# both hosts dialled every time. Prints what is wrong; empty = all right.
p_all() {
  local c g want rc
  for c in ja nei; do for g in ja nei; do
    want="cloud=$c"$'\n'"guerrilla=$g"; rc=1
    [ "$c$g" != jaja ] || rc=0
    p_run "$1" "$([ "$c" = ja ] || echo cp.example.invalid) $([ "$g" = ja ] || echo guerrilla.example.invalid)"
    [ "$P_OUT" = "$want" ] && [ "$P_RC" = "$rc" ] \
      && [ "$(grep -c '^>>> ssh ' "$WORK/p-side.txt")" = 2 ] || printf ' [cloud %s, guerrilla %s]' "$c" "$g"
  done; done
}
p_bad=$(p_all "$SCRIPT")
if [ -z "$p_bad" ]; then
  ok "P  ja/nei per host for all four combinations: two lines, nothing else, red unless both are ja"
else
  bad "P  wrong answer:$p_bad"
fi
# Controls: an arm that reads ssh's OUTPUT for its answer, and one that lets
# ssh's words through, must each red the check above.
mkdir -p "$WORK/p/scripts" "$WORK/p/deploy"
# reads-output drops ssh's exit code (`|| true`) and its grep reads to the end,
# so the answer is the same whether SIGPIPE is ignored (GitHub Actions) or not.
sed -e 's|&& timeout 60 \$SSH |\&\& { timeout 60 $SSH |' \
  -e 's| true </dev/null >/dev/null 2>&1; then$| true </dev/null 2>\&1 \|\| true; } \| grep . >/dev/null; then|' \
  "$SCRIPT" > "$WORK/p/scripts/reads-output.sh"
sed 's| true </dev/null >/dev/null 2>&1; then$| true </dev/null; then|' "$SCRIPT" > "$WORK/p/scripts/lets-through.sh"
for m in reads-output lets-through; do
  if ! differs "$SCRIPT" "$WORK/p/scripts/$m.sh"; then
    bad "P  control $m: the edit did not change the arm"
  elif [ -n "$(p_all "$WORK/p/scripts/$m.sh")" ]; then
    ok "P  control: an arm that $m reds the check"
  else
    bad "P  control: an arm that $m still passes"
  fi
done

# Non-vacuity floor: a green run makes 311 passing checks today. A run that
# skipped whole clauses (a loop over an empty list, a stub that never ran)
# can still end with 0 failures, so too few passes is a setup failure.
[ "$PASS" -ge 300 ] || { echo "cp-ops.test.sh: only $PASS checks passed, expected >= 300" >&2; exit 2; }
CP_OPS_TEST_END=1
harness_finish "cp-ops.test.sh"
echo "cp-ops.test.sh: all green"
