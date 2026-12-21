#!/usr/bin/env bash
# Hermetic test for scripts/file-ci-failure-issue.sh — stands up a fake GitHub
# REST API on localhost so no network, no token and no real repository are
# needed. Proves every path in the alerting contract BY MUTATION: each check
# flips exactly one input and asserts the script's observable behaviour
# (exit code, ::error:: on stderr, and the requests the fake API actually
# received) changes accordingly.
#
# The request log is the point. Asserting only the exit code would let a
# notifier that silently no-ops pass this suite — the same class of defect the
# script exists to prevent. So idempotency is proven by "the API received ZERO
# POST /issues on the second failure", not by a green exit.
#
# Run: bash scripts/file-ci-failure-issue.test.sh   (exit 0 = all green)

set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
cd "$(dirname "$0")/.."
SCRIPT="scripts/file-ci-failure-issue.sh"

harness_tmpdir file-ci-failure-issue || exit 1
work="$TMP"
SRV_PID=""
# Stop the fake API before the scratch dir goes. `wait` reaps it, so the shell
# prints no "Terminated" job notice on stderr.
trap 'if [ -n "${SRV_PID:-}" ]; then kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; fi; harness_cleanup' EXIT

MODE_FILE="$work/mode"
LOG_FILE="$work/requests.log"
BODY_FILE="$work/bodies.jsonl"
: >"$LOG_FILE"
: >"$BODY_FILE"
printf 'no-existing-issues' >"$MODE_FILE"

# --- fake GitHub API -------------------------------------------------------
# Reads $MODE_FILE per request, so a single long-lived server can play every
# scenario. Appends "<METHOD> <PATH>" to $LOG_FILE for every request received,
# and one {"path":…,"body":…} line per request WITH a body to $BODY_FILE — the
# request log alone cannot tell a routed issue from an unrouted one.
cat >"$work/fake-github.py" <<'PY'
import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

MODE_FILE, LOG_FILE, BODY_FILE = sys.argv[1], sys.argv[2], sys.argv[3]
STATE_FILE = sys.argv[4]
PAGES_LOG = sys.argv[5]
TITLE = "CI failure: proof-workflow"

# STATEFUL ARM. Every mode above answers from a fixed script, which cannot
# express "the Nth consecutive firing" — the property the escalation is about.
# The `sequence` mode instead keeps the repository's real state in a file the
# server reads and writes: whether the issue exists, its title, its labels and
# its comment COUNT. The subject then walks a planted run of firings against a
# world that actually changes underneath it, and the counts asserted afterwards
# are what the API received, not what the test arranged.
def state():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except Exception:
        return {"open": False}

def put_state(st):
    with open(STATE_FILE, "w") as f:
        json.dump(st, f)

def mode():
    with open(MODE_FILE) as f:
        return f.read().strip()

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _record(self):
        with open(LOG_FILE, "a") as f:
            f.write(f"{self.command} {self.path.split('?')[0]}\n")

    def _send(self, code, payload):
        raw = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self._record()
        m = mode()
        if m.startswith(("paged:", "paged-fail2:")):
            # PAGED ARM (task-58e95d67f56b86fb). The whole open list lives in a
            # fixture file named after the colon, newest first, and is served
            # 100 per page exactly as GitHub does: no `page` means page 1. Every
            # page asked for is logged, so the tests can count list calls.
            from urllib.parse import urlparse, parse_qs
            q = parse_qs(urlparse(self.path).query)
            page = int(q.get("page", ["1"])[0])
            per = int(q.get("per_page", ["30"])[0])
            with open(PAGES_LOG, "a") as f:
                f.write(f"{page}\n")
            if m.startswith("paged-fail2:") and page > 1:
                return self._send(500, {"message": "Internal Server Error"})
            with open(m.split(":", 1)[1]) as f:
                issues = json.load(f)
            return self._send(200, issues[(page - 1) * per: page * per])
        if m == "sequence":
            st = state()
            if not st.get("open"):
                return self._send(200, [])
            return self._send(200, [{
                "number": 42,
                "title": st.get("title", TITLE),
                "assignees": [{"login": a} for a in st.get("assignees", [])],
                "comments": st.get("comments", 0),
                "created_at": "2026-09-01T00:00:00Z",
                "labels": [{"name": n} for n in st.get("labels", ["ci-failure"])],
            }])
        if m == "list-500":
            return self._send(500, {"message": "Internal Server Error"})
        if m in ("issue-already-open", "assign-patch-rejected", "close-rejected", "resolution-comment-rejected"):
            # The shape #5658 has: open, labelled, and nobody assigned. The
            # list response is where the comment path learns that.
            return self._send(200, [{"number": 42, "title": TITLE,
                                     "assignees": []}])
        if m == "issue-already-open-assigned":
            return self._send(200, [{"number": 42, "title": TITLE,
                                     "assignees": [{"login": "acme"}]}])
        if m == "only-a-pull-request":
            # A PR whose title collides must NOT be mistaken for the issue.
            return self._send(200, [
                {"number": 7, "title": TITLE, "pull_request": {"url": "x"}}
            ])
        if m == "unrelated-issue-open":
            return self._send(200, [{"number": 9,
                "title": "CI failure: other [ESCALATED after 3 repeats]",
                "labels": [{"name": "ci-failure-escalated"}]}])
        return self._send(200, [])

    def _read_body(self):
        body = {}
        try:
            n = int(self.headers.get("Content-Length") or 0)
            if n:
                raw = self.rfile.read(n)
                body = json.loads(raw)
                with open(BODY_FILE, "a") as f:
                    f.write(json.dumps(
                        {"path": self.path.split("?")[0], "body": body}) + "\n")
        except Exception:
            pass
        return body

    def do_PATCH(self):
        # The comment path's route-once assignment. GitHub answers a successful
        # issue edit with 200 and the updated issue.
        self._record()
        body = self._read_body()
        if mode() == "sequence":
            st = state()
            if body.get("state") == "closed":
                st["open"] = False
            if "labels" in body:
                st["labels"] = list(body["labels"])
            if "title" in body:
                st["title"] = body["title"]
            if "assignees" in body:
                st["assignees"] = list(body["assignees"])
            put_state(st)
            return self._send(200, {"number": 42, "labels": [
                {"name": n} for n in st.get("labels", [])]})
        if mode() == "assign-patch-rejected":
            return self._send(422, {"message": "Validation Failed",
                                    "errors": [{"field": "assignees"}]})
        if mode() == "close-rejected":
            return self._send(500, {"message": "Internal Server Error"})
        return self._send(200, {"number": 42, "assignees": [
            {"login": a} for a in (body.get("assignees") or [])]})

    def do_POST(self):
        self._record()
        m = mode()
        body = self._read_body()
        assignees = body.get("assignees") or []
        if m == "sequence":
            st = state()
            if self.path.endswith("/comments"):
                st["comments"] = st.get("comments", 0) + 1
                put_state(st)
                return self._send(201, {"id": 999})
            # A create. The ESCALATION issue carries its own title/label and
            # must NOT become the thing the dedupe lookup finds next firing.
            if (body.get("title") or "").startswith("CI escalation:"):
                st["escalations"] = st.get("escalations", 0) + 1
                put_state(st)
                return self._send(201, {"number": 4242, "assignees": []})
            st.update({"open": True, "comments": 0, "title": body.get("title"),
                       "labels": list(body.get("labels") or []),
                       "assignees": list(assignees)})
            put_state(st)
            return self._send(201, {"number": 42, "assignees": [
                {"login": a} for a in assignees]})
        if m == "create-422":
            return self._send(422, {"message": "Validation Failed"})
        if self.path.endswith("/comments"):
            if m == "resolution-comment-rejected":
                return self._send(500, {"message": "Internal Server Error"})
            return self._send(201, {"id": 999})
        # GitHub rejects the WHOLE create when an assignee cannot be assigned.
        if m == "assignee-rejected" and assignees:
            return self._send(422, {"message": "Validation Failed",
                                    "errors": [{"field": "assignees"}]})
        # …and in other shapes accepts the create and silently drops them.
        if m == "assignee-dropped":
            return self._send(201, {"number": 123, "assignees": []})
        return self._send(201, {"number": 123,
                                "assignees": [{"login": a} for a in assignees]})

