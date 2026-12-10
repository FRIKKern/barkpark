#!/usr/bin/env bash
# CLI RELEASE CADENCE GATE — is the shipped `bp` source newer than its newest release tag?
#
# Row pds-bl-w49-cli-release-cadence-gate (PDS-D711). The CLI is distributed as a
# tagged binary: `curl -fsSL .../install-cli.sh | sh` resolves the newest
# `cli-v*` GitHub RELEASE (install-cli.sh:31-41 prefers `/releases?per_page=30`,
# falling back to the `releases/latest` redirect), and cli-release.yml only ever
# cuts such a release FROM a `cli-v*` tag push. So everything a `curl|sh` user
# runs is the tree AT THAT TAG. Nothing
# measured whether the shipped source had moved past it, and the first time that
# mattered a fix to the go:embed'ed installer sat on main, unreleased, for weeks
# while every fresh install kept getting the pre-fix bytes.
#
# THE ORACLE IS PURE GIT AND OFFLINE. No network, no `gh`, no release feed, no
# `strings` on a downloaded binary: newest `cli-v*` tag by VERSION sort, then
# `git rev-list --count <tag>..HEAD -- <scope>`. Non-zero means the shipped
# assets moved and no tag carried them to a user. THE REPAIR IS A TAG — the
# cli-v namespace has no immutability wall (unlike npm), so cutting the next
# cli-v<semver> is both the fix and the only fix.
#
# WHY THE SCOPE IS `internal/cli/setup/assets` AND NOT `internal/cli`.
# Measured on origin/main 5d1be5f1f (2026-09-11), newest tag cli-v1.21.0:
#     internal/cli/setup/assets  ->   3 commits   <- this gate's scope
#     internal/cli               -> 118 commits   <- what a wider gate would see
# A gate scoped to `internal/cli` reds on essentially every commit to the CLI,
# and a gate that is red on every PR is not a gate: it is a red that gets muted,
# then weakened, then deleted. `internal/cli/setup/assets` is DISPOSABLE in the
# precise sense the row demands — it is two files (assets.go and the go:embed'ed
# deploy.sh) that change a handful of times per release cycle, so its count
# returns to zero the moment a tag is cut and STAYS zero for most of a cycle.
# That is what makes "red" mean "cut a tag", instead of "yes, the CLI changed".
#
# The scheduled workflow runs --report-drift to report drift and resolve its
# issue when a release restores cadence. Successful issue handling returns 0.
#
# EXITS: 0 in cadence or drift reported · 1 DRIFT in the offline mode
# · 2 instrument fault (for example, no visible tags or issue delivery failed).
#
# Self-check: `bash scripts/cli-release-cadence-gate.sh --selftest` drives both
# directions against scratch repos in a tmpdir. It is a SUBCOMMAND, not a
# separate *_test.sh, so it needs no harness registration to stay reachable.

set -euo pipefail

SCOPE="${CLI_CADENCE_SCOPE:-internal/cli/setup/assets}"
REPO="${CLI_CADENCE_REPO:-.}"
REF="${CLI_CADENCE_REF:-HEAD}"
TAG_GLOB="${CLI_CADENCE_TAG_GLOB:-cli-v*}"

die_instrument() {
  echo "::error title=cli release cadence gate: instrument fault::$1"
  echo "cli-release-cadence-gate: INSTRUMENT FAULT — $1" >&2
  exit 2
}

