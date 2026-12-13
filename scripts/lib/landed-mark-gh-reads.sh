# shellcheck shell=bash disable=SC2034  # the FALLBACK_* globals are read by landed-mark.sh, which sources this
# landed-mark-gh-reads.sh — the two GitHub REST reads of scripts/landed-mark.sh:
# the PR a landed sha belongs to (the PR-body fallback) and that PR's changed
# paths. Sourced by landed-mark.sh, which owns every variable used here
# (FIXTURE_DIR, REPO_SLUG, MAX_FILE_PAGES, PYHELPER) and the warn /
# trailer_ids_for helpers. Split out to keep landed-mark.sh under its
# file-size baseline (scripts/file-size-ratchet.py). Defines functions and
# three globals; runs nothing when sourced.

# ── The PR-BODY FALLBACK (measured 2026-09-09T22:47Z) ────────────────────────
# THE DEFECT. This repo's squash setting is COMMIT_MESSAGES, so the squash
# commit GitHub writes on main carries the BRANCH's commit messages — not the
# PR body. The `Task:` trailer lives in the PR BODY (that is where pr-task-gate
# reads it, and the brief tells builders to put it there), so for every PR whose
# branch commits did not happen to repeat the trailer, the walk above reads a
# message with no trailer, marks nothing, and exits 0 — silence that is
# byte-identical to the common "this commit really names no task" case.
# Measured over origin/main 2026-09-09 16:00Z..23:00Z: 30 squash commits with a
# `(#N)` subject carried NO column-0 `Task:` line, and every one of them
# resolved to a task row through its PR body. None of those 30 rows carried the
# mark for its sha.
#
# THE FIX, AND WHY IT IS A FALLBACK AND NOT A REPLACEMENT. The commit message
# is still read FIRST: it is free, it needs no token, and when a body-carried
# trailer is there it is the author's own statement about this exact commit.
# Only when it yields nothing does this ask GitHub which PR the sha landed
# under and run the SAME extractor over that PR's body. There is no second
# grammar here either — `pr-task-gate.sh --extract-task-id` decides, exactly as
# it does for the commit message, so an ambiguous PR body is refused (rc 4) and
# not resolved by position.
#
# REST, NEVER GraphQL. `gh api repos/<o>/<r>/commits/<sha>/pulls` is one cheap
# REST call against the standard rate pool; the GraphQL pool is small, shared
# and burned first, and a lookup that fails on a budget makes this fallback a
# silent no-op again.
#
# A FAILED LOOKUP IS NEVER A ZERO. No gh, no owner/repo, a non-2xx, or a body
# that is not a list: each prints a distinct `CANNOT READ` warning naming the
# sha, and the commit is counted as SKIPPED. It is not fatal — the code is
# already on main, and this whole file exits 0 on everything but a refused
# credential.
# THESE ARE GLOBALS AND THE CALL BELOW IS NOT A COMMAND SUBSTITUTION, on
# purpose: `id="$(trailer_from_pr_body "$sha")"` would run the whole function in
# a SUBSHELL, and every assignment it made would die with that subshell — the
# id would arrive and the PR number would silently be empty. (Measured: the
# 2026-09-09 first cut did exactly this; the mark landed with no PR on it.)
FALLBACK_ID=""
FALLBACK_PR=""
FALLBACK_BODY=""

pulls_json_for_sha() { # $1 sha, $2 out file -> rc 0 wrote JSON, 1 CANNOT READ
  local sha="$1" out="$2"
  if [ -n "$FIXTURE_DIR" ]; then
    # The hermetic door. A fixture directory with no pulls/<sha>.json is the
    # "GitHub knows no PR for this sha" case, and it is spelled as an empty
    # list rather than a read failure — an absent association is an ANSWER.
    if [ -f "$FIXTURE_DIR/pulls/$sha.json" ]; then
      cat "$FIXTURE_DIR/pulls/$sha.json" > "$out"
    else
      printf '[]\n' > "$out"
    fi
    return 0
  fi
  command -v gh >/dev/null 2>&1 || { warn "CANNOT READ the PR for ${sha:0:10} — gh is not on PATH, so the PR-body fallback could not run. This commit is UNMEASURED, not trailer-less."; return 1; }
  [ -n "$REPO_SLUG" ] || { warn "CANNOT READ the PR for ${sha:0:10} — no owner/repo (GITHUB_REPOSITORY / LANDED_MARK_REPO is empty), so the PR-body fallback could not run. This commit is UNMEASURED, not trailer-less."; return 1; }
  # REST. `-H Accept` pinned so a future default cannot change the shape.
  gh api -H "Accept: application/vnd.github+json" \
     "repos/${REPO_SLUG}/commits/${sha}/pulls" > "$out" 2>/dev/null && return 0
  warn "CANNOT READ the PR for ${sha:0:10} — GET repos/${REPO_SLUG}/commits/${sha}/pulls failed (token scope, rate limit, or network). This commit is UNMEASURED, not trailer-less."
  return 1
}