HTTPServer(("127.0.0.1", 0), H).serve_forever()
PY

STATE_FILE="$work/state.json"
PAGES_LOG="$work/pages.log"
: >"$PAGES_LOG"
python3 "$work/fake-github.py" "$MODE_FILE" "$LOG_FILE" "$BODY_FILE" "$STATE_FILE" "$PAGES_LOG" &
SRV_PID=$!

# Discover the assigned port from the socket the child is listening on.
port=""
for _ in $(seq 1 50); do
  port="$(python3 - "$SRV_PID" <<'PY' 2>/dev/null || true
import sys, subprocess, re
out = subprocess.run(["lsof","-Pan","-p",sys.argv[1],"-iTCP","-sTCP:LISTEN"],
                     capture_output=True, text=True).stdout
m = re.search(r":(\d+) \(LISTEN\)", out)
print(m.group(1) if m else "")
PY
)"
  [ -n "$port" ] && break
  sleep 0.1
done
[ -n "$port" ] || { echo "TEST HARNESS FAIL: could not find fake API port" >&2; exit 99; }
API="http://127.0.0.1:$port"

# --- assertions ------------------------------------------------------------
out=""; err=""; got=0

run() { # run <mode> [--resolve] [env overrides...]
  printf '%s' "$1" >"$MODE_FILE"; shift
  local option=''
  if [ "${1-}" = --resolve ]; then option="$1"; shift; fi
  : >"$LOG_FILE"
  : >"$BODY_FILE"
  out="$work/out"; err="$work/err"
  ( eval "GITHUB_API_URL=\"$API\" \
          GITHUB_SERVER_URL=https://github.test \
          GITHUB_TOKEN=fake-token \
          GITHUB_REPOSITORY=acme/widgets \
          GITHUB_WORKFLOW=proof-workflow \
          GITHUB_RUN_ID=555 \
          GITHUB_JOB=audit \
          GITHUB_EVENT_NAME=schedule \
          $* bash \"$SCRIPT\" $option" ) >"$out" 2>"$err"
  got=$?
}

want_exit() { # want_exit <label> <expected>
  if [ "$got" = "$2" ]; then ok "$1 (exit $got)"; else bad "$1 — want exit $2 got $got"; fi
}
want_loud() { # want_loud <label> — degrade must be ::error::, never a quiet pass
  if grep -q '^::error' "$err"; then ok "$1 (::error:: emitted)"
  else bad "$1 — no ::error:: on stderr; stderr was: $(head -c 200 "$err")"; fi
}
want_not_loud() {
  if grep -q '^::error' "$err"; then bad "$1 — unexpected ::error::"; else ok "$1"; fi
}
want_warn() { # want_warn <label> — the SOFT degrade: routing lost, alarm kept
  if grep -q '^::warning' "$err"; then ok "$1 (::warning:: emitted)"
  else bad "$1 — no ::warning:: on stderr; stderr was: $(head -c 200 "$err")"; fi
}
want_not_warn() {
  if grep -q '^::warning' "$err"; then bad "$1 — unexpected ::warning::"; else ok "$1"; fi
}
want_requests() { # want_requests <label> <expected count> <grep pattern>
  local n; n="$(grep -c -- "$3" "$LOG_FILE" 2>/dev/null || true)"
  if [ "$n" = "$2" ]; then ok "$1 ($3 x$n)"; else bad "$1 — want $2 '$3' got $n"; fi
}
# A create call's payload, as the fake API actually received it. `which` is
# first|last, because a rejected assignment retries and the two payloads differ.
want_create_field() { # want_create_field <label> <first|last> <jq filter> <expected>
  local got
  got="$(jq -r 'select(.path | endswith("/issues")) | .body' "$BODY_FILE" 2>/dev/null \
        | jq -sr "$2 | $3" 2>/dev/null)"
  if [ "$got" = "$4" ]; then ok "$1 ($2 create: $3 = $got)"
  else bad "$1 — want $2 create '$3' = '$4' got '$got'"; fi
}
# The same assertion for any other request that carries a body — the comment
# path's comment and its route-once assignment PATCH.
want_body_field() { # want_body_field <label> <path suffix> <first|last> <jq> <expected>
  local got
  got="$(jq -r --arg suf "$2" 'select(.path | endswith($suf)) | .body' "$BODY_FILE" 2>/dev/null \
        | jq -sr "$3 | $4" 2>/dev/null)"
  if [ "$got" = "$5" ]; then ok "$1 ($2 $3: $4 = $got)"
  else bad "$1 — want $2 $3 '$4' = '$5' got '$got'"; fi
}

echo "--- happy path: a new failure files an issue"
run no-existing-issues
want_exit      "new failure exits 0" 0
want_not_loud  "new failure is not a degrade"
want_requests  "new failure POSTs one issue" 1 "POST /repos/acme/widgets/issues"

echo
echo "--- ROUTING: the create carries a human, derived from GITHUB_REPOSITORY"
# Filed is not routed. An UNSUBSCRIBED owner is notified only when assigned,
# participating or @mentioned, so the create must carry the assignee itself —
# asserted against the payload the API RECEIVED, not against the exit code.
run no-existing-issues
want_create_field "create assigns the repository owner" last '.assignees | join(",")' "acme"
want_create_field "create @mentions them in the body"   last '.body | test("@acme")' "true"
want_not_warn     "a routed create warns about nothing"

