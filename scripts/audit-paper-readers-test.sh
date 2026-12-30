#!/usr/bin/env bash
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/harness.sh
. "$repo/scripts/lib/harness.sh"
harness_tmpdir bp-paper-audit-test || exit 1
tmp="$TMP"

cat >"$tmp/fake-bp" <<'FAKE_BP'
#!/usr/bin/env bash
# Per-verb invocation counters for the transport-retry fixtures.
bp_count() {
  local key="$1" file count
  [[ -n "${BP_FIXTURE_COUNT_DIR:-}" ]] || { printf 1; return; }
  file="$BP_FIXTURE_COUNT_DIR/bp_$key"
  count=$(( $(cat "$file" 2>/dev/null || printf 0) + 1 ))
  printf '%s' "$count" >"$file"
  printf '%s' "$count"
}
if [[ " $* " == *" search query "* ]]; then
  if [[ -n "${BP_FIXTURE_INVENTORY_ARGS_FILE:-}" ]]; then
    printf '%s\n' "$*" >"$BP_FIXTURE_INVENTORY_ARGS_FILE"
  fi
  if [[ "${BP_FIXTURE_INVENTORY_FLAKY:-}" == "1" && "$(bp_count inventory)" -le 2 ]]; then
    printf '%s\n' '{"error":{"code":"internal_error","message":"server error (fixture)"},"ok":false}' >&2
    exit 8
  fi
  # The same failures as an error body on STDOUT, which is where bp puts them
  # when -o json is typed. The text comes from the fixture, and every call is
  # counted; _ONCE heals on call 2.
  if [[ -n "${BP_FIXTURE_INVENTORY_STDOUT_ONCE:-}" && "$(bp_count inventory_stdout)" -le 1 ]]; then
    printf '%s\n' "$BP_FIXTURE_INVENTORY_STDOUT_ONCE"
    exit 1
  fi
  if [[ -n "${BP_FIXTURE_INVENTORY_STDOUT:-}" ]]; then
    bp_count inventory_stdout >/dev/null
    printf '%s\n' "$BP_FIXTURE_INVENTORY_STDOUT"
    exit 1
  fi
  if [[ "${BP_FIXTURE_INVENTORY_REFUSED:-}" == "1" ]]; then
    # The real 2026-09-11..24 shape: -o json puts the envelope on STDOUT,
    # stderr stays empty, exit 3.
    printf '%s\n' '{"error":{"code":"unauthorized","message":"the configured API token was refused (fixture)"},"ok":false}'
    exit 3
  fi
  if [[ "${BP_FIXTURE_EMPTY:-}" == "1" ]]; then
    printf '%s\n' '{"documents":[]}'
  elif [[ -n "${BP_FIXTURE_PAPERS:-}" ]]; then
    jq -nc --argjson n "$BP_FIXTURE_PAPERS" '{documents:[range(1; $n + 1) | {_id:"paper-\(.)"}]}'
  else
    printf '%s\n' '{"documents":[{"_id":"blocks-paper"},{"id":"html-paper"}]}'
  fi
  exit 0
fi
if [[ " $* " == *" paper view "* && " $* " == *" --profile none "* ]]; then
  # What a person watching the run sees at the moment this Paper is read.
  if [[ -n "${BP_FIXTURE_WATCH_STDERR:-}" ]]; then
    printf '%s\n' "$(tail -n 1 "$BP_FIXTURE_WATCH_STDERR")" >>"$BP_FIXTURE_WATCH_STDERR.seen"
  fi
  if [[ "${BP_FIXTURE_CLI_FLAKY:-}" == "1" && "$(bp_count cli)" -le 2 ]]; then
    printf '%s\n' '{"error":{"code":"internal_error","message":"server error (fixture)"},"ok":false}' >&2
    exit 8
  fi
  # Non-transport CLI failure: a real exit code and a stderr envelope that is
  # NOT internal_error, so the retry loop must not touch it.
  if [[ "${BP_FIXTURE_CLI_FAIL:-}" == "1" ]]; then
    printf '%s\n' '{"error":{"code":"not_found","message":"paper view exploded (fixture)"},"ok":false}' >&2
    exit 3
  fi
  # The shape EVERY real CLI red since PR #15760 actually had: exit 4 with an
  # HTTP 500 from the box on stderr, rendered as an HTML page rather than the
  # JSON internal_error envelope (5 reds on 2026-09-06). _ONCE heals on call 2.
  if [[ "${BP_FIXTURE_CLI_HTML500:-}" == "1" ]] ||
    [[ "${BP_FIXTURE_CLI_HTML500_ONCE:-}" == "1" && "$(bp_count cli_html500_once)" -le 1 ]]; then
    printf '%s\n' 'paper view: source: status 500: <!DOCTYPE html><html><body>Internal</body></html>' >&2
    exit 4
  fi
  # The other real shape: a Go transport error — the client never reached the
  # box at all (1 red on 2026-09-08). _ONCE heals on call 2.
  if [[ "${BP_FIXTURE_CLI_TRANSPORT:-}" == "1" ]] ||
    [[ "${BP_FIXTURE_CLI_TRANSPORT_ONCE:-}" == "1" && "$(bp_count cli_transport_once)" -le 1 ]]; then
    printf '%s\n' 'Get "https://fixture.invalid/papers/x": dial tcp 10.0.0.1:443: connect: connection refused' >&2
    exit 4
  fi
  # The EXCLUDED transport shape: DNS resolution failure. Persistent by nature
  # (a broken base URL), so it must be seen on attempt 1 — the Go-string twin
  # of curl exit 6, which fixture 6 pins for the HTTP legs. Deliberately the
  # RESOLVER-TIMEOUT wording rather than a bare `no such host`: it carries
  # `i/o timeout`, so it WOULD match the retryable transport class if the
  # exclusion were not there. A fixture the exclusion cannot change tests
  # nothing (measured: with a bare `no such host` string, deleting the
  # exclusion left this run green).
  if [[ "${BP_FIXTURE_CLI_DNS:-}" == "1" ]]; then
    printf '%s\n' 'Get "https://fixture.invalid/papers/x": dial tcp: lookup fixture.invalid on 8.8.8.8:53: read udp 10.0.0.2:53: i/o timeout' >&2
    exit 4
  fi
  # The shape the 2026-09-02 red could have been and the witness could not say:
  # a clean exit with nothing on stdout.
  if [[ "${BP_FIXTURE_CLI_EMPTY:-}" == "1" ]]; then
    exit 0
  fi
  # The SAME shape, but healing on the second call — a would-be transient. The
  # ruling at the top of audit-paper-readers.sh says the audit must NOT chase
  # it, so this stub exists to prove the second call never happens.
  if [[ "${BP_FIXTURE_CLI_EMPTY_ONCE:-}" == "1" && "$(bp_count cli_empty_once)" -le 1 ]]; then
    exit 0
  fi
  if [[ "${BP_FIXTURE_WIDE:-}" == "1" ]]; then
    printf '%081d\n' 0
    exit 0
  fi
  if [[ "${BP_FIXTURE_PUNCTUATION_BODY:-}" == "1" ]]; then
    printf '/\n'
    exit 0
  fi
  printf 'readable\n'
  exit 0
