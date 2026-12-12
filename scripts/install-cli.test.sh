#!/usr/bin/env bash
# Hermetic behavioral regression for install-cli.sh's PATH postcondition.
#
# No real network, no writes outside an isolated $TMP: a fake `curl` (shadowing
# the real one on a PATH-only bin dir) "downloads" a fake bp binary, the install
# dir + $HOME are throwaway, and every network fetch is appended to DANGER_LOG.
# The proofs, one per acceptance obligation:
#   (a) after a simulated install, a FRESHLY-SPAWNED child shell resolves bp;
#   (b) the login rc file was patched (once) when bp started off-PATH;
#   (c) re-running the installer does NOT double-append the rc stanza;
#   (d) the GUI-agent stale-PATH caveat is printed;
#   (e) the Windows mirror (install-cli.ps1) carries the same verify + caveat;
#   (g) with no BARKPARK_BIN_DIR, bp goes to $HOME/.local/bin and nowhere else;
#   (i) replacing a bp prints the old and the new version first;
#   (j) --help prints usage and installs nothing;
#   (k) with no HOME and no BARKPARK_BIN_DIR the install stops.
#
# Templated on scripts/fetch-prebuilt.test.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
fails=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1 (cond: $2)"; fi; }

# ── Digest: resolve ONE tool up front, then REFUSE on failure ───────────────
# `shasum` is the macOS-canonical digest tool; GNU coreutils ships `sha256sum`
# and `shasum` only arrives with perl. RESOLUTION falls back (that is a probe);
# EXECUTION does not — a silent fallback hides a broken canonical tool exactly
# the way a silent skip does. A failed or empty digest is a REFUSAL, never an
# empty string: `x="$(shasum …)"` does not trip `set -e`, and two empty
# captures compare EQUAL, so the assertion prints PASS having measured nothing.
DIGEST_BIN=""
if DIGEST_BIN="$(command -v shasum 2>/dev/null)" && [ -n "$DIGEST_BIN" ]; then
  DIGEST_DESC="$DIGEST_BIN -a 256"
  digest_run() { "$DIGEST_BIN" -a 256 "$@"; }
elif DIGEST_BIN="$(command -v sha256sum 2>/dev/null)" && [ -n "$DIGEST_BIN" ]; then
  DIGEST_DESC="$DIGEST_BIN"
  digest_run() { "$DIGEST_BIN" "$@"; }
else
  echo "CANNOT MEASURE: no digest tool on PATH (need shasum or sha256sum)" >&2
  exit 2
fi
digest() {
  local out rc
  out="$(digest_run "$@" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "CANNOT MEASURE: digest tool '$DIGEST_DESC' failed (exit $rc) on: $* -- $out" >&2
    return 1
  fi
  if [ -z "$out" ]; then
    echo "CANNOT MEASURE: digest tool '$DIGEST_DESC' produced an EMPTY digest for: $*" >&2
    return 1
  fi
  printf '%s\n' "$out"
}
die_digest() {
  echo "CANNOT MEASURE: $* — refusing to compare unmeasured digests" >&2
  exit 2
}
# Compare two already-captured digests WITHOUT re-entering `eval`, so no call
# site can smuggle an unguarded `$( … )` back into an equality assertion.
check_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (digests differ)"; fi; }

TMP="$(mktemp -d)"
cleanup() { chmod -R u+w "$TMP" 2>/dev/null || true; find "$TMP" -depth -delete 2>/dev/null || true; }
trap cleanup EXIT

# ── Fakes: a curl that serves a fake bp binary; checksums.txt 404s so the
# installer takes its documented warn-and-continue branch (checksum policy is
# covered elsewhere — this test is about the PATH postcondition). ────────────
FAKE="$TMP/fakebin"
mkdir -p "$FAKE"

# The "released" bp: a tiny executable so `command -v bp` in a child shell and
# the installer's `bp version` readout both succeed.
FAKE_BP_SRC="$TMP/fake-bp"
cat > "$FAKE_BP_SRC" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = version ] && { echo '{"cli_version":"9.9.9-test"}'; exit 0; }
exit 0
EOF

cat > "$FAKE/curl" <<EOF
#!/usr/bin/env bash
# Fake curl: understands the installer's two GETs. -o OUT names the sink.
out=""; url=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -*) shift ;;
    *)  url="\$1"; shift ;;
  esac