echo
echo "--- ROUTING: CI_FAILURE_ASSIGNEE overrides the derived owner"
run no-existing-issues 'CI_FAILURE_ASSIGNEE=octocat'
want_exit         "explicit assignee exits 0" 0
want_create_field "create assigns the explicit login" last '.assignees | join(",")' "octocat"

echo
echo "--- ROUTING: an EMPTY CI_FAILURE_ASSIGNEE is a deliberate opt-out"
run no-existing-issues 'CI_FAILURE_ASSIGNEE='
want_exit         "opt-out exits 0" 0
want_create_field "opt-out assigns nobody" last '.assignees | length' "0"
want_not_warn     "an opt-out is not a degrade"

echo
echo "--- DEGRADE: a REJECTED assignment still files the alarm, warns, exits 0"
# GitHub rejects the whole create for one bad login. The issue is the alarm:
# losing it to a routing problem would be strictly worse than filing it
# unrouted, so this is the one path that warns instead of dying.
run assignee-rejected
want_exit         "rejected assignment still exits 0" 0
want_not_loud     "rejected assignment is NOT a hard failure"
want_warn         "rejected assignment warns that it was filed but not routed"
want_requests     "rejected assignment refiles the issue" 2 "POST /repos/acme/widgets/issues$"
want_create_field "the rejected attempt carried the assignee" first '.assignees | join(",")' "acme"
want_create_field "the refile carries none"                   last  '.assignees | length' "0"

echo
echo "--- DEGRADE: an assignment SILENTLY DROPPED by the API also warns"
run assignee-dropped
want_exit      "dropped assignment exits 0" 0
want_not_loud  "dropped assignment is NOT a hard failure"
want_warn      "dropped assignment warns that nobody is assigned"
want_requests  "dropped assignment files exactly one issue" 1 "POST /repos/acme/widgets/issues$"

echo
echo "--- idempotency: the SAME ongoing failure must not mint a second issue"
run issue-already-open
want_exit      "recurring failure exits 0" 0
want_requests  "recurring failure POSTs NO new issue" 0 "POST /repos/acme/widgets/issues$"
want_requests  "recurring failure comments instead" 1 "POST /repos/acme/widgets/issues/42/comments"

echo
echo "--- ROUTING on the COMMENT path: an UNASSIGNED open issue gets routed once"
# The path a chronic red actually takes. #5658 proves the defect it closes:
# open since 2026-07-22, 8 comments, every one from github-actions, nobody
# assigned — so the alarm kept firing at nobody. Assign AND @mention, both
# gated on the same zero-assignee test, so the assignment silences the mention.
run issue-already-open
want_exit        "unassigned existing issue exits 0" 0
want_not_loud    "routing an existing issue is not a degrade"
want_not_warn    "an accepted assignment warns about nothing"
want_requests    "the unassigned issue is assigned exactly once" 1 "PATCH /repos/acme/widgets/issues/42$"
want_body_field  "the PATCH assigns the derived owner" "/issues/42" last '.assignees | join(",")' "acme"
want_requests    "the comment is still posted" 1 "POST /repos/acme/widgets/issues/42/comments"
want_body_field  "the comment @mentions them too" "/comments" last '.body | test("@acme")' "true"
want_body_field  "the comment still reports the ongoing failure" "/comments" last '.body | test("Still failing")' "true"
want_requests    "routing an existing issue mints no duplicate" 0 "POST /repos/acme/widgets/issues$"

echo
echo "--- ROUTING on the COMMENT path: an ALREADY-ASSIGNED issue is left alone"
# Route ONCE. The crown fires 6-hourly; mentioning on every comment would be
# ~4 notifications a day forever, which is how an alarm gets muted by a human.
run issue-already-open-assigned
want_exit      "assigned existing issue exits 0" 0
want_not_warn  "no routing was attempted, so nothing warns"
want_requests  "an assigned issue is NOT re-assigned" 0 "PATCH"
want_requests  "an assigned issue still gets its comment" 1 "POST /repos/acme/widgets/issues/42/comments"
want_body_field "the comment does NOT nag with a mention" "/comments" last '.body | test("@acme")' "false"

echo
echo "--- ROUTING on the COMMENT path: CI_FAILURE_ASSIGNEE= opts out of it"
run issue-already-open 'CI_FAILURE_ASSIGNEE='
want_exit      "comment-path opt-out exits 0" 0
want_requests  "opt-out assigns nobody" 0 "PATCH"
want_not_warn  "an opt-out is not a degrade on the comment path either"

echo
echo "--- DEGRADE: a REJECTED assignment on the comment path warns, comment stands"
run assign-patch-rejected
want_exit        "rejected assignment on the comment path exits 0" 0
want_not_loud    "rejected assignment is NOT a hard failure"
want_warn        "rejected assignment warns that nobody is assigned"
want_requests    "the comment is posted anyway" 1 "POST /repos/acme/widgets/issues/42/comments"
want_body_field  "the mention survives the rejection" "/comments" last '.body | test("@acme")' "true"
want_body_field  "the comment names the HTTP status that rejected it" "/comments" last '.body | test("HTTP 422")' "true"

echo
echo "--- an unrelated escalated issue must not suppress this failure"
run unrelated-issue-open
want_exit      "different key still files" 0
want_requests  "different key POSTs its own issue" 1 "POST /repos/acme/widgets/issues$"

echo
echo "--- resolution: the matching escalated issue closes with a comment"
printf '%s\n' '{"open":true,"title":"CI failure: recovered-check [ESCALATED after 3 repeats]","labels":["ci-failure","ci-failure-escalated"]}' >"$STATE_FILE"
run sequence --resolve 'CI_FAILURE_KEY=recovered-check' "CI_FAILURE_DETAIL='The service recovered.'"
want_exit       "resolution exits 0" 0
want_requests   "resolution posts one comment" 1 '^POST .*/issues/42/comments$'
want_body_field "resolution comment carries the detail" '/comments' last '.body' 'The service recovered.'
want_body_field "resolution closes the matching issue" '/issues/42' last '.state' 'closed'
run sequence --resolve 'CI_FAILURE_KEY=recovered-check'
want_exit       "resolution with no open issue exits 0" 0
want_requests   "resolution with no open issue only checks for a match" 1 '^GET '
want_requests   "resolution with no open issue makes no writes" 0 '^P'

echo
echo "--- resolution: API errors leave the issue available for retry"
run resolution-comment-rejected --resolve
want_exit      "rejected resolution comment exits non-zero" 1
want_loud      "rejected resolution comment is loud"
want_requests  "rejected resolution comment prevents closing" 0 '^PATCH '
run close-rejected --resolve
want_exit      "rejected close exits non-zero" 1
want_loud      "rejected close is loud"
want_requests  "close was attempted once" 1 '^PATCH .*/issues/42$'

