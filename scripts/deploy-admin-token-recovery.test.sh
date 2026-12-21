#!/usr/bin/env bash
# check() evals its condition later, so single quotes and "unused" vars are intended.
# shellcheck disable=SC2016,SC2034
# Runs deploy.sh's admin token blocks, sliced out of deploy.sh itself, with a
# fake `docker`. It pins that a re-run (existing .env) with no token file mints
# through the image's bin/admin-token into that file, as root in the container
# with the file's directory mounted, that a fresh box and a box with the file
# do not call it, and that a failed mint does not stop the run. Then the
# operator list block (below): a fresh box lists the setup token's id, also on
# the re-run of a first install that stopped before the list step, and no token
# id is ever printed.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
harness_tmpdir deploy-admin-token-recovery || exit 1

check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
# A fixture step that fails stops the run.
fixture_failed() { echo "deploy-admin-token-recovery.test.sh: could not build the fixture ($1)" >&2; exit 1; }
# stub_first <bindir> <tool>: the planted stub is the one PATH finds first, so a
# run can never reach the real tool (a real sudo, docker or sed).
stub_first() {
  [ -x "$1/$2" ] && [ "$(PATH="$1:$PATH" command -v "$2")" = "$1/$2" ] \
    || { echo "deploy-admin-token-recovery.test.sh: the $2 stub in $1 is not executable or not first on PATH" >&2; exit 1; }
}

awk '/^bp_run\(\) \{$/{on=1} on{print} on && /^\}$/{exit}' "$ROOT/deploy.sh" > "$TMP/run.sh"
awk '/^bp_mask_ids\(\) \{$/{on=1} on{print} on && /^\}$/{exit}' "$ROOT/deploy.sh" >> "$TMP/run.sh"
awk '/^SEED_PROFILE="\$\{BARKPARK_SEED_PROFILE:-clean\}"$/{on=1} on{print} on && /^fi$/{exit}' "$ROOT/deploy.sh" > "$TMP/pre.sh"
awk '/^if \[ -n "\$RECOVERY_MINT" \]/{on=1} on{print} on && /^fi$/{exit}' "$ROOT/deploy.sh" > "$TMP/post.sh"
grep -q 'docker run --rm --network host' "$TMP/run.sh" || { echo "FATAL: bp_run not found in deploy.sh" >&2; exit 1; }
grep -q RECOVERY_MINT=1 "$TMP/pre.sh" || { echo "FATAL: token block not found in deploy.sh" >&2; exit 1; }
grep -q 'bin/admin-token' "$TMP/post.sh" || { echo "FATAL: recovery block not found in deploy.sh" >&2; exit 1; }