trailer_from_pr_body() { # $1 sha -> sets FALLBACK_ID/_PR/_BODY; rc 4 ambiguous, rc 1 no PR / CANNOT READ
  local sha="$1" f raw prn body out rcx
  FALLBACK_ID=""; FALLBACK_PR=""; FALLBACK_BODY=""
  f="$(mktemp -t landed-mark-pulls.XXXXXX)"
  if ! pulls_json_for_sha "$sha" "$f"; then rm -f "$f"; return 1; fi
  raw="$(python3 "$PYHELPER" pulls-first "$f" "$sha" 2>/dev/null)"; rcx=$?
  rm -f "$f"
  [ "$rcx" = "0" ] || return 1
  prn="$(sed -n '1p' <<<"$raw")"
  body="$(sed -n '2,$p' <<<"$raw")"
  FALLBACK_PR="$prn"; FALLBACK_BODY="$body"
  # A PR with an EMPTY body is a real answer: no trailer. rc 0, empty stdout —
  # the same shape the extractor returns for a body without one.
  [ -n "$body" ] || return 0
  out="$(trailer_ids_for "$body")"; rcx=$?
  FALLBACK_ID="$out"
  return "$rcx"
}

# ── THE CHANGED-PATHS READ (task-c3c9922e7d8e3815) ───────────────────────────
#
# `GET repos/<o>/<r>/pulls/<n>/files` is a REST call against the standard rate
# pool, for the same reason the PR lookup above is: the GraphQL pool is small,
# shared and burned first. It is PAGED — 100 per page — and a caller that reads
# page 1 and stops reports a 300-file squash as 100 files with no sign that it
# truncated, so the loop asks for the next page whenever the last one came back
# full, up to $MAX_FILE_PAGES.
#
# A FAILED READ IS NEVER AN EMPTY LIST. Every arm below — no gh, no owner/repo,
# no PR number, a non-2xx, a page that is not a list of file objects, or a total
# of zero files (which a merged PR cannot have) — prints its OWN `CANNOT READ`
# line naming the PR and returns non-zero with state "unknown". The landing
# sentence then says `files: UNREAD` in words. An empty list would be
# byte-identical to "this PR changed nothing", which is the exact shape of
# silence this whole file exists to stop shipping.
#
# NOT FATAL TO THE SCRIPT, on purpose and consistent with every other read here:
# the code is already on main, a red cannot unland it, and a landing that goes
# unmarked because GitHub rate-limited for ten seconds is the defect landed-mark
# was written to remove. The READER is non-zero; the RUN is not.
pr_files_for() { # $1 pr number, $2 out {state,files,count} json -> rc 0 read, 1 CANNOT READ
  local pr="$1" out="$2" dir page n
  printf '{"state":"unknown","files":[],"count":0}\n' > "$out"
  if [ -z "$pr" ]; then
    warn "CANNOT READ the changed paths — this landing resolved no PR number, so repos/<owner>/<repo>/pulls/<n>/files has no <n> to ask for. The landing is UNMEASURED for paths, not path-less."
    return 1
  fi
  dir="$(mktemp -d -t landed-mark-files.XXXXXX)"
  if [ -n "$FIXTURE_DIR" ]; then
    # The hermetic door. Unlike pulls/<sha>.json above, an ABSENT file here is
    # a CANNOT READ and not an answer: a merged PR always changed something, so
    # "no file list" can only ever mean the read did not happen.
    if [ -f "$FIXTURE_DIR/pullfiles/$pr.json" ]; then
      cp "$FIXTURE_DIR/pullfiles/$pr.json" "$dir/1.json"
    else
      warn "CANNOT READ the changed paths for PR #${pr} — the fixture holds no pullfiles/${pr}.json. An absent file list is UNMEASURED, never an empty one."
      rm -rf "$dir"; return 1
    fi
  else
    command -v gh >/dev/null 2>&1 || { warn "CANNOT READ the changed paths for PR #${pr} — gh is not on PATH. The landing is UNMEASURED for paths, not path-less."; rm -rf "$dir"; return 1; }
    [ -n "$REPO_SLUG" ] || { warn "CANNOT READ the changed paths for PR #${pr} — no owner/repo (GITHUB_REPOSITORY / LANDED_MARK_REPO is empty). The landing is UNMEASURED for paths, not path-less."; rm -rf "$dir"; return 1; }
    page=1
    while [ "$page" -le "$MAX_FILE_PAGES" ]; do
      if ! gh api -H "Accept: application/vnd.github+json" \
           "repos/${REPO_SLUG}/pulls/${pr}/files?per_page=100&page=${page}" > "$dir/${page}.json" 2>/dev/null; then
        warn "CANNOT READ the changed paths for PR #${pr} — GET repos/${REPO_SLUG}/pulls/${pr}/files?per_page=100&page=${page} failed (token scope, rate limit, or network). The landing is UNMEASURED for paths, not path-less."
        rm -rf "$dir"; return 1
      fi
      n="$(python3 "$PYHELPER" files-count "$dir/${page}.json" 2>/dev/null)"
      if [ -z "$n" ]; then
        warn "CANNOT READ the changed paths for PR #${pr} — page ${page} of repos/${REPO_SLUG}/pulls/${pr}/files is not a JSON list. The landing is UNMEASURED for paths, not path-less."
        rm -rf "$dir"; return 1
      fi
      [ "$n" -lt 100 ] && break
      page=$((page + 1))
    done
  fi
  if ! python3 "$PYHELPER" files-collect "$out" "$dir"/*.json 2>/dev/null; then
    warn "CANNOT READ the changed paths for PR #${pr} — the file pages held no \`filename\` fields, or held zero files, which a merged PR cannot. The landing is UNMEASURED for paths, not path-less."
    printf '{"state":"unknown","files":[],"count":0}\n' > "$out"
    rm -rf "$dir"; return 1
  fi
  rm -rf "$dir"; return 0
}