echo
echo "--- a same-titled PULL REQUEST must not be mistaken for the issue"
run only-a-pull-request
want_exit      "PR collision still files" 0
want_requests  "PR collision POSTs the issue" 1 "POST /repos/acme/widgets/issues$"
want_requests  "PR collision does NOT comment on the PR" 0 "/issues/7/comments"

echo
echo "--- mutation: remove the token → must degrade LOUDLY, never pass quietly"
run no-existing-issues 'GITHUB_TOKEN='
want_exit      "missing token exits non-zero" 1
want_loud      "missing token is LOUD"
want_requests  "missing token contacts no API" 0 "POST"

echo
echo "--- mutation: remove the repository → loud"
run no-existing-issues 'GITHUB_REPOSITORY='
want_exit      "missing repository exits non-zero" 1
want_loud      "missing repository is LOUD"

echo
echo "--- mutation: API 500 on lookup → loud, and no blind issue is filed"
run list-500
want_exit      "list 500 exits non-zero" 1
want_loud      "list 500 is LOUD"
want_requests  "list 500 files nothing blindly" 0 "POST"

echo
echo "--- mutation: API 422 on create → loud (a rejected file must not read as sent)"
run create-422
want_exit      "create 422 exits non-zero" 1
want_loud      "create 422 is LOUD"

echo
echo "--- mutation: API unreachable → loud"
run no-existing-issues "GITHUB_API_URL=http://127.0.0.1:1"
want_exit      "unreachable API exits non-zero" 1
want_loud      "unreachable API is LOUD"

echo
echo "---"
# ── redaction: credential shapes never reach the public issue body ──────────
run no-existing-issues CI_FAILURE_DETAIL="'step log: token=ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ab Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig BARKPARK_ADMIN_TOKEN=bp_supersecret_value_123 note: DB_PASSWORD=hunter22 harmless=keep-me'"
want_exit "redaction: the create still succeeds" 0
if grep -q 'ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ab' "$BODY_FILE"; then bad "redaction: a GitHub token reached the body"; else ok "redaction: GitHub token masked"; fi
if grep -q 'eyJhbGciOiJIUzI1NiJ9' "$BODY_FILE"; then bad "redaction: a Bearer value reached the body"; else ok "redaction: Bearer value masked"; fi
if grep -q 'bp_supersecret_value_123' "$BODY_FILE"; then bad "redaction: BARKPARK_ADMIN_TOKEN value reached the body"; else ok "redaction: *_TOKEN= value masked"; fi
if grep -q 'hunter22' "$BODY_FILE"; then bad "redaction: DB_PASSWORD value reached the body"; else ok "redaction: *_PASSWORD= value masked"; fi
# The diagnostic bounds the PRODUCER (grep -m1), it does not truncate it with a
# reader: this file runs under `set -o pipefail`, and `grep … | head -1` hands the
# producer SIGPIPE the instant it writes a second match — 141 out of a line whose
# only job is to say what went wrong. See scripts/pipefail-sigpipe-scan.sh.
if grep -q 'BARKPARK_ADMIN_TOKEN=\[REDACTED\]' "$BODY_FILE" && grep -q 'harmless=keep-me' "$BODY_FILE"; then ok "redaction: the key survives, the value does not, and plain text is untouched"; else bad "redaction: key/plain-text handling wrong: $(grep -o -m1 'BARKPARK_ADMIN_TOKEN[^ ]*' "$BODY_FILE") / $(grep -c 'harmless=keep-me' "$BODY_FILE")"; fi
# mutation: with redact() disabled the token MUST reach the body (proves the case can fail)
mut="$work/subject-unredacted.sh"; sed 's/^detail="\$(printf .%s. "\$detail" | redact)"$/: # redaction disarmed for the mutation/' "$SCRIPT" > "$mut"
if grep -q 'redaction disarmed' "$mut"; then
  SAVE_SCRIPT="$SCRIPT"; SCRIPT="$mut"; run no-existing-issues CI_FAILURE_DETAIL="'token=ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ab'"; SCRIPT="$SAVE_SCRIPT"
  if grep -q 'ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ab' "$BODY_FILE"; then ok "redaction mutation: without redact() the token reaches the body (the case can fail)"; else bad "redaction mutation: the disarmed subject still masked — the case is vacuous"; fi
else bad "redaction mutation: could not disarm redact() in the subject copy"; fi


echo
echo "--- PAGING: the lookup reads past the newest 100 open issues (task-58e95d67f56b86fb)"
# mk_pages <file> <filler count> <tail json> — <filler count> unrelated open
# issues (newest first), then the issues in <tail json> behind them.
mk_pages() {
  python3 - "$1" "$2" "$3" <<'MKPY'
import json, sys
out, n, tail = sys.argv[1], int(sys.argv[2]), json.loads(sys.argv[3])
rows = [{"number": 10000 - i, "title": "CI failure: filler-%d" % i,
         "assignees": [{"login": "acme"}], "labels": [{"name": "ci-failure"}]}
        for i in range(n)]
# Every real GitHub issue row carries created_at; the subject's tab-split
# extraction relies on it, so the fixture does too.
rows += tail
for r in rows:
    r.setdefault("created_at", "2026-09-01T00:00:00Z")
json.dump(rows, open(out, "w"))
MKPY
}
ESC_LABELS='[{"name":"ci-failure"},{"name":"ci-failure-escalated"}]'
pages_asked() { tr '\n' ' ' <"$PAGES_LOG" | sed 's/ $//'; }
prun() { : >"$PAGES_LOG"; run "$@"; }

# A plain open issue at position 151: the old lookup missed it and filed a
# duplicate. It must get the comment now.
mk_pages "$work/p-plain.json" 150 '[{"number":42,"title":"CI failure: proof-workflow","assignees":[{"login":"acme"}],"comments":1,"labels":[{"name":"ci-failure"}]}]'
prun "paged:$work/p-plain.json"
want_exit      "issue behind the newest 100: exits 0" 0
want_requests  "issue behind the newest 100: no duplicate is filed" 0 "POST /repos/acme/widgets/issues$"
want_requests  "issue behind the newest 100: it gets the comment" 1 "POST /repos/acme/widgets/issues/42/comments"
if [ "$(pages_asked)" = "1 2" ]; then ok "issue behind the newest 100: read pages 1 and 2, stopped on the short page"
else bad "issue behind the newest 100: pages asked '$(pages_asked)', want '1 2'"; fi

# --resolve finds it too: the old lookup exited 0 and closed nothing.
prun "paged:$work/p-plain.json" --resolve
want_exit      "resolve behind the newest 100: exits 0" 0
want_requests  "resolve behind the newest 100: closes it" 1 "PATCH /repos/acme/widgets/issues/42$"

