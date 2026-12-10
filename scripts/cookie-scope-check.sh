#!/usr/bin/env bash
# cookie-scope-check.sh — no Studio cookie is set wider than host-only Strict.
#
# WHY
# ---
# Barkifact pages (user-written HTML) run on `<page>.media.<host>`, a subdomain
# of the Studio host and so the SAME SITE (Barkifact decision,
# docs/decisions/0012-barkifact-cookie-scope.md). Every Studio cookie is host-only
# `__Host-`, `Secure`, `Path=/` and `SameSite=Strict`, with a check that fails
# on any wider cookie. A `Domain=` cookie would be sent to every page's host; a
# Lax or None cookie rides requests a page can start; an unprefixed name can be
# shadowed by a cookie a page tosses onto the parent domain.
#
# The server sets the session through `Plug.Session` and one SAML finish
# binding through the named writer below. The runtime half of this check is
# `api/test/barkpark_web/studio_cookie_scope_test.exs`, which reads the real
# `Set-Cookie` headers. This half is the static tripwire, so a new cookie can't
# arrive on a route that test doesn't drive. A static grep can be dodged
# (`"set" <> "-cookie"`); the runtime test, which reads the headers actually
# sent, is the guard of record.
#
# The SAML exception permits only `__Host-bp_saml_bind` over HTTPS, with
# Secure, HttpOnly, Path=/, SameSite=Lax, no Domain and a 300-second lifetime
# (Max-Age=0 to clear it). Plain HTTP uses `bp_saml_bind` without Secure.
#
# THE SCRIPT EXCEPTION. The vendored Phoenix LiveView client
# (`api/priv/static/assets/phoenix_live_view.js`) sets two framework cookies
# from script: `__phoenix_flash__` (a signed flash carried across a live
# redirect, 60 s) and `__phoenix_reload_status__` (dev live reload). They are
# host-only (`path=/`, no Domain) but carry no `__Host-` prefix or SameSite,
# because the LiveView server reads them by those fixed names. That one file is
# listed below by path; any OTHER script that sets a cookie fails. Raised with
# the owner as a named exception (Barkifact P1).
#
# THE RULES
# ---------
#   1. Only the endpoint's SAML binding helpers may call `put_resp_cookie`.
#      The SAML controller calls those helpers with the pinned arguments.
#      Hand-written `set-cookie` headers always fail.
#   2. `Plug.Session` and `same_site` appear only in the endpoint.
#   3. The endpoint's session config says `same_site: "Strict"`, `path: "/"`,
#      the `__Host-bp_session` name, and has no `domain:` or `extra:` key
#      anywhere in its `@session_base` block. Comment lines don't count.
#   4. No `document.cookie =` or `cookieStore.set` in `api/assets` or
#      `api/priv/static/assets`, except the one vendored file above. A missing
#      scan root REFUSES, like an empty `api/lib`.
# Lines whose first non-space character is `#`, `//` or `*` are comments, and
# in Elixir a mention inside backticks is prose. JS template literals use
# backticks, so rule 4 exempts no backticks.
#
# Usage:
#   scripts/cookie-scope-check.sh            # check (CI)
#   scripts/cookie-scope-check.sh --selftest # prove the check CAN fail
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBDIR="${COOKIE_SCOPE_LIBDIR:-$ROOT/api/lib}"
JSDIRS="${COOKIE_SCOPE_JSDIRS:-$ROOT/api/assets:$ROOT/api/priv/static/assets}"
JS_EXCEPTION="priv/static/assets/phoenix_live_view.js"
# Rule 4d: the exception is THIS file, byte for byte. The lead's conditions
# (a-c below) were reviewed against these bytes; a LiveView upgrade changes
# the hash and reds this check until someone re-checks the conditions on the
# new client and bumps the pin in the same PR.
LV_SHA256_PINNED=4186093b9f38b6287923a385f528592793ea33fd341c602c6cb8e208e298e423
# The override exists for --selftest's fixture tree only. Anywhere else (a
# workflow `env:`) it would be a one-line way to silence rule 4d, so it is
# refused unless the selftest itself set it.
if [ -n "${COOKIE_SCOPE_LV_SHA256:-}" ] && [ "${COOKIE_SCOPE_SELFTEST:-}" != 1 ]; then
  echo "cookie-scope-check: COOKIE_SCOPE_LV_SHA256 is a selftest-only override — REFUSING." >&2
  exit 3