# run_gate [repo] [mode] — the repo argument exists for --selftest, which must be able
# to point the SAME code path at a scratch repo. Overriding CLI_CADENCE_REPO as
# a command prefix cannot work: $REPO is bound once, at script start.
run_gate() {
  local REPO="${1:-$REPO}"
  local mode="${2:-}"
  local drift_key=cli-release-cadence-drift
  git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 \
    || die_instrument "$REPO is not a git repository, so this gate measured nothing."

  # ANTI-VACUITY 1 — the tag set. A shallow checkout (actions/checkout's default
  # fetch-depth: 1) fetches NO tags, and "newest tag" would then be the empty
  # string: `git rev-list --count ..HEAD` over an empty left side counts every
  # commit ever, or the command errors. Either way a caller that swallowed it
  # would read as informative. Refuse instead, and name the fix.
  local tags newest count release_commit
  tags="$(git -C "$REPO" tag -l "$TAG_GLOB" --sort=v:refname)" \
    || die_instrument "could not list release tags in $REPO."
  if [ -z "$tags" ]; then
    die_instrument "no tag matches '$TAG_GLOB' in $REPO. Either the release namespace was renamed, or this is a shallow/tagless checkout — in CI that means the checkout step needs 'fetch-depth: 0'. A cadence gate with no tag to compare against cannot be green."
  fi
  newest="$(printf '%s\n' "$tags" | tail -1)"

  # ANTI-VACUITY 2 — the corpus. If the scope path is renamed or deleted,
  # `rev-list -- <gone path>` counts 0 and the gate goes permanently, silently
  # green over nothing. Same failure shape deploy-harnesses.yml's MIN_FILES floor
  # exists to refuse. Re-point the scope DELIBERATELY; do not let a green be how
  # you find out the CLI's shipped assets moved house.
  if ! git -C "$REPO" cat-file -e "$REF:$SCOPE" 2>/dev/null; then
    die_instrument "the scope path '$SCOPE' does not exist at $REF. A count of 0 over a path that is gone is not 'in cadence', it is a gate that stopped looking. Re-point CLI_CADENCE_SCOPE in this script."
  fi

  count="$(git -C "$REPO" rev-list --count "$newest..$REF" -- "$SCOPE")" \
    || die_instrument "could not count commits under $SCOPE between $newest and $REF."
  release_commit="$(git -C "$REPO" show -s --abbrev=9 --format='%h, %cs' "$newest^{commit}")" \
    || die_instrument "could not read the commit for $newest."

  echo "cli-release-cadence-gate"
  echo "  newest tag ($TAG_GLOB)   : $newest ($release_commit)"
  echo "  scope                  : $SCOPE"
  echo "  commits since that tag : $count   ($newest..$REF -- $SCOPE)"

  if [ "$count" -eq 0 ]; then
    echo "  VERDICT: IN CADENCE — everything under $SCOPE that exists on $REF also shipped in $newest."
    if [ "$mode" = "--report-drift" ]; then
      CI_FAILURE_KEY="$drift_key" CI_FAILURE_DETAIL="Tag \`$newest\` restored CLI release cadence." \
        bash "$(dirname "$0")/file-ci-failure-issue.sh" --resolve \
        || die_instrument "could not resolve release drift after $newest."
    fi
    return 0
  fi

  echo "  commits a curl|sh user does NOT have:"
  git -C "$REPO" log --oneline "$newest..$REF" -- "$SCOPE" | sed 's/^/    /' \
    || die_instrument "could not list commits under $SCOPE between $newest and $REF."
  local owed_tag="a cli-v release after $newest"
  if [[ "$newest" =~ ^cli-v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    owed_tag="cli-v${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((10#${BASH_REMATCH[3]} + 1))"
  fi
  local detail="$count commit(s) under $SCOPE landed after $newest. Cut $owed_tag to ship the updated setup assets. The cli-release workflow publishes the release on the tag push."
  echo "::warning title=bp CLI release cadence::$detail"
  echo "  VERDICT: DRIFT — $owed_tag is owed."

  if [ "$mode" != "--report-drift" ]; then
    return 1
  fi

  CI_FAILURE_KEY="$drift_key" CI_FAILURE_DETAIL="$detail" \
    bash "$(dirname "$0")/file-ci-failure-issue.sh" \
    || die_instrument "could not report release drift for $owed_tag."
}

# ---------------------------------------------------------------------------
# --selftest: both directions, against scratch repos. Offline, no network, and
# it never touches the repo it guards.
# ---------------------------------------------------------------------------
selftest() {
  local rc fails=0 out
  # NOT `local`: the EXIT trap below runs after this function's frame is gone,
  # and a local $tmp there is an unbound-variable crash under `set -u`.
  SELFTEST_TMP="$(mktemp -d)"
  local tmp="$SELFTEST_TMP"
  trap 'rm -rf "$SELFTEST_TMP"' EXIT
  # Exercise the gate and the real notifier against a synthetic GitHub API.
  cp -f "$0" "$tmp/cadence.sh"
  cp -f "$(dirname "$0")/file-ci-failure-issue.sh" "$tmp/"
  cat > "$tmp/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
body=''
while [ "$#" -gt 1 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    -o) response="$2"; shift ;;
    -d) body="$(jq -c . <<< "$2")"; shift ;;
  esac
  shift
done
path="${1#https://api.example.invalid/repos/example/repo/issues}"
printf '%s %s %s\n' "$method" "$path" "$body" >> "$SELFTEST_REQUESTS"
case "$method $path" in
  'GET ?state=open&labels=ci-failure&per_page=100')
    case "$SELFTEST_API" in
      open|close-fails)
        printf '%s\n' '[{"number":42,"title":"CI failure: cli-release-cadence-drift [ESCALATED after 3 repeats]","labels":[{"name":"ci-failure-escalated"}]}]' > "$response" ;;
      *)
        printf '%s\n' '[{"number":7,"title":"CI failure: cli-release-cadence"}]' > "$response" ;;
    esac
    printf 200 ;;
  'POST ')
    printf '{"number":42}' > "$response"
    if [ "$SELFTEST_API" = report-fails ]; then printf 500; else printf 201; fi ;;
  'POST /42/comments')
    printf '{"id":1}' > "$response"
    printf 201 ;;
  'PATCH /42')
    printf '{}' > "$response"
    if [ "$SELFTEST_API" = close-fails ]; then printf 500; else printf 200; fi ;;
  *) printf 404 ;;