# A non-escalated issue that reached the repeat threshold behind the newest 100
# escalates (it writes), it does not go quiet.
mk_pages "$work/p-due.json" 150 '[{"number":42,"title":"CI failure: proof-workflow","assignees":[{"login":"acme"}],"comments":3,"labels":[{"name":"ci-failure"}]}]'
prun "paged:$work/p-due.json"
want_exit      "due for escalation behind the newest 100: exits 0" 0
want_requests  "due for escalation behind the newest 100: escalates #42" 1 "PATCH /repos/acme/widgets/issues/42$"
want_requests  "due for escalation behind the newest 100: opens the escalation issue" 1 "POST /repos/acme/widgets/issues$"

# NO KEY GOES QUIET. The only open issue for the key is ESCALATED and buried
# behind the newest 100 — the live shape of deploy-production #13608. Matching
# it would silence the key; the report must file a fresh, routed issue that
# names the old one.
mk_pages "$work/p-buried.json" 150 '[{"number":42,"title":"CI failure: proof-workflow [ESCALATED after 3 repeats]","assignees":[{"login":"acme"}],"comments":4,"labels":'"$ESC_LABELS"'}]'
prun "paged:$work/p-buried.json"
want_exit         "buried escalated issue: exits 0" 0
want_requests     "buried escalated issue: a fresh issue is filed (the key is not silenced)" 1 "POST /repos/acme/widgets/issues$"
want_requests     "buried escalated issue: nothing is written to the buried issue" 0 "/issues/42"
want_create_field "buried escalated issue: the fresh issue is routed" last '.assignees | join(",")' "acme"
want_create_field "buried escalated issue: the fresh issue names #42" last '.body | test("#42")' "true"
if grep -q '^::notice title=CI failure: older escalated issue still open::.*#42' "$out"; then
  ok "buried escalated issue: a ::notice:: names #42"
else bad "buried escalated issue: no ::notice:: naming #42"; fi

# …and --resolve still closes it: closing can never silence anything.
prun "paged:$work/p-buried.json" --resolve
want_exit      "resolve a buried escalated issue: exits 0" 0
want_requests  "resolve a buried escalated issue: comments" 1 "POST /repos/acme/widgets/issues/42/comments"
want_requests  "resolve a buried escalated issue: closes it" 1 "PATCH /repos/acme/widgets/issues/42$"

# An escalated issue INSIDE the newest 100 keeps its silence, exactly as before.
mk_pages "$work/p-window.json" 50 '[{"number":42,"title":"CI failure: proof-workflow [ESCALATED after 3 repeats]","assignees":[{"login":"acme"}],"comments":4,"labels":'"$ESC_LABELS"'}]'
prun "paged:$work/p-window.json"
want_exit      "escalated inside the newest 100: exits 0" 0
want_requests  "escalated inside the newest 100: stays silent (no create)" 0 "POST /repos/acme/widgets/issues$"
want_requests  "escalated inside the newest 100: stays silent (no write at all)" 0 "^P"
if [ "$(pages_asked)" = "1" ]; then ok "a short first page: one list call, no page 2 asked"
else bad "a short first page: pages asked '$(pages_asked)', want '1'"; fi

# A newer plain issue beside the buried escalated one: the newest wins, as before.
mk_pages "$work/p-both.json" 120 '[{"number":43,"title":"CI failure: proof-workflow","assignees":[{"login":"acme"}],"comments":0,"labels":[{"name":"ci-failure"}]},{"number":42,"title":"CI failure: proof-workflow [ESCALATED after 3 repeats]","assignees":[],"comments":4,"labels":'"$ESC_LABELS"'}]'
prun "paged:$work/p-both.json"
want_requests  "newest match wins past 100: comment on #43" 1 "POST /repos/acme/widgets/issues/43/comments"
want_requests  "newest match wins past 100: no create" 0 "POST /repos/acme/widgets/issues$"

# Exactly 100 open: page 1 is full, so page 2 is asked and comes back empty.
mk_pages "$work/p-100.json" 100 '[]'
prun "paged:$work/p-100.json"
want_exit      "exactly 100 open, no match: exits 0" 0
want_requests  "exactly 100 open, no match: files one issue" 1 "POST /repos/acme/widgets/issues$"
if [ "$(pages_asked)" = "1 2" ]; then ok "exactly 100 open: page 2 asked, empty, stop"
else bad "exactly 100 open: pages asked '$(pages_asked)', want '1 2'"; fi
want_not_warn  "exactly 100 open: no truncation warning"

# MUTATION: let a report match escalated issues on every page. The buried
# case must then go silent and this check must see it — otherwise the
# "no key goes quiet" rows above are measuring nothing.
win_mut="$work/subject-no-window.sh"
sed 's/select(\$mode == "resolve" or \._page == 1 or (esc | not))/select(true)/' "$SCRIPT" >"$win_mut"
if ! cmp -s "$SCRIPT" "$win_mut"; then
  SAVE_SCRIPT="$SCRIPT"; SCRIPT="$win_mut"
  prun "paged:$work/p-buried.json"
  SCRIPT="$SAVE_SCRIPT"
  if [ "$(grep -c 'POST /repos/acme/widgets/issues$' "$LOG_FILE")" = 0 ]; then
    ok "window mutation: matching buried escalated issues silences the key (the rows above can fail)"
  else
    bad "window mutation: the disarmed subject still filed — the buried-escalation rows are VACUOUS"
  fi
else
  bad "window mutation: could not disarm the newest-100 window in the subject copy"
fi

echo
echo "--- PAGING CAP: 20 pages (2000 issues), then stop — the alarm is never dropped"
# 2050 open, the key's issue at position 2001: past the cap.
mk_pages "$work/p-cap.json" 2050 '[{"number":42,"title":"CI failure: proof-workflow","assignees":[{"login":"acme"}],"comments":0,"labels":[{"name":"ci-failure"}]}]'
prun "paged:$work/p-cap.json"
if [ "$(wc -l <"$PAGES_LOG" | tr -d ' ')" = 20 ]; then ok "cap: exactly 20 list calls, never page 21"
else bad "cap: $(wc -l <"$PAGES_LOG" | tr -d ' ') list calls, want 20"; fi
want_exit      "cap, report, no match in the window: exits 0 (the alarm is filed)" 0
want_requests  "cap, report, no match in the window: files a new issue" 1 "POST /repos/acme/widgets/issues$"
if grep -q '^::warning title=CI failure lookup truncated::' "$err"; then ok "cap, report: a ::warning:: says the read was truncated"
else bad "cap, report: no truncation ::warning::; stderr: $(head -c 200 "$err")"; fi
want_not_loud  "cap, report: not a hard failure"