fi
LV_SHA256="${COOKIE_SCOPE_LV_SHA256:-$LV_SHA256_PINNED}"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
ENDPOINT_REL="barkpark_web/endpoint.ex"

SAML_CONTROLLER_REL="barkpark_web/controllers/saml_controller.ex"
SAML_COOKIE_HELPERS='(put|clear)_saml_binding_cookie'

saml_cookie_definition() {
  cat <<'ELIXIR'
  def saml_binding_cookie_options do
    secure = session_secure?()
    name = if secure, do: "__Host-bp_saml_bind", else: "bp_saml_bind"

    {name,
     [
       secure: secure,
       http_only: true,
       path: "/",
       same_site: "Lax",
       max_age: Barkpark.Sso.Flow.saml_request_ttl_seconds()
     ]}
  end
ELIXIR
}

saml_cookie_writers() {
  cat <<'ELIXIR'
  def put_saml_binding_cookie(conn, value) do
    {name, opts} = saml_binding_cookie_options()
    Plug.Conn.put_resp_cookie(conn, name, value, opts)
  end
  def clear_saml_binding_cookie(conn) do
    {name, opts} = saml_binding_cookie_options()
    Plug.Conn.put_resp_cookie(conn, name, "", Keyword.put(opts, :max_age, 0))
  end
ELIXIR
}