done
echo "curl \$url" >> "\$DANGER_LOG"
case "\$url" in
  *checksums.txt) exit 22 ;;               # simulate 404 -> installer warns
  *) cp "$FAKE_BP_SRC" "\$out" ;;
esac
exit 0
EOF
chmod +x "$FAKE"/* "$FAKE_BP_SRC"

DANGER_LOG="$TMP/danger.log"

# A genuinely fresh child shell — the "new terminal" a real user opens. env -i
# scrubs the environment so the ONLY way bp resolves is via the rc file this
# login shell reads. Mirrors what install-cli.sh's own probe asserts, but is
# computed INDEPENDENTLY here so the proof does not lean on installer internals.
# $2 is the bin dir the install used: the child must run THAT bp, so a bp in
# a system dir on this machine (macOS path_helper adds /usr/local/bin) does not
# satisfy the check.
child_shell_resolves_bp() {
  local home="$1" bin="$2"
  [ "$(env -i HOME="$home" TERM=dumb bash -l -c 'command -v bp' 2>/dev/null | tail -n 1)" = "$bin/bp" ]
}

run_install() {
  # $1 = HOME, $2 = BIN_DIR, $3 = output file. SHELL=bash so the installer maps
  # to a bash rc file and probes with bash -l (no live network: fake curl only).
  env -i PATH="$FAKE:/usr/bin:/bin" HOME="$1" SHELL="/bin/bash" \
    DANGER_LOG="$DANGER_LOG" BARKPARK_CLI_RELEASE_BASE="https://example.invalid/rel" \
    BARKPARK_BIN_DIR="$2" \
    /bin/sh "$HERE/install-cli.sh" > "$3" 2>&1
}

# ════════════════════════════════════════════════════════════════════════════
echo "== install onto a fresh HOME: off-PATH bp -> rc patched, clean shell finds bp =="
H1="$TMP/home1"; BIN1="$TMP/bin1"
mkdir -p "$H1" "$BIN1"
# Precondition: a brand-new terminal does NOT resolve bp (nothing installed).
check "precondition: fresh child shell does NOT resolve bp yet" \
  "! child_shell_resolves_bp '$H1' '$BIN1'"
: > "$DANGER_LOG"
run_install "$H1" "$BIN1" "$TMP/out1.txt"
rc=$?
check "installer exits 0" "[ '$rc' = 0 ]"
check "bp binary landed in BIN_DIR" "[ -x '$BIN1/bp' ]"
# rc file selection: bash + no .bashrc/.bash_profile -> ~/.profile.
RC1="$H1/.profile"
check "login rc file (.profile) was created/patched" "[ -f '$RC1' ]"
check "rc patch carries the idempotency marker" \
  "grep -qF 'barkpark-bp path' '$RC1'"
check "rc patch exports BIN_DIR ahead of PATH" \
  "grep -qF 'export PATH=\"$BIN1:\$PATH\"' '$RC1'"
# (a) THE postcondition: a freshly-spawned child shell now resolves bp.
check "(a) a freshly-spawned child shell resolves bp after install" \
  "child_shell_resolves_bp '$H1' '$BIN1'"
# (d) GUI-agent caveat printed.
check "(d) GUI-agent stale-PATH caveat is printed" \
  "grep -qF 'already-running agent' '$TMP/out1.txt'"
check "installer announces the rc patch" \
  "grep -qF 'added $BIN1 to PATH in $RC1' '$TMP/out1.txt'"
# Only the network fetch touched DANGER_LOG (no rogue side-effect command).
check "only curl fetches were logged (no other dangerous command)" \
  "grep -q '^curl ' '$DANGER_LOG' && ! grep -qv '^curl ' '$DANGER_LOG'"

echo "== re-run is idempotent: rc stanza is NOT double-appended =="
before_sha="$(digest "$RC1")" || die_digest "rc file before re-run"
before_sha="${before_sha%% *}"
marker_count_before="$(grep -cF 'barkpark-bp path' "$RC1")"
: > "$DANGER_LOG"
run_install "$H1" "$BIN1" "$TMP/out2.txt"
rc=$?
marker_count_after="$(grep -cF 'barkpark-bp path' "$RC1")"
after_sha="$(digest "$RC1")" || die_digest "rc file after re-run"
after_sha="${after_sha%% *}"
check "re-run exits 0" "[ '$rc' = 0 ]"
check "(c) marker appears exactly once before and after re-run" \
  "[ '$marker_count_before' = 1 ] && [ '$marker_count_after' = 1 ]"
check_eq "(c) rc file is byte-identical after re-run (no double-append)" \
  "$before_sha" "$after_sha"
check "re-run still resolves bp in a fresh child shell" \
  "child_shell_resolves_bp '$H1' '$BIN1'"

echo "== when a fresh shell already resolves bp, no rc file is touched =="
H3="$TMP/home3"; BIN3="$TMP/bin3"
mkdir -p "$H3" "$BIN3"
# Pre-seed .profile with the export already present (simulating a prior install
# or a user who set it up by hand): installer must NOT re-patch.
printf '# barkpark-bp path (added by install-cli)\nexport PATH="%s:$PATH"\n' "$BIN3" > "$H3/.profile"
seed_sha="$(digest "$H3/.profile")" || die_digest "seeded rc file before install"
seed_sha="${seed_sha%% *}"
: > "$DANGER_LOG"
run_install "$H3" "$BIN3" "$TMP/out3.txt"
rc=$?
check "seeded-rc install exits 0" "[ '$rc' = 0 ]"
seed_sha_after="$(digest "$H3/.profile")" || die_digest "seeded rc file after install"
seed_sha_after="${seed_sha_after%% *}"
check_eq "(b) pre-satisfied PATH leaves the rc file untouched" \
  "$seed_sha" "$seed_sha_after"
check "seeded-rc install does NOT re-announce a patch" \
  "! grep -qF 'added $BIN3 to PATH' '$TMP/out3.txt'"
check "seeded-rc install still prints the GUI-agent caveat" \
  "grep -qF 'already-running agent' '$TMP/out3.txt'"

echo "== BARKPARK_MODIFY_PATH=no leaves the rc file alone and says how =="
H5="$TMP/home5"; BIN5="$TMP/bin5"
mkdir -p "$H5" "$BIN5"
: > "$DANGER_LOG"
env -i PATH="$FAKE:/usr/bin:/bin" HOME="$H5" SHELL="/bin/bash" \
  DANGER_LOG="$DANGER_LOG" BARKPARK_CLI_RELEASE_BASE="https://example.invalid/rel" \
  BARKPARK_BIN_DIR="$BIN5" BARKPARK_MODIFY_PATH=no \
  /bin/sh "$HERE/install-cli.sh" > "$TMP/out5.txt" 2>&1
rc=$?
check "MODIFY_PATH=no install exits 0" "[ '$rc' = 0 ]"
check "MODIFY_PATH=no creates no rc file" "[ ! -e '$H5/.profile' ]"
check "MODIFY_PATH=no prints the export line to add by hand" \
  "grep -qF 'export PATH=\"$BIN5:' '$TMP/out5.txt'"

echo "== an explicit BARKPARK_BIN_DIR that is not writable stops the install =="
H4="$TMP/home4"; RO4="$TMP/ro4"
mkdir -p "$H4" "$RO4"; chmod 555 "$RO4"
run_install "$H4" "$RO4/sub" "$TMP/out4.txt"
rc=$?
check "(f) installer exits non-zero" "[ '$rc' != 0 ]"
check "(f) it names BARKPARK_BIN_DIR" "grep -qF \"BARKPARK_BIN_DIR='$RO4/sub' is not writable\" '$TMP/out4.txt'"
check "(f) nothing fell back to ~/.local/bin" "[ ! -e '$H4/.local/bin/bp' ]"
chmod 755 "$RO4"

echo "== with no BARKPARK_BIN_DIR, bp goes to \$HOME/.local/bin and the bp on PATH is left alone =="
H5="$TMP/home5"; OLD5="$TMP/old5"
mkdir -p "$H5" "$OLD5"
printf '#!/bin/sh\necho old\n' > "$OLD5/bp"; chmod +x "$OLD5/bp"
old5_sha="$(digest "$OLD5/bp")" || die_digest "old bp before install"
old5_sha="${old5_sha%% *}"
env -i PATH="$OLD5:$FAKE:/usr/bin:/bin" HOME="$H5" SHELL="/bin/bash" \
  DANGER_LOG="$DANGER_LOG" BARKPARK_CLI_RELEASE_BASE="https://example.invalid/rel" \
  /bin/sh "$HERE/install-cli.sh" > "$TMP/out5.txt" 2>&1
rc=$?
check "(g) installer exits 0" "[ '$rc' = 0 ]"
check "(g) it names \$HOME/.local/bin as the default" \
  "grep -qF 'installing into $H5/.local/bin (the default; set BARKPARK_BIN_DIR' '$TMP/out5.txt'"
check "(g) it created \$HOME/.local/bin and put bp there" "[ -x '$H5/.local/bin/bp' ]"
old5_after="$(digest "$OLD5/bp")" || die_digest "old bp after install"
old5_after="${old5_after%% *}"
check_eq "(g) the bp already on PATH is byte-identical" "$old5_sha" "$old5_after"
check "(g) it prints how to put the dir on this shell's PATH" \
  "grep -qF 'export PATH=\"$H5/.local/bin:\$PATH\"' '$TMP/out5.txt'"
check "(g) the script has no default that writes /usr/local/bin" \
  "! grep -v '^ *#' '$HERE/install-cli.sh' | grep -v 'only when' | grep -vF 'BARKPARK_BIN_DIR=/usr/local/bin' | grep -qF '/usr/local/bin'"

echo "== under sudo with no BARKPARK_BIN_DIR the install stops before it downloads =="
H10="$TMP/home10"; FAKEID="$TMP/fakeid"
mkdir -p "$H10" "$FAKEID"
printf '#!/bin/sh\necho 0\n' > "$FAKEID/id"; chmod +x "$FAKEID/id"
: > "$DANGER_LOG"
env -i PATH="$FAKEID:$FAKE:/usr/bin:/bin" HOME="$H10" SHELL="/bin/bash" SUDO_USER=someone \
  DANGER_LOG="$DANGER_LOG" BARKPARK_CLI_RELEASE_BASE="https://example.invalid/rel" \
  /bin/sh "$HERE/install-cli.sh" > "$TMP/out10.txt" 2>&1
rc=$?
check "(l) installer exits non-zero" "[ '$rc' != 0 ]"
check "(l) it names the sudo env BARKPARK_BIN_DIR form" \
  "grep -qF 'sudo env BARKPARK_BIN_DIR=/usr/local/bin sh' '$TMP/out10.txt'"
check "(l) nothing was downloaded or installed" "[ ! -s '$DANGER_LOG' ] && [ ! -e '$H10/.local/bin/bp' ]"

echo "== a bp already at the target: old and new versions are printed before the replace =="
H7="$TMP/home7"; BIN7="$TMP/bin7"
mkdir -p "$H7" "$BIN7"
printf '#!/bin/sh\necho "{\\"cli_version\\":\\"1.0.0\\"}"\n' > "$BIN7/bp"; chmod +x "$BIN7/bp"
run_install "$H7" "$BIN7" "$TMP/out7.txt"
rc=$?
check "(i) installer exits 0" "[ '$rc' = 0 ]"
check "(i) it prints the old and the new version" \
  "grep -qF 'replacing $BIN7/bp: bp 1.0.0 -> bp 9.9.9-test' '$TMP/out7.txt'"
check "(i) the replace line comes before the installed line" \
  "[ \"\$(grep -n 'replacing ' '$TMP/out7.txt' | cut -d: -f1)\" -lt \"\$(grep -n 'installed bp' '$TMP/out7.txt' | cut -d: -f1)\" ]"
check "(i) a fresh target prints no replace line" "! grep -qF 'replacing ' '$TMP/out1.txt'"

echo "== --help prints usage and installs nothing =="
H8="$TMP/home8"; mkdir -p "$H8"
: > "$DANGER_LOG"
env -i PATH="$FAKE:/usr/bin:/bin" HOME="$H8" SHELL="/bin/bash" DANGER_LOG="$DANGER_LOG" \
  /bin/sh "$HERE/install-cli.sh" --help > "$TMP/out8.txt" 2>&1
rc=$?
check "(j) --help exits 0" "[ '$rc' = 0 ]"
check "(j) --help prints usage" "grep -qF 'Usage:' '$TMP/out8.txt'"
check "(j) --help names BARKPARK_BIN_DIR and the default" \
  "grep -qF 'BARKPARK_BIN_DIR' '$TMP/out8.txt' && grep -qF 'Default: \$HOME/.local/bin' '$TMP/out8.txt'"
check "(j) --help downloads nothing" "[ ! -s '$DANGER_LOG' ]"
check "(j) --help creates no bin dir" "[ ! -e '$H8/.local' ]"
env -i PATH="$FAKE:/usr/bin:/bin" HOME="$H8" SHELL="/bin/bash" DANGER_LOG="$DANGER_LOG" \
  /bin/sh "$HERE/install-cli.sh" -h > "$TMP/out8h.txt" 2>&1
check "(j) -h prints usage too" "grep -qF 'Usage:' '$TMP/out8h.txt'"
env -i PATH="$FAKE:/usr/bin:/bin" HOME="$H8" SHELL="/bin/bash" DANGER_LOG="$DANGER_LOG" \
  /bin/sh "$HERE/install-cli.sh" --bogus > "$TMP/out8b.txt" 2>&1
rc=$?
check "(j) an unknown argument exits 2" "[ '$rc' = 2 ]"
check "(j) an unknown argument downloads nothing" "[ ! -s '$DANGER_LOG' ]"

echo "== with no HOME and no BARKPARK_BIN_DIR the install stops =="
: > "$DANGER_LOG"
env -i PATH="$FAKE:/usr/bin:/bin" SHELL="/bin/bash" DANGER_LOG="$DANGER_LOG" \
  BARKPARK_CLI_RELEASE_BASE="https://example.invalid/rel" \
  /bin/sh "$HERE/install-cli.sh" > "$TMP/out9.txt" 2>&1
rc=$?
check "(k) installer exits non-zero" "[ '$rc' != 0 ]"
check "(k) it says HOME is not set" "grep -qF 'HOME is not set' '$TMP/out9.txt'"

echo "== a bp earlier on PATH than the new one is named in a warning =="
H6="$TMP/home6"; OTHER6="$TMP/other6"; BIN6="$TMP/bin6"
mkdir -p "$H6" "$OTHER6" "$BIN6"
printf '#!/bin/sh\necho "{\\"cli_version\\":\\"1.0.0\\"}"\n' > "$OTHER6/bp"; chmod +x "$OTHER6/bp"
printf '# barkpark-bp path (added by install-cli)\nexport PATH="%s:$PATH"\n' "$OTHER6" > "$H6/.profile"
env -i PATH="$OTHER6:$FAKE:/usr/bin:/bin" HOME="$H6" SHELL="/bin/bash" \
  DANGER_LOG="$DANGER_LOG" BARKPARK_CLI_RELEASE_BASE="https://example.invalid/rel" \
  BARKPARK_BIN_DIR="$BIN6" /bin/sh "$HERE/install-cli.sh" > "$TMP/out6.txt" 2>&1
rc=$?
check "(h) installer exits 0" "[ '$rc' = 0 ]"
check "(h) bp landed in BARKPARK_BIN_DIR" "[ -x '$BIN6/bp' ]"
check "(h) the warning names the shadowing bp and its version" \
  "grep -qF 'another bp comes first on PATH: $OTHER6/bp (version 1.0.0)' '$TMP/out6.txt'"

echo "== Windows mirror (install-cli.ps1) carries the same postcondition =="
PS1="$HERE/install-cli.ps1"
check "(e) ps1 spawns a fresh child process to verify PATH" \
  "grep -qF 'Test-FreshShellResolvesBp' '$PS1'"
check "(e) ps1 rebuilds PATH from the registry (Machine + User), not \$env:Path" \
  "grep -qF \"GetEnvironmentVariable('Path', 'Machine')\" '$PS1'"
check "(e) ps1 runs the probe in a -NoProfile child host" \
  "grep -qF -e '-NoProfile -NonInteractive' '$PS1'"
check "(e) ps1 answers -Help with usage before any download" \
  "[ \"\$(grep -n 'Write-Host \$Usage; exit 0' '$PS1' | cut -d: -f1)\" -lt \"\$(grep -n 'Invoke-WebRequest -Uri \$url' '$PS1' | cut -d: -f1)\" ]"
check "(e) ps1 prints the old and new version before it replaces bp.exe" \
  "grep -qF 'Note \"replacing \${dest}: bp \$oldVer -> bp \$newVer\"' '$PS1'"
check "(e) ps1 is ASCII only (Windows PowerShell 5.1 misreads UTF-8 without a BOM)" \
  "! LC_ALL=C grep -q '[^ -~	]' '$PS1'"
check "(e) ps1 prints the GUI-agent stale-PATH caveat" \
  "grep -qF \"already-running agent won't see bp\" '$PS1'"

echo "== the old string-membership PATH check is gone from install-cli.sh =="
check "install-cli.sh no longer relies on the membership-only warning" \
  "! grep -qF '*\":\${BIN_DIR}:\"*)' '$HERE/install-cli.sh'"

if [ "$fails" -ne 0 ]; then
  echo "install-cli tests: $fails failure(s)" >&2
  exit 1
fi
echo "install-cli tests: PASS"