prun "paged:$work/p-cap.json" --resolve
want_exit      "cap, resolve, no match in the window: exits 1" 1
want_loud      "cap, resolve, no match in the window: says it cannot prove nothing to close"
want_requests  "cap, resolve: closes nothing" 0 "^PATCH"

# A match INSIDE the capped window is used as usual, cap or not.
mk_pages "$work/p-cap-hit.json" 30 '[{"number":42,"title":"CI failure: proof-workflow","assignees":[{"login":"acme"}],"comments":0,"labels":[{"name":"ci-failure"}]}]'
python3 - "$work/p-cap-hit.json" <<'MKPY'
import json, sys
rows = json.load(open(sys.argv[1]))
rows += [{"number": 5000 - i, "title": "CI failure: tail-%d" % i, "created_at": "2026-09-01T00:00:00Z", "labels": [{"name": "ci-failure"}]} for i in range(2100)]
json.dump(rows, open(sys.argv[1], "w"))
MKPY
prun "paged:$work/p-cap-hit.json" --resolve
want_exit      "cap, resolve, match in the window: exits 0" 0
want_requests  "cap, resolve, match in the window: closes it" 1 "PATCH /repos/acme/widgets/issues/42$"
prun "paged:$work/p-cap-hit.json"
want_requests  "cap, report, match in the window: comments, no create" 1 "POST /repos/acme/widgets/issues/42/comments"
want_not_warn  "cap, report, match in the window: no truncation warning"

echo
echo "--- PAGING: a failed page 2 is loud and writes nothing"
# GitHub answers page 1 and fails page 2: the lookup is incomplete, so no
# blind create.
prun "paged-fail2:$work/p-plain.json"
want_exit      "page 2 fails: exits 1" 1
want_loud      "page 2 fails: loud"
want_requests  "page 2 fails: no blind create" 0 "^POST"
if grep -q 'page 2' "$err"; then ok "page 2 fails: the error names the page"
else bad "page 2 fails: the error does not name page 2"; fi
echo
echo "--- ESCALATION: N repeats collapse into ONE escalation, then SILENCE (task-5753ff3072d00b67)"
# WHY. Measured 2026-09-17 against the live repository: 18 open ci-failure
# issues carry 2782 automated comments between them; #11714 (crown-reconcile)
# alone carries 1283 in 31 days, and NONE of the 18 has a ledger row. The
# append path is unbounded, so this arm plants a real run of firings against a
# STATEFUL fake repository and counts what the API received.
#
# N is READ OUT OF THE SUBJECT, never retyped: a test that carries its own copy
# of the threshold passes when the subject's copy changes.
N="$(sed -n 's/^escalate_after=\([0-9][0-9]*\)$/\1/p' "$SCRIPT" | head -1)"
if [ -n "$N" ] && [ "$N" -gt 0 ] 2>/dev/null; then
  ok "escalation threshold read from the subject: escalate_after=$N (N > 0)"
else
  bad "escalation threshold: could not read a positive escalate_after= literal out of $SCRIPT (got '$N')"
  N=3
fi
# UPPER BOUND, because this arm plants N+3 REAL firings against a real socket.
# An escalate_after raised out of reach would not fail this suite, it would HANG
# it — a disarm experiment with escalate_after=999999 planted a million firings
# and had to be killed. A threshold nobody can sit through is itself the defect
# (the spiral is back), so name it rather than run it.
if [ "$N" -gt 25 ] 2>/dev/null; then
  bad "escalation threshold: escalate_after=$N is too high to be an escalation — $N repeat notifications IS the spiral this bounds. Cap it at 25."
  N=25
fi

# fire — one firing against the LIVE state file, appending to the shared logs.
# `run` truncates them, which would erase the very history this arm counts.
fire() {
  ( eval "GITHUB_API_URL=\"$API\" \
          GITHUB_SERVER_URL=https://github.test \
          GITHUB_TOKEN=fake-token \
          GITHUB_REPOSITORY=acme/widgets \
          GITHUB_WORKFLOW=proof-workflow \
          GITHUB_RUN_ID=555 \
          GITHUB_JOB=audit \
          GITHUB_EVENT_NAME=schedule \
          $* bash \"$SCRIPT\"" ) >>"$work/seq.out" 2>>"$work/seq.err"
  printf '%s\n' "$?" >>"$work/seq.codes"
}

# n_appends — "Still failing." comments the API actually received.
n_appends() { jq -r 'select(.path | endswith("/comments")) | .body.body' "$BODY_FILE" 2>/dev/null | grep -c '^Still failing' || true; }
n_esc_comments() { jq -r 'select(.path | endswith("/comments")) | .body.body' "$BODY_FILE" 2>/dev/null | grep -c 'no further automated comments' || true; }
n_esc_issues() { jq -r 'select(.path | endswith("/issues")) | .body.title' "$BODY_FILE" 2>/dev/null | grep -c '^CI escalation:' || true; }
n_parent_creates() { jq -r 'select(.path | endswith("/issues")) | .body.title' "$BODY_FILE" 2>/dev/null | grep -c '^CI failure: proof-workflow$' || true; }

sequence() { # sequence <total firings> — replays a cold repository from scratch
  printf 'sequence' >"$MODE_FILE"
  printf '{"open":false}' >"$STATE_FILE"
  : >"$LOG_FILE"; : >"$BODY_FILE"
  : >"$work/seq.out"; : >"$work/seq.err"; : >"$work/seq.codes"
  local i=0
  while [ "$i" -lt "$1" ]; do fire; i=$((i+1)); done
}