mkdir -p "$TMP/bin" || fixture_failed "bin"
cat > "$TMP/bin/docker" <<'DOCKER' || fixture_failed "fake docker"
#!/usr/bin/env bash
echo "$*" >> "$DOCKER_LOG"
[ -n "${MINT_FAIL:-}" ] && { echo "admin-token: boom" >&2; exit 1; }
file=""
while [ $# -gt 0 ]; do [ "$1" = "--file" ] && file="$2"; shift; done
mkdir -p "$(dirname "$file")"
printf 'bp_admin_fake\n' > "$file"
echo "Admin token id: 11111111-2222-3333-4444-555555555555"
echo "Token written to $file (mode 0600). Id written to $file.id."
DOCKER
chmod +x "$TMP/bin/docker" || fixture_failed "fake docker"
stub_first "$TMP/bin" docker

run() { # $1 = FRESH_ENV value; rest = extra env
  local fresh="$1"; shift
  : > "$TMP/docker.log"
  env -u BARKPARK_SEED_ADMIN_TOKEN PATH="$TMP/bin:$PATH" DOCKER_LOG="$TMP/docker.log" \
    BARKPARK_ADMIN_TOKEN_FILE="$TMP/etc/admin-token" APP_DIR=/opt/barkpark MEDIA_DIR=/opt/barkpark/uploads \
    BARKPARK_IMAGE=ghcr.io/frikkern/barkpark:9.9.9 FRESH_ENV="$fresh" "$@" \
    bash -c 'set -euo pipefail; ADMIN_TOKEN_ID=""; . "$1"; . "$2"; . "$3"; echo "ID=$ADMIN_TOKEN_ID TOKEN=${ADMIN_TOKEN:+set}"' \
    _ "$TMP/run.sh" "$TMP/pre.sh" "$TMP/post.sh" 2>&1
}

out="$(run "")"
log="$(cat "$TMP/docker.log")"
check "re-run without the file calls bin/admin-token in the image" 'grep -q "ghcr.io/frikkern/barkpark:9.9.9 bin/admin-token --label admin (deploy.sh re-run) --file $TMP/etc/admin-token$" <<<"$log"'
check "the mint runs as root with the token directory mounted" 'grep -q -- "-u 0 -v $TMP/etc:$TMP/etc " <<<"$log"'
check "the mint gets the .env and the host network" 'grep -q -- "--network host --env-file /opt/barkpark/.env" <<<"$log"'
check "re-run picks up the id" 'grep -q "^ID=11111111-2222-3333-4444-555555555555 TOKEN=set$" <<<"$out"'
check "the token value is not printed" '! grep -q bp_admin_fake <<<"$out"'
# (the harness's own ID= line is the one place the id may appear)
check "the minted token's id is not printed" '! grep -v "^ID=" <<<"$out" | grep -q 11111111-2222-3333-4444-555555555555 && grep -q "^Admin token id: <id, kept on the box>$" <<<"$out"'

out="$(run "")"
check "a second re-run finds the file and does not mint" '[ ! -s "$TMP/docker.log" ] && grep -q "TOKEN=set" <<<"$out"'

rm -rf "${TMP:?}/etc"
out="$(run 1)"
check "a fresh box mints in the seed, not the recovery command" '[ ! -s "$TMP/docker.log" ] && [ -s "$TMP/etc/admin-token" ]'

rm -rf "${TMP:?}/etc"
out="$(run "" BARKPARK_SEED_PROFILE=demo)"
check "the demo profile does not mint" '[ ! -s "$TMP/docker.log" ]'

out="$(run "" MINT_FAIL=1)"; rc=$?
check "a failed mint does not stop the run" '[ "$rc" -eq 0 ] && grep -q "docker exec barkpark bin/admin-token" <<<"$out"'


# ── The operator list (BARKPARK_OPERATOR_TOKEN_IDS) ─────────────────────────
# deploy.sh's operator list block, sliced out of deploy.sh, with a fake `sudo`
# standing in for the box's psql. A fresh box gets the list set to the setup
# token's id, resolved by token hash in one read-only session with statement
# logging off; a box installed earlier keeps its .env unless its list is
# already armed (fail-closed, an id list, or the retired marker); no token id
# or token value is ever printed or put in sed's arguments; bp_mask_ids masks
# ids.
echo "operator list:"
awk '/^bp_mask_ids\(\) \{$/{on=1} on{print} on && /^\}$/{exit}' "$ROOT/deploy.sh" > "$TMP/mask.sh"
awk '/^bp_setup_token_id\(\) \{$/{on=1} on{print} on && /^\}$/{exit}' "$ROOT/deploy.sh" > "$TMP/resolve.sh"
awk '/^ADMIN_TOKEN_ID_FILE="\$ADMIN_TOKEN_FILE\.id"$/{on=1} on{print} on && /^# ── end operator list ──$/{exit}' "$ROOT/deploy.sh" > "$TMP/list.sh"
grep -q 'sed \$u -E' "$TMP/mask.sh" || { echo "FATAL: bp_mask_ids not found in deploy.sh" >&2; exit 1; }
grep -q 'BEGIN READ ONLY' "$TMP/resolve.sh" || { echo "FATAL: bp_setup_token_id not found in deploy.sh" >&2; exit 1; }
grep -q 'end operator list' "$TMP/list.sh" || { echo "FATAL: operator list block not found in deploy.sh" >&2; exit 1; }

# Synthetic fixtures only.
TOKEN="bp_admin_synthetic-operator-list-fixture"
ID="0b0b0b0b-1111-4222-8333-444455556666"
OTHER="0c0c0c0c-1111-4222-8333-444455556666"
if command -v sha256sum > /dev/null 2>&1; then
  HASH="$(printf '%s' "$TOKEN" | sha256sum | cut -d' ' -f1)"
else
  HASH="$(printf '%s' "$TOKEN" | shasum -a 256 | cut -d' ' -f1)"
fi

mkdir -p "$TMP/opbin" || fixture_failed "opbin"
# fake sudo: `sudo -u postgres env PGOPTIONS=... psql ... -d DB`, SQL on stdin.
# It logs argv and the SQL, and answers from $ROWS ("one", "none", "two", "fail").
cat > "$TMP/opbin/sudo" <<'SUDO' || fixture_failed "fake sudo"
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SUDO_LOG"
sql="$(cat)"
printf '%s\n' "$sql" >> "$SQL_LOG"
case "$ROWS" in
  fail) exit 2 ;;
  none) exit 0 ;;