fi
exit 9
FAKE_BP

cat >"$tmp/curl" <<'FAKE_CURL'
#!/usr/bin/env bash
out=""
url=""
while (($#)); do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w|-H|--connect-timeout|--max-time) shift 2 ;;
    -L|-sS) shift ;;
    *) url="$1"; shift ;;
  esac
done
# Per-URL invocation counter, used by the transport-retry fixtures and by the
# no-retry assertions (a 4xx must be fetched exactly once).
count=1
if [[ -n "${BP_FIXTURE_COUNT_DIR:-}" ]]; then
  key="$(printf '%s' "$url" | tr -c 'A-Za-z0-9' '_')"
  count_file="$BP_FIXTURE_COUNT_DIR/$key"
  count=$(( $(cat "$count_file" 2>/dev/null || printf 0) + 1 ))
  printf '%s' "$count" >"$count_file"
fi
# NO-ANSWER transport failure on the GUI edge: curl produces `%{http_code}` 000
# and a transport exit code, exactly the shape run 33740962470 recorded as
# `gui:{status:0}` for one paper out of 1050. FLAKY fails attempt 1 only;
# PERSISTENT never heals. `${BP_FIXTURE_TRANSPORT_EXIT:-7}` lets one fixture
# drive both a retryable class and an excluded one (6, DNS) through the same
# path, so the exclusion list is tested, not just asserted in a comment.
if [[ "$url" != */email && "$url" != */source ]]; then
  if [[ "${BP_FIXTURE_TRANSPORT_FLAKY:-}" == "1" && "$count" -le 1 ]] ||
    [[ "${BP_FIXTURE_TRANSPORT_PERSISTENT:-}" == "1" ]]; then
    printf '000'
    exit "${BP_FIXTURE_TRANSPORT_EXIT:-7}"
  fi
fi
# Transport flake: the server's per-request internal_error 500 (dropped DB
# connection). FLAKY heals on the third try; PERSISTENT never does.
if [[ "${BP_FIXTURE_FLAKY_500:-}" == "1" && "$count" -le 2 ]] ||
  [[ "${BP_FIXTURE_PERSISTENT_500:-}" == "1" ]]; then
  printf '%s' '{"error":{"code":"internal_error","hint":"Retry shortly","message":"server error (fixture)"},"ok":false}' >"$out"
  printf '500'
  exit 0
fi
if [[ "$url" == */source ]]; then
  if [[ "$url" == *html-paper* ]]; then
    printf '%s' '{"source":{"kind":"html","html":"<p>legacy</p>"}}' >"$out"
  elif [[ "${BP_FIXTURE_STRUCTURAL:-}" == "1" ]]; then
    printf '%s' '{"_rev":"rev-1","source":{"kind":"blocks","blocks":[{"type":"list","items":[{"content":[{"type":"text","value":"invisible"}]}]}]}}' >"$out"
  else
    printf '%s' '{"source":{"kind":"blocks","blocks":[]}}' >"$out"
  fi