# Print `path:line:text` for every executable hit of $2 under $1, skipping
# comment lines, backticked prose and the files named in $3 (a | list).
hits() {
  local dir="$1" pattern="$2" allowed="${3:-}" backticks="${4:-exempt}"
  local raw
  raw="$(grep -rHn --include='*.ex' --include='*.exs' --include='*.heex' --include='*.eex' --include='*.js' --include='*.mjs' --include='*.ts' --include='*.tsx' -E "$pattern" "$dir" || true)"
  [ -n "$raw" ] || return 0
  printf '%s\n' "$raw" | awk -F: -v allowed="$allowed" -v bt="$backticks" -v pat="$pattern" '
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
  local lib="$1" jsdirs="$2" bad=0 out
  [ -d "$lib" ] || { echo "cookie-scope-check: $lib does not exist — REFUSING." >&2; exit 3; }
  if [ -z "$(find "$lib" -name '*.ex' -type f -print -quit)" ]; then
    echo "cookie-scope-check: $lib holds no .ex file — REFUSING (a green over zero files)." >&2
    exit 3
  fi
  local ep="$lib/$ENDPOINT_REL"
  [ -f "$ep" ] || { echo "cookie-scope-check: $ep is missing — REFUSING." >&2; exit 3; }

  # Strip header reads and deletes before checking for cookie writes. Allow
  # the pinned lines in their expected files. Rule 3 checks the full bodies.
  out="$(hits "$lib" "put_resp_cookie|[Ss][Ee][Tt]-[Cc][Oo][Oo][Kk][Ii][Ee]|$SAML_COOKIE_HELPERS" \
    | sed -E 's/(delete|get)_resp_header[(][^()]*[)]//g' \
    | grep -iE "^[^:]*:[^:]*:.*(put_resp_cookie|set-cookie|$SAML_COOKIE_HELPERS)" \
    | awk -v ep="$ep" -v controller="$lib/$SAML_CONTROLLER_REL" -F: '
        BEGIN {
          allowed[ep, "def put_saml_binding_cookie(conn, value) do"] = 1
          allowed[ep, "def clear_saml_binding_cookie(conn) do"] = 1
          allowed[ep, "Plug.Conn.put_resp_cookie(conn, name, value, opts)"] = 1
          allowed[ep, "Plug.Conn.put_resp_cookie(conn, name, \"\", Keyword.put(opts, :max_age, 0))"] = 1
          allowed[controller, "|> Endpoint.put_saml_binding_cookie(binding)"] = 2
          allowed[controller, "|> Endpoint.clear_saml_binding_cookie()"] = 1
        }
        {
          line = $0; sub(/^[^:]*:[^:]*:/, "", line)
          if (seen[$1, line]++ < allowed[$1, line]) next
          print
        }
      ' || true)"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: an unapproved cookie write was found (rule 1):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  out="$(hits "$lib" 'Plug[.]Session|same_site' "$ENDPOINT_REL")"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: session or SameSite config outside the endpoint (rule 2):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  # Rule 3 reads the endpoint without its comment lines, and the session
  # block from `@session_base [` to its closing `]`.
  local code block saml writers_block other
  code="$(grep -vE '^[[:space:]]*#' "$ep")"
  block="$(printf '%s\n' "$code" | awk '/@session_base[[:space:]]*\[/{on=1} on{print} on&&/\]/{exit}')"
  [ -n "$block" ] || { echo "cookie-scope-check: no @session_base block in the endpoint (rule 3)." >&2; bad=1; }
  grep -qE 'same_site: "Strict"' <<<"$block" || { echo "cookie-scope-check: the session is not same_site: \"Strict\" (rule 3)." >&2; bad=1; }
  grep -qE 'path: "/"' <<<"$block" || { echo "cookie-scope-check: the session has no path: \"/\" (rule 3)." >&2; bad=1; }
  if grep -nE '(^|[^a-z_])(domain|extra):' <<<"$block" >&2; then
    echo "cookie-scope-check: the session sets a domain or extra attributes (rule 3)." >&2; bad=1
  fi
  if grep -nE 'Keyword[.](put|merge)[^)]*:(domain|extra|same_site)' <<<"$code" >&2; then
    echo "cookie-scope-check: the endpoint widens the session options at runtime (rule 3)." >&2; bad=1
  fi
  grep -qF '"__Host-bp_session"' <<<"$code" || { echo "cookie-scope-check: the endpoint has no __Host-bp_session name (rule 3)." >&2; bad=1; }
  saml="$(awk '/^  def saml_binding_cookie_options do$/{on=1} on{print} on&&/^  end$/{on=0}' <<<"$code")"
  if [ "$saml" != "$(saml_cookie_definition)" ]; then
    echo "cookie-scope-check: the SAML binding cookie options differ from the named exception (rule 3)." >&2; bad=1
  fi
  writers_block="$(awk '/^  def (put|clear)_saml_binding_cookie\(/ {on=1} on{print} on&&/^  end$/{on=0}' <<<"$code")"
  if [ "$writers_block" != "$(saml_cookie_writers)" ]; then
    echo "cookie-scope-check: the SAML binding cookie writers differ from the named exception (rule 3)." >&2; bad=1
  fi
  other="$(awk '/^  def saml_binding_cookie_options do$/{on=1} !on{print} /^  end$/{on=0}' <<<"$code")"
  if grep -niE 'same_site[[:space:]]*:[[:space:]]*"(lax|none)"' <<<"$other" >&2; then
    echo "cookie-scope-check: the endpoint names a wider SameSite outside the SAML exception (rule 3)." >&2; bad=1
  fi

  # Rule 4 in the server templates too: a `<script>` in a layout is a script.
  out="$(hits "$lib" 'document[.]cookie[[:space:]]*=|cookieStore[.]set' "" keep)"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: a template script sets a cookie (rule 4):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  local dir seen=0 IFS=:
  for dir in $jsdirs; do
    [ -d "$dir" ] || continue
    seen=1
    out="$(hits "$dir" 'document[.]cookie[[:space:]]*=|cookieStore[.]set' "$JS_EXCEPTION" keep)"
    if [ -n "$out" ]; then
      echo "cookie-scope-check: a script sets a cookie (rule 4):" >&2
      printf '%s\n' "$out" >&2; bad=1
    fi
  done
  # THE NAMED EXCEPTION'S CONDITIONS (lead ruling, Barkifact P1). The vendored
  # LiveView client may set its two framework cookies only while ALL hold,
  # each checked here, not asserted in a comment:
  #   a. it sets exactly those two names and no other cookie;
  #   b. every cookie write in it (set and delete) is `path=/` with no Domain
  #      (host-only);
  #   c. nothing in api/lib reads or names either cookie, so neither can carry
  #      authentication or authorisation here (LiveView's own server reads the
  #      flash as a SIGNED token: test/barkpark_web/live_view_cookie_exception_test.exs).
  for dir in $jsdirs; do
    local ex="$dir/${JS_EXCEPTION#priv/static/assets/}"
    case "$dir" in *priv/static/assets) ;; *) continue ;; esac
    # A renamed or removed client skips 4a-4d here, and is then just another
    # script under the generic rule 4, which fails on any cookie write in it.
    [ -f "$ex" ] || continue
    local names writers
    if [ "$(sha256_of "$ex")" != "$LV_SHA256" ]; then
      echo "cookie-scope-check: the vendored LiveView client changed (sha256 $(sha256_of "$ex")); re-check the exception's conditions on it, then bump LV_SHA256 (rule 4d)." >&2; bad=1
    fi
    names="$(grep -oE '__phoenix_[a-z_]+__' "$ex" | sort -u | tr '\n' ' ')"
    if [ "$names" != "__phoenix_flash__ __phoenix_reload_status__ " ]; then
      echo "cookie-scope-check: the LiveView exception names other cookies: $names (rule 4a)." >&2; bad=1
    fi
    writers="$(grep -oE 'document[.]cookie=`[^`]*`' "$ex" | sort -u)"
    if [ -z "$writers" ] || grep -qv 'path=/' <<<"$writers" || grep -qi 'domain' <<<"$writers"; then
      echo "cookie-scope-check: a LiveView cookie write is not host-only path=/: $writers (rule 4b)." >&2; bad=1
    fi
  done
  out="$(hits "$lib" '__phoenix_(flash|reload_status)__' "" keep)"
  if [ -n "$out" ]; then
    echo "cookie-scope-check: api/lib names a LiveView framework cookie (rule 4c):" >&2
    printf '%s\n' "$out" >&2; bad=1
  fi

  if [ "$seen" -eq 0 ]; then
    echo "cookie-scope-check: none of the script roots exist ($jsdirs) — REFUSING (rule 4 would read nothing)." >&2
    exit 3
  fi

  return $bad
}

