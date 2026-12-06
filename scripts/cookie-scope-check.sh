#!/usr/bin/env bash
# cookie-scope-check.sh — no Studio cookie is set wider than host-only Strict.
#
# WHY
# ---
# Barkifact pages (user-written HTML) run on `<page>.media.<host>`, a subdomain
# of the Studio host and so the SAME SITE (Barkifact decision, 2026-12-06). The
# condition the owner set for that address: every Studio cookie is host-only
# `__Host-`, `Secure`, `Path=/` and `SameSite=Strict`, with a check that fails
# on any wider cookie. A `Domain=` cookie would be sent to every page's host; a
# Lax or None cookie rides requests a page can start; an unprefixed name can be
# shadowed by a cookie a page tosses onto the parent domain.
#
# Studio sets exactly ONE cookie: the session, through `Plug.Session` in
# `api/lib/barkpark_web/endpoint.ex`. The runtime half of this check is
# `api/test/barkpark_web/studio_cookie_scope_test.exs`, which reads the real
# `Set-Cookie` headers. This half is the static tripwire, so a new cookie can't
# arrive on a route that test doesn't drive.
#
# THE RULES
# ---------
#   1. `put_resp_cookie` appears nowhere in `api/lib` (executable code).
#   2. `Plug.Session` and `same_site` appear only in the endpoint.
#   3. The endpoint's session config says `same_site: "Strict"`, `path: "/"`,
#      the `__Host-bp_session` name, and no `domain:` or `extra:` key.
#   4. No `document.cookie` write in `api/assets/js` (a cookie set by script).
# Lines whose first non-space character is `#` or `//` are comments, and a
# mention inside backticks is prose (Elixir and these JS files have no
# backtick-quoted code that could hide a call... JS template literals excepted,
# so rule 4 does not exempt backticks).
#
# Usage:
#   scripts/cookie-scope-check.sh            # check (CI)
#   scripts/cookie-scope-check.sh --selftest # prove the check CAN fail
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBDIR="${COOKIE_SCOPE_LIBDIR:-$ROOT/api/lib}"
JSDIR="${COOKIE_SCOPE_JSDIR:-$ROOT/api/assets/js}"
ENDPOINT_REL="barkpark_web/endpoint.ex"