esac
grep -q "token_hash = '$WANT_HASH'" <<<"$sql" || exit 0
case "$ROWS" in
  one) echo "$FIX_ID" ;;
  two) echo "$FIX_ID"; echo "$FIX_OTHER" ;;
esac
SUDO
chmod +x "$TMP/opbin/sudo" || fixture_failed "fake sudo"
stub_first "$TMP/opbin" sudo
# sed shim: logs its argv, then runs the real sed, so a check can see that no
# token id is ever in a command's arguments.
REAL_SED="$(command -v sed)" && [ -n "$REAL_SED" ] || fixture_failed "no sed on PATH"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$SED_LOG"\nexec "%s" "$@"\n' "$REAL_SED" > "$TMP/opbin/sed" \
  && chmod +x "$TMP/opbin/sed" || fixture_failed "sed shim"
stub_first "$TMP/opbin" sed
if ! command -v sha256sum > /dev/null 2>&1; then
  printf '#!/usr/bin/env bash\nexec shasum -a 256 "$@"\n' > "$TMP/opbin/sha256sum" \
    && chmod +x "$TMP/opbin/sha256sum" || fixture_failed "sha256sum shim"
  stub_first "$TMP/opbin" sha256sum
fi

# oprun FRESH ROWS ADMIN_TOKEN_ID [extra env...] — the block on $TMP/opapp/.env
oprun() {
  local fresh="$1" rows="$2" seed_id="$3"; shift 3
  : > "$TMP/sudo.log"; : > "$TMP/sql.log"; : > "$TMP/sed.log"
  env PATH="$TMP/opbin:$PATH" SUDO_LOG="$TMP/sudo.log" SQL_LOG="$TMP/sql.log" SED_LOG="$TMP/sed.log" ROWS="$rows" \
    WANT_HASH="$HASH" FIX_ID="$ID" FIX_OTHER="$OTHER" \
    APP_DIR="$TMP/opapp" DB_NAME=barkpark_prod ADMIN_TOKEN_FILE="$TMP/opetc/admin-token" \
    FRESH_ENV="$fresh" ENV_FRESH_MARK="$TMP/opapp/.env.installing" SEED_ID="$seed_id" "$@" \
    bash -c 'set -euo pipefail; ADMIN_TOKEN_ID="$SEED_ID"; . "$1"; . "$2"; . "$3"; echo "STATE=$OPERATOR_LIST"' \
    _ "$TMP/mask.sh" "$TMP/resolve.sh" "$TMP/list.sh" 2>&1
}
fresh_env() {
  rm -rf "${TMP:?}/opapp" "${TMP:?}/opetc" && mkdir -p "$TMP/opapp" &&
    printf 'SECRET_KEY_BASE=x\nBARKPARK_SHAPE=solo\n' > "$TMP/opapp/.env" || fixture_failed "fresh .env"
}
ids_line() { grep '^BARKPARK_OPERATOR_TOKEN_IDS=' "$TMP/opapp/.env" || true; }

