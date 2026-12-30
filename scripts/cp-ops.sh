#!/usr/bin/env bash
# cp-ops.sh — the operation arms of .github/workflows/cp-ops.yml, as a FILE.
#
# Usage: bash scripts/cp-ops.sh <operation>      (cwd-independent; cds to the repo root)
#
# WHY A FILE (task-2ea65cb8f1c71a2a). These arms were the body of cp-ops.yml's
# one `run:` step: 22,389 bytes, past GitHub's 21,000-character expression cap.
# It worked only because the scalar carried no `${{ }}` — one interpolation
# would have made GitHub refuse the whole workflow at startup, every arm dark
# at once (scripts/workflow-run-block-length-check.sh). And inside YAML no gate
# saw the arms: actionlint passed, the SIGPIPE scanner skipped them, and
# deleting an arm reddened nothing.
#
# THE CONTRACT WITH THE WORKFLOW. The workflow keeps the workflow_dispatch
# choice list and the secrets/inputs plumbing; it passes everything as step
# env, unchanged names: DEPLOY_SSH_KEY CP_HOST GUERRILLA_HOST TEAM NEEDLE
# BOX_IP ARTIFACT_REPO ARTIFACT_REF UNIT FILE_PATH, and the operation as $1.
# PLATFORM_ADMIN_USER_IDS (a secret, cp-set-platform-admin-ids) came later,
# and MIN_VERSION (fleet-bundle-import-inventory, optional) after it, and BOX
# (cloud-autoupdate-audit, optional) after that.
# Every arm below is the workflow's text moved VERBATIM (the YAML scalar after
# folding, byte for byte): same validation, same ssh argv, same quoting, same
# runner-side vs remote-side expansion sites.
#
# CP_OPS_DRY_RUN=1 skips writing /tmp/deploy_key — the one runner-side side
# effect outside ssh. The arms still run; scripts/cp-ops.test.sh puts a stub
# `ssh` first on PATH, so each arm's argv and stdin are CAPTURED instead of
# sent, and compared against scripts/fixtures/cp-ops/golden.txt, which was
# captured from the ORIGINAL workflow block (origin/main 6d6804020) before
# the move; the one later delta is a `lineref-ok` hatch on a comment line in
# box-migrate's remote body, and the runner-side $SSH host-key options
# (accept-new + /tmp/known -> yes + deploy/known_hosts, #36455). An arm edit is
# a golden edit, in the same diff.
#
# ADDING AN ARM: a choice option in cp-ops.yml AND a case arm here AND a golden
# row (scripts/cp-ops.test.sh --regen). The test reds on either half alone.
#
# EXIT 78 = DECLINED. A read-only PLAN arm that ran cleanly and declines on
# purpose (nothing to do, or it would refuse to write) exits 78 and writes ONE
# verdict line, `PLAN: ...`, to stdout and to the file $CP_OPS_VERDICT names
# (when set). cp-ops.yml turns 78 WITH a non-empty verdict file into a green
# step and puts the line in the job summary; any other non-zero, and 78 with
# no verdict, stays red. Only the -plan arms decline (cp_ops_decline, through
# inv_report's INV_VERDICT); a WRITE arm that refuses still exits 1, and a 78
# that reaches inv_report with no verdict is turned into 1.
set -euo pipefail
cd "$(dirname "$0")/.."
OP="${1:?usage: scripts/cp-ops.sh <operation>}"
CP_OPS_DECLINED=78
INV_VERDICT=""   # set only by the two -plan arms; never from the environment
[ -z "${CP_OPS_VERDICT:-}" ] || : > "$CP_OPS_VERDICT"
# cp_ops_decline VERDICT — print VERDICT, record it, exit 78. Fixed words and
# counts only: the line reaches the job summary.
cp_ops_decline() {
  printf '%s\n' "$1"
  [ -z "${CP_OPS_VERDICT:-}" ] || printf '%s\n' "$1" > "$CP_OPS_VERDICT"
  exit "$CP_OPS_DECLINED"
}
if [ "${CP_OPS_DRY_RUN:-}" != 1 ]; then
  printf '%s\n' "$DEPLOY_SSH_KEY" > /tmp/deploy_key
  chmod 600 /tmp/deploy_key