elif [[ "$url" == */email ]]; then
  if [[ "${BP_FIXTURE_STALLED:-}" == "1" ]]; then
    printf '000'
    exit 28
  elif [[ "${BP_FIXTURE_EMPTY_BODY:-}" == "1" ]]; then
    printf '%s' '<!doctype html><body class="bp-paper-surface"></body>' >"$out"
  elif [[ "${BP_FIXTURE_PUNCTUATION_BODY:-}" == "1" ]]; then
    printf '%s' '<!doctype html><body class="bp-paper-surface"><p>/</p></body>' >"$out"
  else
    if [[ "${BP_FIXTURE_BAD_EMAIL_LINK:-}" == "1" ]]; then
      printf '%s' '<!doctype html><body class="bp-paper-surface"><p>mail</p><a href="./relative">bad</a></body>' >"$out"
    else
      printf '%s' '<!doctype html><body class="bp-paper-surface"><p>mail</p><a href="https://fixture.invalid/papers/next">next</a></body>' >"$out"
    fi
  fi
else
  if [[ "${BP_FIXTURE_EMPTY_BODY:-}" == "1" ]]; then
    printf '%s' '<!doctype html><article id="paper-body"></article>' >"$out"
  elif [[ "${BP_FIXTURE_PUNCTUATION_BODY:-}" == "1" ]]; then
    printf '%s' '<!doctype html><article id="paper-body"><p>/</p></article>' >"$out"
  else
    printf '%s' '<!doctype html><article id="paper-body"><p>reader</p></article>' >"$out"
  fi
  # The GUI route answers non-200 while still serving a perfectly well-formed,
  # meaningful body. This is the shape that actually happened in production:
  # content checks alone say "looks fine", and only the status gate catches it.
  if [[ "${BP_FIXTURE_GUI_422:-}" == "1" ]]; then
    printf '422'
    exit 0
  fi
fi
printf '200'
FAKE_CURL

chmod +x "$tmp/fake-bp" "$tmp/curl"
PATH="$tmp:$PATH" BP_FIXTURE_INVENTORY_ARGS_FILE="$tmp/inventory-args" \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/result.json"

inventory_args="$(<"$tmp/inventory-args")"
if [[ " $inventory_args " == *" -w "* || " $inventory_args " == *" -p "* ]]; then
  printf 'default public inventory unexpectedly used the authenticated scoped route: %s\n' \
    "$inventory_args" >&2
  exit 1
fi
if [[ " $inventory_args " != *" -s guerrilla "* || " $inventory_args " != *" -d production "* ]]; then
  printf 'default public inventory lost its explicit server/dataset: %s\n' "$inventory_args" >&2
  exit 1
fi

jq -e '
  .ok and .inventory == 2 and .audited == 2 and .passed == 2 and .failed == 0 and
  .structure.papers_scanned == 1 and .structure.violations == 0 and
  .inventory_ids == ["blocks-paper", "html-paper"] and
  (.inventory_digest | test("^[0-9a-f]{64}$")) and
  (.results | length == 2) and
  all(.results[];
    .tui.max_display_width <= 80 and .tui.overflow_lines == 0 and
    .gui.content.body_found and .gui.content.meaningful and
    .email.content.body_found and .email.content.meaningful and
    .email.content.links_valid and .email.content.invalid_links == 0 and
    .cli.ok and .cli.arm == "ok" and .cli.exit == 0 and .cli.attempts == 1 and
    .cli.stderr == "" and
    .gui.arm == "ok" and .gui.exit == 0 and .gui.first_exit == 0 and
    .gui.attempts == 1 and
    .email.arm == "ok" and .email.exit == 0 and .email.attempts == 1 and
    .source.arm == "ok" and .source.exit == 0 and .source.attempts == 1
  )
' \
  "$tmp/result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_WIDE=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/wide-result.json"; then
  printf 'wide TUI output unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .tui.max_display_width == 81 and .tui.overflow_lines == 1 and
    .cli.ok == false and .cli.arm == "tui_overflow" and .cli.exit == 0
  )
' "$tmp/wide-result.json" >/dev/null

# ── The CLI leg must NAME which clause said no ────────────────────────────────
# paper-readers.yml went red on 2026-08-28 (run 33194662611) and 2026-09-02
# (run 33615074664) with a witness that said only `cli:{ok:false}` plus
# `tui:{max_display_width:0,overflow_lines:0}` — the reading a failed command
# and an empty-but-successful render produce IDENTICALLY. Both healed on the
# next scheduled run, so the cause is now unrecoverable. These two fixtures
# hold the witness to telling them apart.
if PATH="$tmp:$PATH" BP_FIXTURE_CLI_FAIL=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-fail-result.json"; then
  printf 'a failing bp paper view unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .cli.ok == false and .cli.arm == "command_failed" and
    .cli.exit == 3 and .cli.attempts == 1 and
    (.cli.stderr | contains("paper view exploded (fixture)")) and
    .tui.max_display_width == 0 and .tui.overflow_lines == 0
  )
' "$tmp/cli-fail-result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_CLI_EMPTY=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-empty-result.json"; then
  printf 'an empty bp paper view render unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .cli.ok == false and .cli.arm == "empty_output" and
    .cli.exit == 0 and .cli.attempts == 1 and .cli.stderr == "" and
    .tui.max_display_width == 0 and .tui.overflow_lines == 0
  )