echo "fresh box, the setup token resolves:"
fresh_env
out="$(oprun 1 one "" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "the block succeeds" '[ "$rc" -eq 0 ]'
check "the .env lists exactly the setup token's id" '[ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ]'
check "the id file holds the id with mode 600" '[ "$(cat "$TMP/opetc/admin-token.id")" = "$ID" ] && [ "$(stat -c %a "$TMP/opetc/admin-token.id" 2>/dev/null || stat -f %Lp "$TMP/opetc/admin-token.id")" = 600 ]'
check "the state says set" 'grep -q "^STATE=set " <<<"$out"'
check "no token id is printed" '! grep -q "$ID" <<<"$out"'
check "the token value is printed nowhere" '! grep -q "$TOKEN" <<<"$out"'
check "the token value is in no psql argv and no SQL" '! grep -q "$TOKEN" "$TMP/sudo.log" "$TMP/sql.log"'
check "psql runs as postgres on the box database" 'grep -q "^-u postgres env PGOPTIONS=" "$TMP/sudo.log" && grep -q -- "-d barkpark_prod$" "$TMP/sudo.log"'
check "the session is read-only twice over" 'grep -q "default_transaction_read_only=on" "$TMP/sudo.log" && grep -q "^BEGIN READ ONLY;$" "$TMP/sql.log"'
check "statement logging is off for the session" 'grep -q "log_statement=none" "$TMP/sudo.log" && grep -q "log_min_error_statement=panic" "$TMP/sudo.log"'
check "the lookup asks for a live admin row by hash" 'grep -q "token_hash = '"'"'$HASH'"'"' AND revoked_at IS NULL" "$TMP/sql.log" && grep -q "'"'"'admin'"'"' = ANY(permissions)" "$TMP/sql.log"'

out="$(oprun 1 one "$ID" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"
check "a second pass writes the id once" '[ "$(grep -c "^BARKPARK_OPERATOR_TOKEN_IDS=" "$TMP/opapp/.env")" = 1 ] && [ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ]'

echo "fresh box, the setup token does not resolve:"
for rows in none two fail; do
  fresh_env
  out="$(oprun 1 "$rows" "" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
  check "$rows: the block still succeeds" '[ "$rc" -eq 0 ]'
  check "$rows: the list stays unset" '[ -z "$(ids_line)" ]'
  check "$rows: it says so" 'grep -q "setup token was not found on this box" <<<"$out" && grep -q "^STATE=unset" <<<"$out"'
  check "$rows: no id is printed" '! grep -q "$ID\|$OTHER" <<<"$out"'
done

echo "fresh box, no setup token on this run:"
fresh_env
out="$(oprun 1 one "" BARKPARK_SEED_ADMIN_TOKEN=)"
check "the list stays unset and psql is not asked" '[ -z "$(ids_line)" ] && [ ! -s "$TMP/sudo.log" ] && grep -q "^STATE=unset (no setup token" <<<"$out"'

echo "box installed earlier:"
fresh_env
out="$(oprun "" one "$ID" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"
check "an unarmed box keeps its .env (and its startup warning)" '[ -z "$(ids_line)" ] && [ ! -s "$TMP/sudo.log" ] && grep -q "^STATE=$" <<<"$out"'
check "its id file is still written" '[ "$(cat "$TMP/opetc/admin-token.id")" = "$ID" ]'
fresh_env; echo 'BARKPARK_OPERATOR_FAIL_CLOSED=1' >> "$TMP/opapp/.env" || fixture_failed "armed .env"
out="$(oprun "" one "$ID")"
check "an armed box gets the new admin token's id, as before" '[ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ]'
check "without printing it" '! grep -q "$ID" <<<"$out"'
fresh_env; printf 'BARKPARK_OPERATOR_FAIL_CLOSED=1\nBARKPARK_OPERATOR_TOKEN_IDS=%s\n' "$OTHER" >> "$TMP/opapp/.env" || fixture_failed "armed .env"
out="$(oprun "" one "$ID")"
check "an armed box keeps the ids it has" '[ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$OTHER,$ID" ] && [ ! -e "$TMP/opapp/.env.bak" ]'
check "no id is in sed's arguments" '[ -s "$TMP/sed.log" ] && ! grep -q "$ID\|$OTHER" "$TMP/sed.log"'
fresh_env; printf 'BARKPARK_OPERATOR_TOKEN_IDS=%s\n' "$OTHER" >> "$TMP/opapp/.env" || fixture_failed "armed .env"
out="$(oprun "" one "$ID")"
check "a box armed by its id list gets a re-run's new admin token id" '[ "$(grep -c "^BARKPARK_OPERATOR_TOKEN_IDS=" "$TMP/opapp/.env")" = 1 ] && [ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$OTHER,$ID" ]'
check "without printing either id" '! grep -q "$ID\|$OTHER" <<<"$out"'
fresh_env; printf 'BARKPARK_OPERATOR_TOKEN_IDS=" , "\n' >> "$TMP/opapp/.env" || fixture_failed "armed .env"
out="$(oprun "" one "$ID")"
check "a blank id list does not count as armed" '[ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=\" , \"" ]'