# Print `path:line:text` for every executable hit of $2 under $1, skipping
# comment lines, backticked prose and the files named in $3 (a | list).
hits() {
  local dir="$1" pattern="$2" allowed="${3:-}" backticks="${4:-exempt}"
  local raw
  raw="$(grep -rHn --include='*.ex' --include='*.exs' --include='*.js' --include='*.ts' -E "$pattern" "$dir" || true)"
  [ -n "$raw" ] || return 0
  printf '%s\n' "$raw" | awk -v allowed="$allowed" -v bt="$backticks" -v pat="$pattern" '
    {
      path = $1; line = $2; text = $0
      sub(/^[^:]*:[^:]*:/, "", text)
      if (allowed != "") {
        n = split(allowed, al, "|")
        for (i = 1; i <= n; i++) if (index(path, al[i]) > 0) next
      }
      s = text; sub(/^[ \t]*/, "", s)
      if (substr(s, 1, 1) == "#" || substr(s, 1, 2) == "//" || substr(s, 1, 1) == "*") next
      if (bt == "exempt") {
        t = text; gsub(/`[^`]*`/, "", t)
        if (t !~ pat) next
      }
      printf "%s:%s:%s\n", path, line, s
    }'
}

check() {
  local lib="$1" js="$2" bad=0 out
  [ -d "$lib" ] || { echo "cookie-scope-check: $lib does not exist — REFUSING." >&2; exit 3; }
  if [ -z "$(find "$lib" -name '*.ex' -type f -print -quit)" ]; then
    echo "cookie-scope-check: $lib holds no .ex file — REFUSING (a green over zero files)." >&2
    exit 3
  fi
  local ep="$lib/$ENDPOINT_REL"
  [ -f "$ep" ] || { echo "cookie-scope-check: $ep is missing — REFUSING." >&2; exit 3; }

  out="$(hits "$lib" 'put_resp_cookie')"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: a cookie is set outside the session (rule 1):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  out="$(hits "$lib" 'Plug\.Session|same_site' "$ENDPOINT_REL")"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: session or SameSite config outside the endpoint (rule 2):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  grep -qE 'same_site: "Strict"' "$ep" || { echo "cookie-scope-check: the endpoint session is not same_site: \"Strict\" (rule 3)." >&2; bad=1; }
  grep -qE 'path: "/"' "$ep" || { echo "cookie-scope-check: the endpoint session has no path: \"/\" (rule 3)." >&2; bad=1; }
  grep -qF '"__Host-bp_session"' "$ep" || { echo "cookie-scope-check: the endpoint has no __Host-bp_session name (rule 3)." >&2; bad=1; }
  if grep -nE 'same_site: "(Lax|None|lax|none)"' "$ep" >&2; then
    echo "cookie-scope-check: the endpoint names a wider SameSite (rule 3)." >&2; bad=1
  fi
  out="$(hits "$ep" '^[[:space:]]*(domain|extra):')"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: the endpoint session sets a domain or extra attributes (rule 3):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  if [ -d "$js" ]; then
    out="$(hits "$js" 'document\.cookie[[:space:]]*=' "" keep)"
    if [ -n "$out" ]; then
      echo "cookie-scope-check: a script sets a cookie (rule 4):" >&2
      printf '%s\n' "$out" >&2; bad=1
    fi
  fi

  return $bad
}

selftest() {
  local tmp rc
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  mkdir -p "$tmp/lib/barkpark_web" "$tmp/js"
  cat >"$tmp/lib/barkpark_web/endpoint.ex" <<'EP'
defmodule Fake.Endpoint do
  @session_base [store: :cookie, same_site: "Strict", path: "/"]
  @key "__Host-bp_session"
  def go(conn), do: Plug.Session.call(conn, Plug.Session.init(@session_base))
end
EP
  cat >"$tmp/lib/prose.ex" <<'PROSE'
defmodule Fake.Prose do
  @moduledoc "Never call `put_resp_cookie` here; the session is the only cookie."
  # put_resp_cookie would widen the scope.
  def noop, do: :ok
end
PROSE
  echo '// document.cookie = "x" is forbidden' >"$tmp/js/app.js"

  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIR="$tmp/js" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 0 ] || { echo "cookie-scope-check --selftest FAILED: a clean tree exited $rc." >&2; exit 1; }

  plant() { # $1 file, $2 content; expect exit 1, then remove
    local f="$1"
    printf '%s\n' "$2" >"$f"
    set +e
    COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIR="$tmp/js" bash "$0" >/dev/null 2>&1; rc=$?
    set -e
    rm -f "$f"
    [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: planted $3 exited $rc, expected 1." >&2; exit 1; }
  }
  plant "$tmp/lib/bad1.ex" 'defmodule B1 do
  def f(conn), do: put_resp_cookie(conn, "x", "y", domain: ".barkpark.cloud")
end' "a put_resp_cookie"
  plant "$tmp/lib/bad2.ex" 'defmodule B2 do
  def f(conn), do: Plug.Session.call(conn, Plug.Session.init(key: "k", same_site: "Lax"))
end' "a second Plug.Session"
  plant "$tmp/js/bad.js" 'document.cookie = `sid=${v}; domain=.barkpark.cloud`;' "a script cookie"

  cp "$tmp/lib/barkpark_web/endpoint.ex" "$tmp/ep.bak"
  sed 's/same_site: "Strict"/same_site: "Lax"/' "$tmp/ep.bak" >"$tmp/lib/barkpark_web/endpoint.ex"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIR="$tmp/js" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: a Lax session exited $rc, expected 1." >&2; exit 1; }
  { cat "$tmp/ep.bak"; echo '  @x [domain: ".barkpark.cloud"]'; } >"$tmp/lib/barkpark_web/endpoint.ex"
  sed -i.b 's/  @x \[domain/  domain/' "$tmp/lib/barkpark_web/endpoint.ex"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIR="$tmp/js" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: a domain: key exited $rc, expected 1." >&2; exit 1; }
  cp "$tmp/ep.bak" "$tmp/lib/barkpark_web/endpoint.ex"

  mkdir -p "$tmp/empty"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/empty" COOKIE_SCOPE_JSDIR="$tmp/js" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -ne 0 ] || { echo "cookie-scope-check --selftest FAILED: an empty tree exited 0." >&2; exit 1; }

  echo "cookie-scope-check --selftest: OK (clean tree passes; 5 planted wider cookies fail; empty tree refuses)"
}

if [ "${1:-}" = "--selftest" ]; then
  selftest
  exit 0
fi

if check "$LIBDIR" "$JSDIR"; then
  echo "cookie-scope-check: OK (one cookie, the session: __Host-, Path=/, SameSite=Strict, no Domain)"
else
  exit 1
fi