' "$tmp/cli-empty-result.json" >/dev/null

# ── RULING PIN: empty_output is NOT retried (2026-09-11) ──────────────────────
# The fixture above already fixes the persistent case at ONE attempt. This one
# fixes the transient case: a render that is empty on call 1 and readable on
# call 2. If the audit ever grew an empty-output retry, this run would go GREEN
# — so it must stay RED at attempts == 1. Evidence for the ruling (full
# reasoning in the script header): 6,274 CLI observations across the six reds
# since PR #15760 named the arm (runs 33956981205, 34024640087, 34110681290,
# 34211257256, 34336441737, 34462179731) contain ZERO empty_output; every CLI
# red there is command_failed with a named stderr. An empty render on a clean
# exit is also the shape of a real regression, and retrying it would launder
# that regression as a flake.
mkdir "$tmp/counts-cli-empty-once"
if PATH="$tmp:$PATH" BP_FIXTURE_CLI_EMPTY_ONCE=1 \
  BP_FIXTURE_COUNT_DIR="$tmp/counts-cli-empty-once" BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-empty-once-result.json"; then
  printf 'a once-empty CLI render was retried to green — empty_output must NOT be retried (see the RULING block in audit-paper-readers.sh)\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 1 and
  (.failures[0].cli | .ok == false and .arm == "empty_output" and
    .exit == 0 and .attempts == 1 and .stderr == "") and
  (.failures[0].tui | .max_display_width == 0 and .overflow_lines == 0)
' "$tmp/cli-empty-once-result.json" >/dev/null

# Control: the stub really does heal on its SECOND call, so the red above is
# the audit declining to retry and not a stub that can only ever be empty. The
# second paper in the same run consumed call 2 and rendered fine.
jq -e '[.results[] | select(.cli.arm == "ok" and .cli.ok)] | length == 1' \
  "$tmp/cli-empty-once-result.json" >/dev/null
if [[ "$(cat "$tmp/counts-cli-empty-once/bp_cli_empty_once" 2>/dev/null)" != "2" ]]; then
  printf 'the once-empty CLI stub was not invoked exactly twice; the pin measured nothing\n' >&2
  exit 1
fi

# The two reds above are indistinguishable in the OLD witness and must stay
# distinguishable in this one: same tui metrics, different arm.
if [[ "$(jq -r '.failures[0].arm // .failures[0].cli.arm' "$tmp/cli-fail-result.json")" == \
  "$(jq -r '.failures[0].arm // .failures[0].cli.arm' "$tmp/cli-empty-result.json")" ]]; then
  printf 'a failed CLI command and an empty CLI render report the same arm\n' >&2
  exit 1
fi

if PATH="$tmp:$PATH" BP_FIXTURE_EMPTY_BODY=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/empty-body-result.json"; then
  printf 'empty GUI/email Paper bodies unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    (.gui.content.body_found and (.gui.content.meaningful | not)) and
    (.email.content.body_found and (.email.content.meaningful | not))
  )
' "$tmp/empty-body-result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_PUNCTUATION_BODY=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/punctuation-body-result.json"; then
  printf 'punctuation-only GUI/email Paper bodies unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    (.gui.content.visible_chars == 1 and (.gui.content.meaningful | not)) and
    (.email.content.visible_chars == 1 and (.email.content.meaningful | not))
  )
' "$tmp/punctuation-body-result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_BAD_EMAIL_LINK=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/bad-link-result.json"; then
  printf 'relative email link unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[]; .email.content.links_valid == false and .email.content.invalid_links == 1)
' "$tmp/bad-link-result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_STRUCTURAL=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/structural-result.json"; then
  printf 'structurally invisible block content unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 0 and
  .structure.papers_affected == 1 and
  .structure.violations == 1 and
  .structure.violation_counts.list_item_object_wrapper == 1 and
  (.structure.findings | length == 1) and
  .structure.findings[0].path == "blocks[0].items[0]" and
  .structure.findings[0].kind == "list_item_object_wrapper" and
  (.structure.findings[0] | has("revision") and has("safe_repair"))
' "$tmp/structural-result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_STALLED=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/stalled-result.json"; then
  printf 'failed/stalled email transfer unexpectedly passed\n' >&2
  exit 1
fi

# The stall is a curl exit 28 with `%{http_code}` 000. It is retried (28 is in
# the transport class) but never heals, so the LAST answer stands and the paper
# still FAILS — and the witness now names the arm and the exit code instead of
# leaving a bare `status: 0` nobody can act on.
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .email.status == 0 and .email.content.body_found == false and
    .email.arm == "timeout" and .email.exit == 28 and
    .email.first_exit == 28 and .email.attempts == 4
  )
' "$tmp/stalled-result.json" >/dev/null

# HTTP 422 on the GUI route with an otherwise-perfect body. The audit's status
# handling was proven real against incident history but had no checked-in test,
# so a refactor could have deleted it silently. Note the audit defends this with
# TWO redundant layers — the ok-gate requires gui_code == 200, AND the content
# check only runs when the status is 200 (so gui_content stays all-false
# otherwise). Both must be removed to turn this green; that redundancy is a
# feature, not duplication to tidy away.
if PATH="$tmp:$PATH" BP_FIXTURE_GUI_422=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/gui-422-result.json"; then
  printf 'HTTP 422 on the GUI route unexpectedly passed\n' >&2
  exit 1