echo "fresh box, the setup token does not resolve, the env file armed the list:"
fresh_env; echo 'BARKPARK_OPERATOR_FAIL_CLOSED=1' >> "$TMP/opapp/.env" || fixture_failed "armed .env"
out="$(oprun 1 none "$ID" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "the seed's id goes on the list, as before" '[ "$rc" -eq 0 ] && [ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ] && grep -q "^STATE=set " <<<"$out"'
check "and the run does not claim the list is unset" '! grep -q "stays unset" <<<"$out" && ! grep -q "$ID" <<<"$out"'

echo "first install stopped between the .env write and the list step:"
# deploy.sh's .env block, sliced out too. A first run writes the .env and then
# stops (a failed seed ends the run under set -e); the re-run sees the .env and
# must still set the list, as the fresh box it is. A .env without the marker
# (a box installed earlier) is untouched, as before.
awk '/^FRESH_ENV=""$/{on=1} on{print} on && /^fi$/{exit}' "$ROOT/deploy.sh" > "$TMP/env.sh"
grep -q 'Generating .env' "$TMP/env.sh" || { echo "FATAL: .env block not found in deploy.sh" >&2; exit 1; }
# The .env block's `sed -i EXPR FILE` is GNU sed; this shim runs it on BSD sed too.
mkdir -p "$TMP/envbin" || fixture_failed "envbin"
printf '#!/usr/bin/env bash\nif [ "$1" = -i ]; then "%s" "$2" "$3" > "$3.new" && cat "$3.new" > "$3" && rm -f "$3.new"; else exec "%s" "$@"; fi\n' "$REAL_SED" "$REAL_SED" > "$TMP/envbin/sed" \
  || fixture_failed "BSD sed -i shim"