esac
EOF
  chmod +x "$tmp/curl"
  local requests="$tmp/requests"

  run_check() { # <repo> <API fixture> [--report-drift]
    : > "$requests"
    PATH="$tmp:$PATH" SELFTEST_REQUESTS="$requests" SELFTEST_API="$2" \
      GITHUB_API_URL=https://api.example.invalid GITHUB_REPOSITORY=example/repo \
      GITHUB_TOKEN=fake-token CI_FAILURE_LABEL=ci-failure CI_FAILURE_ASSIGNEE= \
      CLI_CADENCE_REPO="$1" bash "$tmp/cadence.sh" "${@:3}"
  }

  mk_repo() { # $1 = dir
    local d="$1"
    mkdir -p "$d/internal/cli/setup/assets"
    git -C "$d" init -q
    git -C "$d" config user.email selftest@example.invalid
    git -C "$d" config user.name selftest
    git -C "$d" config commit.gpgsign false
    printf 'a\n' > "$d/internal/cli/setup/assets/deploy.sh"
    printf 'other\n' > "$d/internal/cli/other.go"
    git -C "$d" add -A
    git -C "$d" commit -qm "base"
  }

  judge() { # $1 = label, $2 = expected rc, $3 = actual rc, $4 = output
    if [ "$2" = "$3" ]; then
      echo "  ok   $1 (exit $3)"
    else
      echo "  FAIL $1 — expected exit $2, got $3"
      printf '%s\n' "$4" | sed 's/^/       /'
      fails=$((fails + 1))
    fi
  }

  echo "cli-release-cadence-gate --selftest"

  # A — tagged tip, nothing after it: GREEN.
  mk_repo "$tmp/a"
  git -C "$tmp/a" tag cli-v1.0.0
  out="$(run_check "$tmp/a" open 2>&1)" && rc=0 || rc=$?
  [ ! -s "$requests" ] || rc=unexpected-api-call
  judge "in-cadence repo is green" 0 "$rc" "$out"

  # B — one commit in scope after the tag. The offline oracle reports drift
  # with exit 1, and CI files an issue and returns 0.
  cp -R "$tmp/a" "$tmp/b"
  printf 'b\n' >> "$tmp/b/internal/cli/setup/assets/deploy.sh"
  git -C "$tmp/b" commit -qam "asset change after the tag"
  out="$(run_check "$tmp/b" empty 2>&1)" && rc=0 || rc=$?
  [ ! -s "$requests" ] || rc=unexpected-api-call
  judge "offline check identifies drift" 1 "$rc" "$out"
  out="$(run_check "$tmp/b" empty --report-drift 2>&1)" && rc=0 || rc=$?
  judge "reporting cadence drift stays green" 0 "$rc" "$out"
  if [ "$(wc -l < "$requests")" -eq 2 ] &&
    grep -q '^GET ' "$requests" &&
    grep -Eq '^POST  .*"title":"CI failure: cli-release-cadence-drift".*Cut cli-v1\.0\.1 ' "$requests"; then
    echo "  ok   drift files one issue with its own key and the owed tag"
  else
    echo "  FAIL expected one drift issue naming cli-v1.0.1"
    cat "$requests"
    fails=$((fails + 1))
  fi

  # C — DISCRIMINATION. A commit OUTSIDE the scope must NOT red, or the gate is
  # just "the CLI changed" and is the always-red c1 forbids.
  cp -R "$tmp/a" "$tmp/c"
  printf 'c\n' >> "$tmp/c/internal/cli/other.go"
  git -C "$tmp/c" commit -qam "non-asset CLI change after the tag"
  out="$(run_check "$tmp/c" empty 2>&1)" && rc=0 || rc=$?
  [ ! -s "$requests" ] || rc=unexpected-api-call
  judge "a post-tag commit OUTSIDE the scope stays green" 0 "$rc" "$out"

  # D — VERSION SORT, not lexical. `sort`/refname order puts cli-v1.9.0 AFTER
  # cli-v1.21.0 and the gate would compare against a tag five releases old,
  # reporting drift that is not there (or hiding drift that is).
  cp -R "$tmp/a" "$tmp/d"
  git -C "$tmp/d" tag cli-v1.9.0
  git -C "$tmp/d" tag cli-v1.21.0
  out="$(run_check "$tmp/d" empty 2>&1)" && rc=0 || rc=$?
  if [ "$rc" -eq 0 ] && [ ! -s "$requests" ] &&
    grep -Fq "newest tag (cli-v*)   : cli-v1.21.0" <<< "$out"; then
    echo "  ok   version sort picks cli-v1.21.0 over cli-v1.9.0"
  else
    echo "  FAIL version sort picked the wrong tag (lexical order would say cli-v1.9.0)"
    printf '%s\n' "$out" | sed 's/^/       /'
    fails=$((fails + 1))
  fi

  # E — NO TAGS AT ALL (the shallow-checkout shape): exit 2, never 0.
  mk_repo "$tmp/e"
  out="$(run_check "$tmp/e" empty --report-drift 2>&1)" && rc=0 || rc=$?
  [ ! -s "$requests" ] || rc=unexpected-api-call
  judge "a tagless (shallow) checkout is an INSTRUMENT FAULT, not a green" 2 "$rc" "$out"

  # F — THE CORPUS EVAPORATES: scope path gone => exit 2, never a vacuous 0.
  cp -R "$tmp/a" "$tmp/f"
  git -C "$tmp/f" rm -rq internal/cli/setup/assets
  git -C "$tmp/f" commit -qm "assets moved house"
  out="$(run_check "$tmp/f" empty --report-drift 2>&1)" && rc=0 || rc=$?
  [ ! -s "$requests" ] || rc=unexpected-api-call
  judge "a vanished scope path is an INSTRUMENT FAULT, not a green" 2 "$rc" "$out"

  out="$(run_check "$tmp/b" report-fails --report-drift 2>&1)" && rc=0 || rc=$?
  grep -q '^POST  ' "$requests" || rc=missing-report-attempt
  judge "a failed drift notification is an INSTRUMENT FAULT" 2 "$rc" "$out"

  git -C "$tmp/b" tag cli-v1.0.1
  out="$(run_check "$tmp/b" open --report-drift 2>&1)" && rc=0 || rc=$?
  if [ "$(wc -l < "$requests")" -ne 3 ] ||
    ! grep -Fxq 'POST /42/comments {"body":"Tag `cli-v1.0.1` restored CLI release cadence."}' "$requests" ||
    ! grep -Fxq 'PATCH /42 {"state":"closed","state_reason":"completed"}' "$requests"; then
    rc=missing-resolution
  fi
  judge "the new tag resolves the open drift issue" 0 "$rc" "$out"

  out="$(run_check "$tmp/b" empty --report-drift 2>&1)" && rc=0 || rc=$?
  if [ "$(wc -l < "$requests")" -ne 1 ] || ! grep -q '^GET ' "$requests"; then
    rc=unexpected-api-calls
  fi
  judge "in cadence with no drift issue makes no GitHub writes" 0 "$rc" "$out"

  out="$(run_check "$tmp/b" close-fails --report-drift 2>&1)" && rc=0 || rc=$?
  grep -q '^PATCH /42 ' "$requests" || rc=missing-close-attempt
  judge "a failed close is an INSTRUMENT FAULT" 2 "$rc" "$out"

  if [ "$fails" -ne 0 ]; then
    echo "cli-release-cadence-gate --selftest: $fails check(s) FAILED"
    return 1
  fi
  echo "cli-release-cadence-gate --selftest: 12/12 checks passed"
  return 0
}

case "${1-}" in
  --selftest) selftest ;;
  --report-drift) run_gate "$REPO" --report-drift ;;
  "") run_gate ;;
  -h | --help)
    sed -n '2,40p' "$0"
    ;;
  *)
    echo "usage: $0 [--report-drift | --selftest]" >&2
    exit 64
    ;;
esac