fi

jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .gui.status == 422 and
    (.gui.content.body_found | not) and (.gui.content.meaningful | not) and
    .gui.arm == "http" and .gui.exit == 0 and .gui.attempts == 1
  )
' "$tmp/gui-422-result.json" >/dev/null

if PATH="$tmp:$PATH" BP_FIXTURE_EMPTY=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/empty-result.json"; then
  printf 'empty paper inventory unexpectedly passed\n' >&2
  exit 1
fi

jq -e '.ok == false and .error == "paper inventory must be a non-empty documents array with string ids"' \
  "$tmp/empty-result.json" >/dev/null

# A refused inventory read must NAME its cause. bp -o json prints the error
# envelope on stdout with stderr empty; the witness used to carry `detail: ""`
# for 14 straight nights while the refusal went unprinted (task-c3b8d7a5e1745a17).
if PATH="$tmp:$PATH" BP_FIXTURE_INVENTORY_REFUSED=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/refused-result.json"; then
  printf 'refused paper inventory unexpectedly passed\n' >&2
  exit 1
fi
jq -e '.ok == false and .error == "paper inventory query failed" and
  (.detail | test("unauthorized"))' "$tmp/refused-result.json" >/dev/null || {
  printf 'refused inventory witness does not name the refusal: %s\n' "$(cat "$tmp/refused-result.json")" >&2
  exit 1
}

# ── Narrow transport retry (dropped-DB-connection 500s) ───────────────────────
# Production measurement 2026-08-23: ~27% of requests answered HTTP 500 with
# the `"code":"internal_error"` envelope — per REQUEST (one BEAM losing
# individual DB connections), so one flake anywhere in 871 papers x 4 edges
# red the whole audit. The audit retries EXACTLY that shape up to 3 times.

# 1. A transient internal_error 500 (heals on the 3rd try) must PASS — on
#    every edge: GUI/email/source curls, the CLI reader, and the inventory.
mkdir "$tmp/counts-flaky"
PATH="$tmp:$PATH" BP_FIXTURE_FLAKY_500=1 BP_FIXTURE_CLI_FLAKY=1 \
  BP_FIXTURE_INVENTORY_FLAKY=1 BP_FIXTURE_COUNT_DIR="$tmp/counts-flaky" \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/flaky-result.json" || {
  printf 'transient internal_error 500s were not retried to green\n' >&2
  exit 1
}
jq -e '.ok and .failed == 0 and all(.results[]; .gui.status == 200 and .cli.ok)' \
  "$tmp/flaky-result.json" >/dev/null
# …and the witness says the leg was retried, so a green that cost three tries
# is no longer indistinguishable from a green that cost one.
jq -e '[.results[] | select(.cli.attempts >= 2 and .cli.arm == "ok")] | length >= 1' \
  "$tmp/flaky-result.json" >/dev/null

# 2. A PERSISTENT internal_error 500 must still FAIL — the retry gives up and
#    the last answer stands. An audit that retries forever has stopped looking.
if PATH="$tmp:$PATH" BP_FIXTURE_PERSISTENT_500=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/persistent-500-result.json"; then
  printf 'persistent internal_error 500s unexpectedly passed\n' >&2
  exit 1
fi
jq -e '.ok == false and .failed == 2 and all(.failures[]; .gui.status == 500)' \
  "$tmp/persistent-500-result.json" >/dev/null

# 3. NON-transport failures are never retried: the 422 fixture must hit each
#    GUI route exactly once. Retrying a 4xx would be the first step toward an
#    audit that launders real refusals as flakes.
mkdir "$tmp/counts-422"
if PATH="$tmp:$PATH" BP_FIXTURE_GUI_422=1 BP_FIXTURE_COUNT_DIR="$tmp/counts-422" \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >/dev/null; then
  printf 'HTTP 422 on the GUI route unexpectedly passed (retry-count run)\n' >&2
  exit 1
fi
for count_file in "$tmp/counts-422"/https___fixture_invalid_papers_blocks_paper \
  "$tmp/counts-422"/https___fixture_invalid_papers_html_paper; do
  if [[ ! -f "$count_file" ]]; then
    printf 'retry-count fixture never saw the GUI fetch: %s\n' "$count_file" >&2
    exit 1
  fi
  if [[ "$(cat "$count_file")" != "1" ]]; then
    printf 'a 422 GUI response was retried (%s fetches) — retry must stay transport-narrow\n' \
      "$(cat "$count_file")" >&2
    exit 1
  fi
done

# ── Narrow transport retry (no HTTP answer at all) ────────────────────────────
# 2026-09-03, scheduled run 33740962470: ONE paper of 1050 failed with
# `gui:{status:0, body_found:false}` while its email and source edges answered
# 200 and its CLI leg was clean; the same URL answered 200 in 0.2s by hand
# minutes later. status 0 is curl's `%{http_code}` 000 — NO HTTP answer, so
# there is nothing to be loud about — and the old witness could not even say
# which transport failure it was, because `|| true` discarded the exit code.
# These fixtures hold the new behaviour to both halves: name it, and retry it
# on the same narrow terms as the internal_error 500.