chmod +x "$TMP/envbin/sed" || fixture_failed "BSD sed -i shim"
stub_first "$TMP/envbin" sed
# envrun ROWS ADMIN_TOKEN_ID STOP [extra env...] — the .env block on $TMP/opapp,
# then, unless STOP is set, the list block; STOP ends the run with a failure.
envrun() {
  local rows="$1" seed_id="$2" stop="$3"; shift 3
  : > "$TMP/sudo.log"; : > "$TMP/sql.log"; : > "$TMP/sed.log"
  env PATH="$TMP/envbin:$TMP/opbin:$PATH" SUDO_LOG="$TMP/sudo.log" SQL_LOG="$TMP/sql.log" SED_LOG="$TMP/sed.log" ROWS="$rows" \
    WANT_HASH="$HASH" FIX_ID="$ID" FIX_OTHER="$OTHER" \
    APP_DIR="$TMP/opapp" DB_NAME=barkpark_prod DB_USER=barkpark DB_PASS=synthetic-db-pass DOMAIN=example.test PHX_SCHEME=https APP_PORT=4000 \
    ADMIN_TOKEN_FILE="$TMP/opetc/admin-token" SEED_ID="$seed_id" STOP="$stop" "$@" \
    bash -c 'set -euo pipefail; . "$1"; [ -z "$STOP" ] || { echo "seed failed"; exit 1; }; ADMIN_TOKEN_ID="$SEED_ID"; . "$2"; . "$3"; . "$4"; echo "STATE=$OPERATOR_LIST"' \
    _ "$TMP/env.sh" "$TMP/mask.sh" "$TMP/resolve.sh" "$TMP/list.sh" < /dev/null 2>&1
}
rm -rf "${TMP:?}/opapp" "${TMP:?}/opetc" && mkdir -p "$TMP/opapp" || fixture_failed "empty opapp"
out="$(envrun one "" 1 BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "the first run fails after writing the .env" '[ "$rc" -ne 0 ] && grep -q "^DATABASE_URL=" "$TMP/opapp/.env" && [ -z "$(ids_line)" ]'
check "it leaves the fresh-install marker" '[ -e "$TMP/opapp/.env.installing" ]'
# The re-run: the seed keeps the admin token it installed, so it prints no id.
out="$(envrun one "" "" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "the re-run keeps the .env's secrets and finishes the install" '[ "$rc" -eq 0 ] && grep -q "first install that stopped early" <<<"$out" && grep -q "keeping secrets" <<<"$out"'
check "the re-run lists exactly the setup token's id" '[ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ] && grep -q "^STATE=set " <<<"$out"'
check "the re-run resolves it by hash, read-only" 'grep -q "default_transaction_read_only=on" "$TMP/sudo.log" && grep -q "^BEGIN READ ONLY;$" "$TMP/sql.log"'
check "the re-run prints no id and no token" '! grep -q "$ID\|$TOKEN" <<<"$out" && ! grep -q "$ID\|$TOKEN" "$TMP/sed.log"'
check "the list step removes the marker" '[ ! -e "$TMP/opapp/.env.installing" ]'
cp "$TMP/opapp/.env" "$TMP/env.armed" || fixture_failed "env.armed copy"
out="$(envrun one "" "" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "a later re-run is an installed box's re-run" '[ "$rc" -eq 0 ] && ! grep -q "first install that stopped early" <<<"$out" && ! grep -q PGOPTIONS "$TMP/sudo.log" && [ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ]'

echo "a first install that runs through:"
rm -rf "${TMP:?}/opapp" "${TMP:?}/opetc" && mkdir -p "$TMP/opapp" || fixture_failed "empty opapp"
out="$(envrun one "$ID" "" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "it sets the list and leaves no marker" '[ "$rc" -eq 0 ] && [ "$(ids_line)" = "BARKPARK_OPERATOR_TOKEN_IDS=$ID" ] && [ ! -e "$TMP/opapp/.env.installing" ]'

echo "an old .env without the marker:"
fresh_env; cp "$TMP/opapp/.env" "$TMP/env.before" || fixture_failed "env.before copy"
out="$(envrun one "$ID" "" BARKPARK_SEED_ADMIN_TOKEN="$TOKEN")"; rc=$?
check "an unarmed box keeps its .env byte for byte" '[ "$rc" -eq 0 ] && cmp -s "$TMP/env.before" "$TMP/opapp/.env" && grep -q "^STATE=$" <<<"$out"'
check "it is not treated as fresh and the lookup does not run" '! grep -q "first install that stopped early" <<<"$out" && ! grep -q PGOPTIONS "$TMP/sudo.log" && [ ! -e "$TMP/opapp/.env.installing" ]'

echo "bp_mask_ids:"
masked="$(printf 'Admin token id: %s\n  To give this token platform operator access, add the id to\n  BARKPARK_OPERATOR_TOKEN_IDS and restart.\nSeeded welcome paper\n' "$ID" | bash -c '. "$1"; bp_mask_ids' _ "$TMP/mask.sh")"
check "the id is masked" '! grep -q "$ID" <<<"$masked" && grep -q "^Admin token id: <id, kept on the box>$" <<<"$masked"'
check "the hint is dropped and other lines pass through" '! grep -q "To give this token" <<<"$masked" && ! grep -q "and restart\.$" <<<"$masked" && grep -q "^Seeded welcome paper$" <<<"$masked"'

harness_finish "deploy-admin-token-recovery.test.sh"