# N+3 firings: 1 create, then the appends, then the escalation, then the
# firings that must write NOTHING. This spans the N+2 point the row names and
# keeps going, because "stops appending" is only observable AFTER it stops.
total=$((N + 3))
sequence "$total"
echo "    planted $total consecutive failures on one key (escalate_after=$N)"
if [ "$(n_parent_creates)" = 1 ]; then ok "escalation: the FIRST failure opened exactly one issue (D8 — the alert can still fire)"
else bad "escalation: want 1 create of 'CI failure: proof-workflow', got $(n_parent_creates)"; fi
if [ "$(n_appends)" = "$N" ]; then ok "escalation: exactly N=$N 'Still failing.' appends over $total firings"
else bad "escalation: want $N appends, got $(n_appends) over $total firings"; fi
if [ "$(n_esc_comments)" = 1 ]; then ok "escalation: exactly ONE escalation comment"
else bad "escalation: want 1 escalation comment, got $(n_esc_comments)"; fi
if [ "$(n_esc_issues)" = 1 ]; then ok "escalation: exactly ONE 'CI escalation:' issue opened per key"
else bad "escalation: want 1 escalation issue, got $(n_esc_issues)"; fi
if ! grep -q '[^0]' "$work/seq.codes"; then ok "escalation: every firing exited 0"
else bad "escalation: a firing exited non-zero: $(tr '\n' ' ' <"$work/seq.codes") / $(grep '^::error' "$work/seq.err" | head -1)"; fi
# The retitle: count, age and the latest run URL all land on the issue itself.
#
# CAPTURE, THEN MATCH — never `jq … | grep -q`. `grep -q` exits on its first hit,
# jq takes SIGPIPE, and under `set -o pipefail` the pipeline returns 141, so a
# TRUE assertion reads FALSE. It is a race on the pipe buffer, so it fails
# intermittently and on the big payloads only: two of these arms failed exactly
# that way on their first run. Every match below is a glob against a captured
# string, which has no pipeline to poison.
has() { # has <haystack> <needle>
  case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac
}
esc_patch_title="$(jq -r 'select(.path == "/repos/acme/widgets/issues/42") | .body.title // empty' "$BODY_FILE" 2>/dev/null)"
esc_patch_body="$(jq -r 'select(.path == "/repos/acme/widgets/issues/42") | .body.body // empty' "$BODY_FILE" 2>/dev/null)"
esc_comment_body="$(jq -r 'select(.path | endswith("/comments")) | .body.body' "$BODY_FILE" 2>/dev/null)"
seq_err="$(cat "$work/seq.err" 2>/dev/null)"
if has "$esc_patch_title" "ESCALATED after $N repeats"; then
  ok "escalation: the issue is retitled with the repeat count"
else bad "escalation: the retitle does not carry the count: '$esc_patch_title'"; fi
if has "$esc_patch_body" "first seen:" && has "$esc_patch_body" "actions/runs/555"; then
  ok "escalation: the rewritten body carries the first-seen age and the latest run URL"
else bad "escalation: the rewritten body is missing the age or the run URL"; fi
if has "$esc_comment_body" "@acme"; then
  ok "escalation: the escalation comment @-mentions the assignee"
else bad "escalation: the escalation comment does not @-mention the assignee"; fi
# NO SILENT SUCCESS. Barkpark's intake drops Bot senders (Intake.bot_sender?/1),
# so the escalation issue mints no gh-<n> row. The comment must SAY that.
if has "$esc_comment_body" "LEDGER: NOT ADOPTED"; then
  ok "escalation: the comment states the ledger does NOT adopt it (bot-sender drop), rather than implying a mirror"
else bad "escalation: the escalation comment does not disclose the ledger drop"; fi
if has "$seq_err" "NO ledger row was created"; then
  ok "escalation: the run log warns that no ledger row was created"
else bad "escalation: no ::warning:: about the missing ledger row"; fi

echo
echo "--- ESCALATION: the alert can STILL fire after a key has escalated (D8)"
# The escalated issue is closed (or the key is new): state goes cold and the
# very next failure must open a fresh issue. An escalation that permanently
# silences a key would be a worse defect than the spiral it replaces.
: >"$BODY_FILE"; : >"$LOG_FILE"; : >"$work/seq.err"; : >"$work/seq.codes"
printf '{"open":false}' >"$STATE_FILE"
fire
if [ "$(n_parent_creates)" = 1 ]; then ok "post-escalation: a first failure on a cold key opens an issue again"
else bad "post-escalation: want 1 create, got $(n_parent_creates)"; fi
if [ "$(n_appends)" = 0 ]; then ok "post-escalation: it is a create, not an append"
else bad "post-escalation: it appended instead of creating"; fi

echo
echo "--- MUTATION: disarm the escalation arm → this suite must go RED"
# Raising the threshold out of reach is the smallest disarm that leaves the
# script otherwise identical. The counts above must then fail; if they do not,
# they were measuring nothing.
esc_mut="$work/subject-no-escalation.sh"
sed 's/^escalate_after=[0-9][0-9]*$/escalate_after=999999/' "$SCRIPT" >"$esc_mut"
if grep -q '^escalate_after=999999$' "$esc_mut"; then
  SAVE_SCRIPT="$SCRIPT"; SCRIPT="$esc_mut"
  sequence "$total"
  SCRIPT="$SAVE_SCRIPT"
  mut_appends="$(n_appends)"; mut_esc="$(n_esc_issues)"
  if [ "$mut_appends" != "$N" ] && [ "$mut_esc" = 0 ]; then
    ok "escalation mutation: disarmed, the subject appends $mut_appends times (not $N) and escalates 0 times — the arm can fail"
  else
    bad "escalation mutation: the disarmed subject still looks escalated (appends=$mut_appends escalations=$mut_esc) — the arm is VACUOUS"
  fi
else
  bad "escalation mutation: could not raise escalate_after in the subject copy"
fi

echo
echo "--- main-gate-watch reporter wiring (task-d1d19ca64ddd2f59) ---"
# WHY THIS ARM LIVES HERE. main-gate-watch.yml concluded FAILURE on NINE
# consecutive main runs (34710221041 .. 34749744107, 2026-09-12T18:07Z ..
# 2026-09-13T09:34Z) and reached nobody, because it had no reporter job wired to
# THIS script. The fix is three reporter jobs, and what has to stay true about
# them is a property of the WORKFLOW FILE, not of this script's runtime — so it
# is checked by PARSING the YAML. Every `needs:`, `if:` and `env:` below is read
# out of the file; nothing about the guards is retyped into this test. The
# scenario table then evaluates each reporter's real `if:` expression under the
# job results a fault / a scream / an absence / a green / a cancelled / a
# not-on-main run actually produce, so "fires for a fault, not for a green" is
# measured rather than asserted.
cat >"$work/mgw-reporter-wiring.py" <<'MGWPY'
import re, sys, yaml

wf_path = sys.argv[1]
wf = yaml.safe_load(open(wf_path))
jobs = wf["jobs"]
fail = []


def chk(cond, msg):
    if cond:
        print("  ok   " + msg)
    else:
        fail.append(msg)
        print("  BAD  " + msg)


# The three reporters, one per failing OUTCOME this workflow can produce.
REPORTERS = ["report-main-gate-watch-fault",
             "report-main-gate-watch-scream",
             "report-main-verdict-presence"]
for r in REPORTERS:
    chk(r in jobs, "workflow declares job %s" % r)
if fail:
    print("CANNOT READ: a reporter job is missing from %s" % wf_path)
    sys.exit(1)