# 4. A transport failure on attempt 1 followed by a 200 must PASS, and the
#    witness must say it cost two attempts and what it survived.
mkdir "$tmp/counts-transport-flaky"
PATH="$tmp:$PATH" BP_FIXTURE_TRANSPORT_FLAKY=1 \
  BP_FIXTURE_COUNT_DIR="$tmp/counts-transport-flaky" \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/transport-flaky-result.json" || {
  printf 'a one-off transport failure was not retried to green\n' >&2
  exit 1
}
jq -e '
  .ok and .failed == 0 and
  all(.results[];
    .gui.status == 200 and .gui.arm == "ok" and .gui.exit == 0 and
    .gui.first_exit == 7 and .gui.attempts == 2
  )
' "$tmp/transport-flaky-result.json" >/dev/null

# 5. A PERSISTENT transport failure must still FAIL, with the arm named and the
#    exit code recorded. An outage is not a flake.
if PATH="$tmp:$PATH" BP_FIXTURE_TRANSPORT_PERSISTENT=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/transport-persistent-result.json"; then
  printf 'a persistent transport failure unexpectedly passed\n' >&2
  exit 1
fi
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .gui.status == 0 and .gui.arm == "transport_failed" and
    .gui.exit == 7 and .gui.first_exit == 7 and .gui.attempts == 4 and
    (.gui.content.body_found | not)
  )
' "$tmp/transport-persistent-result.json" >/dev/null

# 6. A curl exit code OUTSIDE the transport class is NOT retried. 6 is
#    "couldn't resolve host": a broken base URL is persistent by nature, and
#    retrying it would only delay a config fault we must see. One attempt.
if PATH="$tmp:$PATH" BP_FIXTURE_TRANSPORT_PERSISTENT=1 BP_FIXTURE_TRANSPORT_EXIT=6 \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/transport-dns-result.json"; then
  printf 'an unresolvable host unexpectedly passed\n' >&2
  exit 1
fi
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .gui.status == 0 and .gui.arm == "transport_failed" and
    .gui.exit == 6 and .gui.attempts == 1
  )
' "$tmp/transport-dns-result.json" >/dev/null

# 7. A hollow 200 is an ANSWER, not a transport failure: refused on the content
#    clause, fetched exactly once. Together with fixture 3 (the 422) this is
#    the whole "everything that carried an HTTP status stays as loud as before"
#    claim, checked rather than asserted.
if PATH="$tmp:$PATH" BP_FIXTURE_EMPTY_BODY=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/hollow-200-retry-result.json"; then
  printf 'a hollow 200 unexpectedly passed (retry-count run)\n' >&2
  exit 1
fi
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .gui.status == 200 and .gui.arm == "ok" and .gui.attempts == 1 and
    (.gui.content.meaningful | not)
  )
' "$tmp/hollow-200-retry-result.json" >/dev/null

# ── RULING PIN: an HTTP 500 or a transport error on the CLI leg IS retried ────
# (2026-09-11, task-afde65c8c359b163.) The ladder used to grep only the JSON
# `"code":"internal_error"` envelope, so all six real CLI reds since PR #15760
# — command_failed, exit 4, stderr `… source: status 500: <!DOCTYPE html>` (5,
# 2026-09-06) or `Get "https://guerrilla.barkpark.cloud/…` (1, 2026-09-08),
# across runs 33956981205, 34024640087, 34110681290, 34211257256, 34336441737,
# 34462179731 — got attempts == 1. These four fixtures hold the fix to both
# halves: the transient heals and says what it cost; the persistent still FAILS
# after all four attempts; and the excluded DNS shape still gets exactly one.

# 8. A once-HTML-500 CLI red must be retried to GREEN, and the witness must say
#    it cost more than one attempt.
mkdir "$tmp/counts-cli-html500-once"
PATH="$tmp:$PATH" BP_FIXTURE_CLI_HTML500_ONCE=1 \
  BP_FIXTURE_COUNT_DIR="$tmp/counts-cli-html500-once" \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-html500-once-result.json" || {
  printf 'a once-HTML-500 CLI red was not retried to green\n' >&2
  exit 1
}
jq -e '
  .ok and .failed == 0 and
  ([.results[] | select(.cli.ok and .cli.arm == "ok" and .cli.attempts >= 2)] | length == 1)
' "$tmp/cli-html500-once-result.json" >/dev/null
# Control: the stub was actually called three times — paper 1 failed, paper 1
# RETRIED (that is the second call, and the whole point), paper 2 rendered — so
# the green above is a retry and not a stub that never failed. Without the retry
# this counter reads 2.
if [[ "$(cat "$tmp/counts-cli-html500-once/bp_cli_html500_once" 2>/dev/null)" != "3" ]]; then
  printf 'the once-HTML-500 CLI stub was not invoked exactly three times (fail, retry, second paper); the pin measured nothing\n' >&2
  exit 1
fi