selftest() {
  local tmp rc
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  mkdir -p "$tmp/lib/barkpark_web/controllers" "$tmp/js/priv/static/assets"
  {
    cat <<'EP'
defmodule Fake.Endpoint do
  @session_base [store: :cookie, same_site: "Strict", path: "/"]
  @key "__Host-bp_session"
  def go(conn), do: Plug.Session.call(conn, Plug.Session.init(@session_base))
EP
    saml_cookie_definition
    saml_cookie_writers
    echo end
  } >"$tmp/lib/barkpark_web/endpoint.ex"
  cat >"$tmp/lib/$SAML_CONTROLLER_REL" <<'CONTROLLER'
defmodule Fake.SamlController do
  def start(conn, binding) do
    conn
    |> Endpoint.put_saml_binding_cookie(binding)
  end

  def acs(conn, binding) do
    conn
    |> Endpoint.put_saml_binding_cookie(binding)
  end

  def finish(conn) do
    conn
    |> Endpoint.clear_saml_binding_cookie()
  end
end
CONTROLLER
  cat >"$tmp/lib/prose.ex" <<'PROSE'
defmodule Fake.Prose do
  @moduledoc "Never call `put_resp_cookie` here; the session is the only cookie."
  # put_resp_cookie would widen the scope.
  def noop, do: :ok
end
PROSE
  echo '// document.cookie = "x" is forbidden' >"$tmp/js/app.js"
  # The named exception: the vendored LiveView client may set its cookies.
  printf '%s\n' 'setCookie(s,e,t){document.cookie=`${s}=${e}; path=/`} setCookie("__phoenix_flash__",e,60) var D="__phoenix_reload_status__"' \
    >"$tmp/js/priv/static/assets/phoenix_live_view.js"

  COOKIE_SCOPE_LV_SHA256="$(sha256_of "$tmp/js/priv/static/assets/phoenix_live_view.js")"
  COOKIE_SCOPE_SELFTEST=1
  export COOKIE_SCOPE_LV_SHA256 COOKIE_SCOPE_SELFTEST
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 0 ] || { echo "cookie-scope-check --selftest FAILED: a clean tree exited $rc." >&2; exit 1; }
  # 4d: any change to the exception file, here the reviewer's three plants.
  cp "$tmp/js/priv/static/assets/phoenix_live_view.js" "$tmp/lv.orig"
  for extra in 'setCookie("bp_track",1,99999);' 'document.cookie = "evil=1; domain=.barkpark.cloud; SameSite=None";' 'cookieStore.set({name:"x",value:"1",domain:"barkpark.cloud"});'; do
    { cat "$tmp/lv.orig"; printf '%s\n' "$extra"; } >"$tmp/js/priv/static/assets/phoenix_live_view.js"
    set +e; COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?; set -e
    [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: the LiveView file with $extra exited $rc." >&2; exit 1; }
  done
  cp "$tmp/lv.orig" "$tmp/js/priv/static/assets/phoenix_live_view.js"

  plant() { # $1 file, $2 content; expect exit 1, then remove
    local f="$1"
    printf '%s\n' "$2" >"$f"
    set +e
    COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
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
  plant "$tmp/js/bad2.js" 'await cookieStore.set({name: "sid", value: v, domain: "barkpark.cloud"});' "a cookieStore write"
  plant "$tmp/lib/bad4.ex" 'defmodule B4 do
  def f(conn) do
    Plug.Conn.put_resp_header(
      conn,
      "SET-COOKIE",
      "sid=1"
    )
  end
end' "a multi-line upper-case set-cookie header"
  plant "$tmp/lib/bad5.html.heex" '<script>document.cookie = "sid=1; domain=.barkpark.cloud"</script>' "a template script cookie"
  plant "$tmp/lib/bad6.ex" 'defmodule B6 do
  def f(conn), do: conn |> delete_resp_header("x") |> put_resp_header("set-cookie", "sid=1")
end' "a set-cookie on the same line as a delete"
  plant "$tmp/lib/bad3.ex" 'defmodule B3 do
  def f(conn), do: Plug.Conn.put_resp_header(conn, "set-cookie", "sid=1; Domain=.barkpark.cloud")
end' "a hand-written set-cookie header"

  cp "$tmp/lib/barkpark_web/endpoint.ex" "$tmp/ep.bak"
  sed 's/same_site: "Strict"/same_site: "Lax"/' "$tmp/ep.bak" >"$tmp/lib/barkpark_web/endpoint.ex"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: a Lax session exited $rc, expected 1." >&2; exit 1; }
  sed 's/same_site: "Strict", path/same_site: "Strict", domain: ".barkpark.cloud", path/' "$tmp/ep.bak" >"$tmp/lib/barkpark_web/endpoint.ex"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: an inline domain: key exited $rc, expected 1." >&2; exit 1; }
  { grep -v 'same_site' "$tmp/ep.bak"; } | sed 's/@session_base \[store: :cookie, /@session_base [store: :cookie, path: "\/"]\n  # same_site: "Strict"\n  @x [/' >"$tmp/lib/barkpark_web/endpoint.ex"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: a Strict that lives only in a comment exited $rc, expected 1." >&2; exit 1; }
  cp "$tmp/ep.bak" "$tmp/lib/barkpark_web/endpoint.ex"

  cp "$tmp/lib/$SAML_CONTROLLER_REL" "$tmp/saml.bak"
  for write in '|> Endpoint.put_saml_binding_cookie("__Host-other", binding)' \
    '|> Plug.Conn.put_resp_cookie("__Host-other", binding, path: "/")' \
    '|> Endpoint.put_saml_binding_cookie(binding)'; do
    awk -v write="$write" '/Endpoint[.]put_saml_binding_cookie/ && !planted++ {print "    " write} {print}' \
      "$tmp/saml.bak" >"$tmp/lib/$SAML_CONTROLLER_REL"
    set +e
    COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
    set -e
    [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: an extra SAML cookie write exited $rc." >&2; exit 1; }
  done
  cp "$tmp/saml.bak" "$tmp/lib/$SAML_CONTROLLER_REL"

  for change in 's/__Host-bp_saml_bind/__Host-other/' 's/http_only: true/http_only: false/' 's/"Lax"/"None"/'; do
    sed "$change" "$tmp/ep.bak" >"$tmp/lib/barkpark_web/endpoint.ex"
    set +e
    COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
    set -e
    [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: altered SAML options exited $rc." >&2; exit 1; }
  done
  awk '/@key/{print "  @extra [key: \"__Host-other\", same_site: \"Lax\"]"} {print}' \
    "$tmp/ep.bak" >"$tmp/lib/barkpark_web/endpoint.ex"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: another Lax cookie exited $rc." >&2; exit 1; }
  cp "$tmp/ep.bak" "$tmp/lib/barkpark_web/endpoint.ex"

  # The exception's conditions: a third name, a Domain, or api/lib reading one.
  cp "$tmp/js/priv/static/assets/phoenix_live_view.js" "$tmp/lv.bak"
  printf '%s\n' 'setCookie(s,e,t){document.cookie=`${s}=${e}; path=/`} "__phoenix_flash__" "__phoenix_reload_status__" "__phoenix_session__"' \
    >"$tmp/js/priv/static/assets/phoenix_live_view.js"
  set +e; COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: a third LiveView cookie exited $rc." >&2; exit 1; }
  printf '%s\n' 'setCookie(s,e,t){document.cookie=`${s}=${e}; path=/; domain=.barkpark.cloud`} "__phoenix_flash__" "__phoenix_reload_status__"' \
    >"$tmp/js/priv/static/assets/phoenix_live_view.js"
  set +e; COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -eq 1 ] || { echo "cookie-scope-check --selftest FAILED: a Domain on the LiveView cookie exited $rc." >&2; exit 1; }
  cp "$tmp/lv.bak" "$tmp/js/priv/static/assets/phoenix_live_view.js"
  plant "$tmp/lib/bad7.ex" 'defmodule B7 do
  def f(conn), do: conn.req_cookies["__phoenix_flash__"]
end' "api/lib reading the flash cookie"

  mkdir -p "$tmp/empty"
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/empty" COOKIE_SCOPE_JSDIRS="$tmp/js:$tmp/js/priv/static/assets" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -ne 0 ] || { echo "cookie-scope-check --selftest FAILED: an empty tree exited 0." >&2; exit 1; }
  set +e
  COOKIE_SCOPE_LIBDIR="$tmp/lib" COOKIE_SCOPE_JSDIRS="$tmp/nope:$tmp/nope2" bash "$0" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -ne 0 ] || { echo "cookie-scope-check --selftest FAILED: missing script roots exited 0." >&2; exit 1; }

  echo "cookie-scope-check --selftest: OK (the clean tree passes; unapproved writes, wider cookies and altered exceptions fail; empty scan roots refuse)"
}

if [ "${1:-}" = "--selftest" ]; then
  selftest
  exit 0
fi

if check "$LIBDIR" "$JSDIRS"; then
  echo "cookie-scope-check: OK (host-only Strict session and the named SAML and LiveView exceptions)"
else
  exit 1
fi