keys = {}
for r in REPORTERS:
    j = jobs[r]
    last = j["steps"][-1] or {}
    env = last.get("env", {}) or {}
    perms = j.get("permissions", {}) or {}
    run = last.get("run", "") or ""
    chk(run.strip() == "bash scripts/file-ci-failure-issue.sh",
        "%s runs the filer verbatim" % r)
    chk(perms.get("issues") == "write",
        "%s carries JOB-LEVEL issues: write" % r)
    chk(bool(env.get("CI_FAILURE_KEY")), "%s sets CI_FAILURE_KEY" % r)
    chk(len((env.get("CI_FAILURE_DETAIL") or "").strip()) > 100,
        "%s sets a substantive CI_FAILURE_DETAIL" % r)
    # The filer reads GITHUB_TOKEN and nothing else — GH_TOKEN is the known slip.
    chk("GITHUB_TOKEN" in env, "%s sets GITHUB_TOKEN (not GH_TOKEN)" % r)
    keys[r] = env.get("CI_FAILURE_KEY")
chk(len(set(keys.values())) == len(REPORTERS),
    "the three CI_FAILURE_KEYs are DISTINCT (dedupe is per key): %s"
    % sorted(set(keys.values())))

# `issues: write` must never be granted workflow-wide: that would re-scope the
# breakglass-token jobs above it.
chk("issues" not in (wf.get("permissions", {}) or {}),
    "no top-level issues: grant was added")


def ancestors(job, seen=None):
    seen = seen if seen is not None else set()
    # `needs:` is a STRING when a job names exactly one dependency and a LIST
    # otherwise — main-gate-watch uses the string form. Iterating the string
    # walks its CHARACTERS and raises KeyError: 'm'; this test caught exactly
    # that on its first run, which is why the normalisation is spelled out.
    needs = jobs[job].get("needs") or []
    if isinstance(needs, str):
        needs = [needs]
    for n in needs:
        if n not in seen:
            seen.add(n)
            ancestors(n, seen)
    return seen


def evaluate(job, results, ref):
    """True when GitHub would RUN this job — its `if:` read from the file."""
    anc = ancestors(job)
    expr = str(jobs[job].get("if", "true")).strip()
    for term in [t.strip() for t in re.split(r"&&", expr)]:
        if term in ("true", "always()"):
            v = True
        elif term == "failure()":
            v = any(results.get(a) == "failure" for a in anc)
        elif term == "success()":
            v = all(results.get(a) == "success" for a in anc)
        elif term == "cancelled()":
            v = any(results.get(a) == "cancelled" for a in anc)
        else:
            m = re.match(r"^(\S+)\s*(==|!=)\s*'([^']*)'$", term)
            if not m:
                raise SystemExit(
                    "CANNOT READ: unparseable if-term %r in %s" % (term, job))
            lhs, op, lit = m.groups()
            n = re.match(r"^needs\.([A-Za-z0-9_-]+)\.result$", lhs)
            if n:
                actual = results.get(n.group(1))
            elif lhs == "github.ref":
                actual = ref
            elif lhs == "github.event_name":
                actual = results.get("__event", "schedule")
            else:
                raise SystemExit(
                    "CANNOT READ: unknown operand %r in %s" % (lhs, job))
            v = (actual == lit) if op == "==" else (actual != lit)
        if not v:
            return False
    return True


MAIN = "refs/heads/main"
S = "success"
SCENARIOS = [
    # rc 3: the fault job reds and SKIPS its sibling (that sibling's own `if:`
    # excludes rc 3), so only the fault key may be filed.
    ("CONFIGURATION FAULT on main", MAIN,
     {"main-gate-watch-fault": "failure", "main-gate-watch": "skipped",
      "main-verdict-presence": S},
     {"report-main-gate-watch-fault"}),
    # rc 1: the watch screams about main's tip.
    ("scream on main", MAIN,
     {"main-gate-watch-fault": S, "main-gate-watch": "failure",
      "main-verdict-presence": S},
     {"report-main-gate-watch-scream"}),
    ("verdict absence on main", MAIN,
     {"main-gate-watch-fault": S, "main-gate-watch": S,
      "main-verdict-presence": "failure"},
     {"report-main-verdict-presence"}),
    ("green on main files NOTHING", MAIN,
     {"main-gate-watch-fault": S, "main-gate-watch": S,
      "main-verdict-presence": S},
     set()),
    # failure() is FALSE for cancelled, deliberately: a run collapsed by the
    # concurrency group executed nothing and has nothing to report.
    ("cancelled on main files NOTHING", MAIN,
     {"main-gate-watch-fault": "cancelled", "main-gate-watch": "cancelled",
      "main-verdict-presence": "cancelled"},
     set()),
    # workflow_dispatch is dispatchable against ANY ref; a topic-branch debug run
    # already has a human attached and must mint no public issue. (The schedule
    # arm can only ever run on the default branch, so the guard passes there.)
    ("scream on a NON-main dispatch files NOTHING", "refs/heads/topic",
     {"main-gate-watch-fault": S, "main-gate-watch": "failure",
      "main-verdict-presence": S},
     set()),
]

for label, ref, results, expected in SCENARIOS:
    fired = set(r for r in REPORTERS if evaluate(r, results, ref))
    chk(fired == expected,
        "%s -> fires %s (expected %s)"
        % (label, sorted(fired) or "nothing", sorted(expected) or "nothing"))

print("mgw reporter wiring: %d failed" % len(fail))
sys.exit(1 if fail else 0)
MGWPY

MGW_WF=".github/workflows/main-gate-watch.yml"
if python3 "$work/mgw-reporter-wiring.py" "$MGW_WF" >"$work/mgw.out" 2>&1; then
  cat "$work/mgw.out"
  ok "mgw wiring: the parsed guards fire on fault/scream/absence and NOT on green/cancelled/non-main"
else
  cat "$work/mgw.out" >&2
  bad "mgw wiring: see the BAD lines above"
fi

# MUTATION: strip the ref guard from the reporters. The non-main scenario must
# then fire and this arm must go RED — a scenario table that stays green under a
# disarmed guard is measuring nothing.
mgw_mut="$work/main-gate-watch.mutated.yml"
sed "s/github\.ref == 'refs\/heads\/main'/true/g" "$MGW_WF" >"$mgw_mut"
if [ "$(grep -c "github.ref == 'refs/heads/main'" "$mgw_mut")" = 0 ] \
   && [ "$(grep -c "github.ref == 'refs/heads/main'" "$MGW_WF")" -ge 3 ]; then
  if python3 "$work/mgw-reporter-wiring.py" "$mgw_mut" >"$work/mgw-mut.out" 2>&1; then
    bad "mgw mutation: the ref guard was stripped and the arm STILL passed — vacuous"
  elif grep -q 'NON-main dispatch' "$work/mgw-mut.out"; then
    ok "mgw mutation: stripping the ref guard reds this arm on the non-main scenario (the case can fail)"
  else
    bad "mgw mutation: reddened, but not on the non-main scenario: $(grep BAD "$work/mgw-mut.out" | head -3)"
  fi
else
  bad "mgw mutation: could not disarm the ref guard in the workflow copy"
fi

harness_finish "file-ci-failure-issue.test.sh"