# 9. A PERSISTENT HTML-500 CLI red must still FAIL, having spent the whole
#    ladder. Retrying forever would launder an outage into a slow green.
if PATH="$tmp:$PATH" BP_FIXTURE_CLI_HTML500=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-html500-result.json"; then
  printf 'a persistent HTML-500 CLI red unexpectedly passed\n' >&2
  exit 1
fi
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .cli.ok == false and .cli.arm == "command_failed" and
    .cli.exit == 4 and .cli.attempts == 4 and
    (.cli.stderr | contains("status 500: <!DOCTYPE html>"))
  )
' "$tmp/cli-html500-result.json" >/dev/null

# 10. A once-transport-error CLI red must be retried to GREEN too — the client
#     never reached the box, so there was no verdict to be loud about.
mkdir "$tmp/counts-cli-transport-once"
PATH="$tmp:$PATH" BP_FIXTURE_CLI_TRANSPORT_ONCE=1 \
  BP_FIXTURE_COUNT_DIR="$tmp/counts-cli-transport-once" \
  BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-transport-once-result.json" || {
  printf 'a once-transport-error CLI red was not retried to green\n' >&2
  exit 1
}
jq -e '
  .ok and .failed == 0 and
  ([.results[] | select(.cli.ok and .cli.arm == "ok" and .cli.attempts >= 2)] | length == 1)
' "$tmp/cli-transport-once-result.json" >/dev/null
# Same control: fail, retry, second paper — 3 calls. 2 would mean no retry.
if [[ "$(cat "$tmp/counts-cli-transport-once/bp_cli_transport_once" 2>/dev/null)" != "3" ]]; then
  printf 'the once-transport CLI stub was not invoked exactly three times (fail, retry, second paper); the pin measured nothing\n' >&2
  exit 1
fi

# 11. A PERSISTENT transport error must still FAIL after the whole ladder.
if PATH="$tmp:$PATH" BP_FIXTURE_CLI_TRANSPORT=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-transport-result.json"; then
  printf 'a persistent transport-error CLI red unexpectedly passed\n' >&2
  exit 1
fi
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .cli.ok == false and .cli.arm == "command_failed" and
    .cli.exit == 4 and .cli.attempts == 4 and
    (.cli.stderr | contains("connection refused"))
  )
' "$tmp/cli-transport-result.json" >/dev/null

# 12. DNS resolution failure is EXCLUDED from the CLI transport class, exactly
#     as curl exit 6 is excluded from the HTTP one (fixture 6). A broken base
#     URL is a config fault; retrying it only delays the report. One attempt.
if PATH="$tmp:$PATH" BP_FIXTURE_CLI_DNS=1 BP_AUDIT_BIN="$tmp/fake-bp" \
  BP_AUDIT_BASE_URL="https://fixture.invalid" \
  "$repo/scripts/audit-paper-readers.sh" >"$tmp/cli-dns-result.json"; then
  printf 'an unresolvable host on the CLI leg unexpectedly passed\n' >&2
  exit 1
fi
jq -e '
  .ok == false and .failed == 2 and
  all(.failures[];
    .cli.ok == false and .cli.arm == "command_failed" and
    .cli.exit == 4 and .cli.attempts == 1 and
    (.cli.stderr | contains("lookup fixture.invalid"))
  )
' "$tmp/cli-dns-result.json" >/dev/null || {
  printf 'a DNS resolution failure on the CLI leg was retried (attempts %s) — the resolver exclusion is gone\n' \
    "$(jq -r '.failures[0].cli.attempts' "$tmp/cli-dns-result.json")" >&2
  exit 1
}

# ── The inventory read: the same failures, told on STDOUT ─────────────────────
# The inventory is read with -o json, and there bp tells an error as a JSON body
# on stdout. The retry rule is the one above; only the place it reads is new.

# inventory_calls <label> — how many times the inventory stub ran.
inventory_calls() { cat "$tmp/counts-$1/bp_inventory_stdout" 2>/dev/null || printf 0; }

# 13. Each retried shape heals on the second call: the internal_error envelope,
#     an HTTP 500 page, and a transport error.
inventory_heals() {
  local label="$1" body="$2"
  mkdir "$tmp/counts-$label"
  PATH="$tmp:$PATH" BP_FIXTURE_INVENTORY_STDOUT_ONCE="$body" \
    BP_FIXTURE_COUNT_DIR="$tmp/counts-$label" \
    BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
    "$repo/scripts/audit-paper-readers.sh" >"$tmp/$label-result.json" || {
    printf '%s: the inventory error on stdout was not retried to green\n' "$label" >&2
    exit 1
  }
  jq -e '.ok and .inventory == 2 and .failed == 0' "$tmp/$label-result.json" >/dev/null
  if [[ "$(inventory_calls "$label")" != "2" ]]; then
    printf '%s: the inventory was read %s times, not 2\n' "$label" "$(inventory_calls "$label")" >&2
    exit 1
  fi
}
inventory_heals inventory-stdout-envelope \
  '{"error":{"code":"internal_error","message":"server error (fixture)","status":500},"ok":false}'
inventory_heals inventory-stdout-html500 \
  '{"error":{"code":"failed","message":"fetch manifest: unexpected status 500 — <!DOCTYPE html>"},"ok":false}'