fi
# Runner -> CP / guerrilla is pinned (#36455): deploy/known_hosts, relative to
# the repo root this script cds to above. An unlisted host key is refused. The
# nested CP -> managed-box hops share the CP root's persistent known_hosts.
# First contact learns the key. If a box is rebuilt or its IP reused, verify
# the replacement key via the provider console before updating that entry.
SSH="ssh -i /tmp/deploy_key -o StrictHostKeyChecking=yes -o UserKnownHostsFile=deploy/known_hosts"
# ── the per-line SECRET GUARD (gh-36444) ───────────────────────────────────
# Used by guerrilla-operator-inventory and fleet-bundle-import-inventory; what
# it withholds and why is in guerrilla-operator-inventory's comment below.
# inv_scan RAW — RAW's derived files: .strip (control characters gone),
# .ctrl (per line, one `C` per control character, nothing else), and
# .tp/.u32/.s40/.uu (the line numbers each pattern hits; .uu, a uuid or a
# 64-hex run before any masking, is read only by inv_print's strict stderr).
# Returns the worst grep exit status >= 2, else 0.
inv_scan() {
  local raw="$1" g worst=0 tag re
  LC_ALL=C tr -d '\000-\011\013-\037\177' < "$raw" > "$raw.strip"
  LC_ALL=C tr -cd '\000-\037\177' < "$raw" | LC_ALL=C tr '\000-\011\013-\037\177' 'C' > "$raw.ctrl"
  g=0
  LC_ALL=C grep -anE '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{64}' \
    "$raw.strip" > "$raw.hit" 2>/dev/null || g=$?
  [ "$g" -le 1 ] || worst=$g
  cut -d: -f1 "$raw.hit" > "$raw.uu"
  LC_ALL=C sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<uuid>/g' \
    "$raw.strip" > "$raw.scan"
  for tag in tp u32 s40; do
    case "$tag" in
      tp) re='(bpk|bpapp|bppat|bplt|bpts|bpshare|bp_admin)_[A-Za-z0-9_-]{8,}' ;;
      u32) re='[A-Za-z0-9_+-]{32,}' ;;
      s40) re='[A-Za-z0-9+/]{40,}' ;;
    esac
    g=0
    LC_ALL=C grep -anE "$re" "$raw.scan" > "$raw.hit" 2>/dev/null || g=$?
    [ "$g" -le 1 ] || { [ "$g" -le "$worst" ] || worst=$g; }
    cut -d: -f1 "$raw.hit" > "$raw.$tag"
  done
  rm -f "$raw.scan" "$raw.hit"
  return "$worst"
}
# inv_print RAW LABEL [strict|all] — RAW through the guard; LABEL is `section`
# or `stderr`. With `strict` (a stderr only), a line holding a uuid or a 64-hex
# run is withheld as well (reason `uuid`); with `all`, on stdout too. Writes "<lines> <withheld>" to
# RAW.count. Reads the hit
# files as line numbers only, and the .strip copy only for a CLEAN line
# (no control character, so .strip == the raw line). It walks to the
# longer of .strip and .ctrl, so a trailing line that was nothing but
# control characters still gets its marker.
inv_print() {
  LC_ALL=C awk -v label="$2" -v strict="${3:-}" -v cf="$1.count" '
    FILENAME == ARGV[1] { tp[$0] = 1; next }
    FILENAME == ARGV[2] { u32[$0] = 1; next }
    FILENAME == ARGV[3] { s40[$0] = 1; next }
    FILENAME == ARGV[4] { uu[$0] = 1; next }
    FILENAME == ARGV[5] { cc[FNR] = length($0); nc = FNR; next }
    { line[FNR] = $0; ns = FNR }
    END {
      n = (ns > nc ? ns : nc); w = 0; sec = "pre"
      for (i = 1; i <= n; i++) {
        c = cc[i] + 0; r = ""
        if (c > 0) r = r ",ctrl"
        if (i in u32) r = r ",b64url32"
        if (i in s40) r = r ",b64std40"
        if (i in tp) r = r ",tokenprefix"
        if ((strict == "all" || (strict == "strict" && label == "stderr")) && (i in uu)) r = r ",uuid"
        if (r == "") {
          print line[i]
          if (label == "section" && line[i] ~ /^== [0-9]\./) sec = substr(line[i], 4, 1)
          continue
        }
        w++
        printf "SECRET-GUARD: line %d withheld (%s; len %d; ctrl %d; reasons: %s)\n", \
          i, (label == "stderr" ? "stderr" : "section " sec), length(line[i]) + c, c, substr(r, 2)
      }
      print n " " w > cf
    }' "$1.tp" "$1.u32" "$1.s40" "$1.uu" "$1.ctrl" "$1.strip"
}
# inv_report DIR RC [strict] — DIR/out and DIR/err (a remote run's stdout and
# stderr, captured apart) through the guard, exactly as
# guerrilla-operator-inventory's tail does: both scanned first, a scan failure
# withholds everything, stdout then stderr under its heading, and any withheld
# line fails with a summary. `strict` also withholds a stderr line holding a
# uuid or a 64-hex run; `all` withholds such a line on stdout as well (an arm
# that prints no id at all). Exits with RC when nothing was withheld; RC 78
# (declined) only with INV_VERDICT set, which cp_ops_decline then prints.
inv_report() {
  local d="$1" rc="$2" strict="${3:-}" g=0 ge n_out w_out n_err w_err
  inv_scan "$d/out" || g=$?
  inv_scan "$d/err" || { ge=$?; [ "$ge" -le "$g" ] || g=$ge; }
  if [ "$g" -ge 2 ]; then
    echo "SECRET-GUARD: output withheld — the scan itself failed (grep exit $g); nothing printed, stdout or stderr"
    exit 1
  fi
  inv_print "$d/out" section "$strict"
  read -r n_out w_out < "$d/out.count"
  if [ -s "$d/err" ]; then
    echo "== stderr (ssh and the remote body; line numbers count from 1 again) =="
    inv_print "$d/err" stderr "$strict"
  else
    echo "0 0" > "$d/err.count"
  fi
  read -r n_err w_err < "$d/err.count"
  if [ $((w_out + w_err)) -gt 0 ]; then
    echo "SECRET-GUARD: $((w_out + w_err)) line(s) withheld (stdout $w_out of $n_out, stderr $w_err of $n_err); remote exit $rc"
    exit 1
  fi
  if [ "$rc" = "$CP_OPS_DECLINED" ]; then
    [ -n "${INV_VERDICT:-}" ] || { echo "cp-ops: exit $rc with no verdict, counted as a failure"; exit 1; }
    cp_ops_decline "$INV_VERDICT"
  fi
  exit "$rc"
}
# fbi_versions OUT — fleet-bundle-import-inventory's version summary, from the
# CP's `box=<id8> version=<v|unknown>` lines in OUT; nothing when OUT has no
# `instances=` summary (a CP failure is not a fleet of zero). Prints
#   min_version=<lowest|unknown> reachable=<N> version_unknown=<N> versions=<v>:<N>,…|none
# and, when MIN_VERSION is set (shape-checked by the arm),
#   at_or_above=<N>/<reachable> wanted=<MIN_VERSION> below=<id8>,…|none
# Versions order by four numeric segments, a missing fourth as 0. A box line
# of any other shape counts as version_unknown.
fbi_versions() {
  grep -Eq '^instances=[0-9]+ ' "$1" || return 0
  LC_ALL=C awk -v want="${MIN_VERSION:-}" '
    function key(v,  p, n, i, k) {
      n = split(v, p, "."); k = ""
      for (i = 1; i <= 4; i++) k = k sprintf("%09d", (i <= n ? p[i] + 0 : 0))
      return k
    }
    !/^box=/ { next }
    {
      id = substr($1, 5); v = (NF == 2 && substr($2, 1, 8) == "version=") ? substr($2, 9) : ""
      if (id !~ /^([a-z0-9-]+|[?])$/ || length(id) > 8 || v !~ /^[0-9]+[.][0-9]+[.][0-9]+([.][0-9]+)?$/) { u++; next }
      r++; k = key(v)
      if (!(v in c)) { d[++nd] = v; kv[v] = k }
      c[v]++
      if (want != "") { if (k < key(want)) bl = bl (bl == "" ? "" : ",") id; else ok++ }
    }
    END {
      for (i = 1; i <= nd; i++) for (j = i + 1; j <= nd; j++)
        if (kv[d[j]] < kv[d[i]] || (kv[d[j]] == kv[d[i]] && d[j] < d[i])) { t = d[i]; d[i] = d[j]; d[j] = t }
      vs = ""; for (i = 1; i <= nd; i++) vs = vs (i > 1 ? "," : "") d[i] ":" c[d[i]]
      printf "min_version=%s reachable=%d version_unknown=%d versions=%s\n", (nd ? d[1] : "unknown"), r, u, (nd ? vs : "none")
      if (want != "") printf "at_or_above=%d/%d wanted=%s below=%s\n", ok, r, want, (bl == "" ? "none" : bl)
    }' "$1"
}
# rsa_arm — guerrilla-revoke-stale-admin and its -plan twin (issue #36474),
# ONE body; RSA_MODE (write|plan) is set by the arm, never by an input.
#
# Revokes the two stale non-system admin tokens the Executive decided on
# (last used 2026-10-09 and 2026-10-13), on guerrilla, reached as
# guerrilla-operator-inventory reaches it (runner --ssh--> guerrilla, pinned
# host key). The rows are SELECTED ON THE BOX by
# scripts/cp-ops-revoke-stale-admin.remote.sh — streamed over stdin and run by
# `bash -c "$(cat)" rsa-plan|rsa-write`; the role word is a constant here, and
# NO dispatch input reaches the box. That file's header has the selection, the
# fail-closed rule (exactly 2 rows, else `refused:count=<n>`, nothing changed)
# and the revoke path: Barkpark.Auth.revoke_token/2 in a one-shot boot of the
# box's own app, never a raw UPDATE. Its ids never leave the box.
#
# OUTPUT: the remote stdout and stderr, captured apart, through the per-line
# secret guard in STRICT-ALL mode (inv_report ... all): a line holding a uuid
# or a 64-hex run is withheld on stdout as well as stderr, since this arm
# prints no id at all — on top of the control-character, token-prefix,
# 32-run and 40-run rules every guarded arm has.
#
# DECLINED (plan only): the remote body's `refused:count=<n>` in rsa-plan
# exits 78; with exactly that one refusal line here, the verdict is
# `PLAN: nothing to revoke (count=0)` or `PLAN: refused to write: count=<n>,
# the decision names exactly 2`. Anything else with 78, or 78 from rsa-write,
# is a failure (exit 1).
rsa_arm() {
  RSA_DIR="$(mktemp -d)"
  trap 'rm -rf "$RSA_DIR"' EXIT
  rsa_rc=0
  case "$RSA_MODE" in
    plan)
      # shellcheck disable=SC2016 # $(cat) must expand on guerrilla, not here
      $SSH "root@${GUERRILLA_HOST}" 'bash -c "$(cat)" rsa-plan' \
        < scripts/cp-ops-revoke-stale-admin.remote.sh > "$RSA_DIR/out" 2> "$RSA_DIR/err" || rsa_rc=$? ;;
    write)
      # shellcheck disable=SC2016 # $(cat) must expand on guerrilla, not here
      $SSH "root@${GUERRILLA_HOST}" 'bash -c "$(cat)" rsa-write' \
        < scripts/cp-ops-revoke-stale-admin.remote.sh > "$RSA_DIR/out" 2> "$RSA_DIR/err" || rsa_rc=$? ;;
    *) echo "refused:mode"; exit 2 ;;
  esac
  INV_VERDICT=""
  if [ "$rsa_rc" = "$CP_OPS_DECLINED" ]; then
    rsa_n=$(sed -n 's/^refused:count=\([0-9]\{1,6\}\)$/\1/p' "$RSA_DIR/out")
    if [ "$RSA_MODE" != plan ] || ! [[ "$rsa_n" =~ ^[0-9]+$ ]] || [ "$rsa_n" = 2 ]; then
      rsa_rc=1
    elif [ "$rsa_n" = 0 ]; then
      INV_VERDICT="PLAN: nothing to revoke (count=0)"
    else
      INV_VERDICT="PLAN: refused to write: count=$rsa_n, the decision names exactly 2"
    fi
  fi
  inv_report "$RSA_DIR" "$rsa_rc" all
}
# oti_fleet_arm — fleet-list-cloud-admin-token and its -plan twin, ONE body;
# OTI_MODE (write|plan) is set by the arm, never by an input.
oti_fleet_arm() {
  # Puts BARKPARK_OPERATOR_TOKEN_IDS=<id> into the boot env sources of every
  # live Cloud-managed instance whose running unit has no such list, where <id>
  # is the api_tokens.id of the admin token Cloud ITSELF holds for that
  # instance; and the same on guerrilla, reached over the runner's pinned
  # GUERRILLA_HOST. Takes NO input (no dispatch input is read). Restarts
  # nothing: the list takes effect at the next restart or update.
  #
  # Cloud stores no token id, only the Vault-encrypted token, so the id is
  # resolved ON EACH BOX by token hash, as cloud-admin-token-match does, and
  # never leaves the box. What each box reads and writes, and why, is in the
  # header of scripts/cp-ops-fleet-operator-token-ids.remote.sh, the ONE file
  # every hop below runs (its role is the fixed word after `bash -c`):
  #
  #   runner --ssh--> CP, `fleet-list-cloud-admin-token`: the fleet inventory's
  #     box list and per-box hop. Per row, an rpc yields only the token's
  #     sha256 and the box gets it as stdin line 1. One row per instance.
  #   runner --ssh--> CP, `guerrilla-hash`: ONE line, the sha256 of the token
  #     Cloud holds for guerrilla (its row found as cloud-admin-token-match
  #     finds it), or a fixed word. Into a variable, never printed.
  #   runner --ssh--> guerrilla, `guerrilla-box`: the hash as stdin line 1
  #     (printf is a builtin: in no argv), then the file; the same box body.
  #
  # PLAN MODE (fleet-list-cloud-admin-token-plan, OTI_MODE=plan): this same
  # function, every hop and read above, with role words that carry a fixed
  # flag (`fleet-plan-cloud-admin-token`, `guerrilla-box-plan`; a fleet
  # box gets it as one fixed payload line). Each box stops after its check
  # pass: no lock is opened or taken, no backup made, no env source written.
  # `would-add` stands where a write run says `added`, and the summary names
  # it `would_add=`; every other word and every count is what a write run
  # reads. A plan run answering `added` (or a write run `would-add`) is
  # `unknown`: the mode a box ran in is checked, not assumed.
  #
  # OUTPUT: the CP's rows, then guerrilla's, then the summary this arm counts:
  #   instance=<id> result=<added|already-set|unknown|refused:<word>|skipped> other_admin_tokens_used_14d=<N|unknown|skipped>
  #   instances=<N> added=<N> already=<N> unknown=<N> refused=<N> other_admin_used=<sum> other_admin_unknown=<N> skipped=<N>
  # (plan mode: result=would-add in place of added, and would_add=<N>.)
  # KEEP-OWN boxes (a constant in the remote file) get Cloud's id PLUS the ids
  # of the box's own rows that count counts, read and written on the box; their
  # row ends ` kept_own=<N|unknown>`, how many such ids the list holds (would
  # hold); the ids themselves never leave the box. The CP prints no skipped
  # row today; the shape is still counted.
  # other_admin_tokens_used_14d is a COUNT read on the box in the same
  # read-only session that resolves Cloud's row: live admin api_tokens rows
  # that are not Cloud's token and were used within 14 days. An UPPER BOUND on
  # the tokens that could need the operator routes once the list is set
  # (last_used_at does not say which route); never an id, label or hash.
  # other_admin_used sums the known counts; other_admin_unknown counts the
  # rows whose count is `unknown`, so the sum is a bound only when it is 0.
  # Unknown and refused rows and CP failures fail the job. Skipped rows
  # count toward instances and skipped. PLAN MODE DECLINES instead (exit 78,
  # cp_ops_decline) when its only findings are unknown or refused rows: the
  # CP body answered 78 (rows only, no CP failure) or 0, guerrilla's hops
  # answered well-formed, and every line is a counted row. A CP failure (its
  # hash rpc for a row included), a malformed or wrong-mode box answer, no
  # fleet box answering at all, or a failed guerrilla hop stays red. Stdout and stderr go through the same
  # per-line secret guard as the inventories, stderr in its strict form: a
  # stderr line holding a uuid or a 64-hex run is withheld as well.
  # TIME CAP: each box ssh runs under `timeout` on the CP inside a fan-out
  # budget, and every hop from here is capped as well.
  { set +x; } 2>/dev/null
  # The role words and success word, constants picked by the arm (OTI_MODE).
  case "${OTI_MODE:-}" in
    write) oti_cp=fleet-list-cloud-admin-token oti_gb=guerrilla-box oti_ok=added oti_key=added ;;
    plan) oti_cp=fleet-plan-cloud-admin-token oti_gb=guerrilla-box-plan oti_ok=would-add oti_key=would_add ;;
    *) echo "fleet-list-cloud-admin-token: no mode"; exit 1 ;;
  esac
  OTI=scripts/cp-ops-fleet-operator-token-ids.remote.sh
  INV_DIR="$(mktemp -d)"
  trap 'rm -rf "$INV_DIR"' EXIT
  oti_rc=0 oti_h="" oti_g=unknown oti_go=unknown oti_ans="" oti_hop=ok
  # shellcheck disable=SC2016,SC2086 # $(cat) expands on the CP; $SSH splits into its argv, as in every arm
  timeout -k 30 1800 $SSH "root@${CP_HOST}" 'bash -c "$(cat)" '"$oti_cp" \
    < "$OTI" > "$INV_DIR/fleet" 2> "$INV_DIR/err" || oti_rc=$?
  # shellcheck disable=SC2016,SC2086 # as above
  oti_h=$(timeout -k 10 300 $SSH "root@${CP_HOST}" 'bash -c "$(cat)" guerrilla-hash' < "$OTI" 2>/dev/null) || oti_h=""
  case "$oti_h" in
    NO-BARKPARK-ROW) oti_g=refused:cloud-no-row ;;
    NO-ADMIN-TOKEN) oti_g=refused:cloud-no-token ;;
    TOKEN-WITHHELD) oti_g=refused:cloud-token-withheld ;;
    *)
      if [[ "$oti_h" =~ ^[0-9a-f]{64}$ ]]; then
        # shellcheck disable=SC2016,SC2086 # the remote command expands on guerrilla; $SSH splits
        oti_ans=$({ printf '%s\n' "$oti_h"; cat "$OTI"; } | timeout -k 10 300 $SSH "root@${GUERRILLA_HOST}" \
          'bash -c '\''IFS= read -r H || H=""; eval "$(cat)"'\'' '"$oti_gb" 2>/dev/null) || oti_ans=""
        # Exactly three lines: `oti-result=<word>`, `oti-other=<N|unknown>`
        # and `oti-end`; else both unknown (the count only as 1-6 digits).
        oti_re="^oti-result=($oti_ok|already-set|unknown|refused:[a-z-]{1,32})"$'\n'"oti-other=([0-9]{1,6}|unknown)"$'\n'"oti-end\$"
        if [[ "$oti_ans" =~ $oti_re ]]; then
          oti_g=${BASH_REMATCH[1]} oti_go=${BASH_REMATCH[2]}
        else
          oti_hop=failed
        fi
      else
        oti_hop=failed
      fi ;;
  esac
  oti_h="" oti_ans=""
  {
    cat "$INV_DIR/fleet"
    echo "instance=guerrilla result=$oti_g other_admin_tokens_used_14d=$oti_go"
  } > "$INV_DIR/out"
  LC_ALL=C awk -v ok="$oti_ok" -v key="$oti_key" '
    /^instance=[a-z0-9-]+ result=skipped other_admin_tokens_used_14d=skipped$/ { n++; k++; next }
    $0 ~ ("^instance=([a-z0-9-]+|[?]) result=(" ok "|already-set|unknown|refused:[a-z-]+) other_admin_tokens_used_14d=([0-9]+|unknown)( kept_own=([0-9]+|unknown))?$") {
      n++; r = substr($2, 8); o = substr($3, 29)
      if (r == ok) a++; else if (r == "already-set") s++; else if (r == "unknown") u++; else f++
      if (o == "unknown") ou++; else os += o
    }
    END { printf "instances=%d %s=%d already=%d unknown=%d refused=%d other_admin_used=%d other_admin_unknown=%d skipped=%d\n", n, key, a, s, u, f, os, ou, k }' \
    "$INV_DIR/out" >> "$INV_DIR/out.sum"
  INV_VERDICT=""
  case "$oti_g" in
    "$oti_ok"|already-set) ;;
    *) if [ "$OTI_MODE" = plan ] && [ "$oti_hop" = ok ]; then
         [ "$oti_rc" != 0 ] || oti_rc=$CP_OPS_DECLINED
       else
         { [ "$oti_rc" != 0 ] && [ "$oti_rc" != "$CP_OPS_DECLINED" ]; } || oti_rc=1
       fi ;;
  esac
  if [ "$oti_rc" = "$CP_OPS_DECLINED" ]; then
    # Every line a counted row, and the summary's own words, or it is a failure.
    INV_VERDICT=$(LC_ALL=C awk -v rows="$(wc -l < "$INV_DIR/out" | tr -d ' ')" -v key="$oti_key" '
      $0 ~ ("^instances=[0-9]+ " key "=[0-9]+ already=[0-9]+ unknown=[0-9]+ refused=[0-9]+ ") {
        split($0, f, /[ =]/)
        if (f[2] == rows && f[8] + f[10] > 0)
          printf "PLAN: refused to write: %d rows unknown, %d refused (of %d); would-add %d, already-set %d\n", f[8], f[10], f[2], f[4], f[6]
      }' "$INV_DIR/out.sum")
    [ "$OTI_MODE" = plan ] && [ -n "$INV_VERDICT" ] || { INV_VERDICT=""; oti_rc=1; }
  fi
  cat "$INV_DIR/out.sum" >> "$INV_DIR/out"; rm -f "$INV_DIR/out.sum"
  inv_report "$INV_DIR" "$oti_rc" strict
}
case "$OP" in
  box-probe)
    # Fixed read-only diagnostics: disk, memory, docker state, units.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    $SSH "root@${CP_HOST}" "
      KEY=/root/.ssh/barkpark_indx
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} '
        echo == df ==; df -h / /var 2>/dev/null | tail -3
        echo == mem ==; free -m | head -2
        echo == docker ps ==; docker ps -a --format \"{{.Names}} {{.Status}} {{.Image}}\" | head -10
        echo == docker disk ==; docker system df 2>/dev/null | head -6
        echo == units ==; systemctl is-active barkpark-agent barkpark-builder barkpark-runtime caddy
        echo == last docker events ==; journalctl -u docker -n 12 --no-pager | tail -12
      '
    "
    ;;
  fleet-bundle-import-inventory)
    # gh-36474: on which live Cloud-managed instances is allow_bundle_import
    # true, and how many POST /api/workspaces/:workspace_slug/import calls did
    # each serve in the last 14 days? (guerrilla is not Cloud-managed: its
    # answer is guerrilla-operator-inventory sections 1 and 4.) STRICTLY
    # READ-ONLY and takes NO input — not even BOX_IP: the box list is the
    # control plane's own registry (every barkparks row with a host), read
    # with an rpc in the running release, and each box is reached the way
    # box-probe reaches one (CP -> box over the CP's barkpark_indx key). The
    # CP body is a FILE streamed over stdin, run by `bash -c "$(cat)"` — what
    # it reads on each box, and why each read is safe, is in its header.
    #
    # It prints one fixed-shape line per live instance, never skipping one —
    #   instance=<id> allow_bundle_import=<true|false|unknown> import_calls_14d=<N|unknown> journal_oldest=<YYYY-MM-DD|unknown> …
    # The row ends with host_turns_app_tokens_14d and host_turns_14d.
    # The CP body lists every field. After each row,
    #   box=<id8> version=<A.B.C[.D]|unknown>
    # the version the box's running unit reports on its own /v1/version. The
    # summary starts with `instances=<N> true=<N> unknown=<N> …`; then this
    # arm adds fbi_versions' min_version= line, and with the optional input
    # MIN_VERSION (A.B.C or A.B.C.D, checked here before any ssh; it never
    # leaves the runner) its at_or_above= line. No IP, hostname, env value,
    # token or path. Its stdout and stderr then go through the SAME per-line
    # secret guard as guerrilla-operator-inventory (inv_report above).
    #
    # TIME CAP: each box ssh runs under `timeout` on the CP and the fan-out
    # has a budget there; this whole hop is capped here as well.
    MIN_VERSION="${MIN_VERSION:-}"
    [ -z "$MIN_VERSION" ] || [[ "$MIN_VERSION" =~ ^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(\.[0-9]{1,6})?$ ]] \
      || { echo "min_version must be A.B.C or A.B.C.D (digits only)"; exit 1; }
    INV_DIR="$(mktemp -d)"
    trap 'rm -rf "$INV_DIR"' EXIT
    inv_rc=0
    # shellcheck disable=SC2016,SC2086 # $(cat) expands on the CP; $SSH splits into its argv, as in every arm
    timeout -k 30 1800 $SSH "root@${CP_HOST}" 'bash -c "$(cat)" fleet-bundle-import-inventory' \
      < scripts/cp-ops-fleet-bundle-import.remote.sh > "$INV_DIR/out" 2> "$INV_DIR/err" || inv_rc=$?
    fbi_versions "$INV_DIR/out" > "$INV_DIR/ver" \
      || { echo "fleet-bundle-import-inventory: VERSION-SUMMARY-FAILED" > "$INV_DIR/ver"; [ "$inv_rc" != 0 ] || inv_rc=1; }
    cat "$INV_DIR/ver" >> "$INV_DIR/out"; rm -f "$INV_DIR/ver"
    inv_report "$INV_DIR" "$inv_rc"
    ;;
  fleet-operator-route-usage)
    # gh-36502: on the two Cloud-managed boxes whose non-Cloud admin tokens
    # were used in the last 14 days (fleet-list-cloud-admin-token's
    # other_admin_tokens_used_14d), how many operator-route requests did each
    # such token make in 14 days, and is each box single- or multi-tenant?
    # STRICTLY READ-ONLY and takes NO input: the two registry ids are FIXED in
    # the CP body, which reaches each box as the fleet arms do (an rpc gives
    # the host, the CP's barkpark_indx key, Cloud's token hash as stdin line
    # 1). What it reads on each box, and why a per-token count is `unknown`
    # unless the journal can attribute every request, is in the header of
    # scripts/cp-ops-fleet-route-usage.remote.sh. It prints, per box:
    #   instance=<id> workspaces=<N> owner_users=<N> operator_route_requests_14d_box=<N|unknown> tokens=<N|unknown> journal_oldest=<date|unknown>
    #   token=t<k> operator_requests_14d=<N|unknown>        (one per token)
    # then a summary. Counts and fixed words only: no token id, label, hash,
    # host or path. Stdout and stderr go through the per-line secret guard,
    # stderr in its strict form (a uuid or 64-hex line is withheld too).
    # TIME CAP: each box ssh runs under `timeout` on the CP; this hop as well.
    INV_DIR="$(mktemp -d)"
    trap 'rm -rf "$INV_DIR"' EXIT
    inv_rc=0
    # shellcheck disable=SC2016,SC2086 # $(cat) expands on the CP; $SSH splits into its argv, as in every arm
    timeout -k 30 900 $SSH "root@${CP_HOST}" 'bash -c "$(cat)" fleet-operator-route-usage' \
      < scripts/cp-ops-fleet-route-usage.remote.sh > "$INV_DIR/out" 2> "$INV_DIR/err" || inv_rc=$?
    inv_report "$INV_DIR" "$inv_rc" strict
    ;;
  cloud-autoupdate-audit)
    # Who paused or unpaused autoupdate on a Cloud box, and when? STRICTLY
    # READ-ONLY. `bp cloud status` looks the same for a rollout's own pause
    # and a person's; the control plane's audit trail tells them apart. The CP
    # body (scripts/cp-ops-cloud-autoupdate-audit.remote.sh, streamed over
    # stdin and run by `bash -c "$(cat)"`) reads it with one rpc in the running
    # release, inside a read-only transaction with Ecto statement logging off;
    # its header has the query and every shape.
    #
    # INPUT: BOX, optional: a lowercase UUID (a registry id) or a slug of
    # [a-z0-9-], checked HERE before any ssh and again on the CP. Empty: every
    # registry box. It reaches the CP only as the word `box=<BOX>`.
    #
    # OUTPUT, per box the newest 5 `barkpark.autoupdate_*` rows:
    #   box=<id8> slug=<slug> action=<paused|changed|…> actor=<none|system|user:<id8>|unknown> reason=<word|none|other> at=<UTC>
    # or, for a box with none, `box=<id8> slug=<slug> rows=0` (not an error);
    # then `boxes=<N> rows=<N>`. On any failure ONE line
    # `cloud-autoupdate-audit: <WORD>` and exit 1 (AUDIT-UNREADABLE when the
    # table cannot be read). The FIXED-LINE FILTER below holds every stdout
    # line to those shapes and withholds any other line by number; then the
    # per-line secret guard in strict-all mode (no full uuid on stdout either).
    # No email, token, hash or free text can reach the log.
    BOX="${BOX:-}"
    if [ -n "$BOX" ] && ! [[ "$BOX" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
       && ! [[ "$BOX" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
      echo "box must be a lowercase UUID or a slug of [a-z0-9-]"; exit 1
    fi
    INV_DIR="$(mktemp -d)"
    trap 'rm -rf "$INV_DIR"' EXIT
    inv_rc=0
    # shellcheck disable=SC2016,SC2086 # $(cat) expands on the CP; $SSH splits into its argv, as in every arm
    timeout -k 30 300 $SSH "root@${CP_HOST}" 'bash -c "$(cat)" cloud-autoupdate-audit box='"$BOX" \
      < scripts/cp-ops-cloud-autoupdate-audit.remote.sh > "$INV_DIR/raw" 2> "$INV_DIR/err" || inv_rc=$?
    # Bash regexes, not awk: mawk and BSD awk differ on {m,n}.
    cpa_b='^box=[a-z0-9?-]{1,8} slug=([a-z0-9-]{1,30}~?|[?])'
    cpa_row="$cpa_b"' action=[a-z][a-z0-9_]{0,31} actor=(none|system|user:[0-9a-f]{8}|unknown) reason=[a-z][a-z0-9_]{0,31} at=([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z|unknown)$'
    cpa_empty="$cpa_b"' rows=0$'
    cpa_sum='^boxes=[0-9]{1,6} rows=[0-9]{1,7}$'
    cpa_fail='^cloud-autoupdate-audit: [A-Z][A-Z-]{1,40}$'
    cpa_n=0 cpa_w=0
    while IFS= read -r cpa_l || [ -n "$cpa_l" ]; do
      cpa_n=$((cpa_n + 1))
      if [[ "$cpa_l" =~ $cpa_row || "$cpa_l" =~ $cpa_empty || "$cpa_l" =~ $cpa_sum || "$cpa_l" =~ $cpa_fail ]]; then
        printf '%s\n' "$cpa_l"
      else
        cpa_w=$((cpa_w + 1))
        echo "cloud-autoupdate-audit: line $cpa_n withheld (not a fixed line)"
      fi
    done < "$INV_DIR/raw" > "$INV_DIR/out" 2>/dev/null
    cpa_l=""
    [ "$cpa_w" = 0 ] || [ "$inv_rc" != 0 ] || inv_rc=1
    rm -f "$INV_DIR/raw"
    inv_report "$INV_DIR" "$inv_rc" all
    ;;
  box-prune)
    # Reclaim disk on a site box: every deploy builds a fresh image
    # and (until jpf-runtime-image-pruning lands in the runtime)
    # nothing removes the superseded ones — the jarl box hit 100%
    # of 38G this way and took the instance down. Removes exited
    # site containers, then dangling/unreferenced images and build
    # cache. The RUNNING deployment and its image are never touched
    # (prune only removes what nothing references). df before/after.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    $SSH "root@${CP_HOST}" "
      KEY=/root/.ssh/barkpark_indx
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} '
        set -euo pipefail
        echo == df before ==; df -h / | tail -1
        echo == removing exited site containers ==
        docker ps -a --filter status=exited --filter \"name=site-\" -q | xargs -r docker rm
        echo == pruning images ==
        docker image prune -af 2>/dev/null | tail -1
        echo == pruning build cache ==
        docker builder prune -af 2>/dev/null | tail -1
        echo == vacuuming journal ==
        journalctl --vacuum-size=200M 2>&1 | tail -1
        echo == df after ==; df -h / | tail -1
      '
    "
    ;;
  box-unit-repair)
    # The disk-full incident left the jarl instance dead AFTER the
    # space came back: nothing on the operator belt could even LOOK
    # at the instance units on a box, let alone restart one. With no
    # unit given: list the barkpark/postgres/caddy units, who owns
    # port 4000, and the recent slot journal. With a unit: journal
    # tail, restart, verify. The allowlist is the security boundary.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    if [ -n "$UNIT" ]; then
      [[ "$UNIT" =~ ^(barkpark-slot@[a-z]|barkpark-agent|barkpark-runtime|barkpark-builder|barkpark|postgresql(@[0-9a-z-]+)?|caddy)$ ]] \
        || { echo "unit not in allowlist"; exit 1; }
    fi
    $SSH "root@${CP_HOST}" "
      KEY=/root/.ssh/barkpark_indx
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} '
        set -uo pipefail
        if [ -z \"${UNIT}\" ]; then
          echo == units ==
          systemctl list-units --all --no-pager --plain \"barkpark*\" \"postgresql*\" caddy.service 2>/dev/null | head -14
          echo == port 4000 ==
          ss -ltnp 2>/dev/null | grep :4000 || echo nothing-listens-on-4000
          echo == recent slot journal ==
          journalctl -u \"barkpark*\" -n 40 --no-pager 2>/dev/null | tail -40
        else
          echo == journal before ==
          journalctl -u \"${UNIT}\" -n 30 --no-pager 2>/dev/null | tail -30
          echo == restarting ${UNIT} ==
          systemctl restart \"${UNIT}\" && sleep 4
          systemctl is-active \"${UNIT}\"
          echo == journal after ==
          journalctl -u \"${UNIT}\" -n 10 --no-pager 2>/dev/null | tail -10
        fi
      '
    "
    ;;
  box-migrate)
    # The dooodo incident (task-8c4105022de20560): the legacy
    # single-box self-update engine (scripts/deploy-rebuild.sh)
    # rebuilds and restarts but never runs ecto.migrate, so a relay
    # update that ships a migration leaves a legacy mix box
    # crashlooping on missing columns — and nothing on the operator
    # belt could apply migrations remotely. This arm stops the
    # (crashlooping) barkpark.service, applies pending Ecto
    # migrations via the box's own api/start.sh env wrapper (ASDF +
    # .env + MIX_ENV=prod — the same `bash start.sh mix ecto.migrate`
    # the Makefile db-migrate target runs), restarts the service, and
    # reports the post-migrate boot state: is-active, the Golden-Rule
    # health curl, a journal tail, and a kernel-log OOM check.
    # Security boundary: box_ip is regex-validated below and the
    # remote script is this FIXED text — no other input reaches the
    # box, no free-form shell. Legacy mix-run boxes only; a slot box
    # (.slots marker) is refused untouched — deploy/instance-deploy.sh
    # owns migrations there (its exit-13 revert path).
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    $SSH "root@${CP_HOST}" "
      KEY=/root/.ssh/barkpark_indx
      [ -f \"\$KEY\" ] || { echo 'warm-pool key missing on CP'; exit 1; }
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} '
        set -uo pipefail
        cd /opt/barkpark/api || { echo no-checkout-at-/opt/barkpark; exit 1; }
        [ -d ../.slots ] && { echo slot-box-refused — use deploy/instance-deploy.sh; exit 1; }
        echo == stopping barkpark ==
        systemctl stop barkpark 2>/dev/null || true
        echo == migrating ==
        MIG=0
        timeout 600 bash start.sh mix ecto.migrate || MIG=\$?
        echo == starting barkpark ==
        systemctl start barkpark 2>/dev/null || true
        sleep 20
        echo == unit state ==
        systemctl is-active barkpark || true
        echo == health ==
        curl -fsS -m 10 -o /dev/null http://localhost:4000/api/schemas && echo HEALTH-OK || echo HEALTH-FAIL
        echo == journal tail ==
        # UNIT SET, DERIVED (not copied) from deploy/instance-deploy.sh
        # by grepping every systemd unit it installs / enables / starts:
        #   barkpark-slot@.service       install :1171, enable :580,:1480
        #                                -> barkpark-slot@blue|green (:478,:1157)
        #   barkpark-site@.service       install :1178, start  :1173
        #                                -> barkpark-site@<slug>__<slot>
        #   barkpark-agent.service       install :1503, enable :1509
        #   barkpark-mcp.service         install :1554, enable :1558
        #   barkpark-connectors.service  install :1689, enable :1691
        #   barkpark.service             NOT created here -- instance-deploy.sh
        #                                DISABLES it (:1482); it is written by
        #                                repo-root deploy.sh:312 / enabled :330, (lineref-ok: moved verbatim)
        #                                i.e. the legacy mix box this op targets.
        #   (no .timer is installed by instance-deploy.sh: 0 matches for 'timer')
        # Every name is barkpark-prefixed and the SET GROWS (site@, mcp and
        # connectors were all added after slot@), so the derived query is the
        # PREDICATE barkpark* -- a hand-kept list goes stale on the next unit.
        # WHY NOT -u barkpark ALONE, even though :152 refuses a .slots box:
        # that guard is a [ -d ../.slots ] test, which reads FALSE on a slot box
        # whose marker is missing (provisioning died before instance-deploy.sh
        # :1179 mkdir, or the dir was removed) -- exactly the broken box whose
        # tail must not come back silent. barkpark* costs nothing on a legacy
        # box, where barkpark is the only match.
        # WHY :405 DIFFERS AND STAYS -u 'barkpark-slot@*': guerrilla-logs-grep
        # greps a KNOWN slot host for a request id, so slot-only is deliberate
        # noise control there, not an oversight. :153 in this same file already
        # uses the barkpark* form this line now matches.
        journalctl -u \"barkpark*\" -n 25 --no-pager 2>/dev/null | tail -25
        echo == kernel oom check ==
        journalctl -k -n 200 --no-pager 2>/dev/null | grep -iE \"out of memory|oom-kill\" | tail -5 || echo no-oom-in-recent-kernel-log
        [ \"\$MIG\" -eq 0 ] || { echo \"MIGRATE-FAILED exit \$MIG\"; exit 1; }
        echo box-migrate complete
      '
    "
    ;;
  caddy-repair)
    # Restore the instance vhosts the site runtime's Caddyfile switch
    # clobbered (gap: the runtime rebuilds the file from its own state
    # and drops blocks it does not own). Appends the two known-shape
    # blocks when missing, validates, reloads. Prints the file head.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    $SSH "root@${CP_HOST}" "
      set -euo pipefail
      KEY=/root/.ssh/barkpark_indx
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} '
        set -euo pipefail
        CF=/etc/caddy/Caddyfile
        cp -a \"\$CF\" \"\$CF.pre-repair.\$(date +%s)\"
        add() {
          local host=\"\$1\" ondemand=\"\$2\"
          grep -q \"^\$host {\" \"\$CF\" && { echo \"vhost \$host present\"; return; }
          {
            echo \"\"
            echo \"# Restored by cp-ops caddy-repair — instance vhost \$host.\"
            echo \"\$host {\"
            [ \"\$ondemand\" = yes ] && printf \"\\ttls {\\n\\t\\ton_demand\\n\\t}\\n\"
            printf \"\\treverse_proxy 127.0.0.1:4000\\n\"
            echo \"}\"
          } >> \"\$CF\"
          echo \"vhost \$host appended\"
        }
        add jarl.barkpark.cloud no
        add barkpark.jarl.no yes
        caddy validate --config \"\$CF\" >/dev/null
        systemctl reload caddy
        echo == caddy repaired ==
        head -40 \"\$CF\"
      '
    "
    ;;
  box-file-tail)
    # Tail a file on a managed box, restricted to the builder log dir.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    [[ "$FILE_PATH" =~ ^/var/log/barkpark-builder/[A-Za-z0-9._-]+$ ]] \
      || { echo "file_path must be a plain file under /var/log/barkpark-builder/"; exit 1; }
    $SSH "root@${CP_HOST}" "
      set -euo pipefail
      KEY=/root/.ssh/barkpark_indx
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} \
        'ls /var/log/barkpark-builder/ && tail -n 200 ${FILE_PATH} 2>/dev/null || echo FILE-MISSING'
    "
    ;;
  box-logs)
    # Last 100 journal lines for an ALLOWLISTED unit on a managed box.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    case "$UNIT" in
      barkpark-builder|barkpark-runtime|barkpark-agent) ;;
      *) echo "unit not in allowlist"; exit 1 ;;
    esac
    $SSH "root@${CP_HOST}" "
      set -euo pipefail
      KEY=/root/.ssh/barkpark_indx
      [ -f \"\$KEY\" ] || { echo 'warm-pool key missing on CP'; exit 1; }
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} \
        'journalctl -u ${UNIT} -n 100 --no-pager'
    "
    ;;
  site-artifact-fetch)
    # Stage a GitHub tarball as a file:// artifact directory on a
    # managed box — the builder's resolveArtifact is file://-only
    # (https blob storage is a future addition), so this is how a
    # public repo's ref becomes buildable on the box. Prints the
    # exact file:// URL to pass to `bp deploy --artifact-url`.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    [[ "$ARTIFACT_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
      || { echo "artifact_repo must be owner/repo"; exit 1; }
    [[ "$ARTIFACT_REF" =~ ^[A-Za-z0-9_./-]{1,120}$ ]] \
      || { echo "artifact_ref must be a plain ref"; exit 1; }
    $SSH "root@${CP_HOST}" "
      set -euo pipefail
      KEY=/root/.ssh/barkpark_indx
      [ -f \"\$KEY\" ] || { echo 'warm-pool key missing on CP'; exit 1; }
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} '
        set -euo pipefail
        DEST=/var/lib/barkpark-builder/uploads/${ARTIFACT_REPO##*/}
        rm -rf \"\$DEST\" \"\$DEST.tmp\" && mkdir -p \"\$DEST.tmp\"
        curl -fsSL https://github.com/${ARTIFACT_REPO}/archive/${ARTIFACT_REF}.tar.gz \
          | tar -xz -C \"\$DEST.tmp\" --strip-components=1
        mv \"\$DEST.tmp\" \"\$DEST\"
        echo \"artifact staged: file://\$DEST\"
      '
    "
    ;;
  site-runtime-install)
    # Install the site-hosting stack (docker, nixpacks, barkpark-builder,
    # barkpark-runtime) on a managed box that `bp launch` provisioned
    # WITHOUT it — the gap that leaves site deployments queued forever.
    # Hops: runner → CP (DEPLOY_SSH_KEY) → box (the CP's warm-pool key
    # ~/.ssh/barkpark_indx — the same key the provisioner's attach-domain
    # worker uses). Idempotent: every step checks before it installs.
    [[ "$BOX_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] \
      || { echo "box_ip must be an IPv4"; exit 1; }
    # Stream the repo's installer to the CP, which relays it to the box
    # with the warm-pool key and runs it there.
    $SSH "root@${CP_HOST}" "
      set -euo pipefail
      cat > /tmp/site-runtime-install.sh
      KEY=/root/.ssh/barkpark_indx
      [ -f \"\$KEY\" ] || { echo 'warm-pool key missing on CP'; exit 1; }
      scp -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no /tmp/site-runtime-install.sh root@${BOX_IP}:/tmp/
      ssh -i \"\$KEY\" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -o UpdateHostKeys=no root@${BOX_IP} 'bash /tmp/site-runtime-install.sh'
    " < deploy/site-runtime-install.sh
    ;;
  cp-app-logs)
    # The control plane's own app logs — the one surface a fleet-list
    # 500 can actually be diagnosed from (operator SSH is deliberately
    # narrow, so this rides the same CI-held key as every other arm).
    # An OPTIONAL needle (same request-id charset as guerrilla's grep)
    # narrows to one request's stacktrace; omitted, a bounded tail.
    if [ -n "$NEEDLE" ]; then
      [[ "$NEEDLE" =~ ^[A-Za-z0-9_-]{4,64}$ ]] \
        || { echo "needle must be 4-64 chars of [A-Za-z0-9_-]"; exit 1; }
    fi
    $SSH "root@${CP_HOST}" "
      set -uo pipefail
      # No pipe into head: under pipefail a truncating reader SIGPIPEs
      # its producer and the pipeline returns 141 -- a step failure
      # under set -e, and a silently wrong status otherwise, visible
      # only when docker is slow enough to still be writing. head on
      # a regular FILE cannot SIGPIPE anything.
      docker ps -q --filter ancestor=cloud-control_plane:latest >/tmp/cp-ops-cid.txt
      c=\$(head -1 /tmp/cp-ops-cid.txt)
      [ -n \"\$c\" ] || { echo 'no running control_plane container'; exit 1; }
      if [ -n '$NEEDLE' ]; then
        # The 141 trap, and why the old one-liner LIED. Under pipefail
        # head -300 closes the pipe on its 301st line, grep dies of
        # SIGPIPE, the pipeline reports 141 and the || arm printed
        # 'no log match' over 300 lines of matches it had just printed
        # -- the verdict inverted by the size of the match, which is
        # exactly the case an operator is grepping for. grep now drains
        # into a file and owns the verdict; head reads that file.
        docker logs --since 3h \"\$c\" >/tmp/cp-ops-logs.txt 2>&1
        if grep -F '$NEEDLE' -B 2 -A 60 /tmp/cp-ops-logs.txt >/tmp/cp-ops-hits.txt; then
          head -300 /tmp/cp-ops-hits.txt
        else
          echo 'no log match for $NEEDLE in the last 3 hours'
        fi
      else
        docker logs --since 90m \"\$c\" 2>&1 | tail -300
      fi
    "
    ;;
  guerrilla-logs-grep)
    # Request ids / tokens only — the needle is interpolated into a
    # remote grep, so the charset is the whole security boundary.
    [[ "$NEEDLE" =~ ^[A-Za-z0-9_-]{4,64}$ ]] \
      || { echo "needle must be 4-64 chars of [A-Za-z0-9_-]"; exit 1; }
    $SSH "root@${GUERRILLA_HOST}" "
      journalctl -u 'barkpark-slot@*' --since '-3 hours' --no-pager 2>/dev/null \
        | grep -F '$NEEDLE' -A 30 | head -200 \
        || echo 'no journal match for $NEEDLE in the last 3 hours'
    "
    ;;
  tilkobling-prove)
    # Connection check: does DEPLOY_SSH_KEY open an ssh session as root on the
    # control plane and on guerrilla? Prints two lines and nothing else:
    #   cloud=ja|nei
    #   guerrilla=ja|nei
    # `ja` is ssh's own exit 0, which needs the login AND the remote `true` to
    # succeed; no output is read or matched. Everything else is `nei`: a
    # refused key, an unknown host key, no answer, an empty host. ssh's own
    # words are dropped, so the log never says which. Both hosts are always
    # tried; one `nei` makes the job red. READ-ONLY, takes no input.
    # IdentitiesOnly: only /tmp/deploy_key counts, never a key an agent holds.
    reach_rc=0
    for reach in "cloud=${CP_HOST:-}" "guerrilla=${GUERRILLA_HOST:-}"; do
      if [ -n "${reach#*=}" ] \
         && timeout 60 $SSH -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=20 \
              "root@${reach#*=}" true </dev/null >/dev/null 2>&1; then
        echo "${reach%%=*}=ja"
      else
        echo "${reach%%=*}=nei"; reach_rc=1
      fi
    done
    exit "$reach_rc"
    ;;
  guerrilla-db-probe)
    # Pool-sizing evidence (task jpf-bl-guerrilla-db-probe-arm; gates
    # jpf-bl-oban-pool-partition): guerrilla's POOL_SIZE, Postgres
    # max_connections, and backends by state. READ-ONLY and takes NO
    # input — the remote script is a SINGLE-QUOTED literal, so not
    # even a runner-side variable expands into it (stricter than the
    # guerrilla-logs-grep arm above, which must interpolate NEEDLE).
    #
    # WHY max_connections HEADROOM IS THE NUMBER: a blue/green flip
    # (deploy/instance-deploy.sh) boots the TARGET slot while the
    # ACTIVE one still serves, so at flip time guerrilla holds
    # 2 x (pool_size + 1) backends, not pool_size + 1. A POOL_SIZE
    # raise must fit twice under max_connections (minus superuser
    # and other-client reservations) or the flip itself fails to
    # connect — measure before any raise.
    #
    # .env HOLDS SECRETS: only lines whose key is exactly POOL_SIZE
    # are printed, never the file. api/start.sh sources .env with
    # set -a, so the LAST POOL_SIZE= line wins; absent, runtime.exs
    # defaults to 10. The running slot's own environ is read too —
    # .env may have changed since boot — again filtered to POOL_SIZE.
    #
    # SIGPIPE: no pipe here ends in a truncating reader (no head, no
    # grep -q); grep reads its whole input, so no producer can die
    # of 141 under pipefail.
    # shellcheck disable=SC2016 # the single quotes ARE the boundary: nothing expands runner-side
    $SSH "root@${GUERRILLA_HOST}" '
      set -uo pipefail
      rc=0
      echo "== POOL_SIZE in /opt/barkpark/.env (last line wins; none = runtime.exs default 10) =="
      grep -nE "^[[:space:]]*(export[[:space:]]+)?POOL_SIZE=" /opt/barkpark/.env \
        || echo "no POOL_SIZE line in /opt/barkpark/.env"
      echo "== POOL_SIZE in each running slot environ =="
      for s in blue green; do
        st=$(systemctl is-active "barkpark-slot@$s" 2>/dev/null)
        pid=$(systemctl show -p MainPID --value "barkpark-slot@$s" 2>/dev/null)
        if [ "$st" = active ] && [ -r "/proc/$pid/environ" ]; then
          v=$(tr "\0" "\n" < "/proc/$pid/environ" | grep -E "^POOL_SIZE=") || v="POOL_SIZE unset (runtime.exs default 10)"
          echo "slot $s active pid $pid: $v"
        else
          echo "slot $s: ${st:-unknown}"
        fi
      done
      cd /tmp
      echo "== show max_connections =="
      sudo -u postgres psql -X -v ON_ERROR_STOP=1 -Atc "show max_connections" || rc=1
      echo "== pg_stat_activity by state (empty state = background process) =="
      sudo -u postgres psql -X -v ON_ERROR_STOP=1 -Atc \
        "select state, count(*) from pg_stat_activity group by state order by state" || rc=1
      [ "$rc" -eq 0 ] || { echo "PSQL-FAILED"; exit 1; }
      echo guerrilla-db-probe complete
    '
    ;;
  guerrilla-operator-inventory)
    # Operator-surface inventory (gh-36444): who calls the 37
    # :require_platform_operator routes, which admin-tier tokens exist,
    # whether the agent health token IS Cloud's held admin token, and
    # whether allow_bundle_import is on. STRICTLY READ-ONLY and takes
    # NO input: the remote body is a FILE in this repo streamed over
    # stdin (it is too long and too quote-heavy for an argv literal,
    # and as a file it is linted and selftested — scripts/cp-ops.test.sh
    # clause D), run by `bash -c "$(cat)"` so nothing lands on disk
    # remotely. Exactly what it prints and why each read is safe is in
    # that file's header.
    #
    # SECRET GUARD, PER LINE. The remote stdout and stderr are CAPTURED to
    # two separate files and each LINE is classified on its own. A line is
    # withheld when it holds a control character (anything but the line feed:
    # a NUL, CR, ESC, tab — the remote body prints none, so one means the line
    # is not what this guard was written for), or when, with control
    # characters stripped and UUIDs (the token ids this arm exists to print)
    # masked, it matches a Barkpark token prefix (bpk_ bpapp_ bppat_ bplt_
    # bpts_ bpshare_ bp_admin_) with a body, a 32+ run of base64url/hex, or a
    # 40+ run of standard base64. A clean line prints verbatim; a withheld
    # line prints as ONE marker built only from counts and fixed words —
    #   SECRET-GUARD: line N withheld (section S; len L; ctrl C; reasons: R)
    # S is the digit of the last clean `== <digit>.` header above it (`pre`
    # before the first), or `stderr` for a stderr line; R is a comma list of
    # ctrl, b64url32, b64std40, tokenprefix. Nothing of a withheld line's own
    # text is read into the marker, not even a header digit. stdout prints
    # first, then stderr under its own heading; any withheld line fails the
    # job after a summary line, so a red run means "look".
    #
    # FAIL-CLOSED, ALSO ON THE SCANNER. Every scan runs on a copy with the
    # control characters stripped, as `LC_ALL=C grep -a` (text, bytewise —
    # never "binary file matches" with exit 0), on a FILE into a FILE, never
    # -q on a pipe: nothing can SIGPIPE, grep's own exit status is the one
    # read. Both streams are scanned before anything prints, and a grep exit
    # >= 2 (it could not scan) withholds EVERYTHING, both streams.
    # inv_scan / inv_print are defined above the case: the
    # fleet-bundle-import-inventory arm prints through the same guard.
    INV_DIR="$(mktemp -d)"
    trap 'rm -rf "$INV_DIR"' EXIT
    inv_rc=0
    # shellcheck disable=SC2016 # $(cat) must expand on guerrilla, not here
    $SSH "root@${GUERRILLA_HOST}" 'bash -c "$(cat)" guerrilla-operator-inventory' \
      < scripts/cp-ops-operator-inventory.remote.sh > "$INV_DIR/out" 2> "$INV_DIR/err" || inv_rc=$?
    inv_g=0
    inv_scan "$INV_DIR/out" || inv_g=$?
    inv_scan "$INV_DIR/err" || { inv_ge=$?; [ "$inv_ge" -le "$inv_g" ] || inv_g=$inv_ge; }
    if [ "$inv_g" -ge 2 ]; then
      echo "SECRET-GUARD: output withheld — the scan itself failed (grep exit $inv_g); nothing printed, stdout or stderr"
      exit 1
    fi
    inv_print "$INV_DIR/out" section
    read -r inv_n_out inv_w_out < "$INV_DIR/out.count"
    if [ -s "$INV_DIR/err" ]; then
      echo "== stderr (ssh and the remote body; line numbers count from 1 again) =="
      inv_print "$INV_DIR/err" stderr
    else
      echo "0 0" > "$INV_DIR/err.count"
    fi
    read -r inv_n_err inv_w_err < "$INV_DIR/err.count"
    if [ $((inv_w_out + inv_w_err)) -gt 0 ]; then
      echo "SECRET-GUARD: $((inv_w_out + inv_w_err)) line(s) withheld (stdout $inv_w_out of $inv_n_out, stderr $inv_w_err of $inv_n_err); remote exit $inv_rc"
      exit 1
    fi
    exit "$inv_rc"
    ;;
  guerrilla-agent-health-token)
    # gh-36474. Replace guerrilla's dead agent health token with a
    # HEALTH-ONLY one, minted by the box's own normal path
    # (`api/start.sh agent-health-token`, Barkpark.Auth.InstanceHealthToken —
    # the same command the provisioner's agentInstallStep runs), then restart
    # barkpark-agent so it loads the file. Before this, the file held a
    # REVOKED admin bearer and GET /v1/instance/site-deploy drew a 401 every
    # beat (10,951 in the journal's window, run 48570824692).
    #
    # MUTATES exactly three things: one new api_tokens row (kind
    # instance_health, permission instance:health, no owner), the file
    # /etc/barkpark/agent.health.token (0600, temp file renamed into place),
    # and earlier instance_health rows revoked AFTER the file is in place. No
    # admin token is read, minted or revoked. Takes NO input: the remote
    # body is a SINGLE-QUOTED literal, so nothing expands into it runner-side.
    #
    # NO SECRET IS EVER PRINTED. The token is generated, hashed and written
    # on the box by the app; it is never on a command line, in an env var or
    # on stdout. The mint's own output is captured and only lines of a FIXED
    # SHAPE are echoed (the row id, the revoked count); anything else prints
    # as a count of withheld lines. Two more lines name what happened in the
    # arm's OWN words, never the mint's: `build_root=slot|default` (slot when
    # api/start.sh said it loaded the active slot's env, so mix used the warm
    # build the slot serves from) and `class=<word>`, one word for the
    # withheld lines, picked by fixed prefixes (slot-not-at-head,
    # slot-env-unreadable, deps-unchecked, runtime-env, db, boot-failed,
    # write-failed, invalid-row, other, compiled; the first in that order
    # wins; none when nothing but the known success lines was held). The mint
    # runs under nice -n 19, as the revoke arm's one-shot does: a compiling
    # boot took the 2-core box from load 1.9 to 6.3 (docs/ops/PROD_OPS.md).
    # REFUSES, changing nothing, when the
    # checkout predates the arm in api/start.sh (self-update guerrilla
    # first). Verify afterwards with guerrilla-operator-inventory:
    # agent_health_token_scope=instance_health, and the 401 count stops
    # growing.
    # shellcheck disable=SC2016 # the single quotes ARE the boundary: nothing expands runner-side
    $SSH "root@${GUERRILLA_HOST}" '
      set -uo pipefail
      S=/opt/barkpark/api/start.sh
      F=/etc/barkpark/agent.health.token
      # As the provisioner (warmpool.go agentInstallStep): the mint opens its
      # temp file before it chmods it 0600, and a reader that opens it in that
      # gap under root default umask (0644) keeps a descriptor to the token.
      umask 077
      if ! grep -Eq "^  agent-health-token\)$" "$S"; then
        echo "REFUSED: $S has no agent-health-token arm (the checkout predates gh-36474); self-update guerrilla first. Nothing changed."
        exit 1
      fi
      rc=0
      out=$(nice -n 19 "$S" agent-health-token --file "$F" 2>&1) || rc=$?
      shown=0; held=0; br=default; cls=""; rank=99
      klass() { if [ "$2" -lt "$rank" ]; then cls=$1; rank=$2; fi; }
      while IFS= read -r l; do
        if [[ "$l" =~ ^Agent\ health\ token\ id:\ [0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
          || [[ "$l" =~ ^Earlier\ agent\ health\ tokens\ revoked:\ [0-9]+\.$ ]]; then
          echo "$l"; shown=$((shown + 1))
        elif [[ "$l" =~ ^start\.sh:\ build\ root\ from\ the\ (green|blue)\ slot$ ]]; then
          br=slot
        elif [ -n "$l" ]; then
          held=$((held + 1))
          case "$l" in
            "REFUSED: slot build is not at HEAD"*) klass slot-not-at-head 1 ;;
            "REFUSED: the active slot"*) klass slot-env-unreadable 2 ;;
            "Unchecked dependencies for environment "*|"** (Mix) Can"?"t continue due to errors on dependencies"*) klass deps-unchecked 3 ;;
            "** (RuntimeError) required settings are missing"*|"** (RuntimeError) environment variable "*) klass runtime-env 4 ;;
            "** (DBConnection.ConnectionError)"*|"** (Postgrex.Error)"*|"agent-health-token: mint failed: database error"*) klass db 5 ;;
            "** (Mix) Could not start application"*|"** (MatchError) no match of right hand side value: {:error,"*) klass boot-failed 6 ;;
            "agent-health-token: could not write "*) klass write-failed 7 ;;
            "agent-health-token: mint failed: invalid row ("*) klass invalid-row 8 ;;
            "Token written to $F (mode 0600)."|"Restart barkpark-agent to load it.") ;;
            "Compiling "*|"Generated barkpark app") klass compiled 10 ;;
            *) klass other 9 ;;
          esac
        fi
      done <<< "$out"
      unset out l
      echo "mint: exit $rc; $shown line(s) shown, $held other line(s) withheld"
      echo "build_root=$br"
      echo "class=${cls:-none}"
      [ "$rc" -eq 0 ] && [ "$shown" -eq 2 ] || { echo "MINT-FAILED: barkpark-agent not restarted"; exit 1; }
      [ -s "$F" ] && [ "$(stat -c %a "$F")" = 600 ] || { echo "FILE-CHECK-FAILED: $F missing, empty or not 0600"; exit 1; }
      echo "file: $F present, mode 600"
      systemctl restart barkpark-agent || { echo "RESTART-FAILED: barkpark-agent"; exit 1; }
      sleep 5
      echo "barkpark-agent: $(systemctl is-active barkpark-agent 2>/dev/null)"
      n=$(journalctl -u barkpark-agent --since "-1 min" --no-pager -o cat 2>/dev/null | grep -c "^barkpark-agent: health token \(read from\|from --health-token\)") || n=0
      echo "agent startup lines naming a health token source in the last minute: $n"
      echo guerrilla-agent-health-token complete
    '
    ;;
  cloud-admin-token-match)
    # gh-36474: is the token Cloud HOLDS for guerrilla the api_tokens row
    # labelled `barkpark cloud admin`? Cloud stores no token id, only the
    # Vault-encrypted token, and a label is tenant-writable; only the token's
    # hash ties the two. STRICTLY READ-ONLY, takes NO input (no dispatch input
    # is read), and prints EXACTLY ONE line:
    #   cloud_holds_labelled_admin_row=yes|no
    # or, on any failure, `refused=<word>` (a fixed word chosen HERE) and exit 1.
    # No remote byte is ever printed: each hop's stdout is matched EXACTLY
    # against fixed strings and the runner prints its own constant. Both hops'
    # stderr goes to /dev/null, nothing goes to $GITHUB_STEP_SUMMARY, and the
    # arm writes no file, here or remotely.
    #
    #   runner --ssh--> CP: in the running Cloud container, an rpc loads the
    #     guerrilla row (Registry.get_barkpark_by_public_host, the hostname-claim
    #     arbiter first) and decrypts its token through
    #     Registry.reveal_admin_token/1 (the same withholding rule every
    #     instance call obeys). The BEAM emits only the sha256, lowercase hex,
    #     exactly as ApiToken.hash_token/1 computes it. The token never leaves
    #     the BEAM. The hash comes back over ssh stdout into a VARIABLE.
    #   runner --ssh--> guerrilla: the hash goes as the ONLY line of ssh STDIN
    #     (printf is a builtin: never in argv, ps, a file or a log). The remote
    #     body reads it into an unexported shell variable, checks the shape
    #     ^[0-9a-f]{64}$ AGAIN, and asks one fixed read-only SQL whose answer is
    #     a boolean, so the row id never leaves the database.
    #
    # Both remote bodies are SINGLE-QUOTED literals: nothing expands here.
    # Inside them, a ' cannot occur, so the rpc's Elixir strings are ~s()
    # sigils and the SQL literals are Postgres dollar-quotes ($l$...$l$).
    # set +x first, here and in both bodies: no trace (bash -x, SHELLOPTS)
    # can print the hash. The arm reads no DEBUG/VERBOSE variable of any kind.
    # psql's session also turns statement logging off (PGOPTIONS), so the
    # hash in the SQL text cannot reach the Postgres log.
    { set +x; } 2>/dev/null
    tm_refuse() { echo "refused=$1"; exit 1; }
    tm_cp="" tm_cprc=0 tm_g="" tm_grc=0
    # shellcheck disable=SC2016 # the single quotes ARE the boundary: nothing expands runner-side
    tm_cp=$($SSH "root@${CP_HOST}" '
      # cloud-admin-token-match: control-plane hop
      set +x
      set -uo pipefail
      c=$(docker ps -q --filter ancestor=cloud-control_plane:latest 2>/dev/null) || c=""
      c=${c%%[!0-9a-f]*}
      [ -n "$c" ] || { echo NO-CONTAINER; exit 1; }
      out=$(docker exec "$c" bin/barkpark_cloud rpc "
        bp = BarkparkCloud.Registry.get_barkpark_by_public_host(~s(guerrilla.barkpark.cloud))
        answer =
          case bp && BarkparkCloud.Registry.reveal_admin_token(bp) do
            nil -> ~s(NO-BARKPARK-ROW)
            {:ok, t} when is_binary(t) and t != ~s() -> Base.encode16(:crypto.hash(:sha256, t), case: :lower)
            {:ok, _} -> ~s(NO-ADMIN-TOKEN)
            _ -> ~s(TOKEN-WITHHELD)
          end
        IO.puts(answer)
        :ok
      " 2>/dev/null) || { out=""; echo RPC-FAILED; exit 1; }
      case "$out" in
        NO-BARKPARK-ROW|NO-ADMIN-TOKEN|TOKEN-WITHHELD) echo "$out"; exit 1 ;;
      esac
      if [[ "$out" =~ ^[0-9a-f]{64}$ ]]; then printf "%s\n" "$out"; out=""; exit 0; fi
      out=""; echo RPC-MALFORMED; exit 1
    ' < /dev/null 2>/dev/null) || tm_cprc=$?
    case "$tm_cp" in
      NO-CONTAINER) tm_refuse cp-no-container ;;
      RPC-FAILED) tm_refuse cp-rpc-failed ;;
      RPC-MALFORMED) tm_refuse cp-rpc-malformed ;;
      NO-BARKPARK-ROW) tm_refuse cloud-no-guerrilla-row ;;
      NO-ADMIN-TOKEN) tm_refuse cloud-no-admin-token ;;
      TOKEN-WITHHELD) tm_refuse cloud-token-withheld ;;
      "") tm_refuse cp-hop-failed ;;
    esac
    if ! [[ "$tm_cp" =~ ^[0-9a-f]{64}$ ]]; then tm_cp=""; tm_refuse hash-malformed; fi
    if [ "$tm_cprc" != 0 ]; then tm_cp=""; tm_refuse cp-hop-failed; fi
    # shellcheck disable=SC2016 # the single quotes ARE the boundary: nothing expands runner-side
    tm_g=$(printf '%s\n' "$tm_cp" | $SSH "root@${GUERRILLA_HOST}" '
      # cloud-admin-token-match: guerrilla hop
      set +x
      set -uo pipefail
      H=""
      IFS= read -r H || H=""
      [[ "$H" =~ ^[0-9a-f]{64}$ ]] || { H=""; echo HASH-MALFORMED; exit 1; }
      cd / 2>/dev/null
      R="${CP_OPS_TM_ROOT:-}"
      # The DB name, from the RUNNING unit DATABASE_URL, else the last
      # /opt/barkpark/.env line: the inventory arm rule. Only the name is kept.
      url=""
      for u in barkpark-slot@blue barkpark-slot@green barkpark; do
        [ "$(systemctl is-active "$u" 2>/dev/null)" = active ] || continue
        pid=$(systemctl show -p MainPID --value "$u" 2>/dev/null)
        case "$pid" in ""|0|*[!0-9]*) continue ;; esac
        url=$(tr "\0" "\n" < "$R/proc/$pid/environ" 2>/dev/null | grep -E "^DATABASE_URL=") && break
        url=""
      done
      if [ -z "$url" ]; then
        url=$(grep -E "^[[:space:]]*(export[[:space:]]+)?DATABASE_URL=" "$R/opt/barkpark/.env" 2>/dev/null | tail -n 1) || url=""
      fi
      url=$(printf "%s\n" "$url" | tail -n 1)
      DB=${url##*/}; DB=${DB%%[!A-Za-z0-9_]*}; url=""
      [ -n "$DB" ] || { H=""; echo DB-UNRESOLVED; exit 1; }
      ans=$(printf "%s\n" \
        "BEGIN READ ONLY;" \
        "SELECT EXISTS (SELECT 1 FROM api_tokens WHERE token_hash = \$h\$${H}\$h\$ AND label = \$l\$barkpark cloud admin\$l\$ AND revoked_at IS NULL);" \
        "COMMIT;" \
        | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on -c log_statement=none -c log_min_duration_statement=-1 -c log_min_error_statement=panic" \
            psql -X -q -A -t -v ON_ERROR_STOP=1 -d "$DB" 2>/dev/null) || ans=PSQL-FAILED
      H=""
      case "$ans" in
        t) echo yes ;;
        f) echo no ;;
        PSQL-FAILED) echo PSQL-FAILED; exit 1 ;;
        *) echo ANSWER-MALFORMED; exit 1 ;;
      esac
    ' 2>/dev/null) || tm_grc=$?
    tm_cp=""
    case "$tm_g" in
      yes|no) [ "$tm_grc" = 0 ] || tm_refuse guerrilla-hop-failed
              echo "cloud_holds_labelled_admin_row=$tm_g"; exit 0 ;;
      HASH-MALFORMED) tm_refuse guerrilla-hash-malformed ;;
      DB-UNRESOLVED) tm_refuse guerrilla-db-unresolved ;;
      PSQL-FAILED) tm_refuse guerrilla-psql-failed ;;
      ANSWER-MALFORMED) tm_refuse guerrilla-answer-malformed ;;
      "") tm_refuse guerrilla-hop-failed ;;
      *) tm_refuse guerrilla-output-malformed ;;
    esac
    ;;
  guerrilla-revoke-stale-admin-plan)
    # Read-only plan of the arm below (#36474): the same remote body in its
    # `rsa-plan` role — the selection, the operator list, no write.
    RSA_MODE="plan"
    rsa_arm
    ;;
  guerrilla-revoke-stale-admin)
    # Writes: see rsa_arm above.
    RSA_MODE="write"
    rsa_arm
    ;;
  guerrilla-barkifact-sweep-dry-run)
    # The Barkifact orphan-blob sweep (#36382, PR #36626) on guerrilla, as a
    # DRY RUN ONLY. It lists barkifact/ in the blobstore, keeps every key a
    # document or revision names, and REPORTS the rest. It deletes nothing.
    # This arm has no apply form and takes no input; an applied sweep would be
    # its own reviewed arm.
    #
    # HOW IT RUNS. guerrilla serves from a checkout (barkpark-slot@ runs
    # api/start.sh, which runs mix phx.server), not a release, so the box has
    # no bin/barkpark eval. The release entry Barkpark.Release.sweep_plugin_blobs()
    # (renamed from sweep_barkifact_blobs/1 inside #36626) is reached through
    # its mix twin, `mix barkpark.plugin_blobs.sweep` with NO --apply, through
    # api/start.sh's `mix` one-shot arm. That arm loads the ACTIVE slot's
    # build root and refuses a slot not built from HEAD (docs/ops/PROD_OPS.md
    # §Operator one-shots). It runs under nice -n 19, as the revoke arm's
    # one-shot does, and under timeout. The task calls
    # Release.sweep_plugin_blobs/1 without :apply, and Sweep.run/1 reads
    # `apply? = Keyword.get(opts, :apply, false) == true`.
    #
    # REFUSED BEFORE SSH: any argument after the operation, or any dispatch
    # input set. Nothing typed reaches the box, so no `apply` can either. The
    # remote body is a SINGLE-QUOTED literal: nothing expands runner-side.
    #
    # OUTPUT BY SHAPE, FILTERED ON THE BOX. The sweep's output is captured on
    # the box, and only lines of a fixed shape leave it:
    #   - the dry-run head: scanned, referenced and too_young (both kept),
    #     orphans, orphan_bytes, deleted=0, failed=0;
    #   - up to 20 `  orphan: barkifact/<key>` sample lines (blob paths the API
    #     never returns);
    #   - the no-sweeper line, when Barkifact is not enabled.
    # Any other line is counted as withheld and named by one class= word of
    # this arm's own, never by its text. A sweep head that is not the dry-run
    # head fails the job (MODE-VIOLATION).
    if [ "$#" -ne 1 ]; then
      echo "REFUSED: guerrilla-barkifact-sweep-dry-run takes no argument ($(($# - 1)) given); it runs the dry run only. Nothing sent."
      exit 1
    fi
    for bsd_v in TEAM NEEDLE BOX_IP ARTIFACT_REPO ARTIFACT_REF UNIT FILE_PATH MIN_VERSION BOX; do
      if [ -n "${!bsd_v:-}" ]; then
        echo "REFUSED: guerrilla-barkifact-sweep-dry-run takes no input ($bsd_v is set); it runs the dry run only. Nothing sent."
        exit 1
      fi
    done
    # shellcheck disable=SC2016 # the single quotes ARE the boundary: nothing expands runner-side
    $SSH "root@${GUERRILLA_HOST}" '
      set -uo pipefail
      S=/opt/barkpark/api/start.sh
      T=/opt/barkpark/api/lib/mix/tasks/barkpark.plugin_blobs.sweep.ex
      [ -x "$S" ] || { echo "REFUSED: $S missing. Nothing ran."; exit 1; }
      if [ ! -f "$T" ]; then
        echo "REFUSED: the checkout predates #36626 (no mix barkpark.plugin_blobs.sweep); self-update guerrilla first. Nothing ran."
        exit 1
      fi
      rc=0
      out=$(timeout -k 30 1500 nice -n 19 "$S" mix barkpark.plugin_blobs.sweep 2>&1) || rc=$?
      head_re="^barkifact blob sweep \(dry run, nothing deleted\): scanned=[0-9]+ referenced=[0-9]+ too_young=[0-9]+ orphans=([0-9]+) orphan_bytes=[0-9]+ deleted=0 failed=0$"
      key_re="^  orphan: barkifact/[A-Za-z0-9/_.-]{1,240}$"
      none_line="plugin blob sweep: no enabled plugin sweeps blobs, nothing to do"
      heads=0; nones=0; keys=0; orphans=0; held=0; bad=0; br=default; cls=""; rank=99
      klass() { if [ "$2" -lt "$rank" ]; then cls=$1; rank=$2; fi; }
      while IFS= read -r l; do
        if [[ "$l" =~ $head_re ]]; then
          echo "$l"; heads=$((heads + 1)); orphans=${BASH_REMATCH[1]}
        elif [[ "$l" =~ $key_re ]]; then
          echo "$l"; keys=$((keys + 1))
        elif [ "$l" = "$none_line" ]; then
          echo "$l"; nones=$((nones + 1))
        elif [[ "$l" =~ ^start\.sh:\ build\ root\ from\ the\ (green|blue)\ slot$ ]]; then
          br=slot
        elif [ -n "$l" ]; then
          held=$((held + 1))
          case "$l" in
            "barkifact blob sweep (APPLIED"*|"barkifact blob sweep (dry run"*) bad=$((bad + 1)); klass mode-violation 0 ;;
            "REFUSED: slot build is not at HEAD"*) klass slot-not-at-head 1 ;;
            "REFUSED: the active slot"*) klass slot-env-unreadable 2 ;;
            "Unchecked dependencies for environment "*|"** (Mix) Can"?"t continue due to errors on dependencies"*) klass deps-unchecked 3 ;;
            "** (Mix) The task \"barkpark.plugin_blobs.sweep\" could not be found"*) klass task-missing 4 ;;
            "** (RuntimeError) required settings are missing"*|"** (RuntimeError) environment variable "*) klass runtime-env 5 ;;
            "** (DBConnection.ConnectionError)"*|"** (Postgrex.Error)"*) klass db 6 ;;
            "** (Mix) Could not start application"*|"** (MatchError) no match of right hand side value: {:error,"*) klass boot-failed 7 ;;
            "barkifact blob sweep FAILED:"*|"** (Mix) plugin blob sweep failed:"*) klass sweep-failed 8 ;;
            "Compiling "*|"Generated barkpark app") klass compiled 10 ;;
            *) klass other 9 ;;
          esac
        fi
      done <<< "$out"
      unset out l
      echo "sweep: exit $rc; $((heads + keys + nones)) line(s) shown, $held other line(s) withheld"
      echo "build_root=$br"
      echo "class=${cls:-none}"
      [ "$bad" -eq 0 ] || { echo "MODE-VIOLATION: the sweep reported something other than a dry run; look at the box"; exit 1; }
      [ "$rc" -eq 0 ] || { echo "SWEEP-FAILED: exit $rc"; exit 1; }
      [ $((heads + nones)) -eq 1 ] || { echo "REPORT-MISSING: $((heads + nones)) report line(s), want exactly 1"; exit 1; }
      if [ "$heads" -eq 1 ]; then
        want=$orphans; [ "$want" -le 20 ] || want=20
        echo "orphan_keys_shown=$keys of $want (the sweep lists at most 20)"
      fi
      echo guerrilla-barkifact-sweep-dry-run complete
    '
    ;;
  fleet-list-cloud-admin-token)
    # Writes: see oti_fleet_arm above.
    OTI_MODE="write"
    oti_fleet_arm
    ;;
  fleet-list-cloud-admin-token-plan)
    # The read-only plan of the arm above: the same body, no lock, backup or
    # write on any box (oti_fleet_arm's PLAN MODE).
    OTI_MODE="plan"
    oti_fleet_arm
    ;;
  cp-set-platform-admin-ids)
    # Copies the PLATFORM_ADMIN_USER_IDS secret (production environment, step
    # env) into the control plane's env file, the one line
    # PLATFORM_ADMIN_USER_IDS=<value>. Takes NO dispatch input. The Cloud app
    # reads it on its next deploy: deploy/cp-deploy.sh (APP=/opt/barkpark, as
    # deploy.yml runs it) cds to $APP, sources cloud/.env with `set -a`, and
    # cloud/docker-compose.yml passes the bare name through to the container.
    # This arm restarts NOTHING.
    #
    #   runner: the value must be comma-separated hyphenated UUIDs, nothing
    #     else (no blanks, no spaces, no empty entries). Empty or anything else
    #     is refused HERE, and nothing is sent.
    #   runner --ssh--> CP: the value is the ONLY line of ssh STDIN (printf is a
    #     builtin: never in argv, ps, a file or a log). The body is a
    #     SINGLE-QUOTED literal: nothing expands here. It checks the shape
    #     again, then in /opt/barkpark/cloud/.env sets or replaces exactly the
    #     PLATFORM_ADMIN_USER_IDS= line; every other line is copied byte for
    #     byte. An identical line is `unchanged` and nothing is written. Before
    #     a write the file is copied next to itself as
    #     .env.pre-admin-ids.<UTC timestamp> (mode and owner kept). The new
    #     file is built beside the old one and moved over it. A second
    #     assignment of the name (a duplicate, an `export` or spaced form) is
    #     refused untouched: under `set -a` the LAST one wins, so editing only
    #     one would be a guess.
    #
    # OUTPUT: four fixed-shape lines, built HERE from constants; the CP's stdout
    # is matched exactly and never printed:
    #   ids=<N>  env_line=<added|replaced|unchanged|unknown>  backup=<yes|no|unknown>
    #   result=<ok|refused:<word>>
    # A refusal leaves the file as it was (env_line=unchanged), except when
    # the CP's answer could not be read at all (unknown). The lines and the
    # CP's stderr (kept apart) then go through the per-line secret guard
    # (inv_report). That guard lets UUIDs through, so before it a stderr that
    # carries any of the ids is dropped whole and the run is refused.
    # set +x first, here and in the body: no trace can print the value.
    { set +x; } 2>/dev/null
    PAI_DIR="$(mktemp -d)"
    trap 'rm -rf "$PAI_DIR"' EXIT
    pai_v="${PLATFORM_ADMIN_USER_IDS:-}"
    # Out of the environment: no child (ssh included) inherits the value.
    unset PLATFORM_ADMIN_USER_IDS
    pai_u='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
    pai_re="^${pai_u}(,${pai_u})*\$"
    # pai_report IDS ENV_LINE BACKUP RESULT RC — the four lines, through the guard.
    # Once a stderr naming an id was seen (pai_leak=1), no report prints it.
    pai_leak=0
    pai_report() {
      pai_v=""
      [ "$pai_leak" != 1 ] || : > "$PAI_DIR/err"
      printf 'ids=%s\nenv_line=%s\nbackup=%s\nresult=%s\n' "$1" "$2" "$3" "$4" > "$PAI_DIR/out"
      inv_report "$PAI_DIR" "$5"
    }
    : > "$PAI_DIR/err"
    if ! [[ "$pai_v" =~ $pai_re ]]; then
      pai_report 0 unchanged no refused:invalid-secret 1
    fi
    pai_ids=${pai_v//[!,]/}; pai_n=$(( ${#pai_ids} + 1 ))
    pai_out="" pai_rc=0
    # The body's CP_OPS_PAI_ROOT (the test fixture root) is read on the CP:
    # the body is single-quoted and $SSH has no SendEnv/SetEnv, so only root
    # on the control plane could set it. No runner input moves the file.
    # shellcheck disable=SC2016 # the single quotes ARE the boundary: nothing expands runner-side
    pai_out=$(printf '%s\n' "$pai_v" | $SSH "root@${CP_HOST}" '
      # cp-set-platform-admin-ids: control-plane hop
      set +x
      exec 2>/dev/null
      set -uo pipefail
      umask 077
      V=""
      IFS= read -r V || V=""
      BK=no T=""
      refuse() {
        V=""; W=""; [ -z "$T" ] || rm -f "$T"
        printf "env_line=unchanged\nbackup=%s\nresult=refused:%s\n" "$BK" "$1"; exit 1
      }
      U="[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
      re="^${U}(,${U})*\$"
      [[ "$V" =~ $re ]] || refuse cp-invalid-value
      F="${CP_OPS_PAI_ROOT:-}/opt/barkpark/cloud/.env"
      W="PLATFORM_ADMIN_USER_IDS=$V"
      V=""
      [ ! -L "$F" ] || refuse env-file-is-symlink
      [ -f "$F" ] && [ -r "$F" ] && [ -w "$F" ] || refuse no-env-file
      g=0; n_any=$(LC_ALL=C grep -acE "^[[:space:]]*(export[[:space:]]+)?PLATFORM_ADMIN_USER_IDS[[:space:]]*=" "$F") || g=$?
      [ "$g" -le 1 ] || refuse env-file-unreadable
      g=0; n=$(LC_ALL=C grep -acE "^PLATFORM_ADMIN_USER_IDS=" "$F") || g=$?
      [ "$g" -le 1 ] || refuse env-file-unreadable
      [ "$n_any" = "$n" ] || refuse nonstandard-line
      [ "$n" -le 1 ] || refuse duplicate-lines
      T="$F.cp-ops-tmp.$$"
      rm -f "$T"
      cp -p "$F" "$T" || refuse tmp-failed
      if [ "$n" = 1 ]; then
        N=$(LC_ALL=C awk "/^PLATFORM_ADMIN_USER_IDS=/ { print NR; exit }" "$F") || refuse env-file-unreadable
        case "$N" in ""|*[!0-9]*) refuse env-file-unreadable ;; esac
        cur=$(LC_ALL=C sed -n "${N}p" "$F") || refuse env-file-unreadable
        if [ "$cur" = "$W" ]; then
          cur=""; W=""; rm -f "$T"
          printf "env_line=unchanged\nbackup=no\nresult=ok\n"; exit 0
        fi
        cur=""; act=replaced
        {
          [ "$N" -le 1 ] || head -n "$((N - 1))" "$F"
          printf "%s\n" "$W"
          tail -n "+$((N + 1))" "$F"
        } > "$T" || refuse tmp-failed
      else
        act=added
        {
          # A last line with no line feed gets one, or the new line would join it.
          [ ! -s "$F" ] || [ -z "$(tail -c 1 "$F")" ] || printf "\n"
          printf "%s\n" "$W"
        } >> "$T" || refuse tmp-failed
      fi
      W=""
      g=0; n=$(LC_ALL=C grep -acE "^PLATFORM_ADMIN_USER_IDS=" "$T") || g=$?
      [ "$g" -le 1 ] && [ "$n" = 1 ] || refuse tmp-check-failed
      B="$F.pre-admin-ids.$(date -u +%Y%m%dT%H%M%SZ)"
      [ ! -e "$B" ] || refuse backup-exists
      cp -p "$F" "$B" || refuse backup-failed
      BK=yes
      mv -f "$T" "$F" || refuse write-failed
      T=""
      printf "env_line=%s\nbackup=yes\nresult=ok\n" "$act"
    ' 2> "$PAI_DIR/err") || pai_rc=$?
    # A stderr that names any id is dropped whole (the guard passes UUIDs).
    # Parameter expansion only: no here-string (bash may back one with a temp
    # file), no argv. Either case of hex counts.
    pai_err=$(cat "$PAI_DIR/err")
    pai_leak=0 pai_rest="$pai_v,"
    shopt -s nocasematch
    while [ -n "$pai_rest" ]; do
      pai_id=${pai_rest%%,*}; pai_rest=${pai_rest#*,}
      [[ "$pai_err" != *"$pai_id"* ]] || pai_leak=1
    done
    shopt -u nocasematch
    pai_err="" pai_id=""
    # Dropped HERE, before any report or early exit below: the refusals for a
    # bad stdout shape or an inconsistent answer report too, and would print it.
    [ "$pai_leak" != 1 ] || : > "$PAI_DIR/err"
    pai_ans=$'^env_line=(added|replaced|unchanged)\nbackup=(yes|no)\nresult=(ok|refused:[a-z][a-z-]{0,39})$'
    if ! [[ "$pai_out" =~ $pai_ans ]]; then
      pai_report "$pai_n" unknown unknown refused:cp-hop-failed 1
    fi
    pai_line=${BASH_REMATCH[1]} pai_bk=${BASH_REMATCH[2]} pai_res=${BASH_REMATCH[3]}
    # The answer must agree with itself and with the hop's exit status.
    case "$pai_res/$pai_line/$pai_bk/$pai_rc" in
      ok/unchanged/no/0|ok/added/yes/0|ok/replaced/yes/0) ;;
      refused:*/unchanged/*/[!0]*) ;;
      *) pai_report "$pai_n" unknown unknown refused:cp-answer-inconsistent 1 ;;
    esac
    if [ "$pai_leak" = 1 ]; then
      pai_report "$pai_n" "$pai_line" "$pai_bk" refused:stderr-withheld 1
    fi
    if [ "$pai_res" = ok ]; then
      pai_report "$pai_n" "$pai_line" "$pai_bk" ok 0
    fi
    pai_report "$pai_n" "$pai_line" "$pai_bk" "$pai_res" 1
    ;;
  grant-forever)
    # UUID only — the rpc string below is built from validated parts.
    [[ "$TEAM" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
      || { echo "team must be a UUID"; exit 1; }
    # rpc into the LIVE release node (mix tasks don't exist in a prod
    # release). grant_forever is idempotent; the caveat about a
    # surviving Stripe-side subscription is the operator's to handle.
    $SSH "root@${CP_HOST}" "
      set -euo pipefail
      # No pipe into head: under pipefail a truncating reader SIGPIPEs
      # its producer and the pipeline returns 141 -- a step failure
      # under set -e, and a silently wrong status otherwise, visible
      # only when docker is slow enough to still be writing. head on
      # a regular FILE cannot SIGPIPE anything.
      docker ps -q --filter ancestor=cloud-control_plane:latest >/tmp/cp-ops-cid.txt
      c=\$(head -1 /tmp/cp-ops-cid.txt)
      [ -n \"\$c\" ] || { echo 'no running control_plane container'; exit 1; }
      docker exec \"\$c\" bin/barkpark_cloud rpc \
        'BarkparkCloud.Billing.grant_forever(\"$TEAM\") |> IO.inspect(label: \"grant_forever\")'
    "
    ;;
  *)
    echo "unknown operation: $OP"; exit 1
    ;;
esac