inventory_heals inventory-stdout-transport \
  '{"error":{"code":"failed","message":"Get \"https://fixture.invalid/v1/capabilities\": dial tcp 10.0.0.1:443: connect: connection refused"},"ok":false}'

# 14. What must be seen on the first call, and what must still fail in the end.
#     <label> <calls> <stdout>
inventory_fails() {
  local label="$1" calls="$2" body="$3"
  mkdir "$tmp/counts-$label"
  if PATH="$tmp:$PATH" BP_FIXTURE_INVENTORY_STDOUT="$body" \
    BP_FIXTURE_COUNT_DIR="$tmp/counts-$label" \
    BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
    "$repo/scripts/audit-paper-readers.sh" >"$tmp/$label-result.json"; then
    printf '%s: a failed inventory read unexpectedly passed\n' "$label" >&2
    exit 1
  fi
  jq -e '.ok == false and .error == "paper inventory query failed"' \
    "$tmp/$label-result.json" >/dev/null
  if [[ "$(inventory_calls "$label")" != "$calls" ]]; then
    printf '%s: the inventory was read %s times, not %s\n' \
      "$label" "$(inventory_calls "$label")" "$calls" >&2
    exit 1
  fi
}
# An outage that does not end spends the four attempts and fails.
inventory_fails inventory-stdout-persistent 4 \
  '{"error":{"code":"internal_error","message":"server error (fixture)","status":500},"ok":false}'
# An unresolvable host is a config fault, whatever its tail says.
inventory_fails inventory-stdout-dns 1 \
  '{"error":{"code":"failed","message":"Get \"https://fixture.invalid/v1/capabilities\": dial tcp: lookup fixture.invalid on 8.8.8.8:53: read udp 10.0.0.2:53: i/o timeout"},"ok":false}'
# A 4xx is an answer, also when its text mentions a timeout.
inventory_fails inventory-stdout-4xx 1 \
  '{"error":{"code":"invalid_query","message":"the filter i/o timeout is not a field","status":422},"ok":false}'
# A broken .barkpark.json is the caller's to repair.
inventory_fails inventory-stdout-repo-file 1 \
  '{"error":{"code":"usage","message":".barkpark.json: invalid character (fixture)"},"ok":false}'
# Paper text is never an error: here a list that was cut short holds every
# phrase the rule looks for.
inventory_fails inventory-stdout-paper-text 1 \
  '{"documents":[{"_id":"blocks-paper","title":"\"code\":\"internal_error\" status 500 connection refused"}]}'
# The same words as bare text, not as an error body.
inventory_fails inventory-stdout-bare-text 1 \
  'A paper about status 500 and connection refused'

# ── Progress on stderr ────────────────────────────────────────────────────────
# A run that is stopped has printed no report. Its log must still tell a slow
# run from one hung call: a line when the first Paper is read, one for every
# 50th, and one when the last is done. Counts and seconds only, never an id.
# stdout is the JSON report and nothing else.

# progress_run <label> <papers> <expected lines, seconds written as T>
progress_run() {
  local label="$1" papers="$2" expected="$3" got
  : >"$tmp/$label.stderr"
  PATH="$tmp:$PATH" BP_FIXTURE_PAPERS="$papers" \
    BP_FIXTURE_WATCH_STDERR="$tmp/$label.stderr" \
    BP_AUDIT_BIN="$tmp/fake-bp" BP_AUDIT_BASE_URL="https://fixture.invalid" \
    "$repo/scripts/audit-paper-readers.sh" >"$tmp/$label.json" 2>>"$tmp/$label.stderr" || {
    printf '%s: the audit failed\n' "$label" >&2
    exit 1
  }
  # The whole of stderr is compared, so any other word in it reds too.
  got="$(sed -E 's/, [0-9]+ s$/, T s/' "$tmp/$label.stderr")"
  if [[ "$got" != "$expected" ]]; then
    printf '%s: progress on stderr was\n%s\nand not\n%s\n' "$label" "$got" "$expected" >&2
    exit 1
  fi
  jq -se --argjson n "$papers" 'length == 1 and .[0].ok and .[0].audited == $n' \
    "$tmp/$label.json" >/dev/null || {
    printf '%s: stdout is not the one JSON report\n' "$label" >&2
    exit 1
  }
}

# 15. 100 Papers. The last is also a 50th, and is told once.
progress_run progress-100 100 'paper audit: 0 of 100 read, T s
paper audit: 50 of 100 read, T s
paper audit: 100 of 100 read, T s'
# The lines come while the audit runs, not at the end: the first was there when
# Paper 1 was read, and the 50th when Paper 51 was.
for seen in '1:0 of 100' '50:0 of 100' '51:50 of 100' '100:50 of 100'; do
  if [[ "$(sed -n "${seen%%:*}p" "$tmp/progress-100.stderr.seen")" != "paper audit: ${seen#*:} read, "* ]]; then
    printf 'when Paper %s was read, the log did not yet say "%s"\n' "${seen%%:*}" "${seen#*:}" >&2
    exit 1
  fi
done

# 16. Fewer than 50: the first and the last are still told.
progress_run progress-2 2 'paper audit: 0 of 2 read, T s
paper audit: 2 of 2 read, T s'

printf 'paper reader audit fixture: PASS\n'
