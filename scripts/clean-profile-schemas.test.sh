#!/usr/bin/env bash
# clean-profile-schemas.test.sh: the checker behind compose-smoke's "clean
# profile" step, judged over fake schema lists. No docker, no network, < 1 s.
#
#   bash scripts/clean-profile-schemas.test.sh      (exit 0 = all green)
#
# Each case writes the three evidence files scripts/clean-profile-schemas.sh
# --ci collects (profile.txt, census.json, schemas.json) into a mktemp dir and
# runs scripts/clean-profile-schemas.sh --evidence on it, then asserts the exit
# code AND a line of the output, so a case cannot pass for the wrong reason.
# The allowed list is read from the REAL docs/setup/SETUP.md and the real
# api/priv/plugins tree, the same inputs CI uses.
#
# Exit: 0 all pass · 1 a case failed · 2 cannot measure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SH="$ROOT/scripts/clean-profile-schemas.sh"
PY="$ROOT/scripts/clean-profile-schemas.py"
command -v python3 >/dev/null || { echo "HARNESS-UNAVAILABLE: python3 missing" >&2; exit 2; }
[ -r "$SH" ] && [ -r "$PY" ] || { echo "HARNESS-UNAVAILABLE: checker missing" >&2; exit 2; }

. "$ROOT/scripts/lib/harness.sh"
# Exit 2 = cannot measure (see the header), so a scratch dir that cannot be made is a 2.
harness_tmpdir clean-profile-schemas-test || exit 2
# bad_out <label> <captured>: a FAIL, then the captured output, indented.
bad_out() { bad "$1"; printf '%s\n' "$2" | sed 's/^/       /' >&2; }

# census <plugin:schema,schema> ...  -> a Census.report_json/0 envelope
census() {
  python3 - "$@" <<'PY'
import json, sys
plugins = []
for arg in sys.argv[1:]:
    name, _, rest = arg.partition(":")
    schemas = [s for s in rest.split(",") if s]
    plugins.append({"name": name, "status": "ok", "schema_count": len(schemas),
                    "schemas": schemas, "error": None})
print(json.dumps({"ok": True, "plugin_count": len(plugins),
                  "schema_count": sum(p["schema_count"] for p in plugins),
                  "failed": [], "plugins": plugins}))
PY
}
# served <name> ...  -> a GET /v1/schemas/:dataset envelope
served() {
  python3 -c 'import json,sys; print(json.dumps({"_schemaVersion": 1, "schemas": [{"name": n, "title": n} for n in sys.argv[1:]]}))' "$@"
}

BULLDOCS="bulldocs:form_response,paper,paper_master,session"
MEDIA="media:mediaAsset,mediaCollection"
TASKS="tasks:listener,task"
# `tag` is a CORE schema: the app registers it on every box, outside the plugin
# registry (Barkpark.Content.TagRegistry, #21965), so it is served but in no
# plugin's census row. SETUP.md's clean row names it in "core schemas (tag)".
CLEAN_SERVED=(form_response paper paper_master session mediaAsset mediaCollection listener task tag)

# expect <label> <want-rc> <want-substring> <dir>
expect() {
  local label="$1" want="$2" needle="$3" dir="$4" out rc
  # evidence() prints no dir when a write failed; never judge half a fixture.
  [ -n "$dir" ] || { bad "$label: could not write the evidence fixture"; return; }
  out="$(bash "$SH" --evidence "$dir" 2>&1)"; rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<<"$out"; then
    ok "$label (rc=$rc): $(grep -m1 -F -- "$needle" <<<"$out")"
  else
    bad_out "$label: want rc=$want and '$needle', got rc=$rc:" "$out"
  fi
}

# evidence <name> <profile> <census-json> <schemas-json> -> dir, or nothing if a
# write failed (it runs in a command substitution, so it cannot count a FAIL).
evidence() {
  local d="$TMP/$1"
  mkdir -p "$d" &&
    printf '%s\n' "$2" >"$d/profile.txt" &&
    printf '%s\n' "$3" >"$d/census.json" &&
    printf '%s\n' "$4" >"$d/schemas.json" &&
    echo "$d"
}

echo "== clean profile schema check =="

# 0. The real doc resolves, and to plugins that exist.
out="$(python3 "$PY" --print-allowed 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'paper -> bulldocs' <<<"$out" && grep -qx 'media -> media' <<<"$out" \
   && grep -qx 'tasks -> tasks' <<<"$out" && [ "$(wc -l <<<"$out" | tr -d ' ')" = 3 ]; then
  ok "0) docs/setup/SETUP.md's clean row resolves: $(tr '\n' ' ' <<<"$out")"
else
  bad "0) docs/setup/SETUP.md's clean row did not resolve to paper -> bulldocs, media -> media, tasks -> tasks (rc=$rc): $out"
fi

# 1. Clean: only the documented plugins' schemas.
d="$(evidence clean clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served "${CLEAN_SERVED[@]}")")"
expect "1) a clean box passes" 0 "PASS  every schema on the clean box belongs to a documented plugin" "$d"
expect "1) and counts what it judged" 0 "9 schemas registered, 8 from the documented plugins (bulldocs, media, tasks), 1 core (tag), 0 stray" "$d"

# 2. One stray: a game schema from frt.
d="$(evidence one-stray clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS" frt:weapon)" "$(served "${CLEAN_SERVED[@]}" weapon)")"
expect "2) one stray schema fails" 1 "registers 1 schema(s) SETUP.md does not list for it: weapon from frt" "$d"
expect "2) and the stray line names schema and plugin" 1 "stray schema weapon                 plugin frt" "$d"

# 3. An unknown plugin: one the checker has never heard of is still a stray.
d="$(evidence unknown-plugin clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS" zz_newcomer:gadget)" "$(served "${CLEAN_SERVED[@]}" gadget)")"
expect "3) a schema from an unknown plugin fails" 1 "gadget from zz_newcomer" "$d"

# 4. A schema the API serves that no plugin registered (a legacy seeded type).
d="$(evidence no-plugin clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served "${CLEAN_SERVED[@]}" post)")"
expect "4) a schema no plugin registered fails" 1 "post from (no plugin)" "$d"

# 5. A census-only stray (registered, not served in this dataset) still counts.
d="$(evidence census-only clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS" sheets:sheet)" "$(served "${CLEAN_SERVED[@]}")")"
expect "5) a stray only the census shows fails" 1 "sheet from sheets" "$d"

# 6. A documented plugin missing from the box.
d="$(evidence missing-media clean "$(census "$BULLDOCS" "$TASKS")" "$(served paper task)")"
expect "6) a documented plugin that registered nothing fails" 1 "documented plugin(s) with nothing registered on this box: media" "$d"

# 7. Not a clean box: cannot judge.
d="$(evidence demo demo "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served "${CLEAN_SERVED[@]}")")"
expect "7) a demo box is not judged" 2 "resolved seed profile 'demo', not 'clean'" "$d"

# 8. Nothing registered: cannot judge, never a vacuous pass.
d="$(evidence empty clean "$(census)" "$(served)")"
expect "8) zero schemas is not a pass" 2 "registered ZERO schemas" "$d"

# 9. Missing evidence file.
d="$(evidence no-census clean "{}" "$(served paper)")" && rm -f "$d/census.json" || d=""
expect "9) a missing census is not a pass" 2 "cannot read the plugin census" "$d"

# 10. The doc is the source: a doc row naming a name no plugin has is a refusal,
#     and a doc that drops the row is a refusal.
mkdir -p "$TMP/doc"
sed 's/plugin schemas only (paper, media and tasks)/plugin schemas only (paper, nosuch and tasks)/' "$ROOT/docs/setup/SETUP.md" >"$TMP/doc/bad-name.md"
grep -qF '(paper, nosuch and tasks)' "$TMP/doc/bad-name.md" || bad "10) anchor drifted: SETUP.md has no '(paper, media and tasks)' row to mutate"
d="$TMP/clean"
out="$(python3 "$PY" --evidence "$d" --setup-doc "$TMP/doc/bad-name.md" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "names 'nosuch' for \`clean\`, which matches 0 plugins" <<<"$out"; then
  ok "10) a doc name no plugin has is a refusal"
else
  bad "10) a doc name no plugin has: want rc=2, got rc=$rc: $out"
fi
# An empty doc would earn the same refusal, so a failed write must red here.
grep -v '^| Schemas |' "$ROOT/docs/setup/SETUP.md" >"$TMP/doc/no-row.md" ||
  bad "10) could not write SETUP.md without its Schemas row"
out="$(python3 "$PY" --evidence "$d" --setup-doc "$TMP/doc/no-row.md" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF 'no table with a `clean` column and a `| Schemas |` row' <<<"$out"; then
  ok "10) a doc without the Schemas row is a refusal"
else
  bad "10) a doc without the Schemas row: want rc=2, got rc=$rc: $out"
fi
# Widening the doc widens the check: add frt to the row and case 2 passes.
sed 's/plugin schemas only (paper, media and tasks)/plugin schemas only (paper, media, tasks and frt)/' "$ROOT/docs/setup/SETUP.md" >"$TMP/doc/with-frt.md"
out="$(python3 "$PY" --evidence "$TMP/one-stray" --setup-doc "$TMP/doc/with-frt.md" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  ok "10) the check follows the doc: listing frt there makes weapon allowed"
else
  bad "10) listing frt in the doc did not allow weapon (rc=$rc): $out"
fi

# 11. The before number: the census main printed on 2026-12-12 (compose-smoke
#     run 48924734142, sha 382b4a59), every plugin on. The schema list is the
#     census's names.
# The commas are the census() row format (plugin:schema,schema), not separators.
# shellcheck disable=SC2054
BEFORE=(
  barkifact:barkifact
  "$BULLDOCS"
  ecosystem_panel:
  forms:form_endpoint,form_submission
  frt:ability,arena,bossAbility,bossType,cameraPreset,coordinatorLoop,enemyType,gameClock,hudElement,overlay,pickup,player,playerStat,projectileType,runRuleset,rune,scalingCurve,sound,spreeTier,theme,timeState,upgradeCard,vfx,waveTemplate,weapon
  github:
  grip:fact
  "$MEDIA"
  onixedit:book
  pulse:
  quiz:quiz
  scaffy:command
  sheets:sheet
  tasks:listener,task
  tickets:ticket
)
# Every box also serves the core `tag` schema, which the row allows.
d="$(evidence before clean "$(census "${BEFORE[@]}")" "$(served tag)")"
expect "11) before: main on 2026-12-12, every plugin on: 42 plugin schemas + core tag, 34 stray" 1 "43 schemas registered, 8 from the documented plugins (bulldocs, media, tasks), 1 core (tag), 34 stray" "$d"
# After: the same census with BARKPARK_PLUGINS=bulldocs,media,tasks, which keeps
# only those plugins in the registry: 0 stray.
AFTER=()
for row in "${BEFORE[@]}"; do
  case "${row%%:*}" in bulldocs|media|tasks) AFTER+=("$row") ;; esac
done
d="$(evidence after clean "$(census "${AFTER[@]}")" "$(served tag)")"
expect "11) after: main's census with bulldocs,media,tasks, plus core tag: 0 stray" 0 "9 schemas registered, 8 from the documented plugins (bulldocs, media, tasks), 1 core (tag), 0 stray" "$d"
# #36668 (2.2c) makes every whitelist add indx, as it adds media. Indx registers
# no schemas, so it shows in the census with none and adds no stray.
d="$(evidence after-indx clean "$(census "${AFTER[@]}" indx:)" "$(served tag)")"
expect "11) after, with indx always on (#36668): still 0 stray" 0 "0 stray" "$d"

# 14. Core schemas come from the doc too (lead's choice (b), 2026-12-13): the
#     row names `tag` as core, and the check has no core list of its own.
out="$(python3 "$PY" --evidence "$TMP/clean" 2>&1)"
grep -qF 'tag -> core' <<<"$out" && ok "14) the real SETUP.md row names tag as core" \
  || bad "14) the real SETUP.md row does not name tag as core: $out"
# The first real s8 run (49136222118): the three plugins plus tag. Green now.
d="$(evidence ci-first clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served "${CLEAN_SERVED[@]}")")"
expect "14) tag and the three plugins pass" 0 "PASS  every schema" "$d"
# The list must stay complete: one more schema no plugin registered is red, naming only it.
d="$(evidence core-plus-unknown clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served "${CLEAN_SERVED[@]}" widget)")"
expect "14) tag plus an unknown schema with no plugin fails, naming only that one" 1 "registers 1 schema(s) SETUP.md does not list for it: widget from (no plugin)" "$d"
# A core schema the doc names but the box lacks is red, like a missing plugin.
d="$(evidence core-missing clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served form_response paper paper_master session mediaAsset mediaCollection listener task)")"
expect "14) a documented core schema the box does not register fails" 1 "documented core schema(s) this box does not register: tag" "$d"
# Core means "no plugin registered it": a plugin that registers `tag` is judged as that plugin.
d="$(evidence core-by-plugin clean "$(census "$BULLDOCS" "$MEDIA" "$TASKS" frt:tag)" "$(served "${CLEAN_SERVED[@]}")")"
expect "14) tag registered by another plugin is that plugin's stray" 1 "tag from frt" "$d"
# The check follows the doc: drop the core group and tag is a stray again.
sed 's/ and core schemas (tag)//' "$ROOT/docs/setup/SETUP.md" >"$TMP/doc/no-core.md"
grep -qF 'core schemas (tag)' "$TMP/doc/no-core.md" && bad "14) anchor drifted: could not drop the core group from SETUP.md"
out="$(python3 "$PY" --evidence "$TMP/ci-first" --setup-doc "$TMP/doc/no-core.md" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'tag from (no plugin)' <<<"$out"; then
  ok "14) without the core group in the doc, tag is a stray again"
else
  bad "14) without the core group: want rc=1 and 'tag from (no plugin)', got rc=$rc: $out"
fi

# 12. The --ci path, end to end against a FAKE docker (no daemon): the boot,
#     the three read-only reads, the verdict, the teardown, and no token value
#     in any docker argv (the request expands it inside the container).
mkdir -p "$TMP/bin"
cat >"$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
case "$*" in *" up -d"*) printf 'UP-ENV BARKPARK_PLUGINS=%s BARKPARK_SEED_PROFILE=%s\n' "${BARKPARK_PLUGINS-<unset>}" "${BARKPARK_SEED_PROFILE-<unset>}" >>"$FAKE_LOG" ;; esac
[ "$1" = inspect ] && { case "$*" in *RestartCount*) echo 0 ;; *) echo true ;; esac; exit 0; }
[ "$1" = logs ] && exit 0
case "$*" in
  *" ps -q api"*) echo cid-fake ;;
  *"Seeds.profile"*) echo "some rpc banner"; echo "$FAKE_PROFILE" ;;
  *"Census.report_json"*) echo "$FAKE_CENSUS" ;;
  *"/v1/schemas/"*) echo "$FAKE_SCHEMAS" ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"
fake_ci() { # fake_ci <label> <want-rc> <needle> <census-json> <schemas-json>
  local out rc
  : >"$TMP/argv.log"
  out="$(PATH="$TMP/bin:$PATH" FAKE_LOG="$TMP/argv.log" RUNNER_TEMP="$TMP" FAKE_PROFILE=clean \
        FAKE_CENSUS="$4" FAKE_SCHEMAS="$5" bash "$SH" --ci 2>&1)"; rc=$?
  if [ "$rc" -eq "$2" ] && grep -qF -- "$3" <<<"$out"; then
    ok "$1 (rc=$rc): $(grep -m1 -F -- "$3" <<<"$out")"
  else
    bad_out "$1: want rc=$2 and '$3', got rc=$rc:" "$out"
  fi
}
fake_ci "12) --ci on a fake clean box passes" 0 "PASS  every schema" \
  "$(census "$BULLDOCS" "$MEDIA" "$TASKS")" "$(served "${CLEAN_SERVED[@]}")"
grep -qx 'UP-ENV BARKPARK_PLUGINS=bulldocs,media,tasks BARKPARK_SEED_PROFILE=clean' "$TMP/argv.log" \
  && ok "12) --ci boots the box a clean install gets (BARKPARK_PLUGINS=bulldocs,media,tasks, profile clean)" \
  || bad "12) --ci did not boot with the clean install's env: $(grep UP-ENV "$TMP/argv.log")"
grep -q -- '-p bp-smoke-clean down -v' "$TMP/argv.log" && ok "12) --ci tears its stack down" || bad "12) --ci never ran compose down"
grep -q -- 'up -d' "$TMP/argv.log" && grep -q 'v1/schemas/\$DATASET' "$TMP/argv.log" \
  && ok "12) --ci booted and read the schema list in-container" || bad "12) --ci did not boot or read the schema list"
if grep -q 'bp_admin_' "$TMP/argv.log"; then bad "12) a token value reached docker's argv"; else ok "12) no token value in any docker argv"; fi
fake_ci "12) --ci on a fake box with a stray fails" 1 "weapon from frt" \
  "$(census "$BULLDOCS" "$MEDIA" "$TASKS" frt:weapon)" "$(served "${CLEAN_SERVED[@]}")"

# 13. One list, four places: what a clean first install writes (deploy.sh and
#     its embedded copy, bp setup's CleanPlugins, the commented .env.example
#     line) must be the plugin set SETUP.md's clean row resolves to, so the
#     smoke boot, the installers and the doc cannot drift apart.
doc_set="$(python3 "$PY" --print-allowed | sed 's/.* -> //' | sort | paste -sd, -)"
sorted() { tr ',' '\n' <<<"$1" | sort | paste -sd, -; }
deploy_list="$(sed -n 's/^CLEAN_PLUGINS="\([^"]*\)"$/\1/p' "$ROOT/deploy.sh")"
embedded_list="$(sed -n 's/^CLEAN_PLUGINS="\([^"]*\)"$/\1/p' "$ROOT/internal/cli/setup/assets/deploy.sh")"
go_list="$(sed -n 's/^const CleanPlugins = "\([^"]*\)"$/\1/p' "$ROOT/internal/cli/setup/plugins.go")"
example_list="$(sed -n 's/^#   BARKPARK_PLUGINS=\(.*\)$/\1/p' "$ROOT/.env.example")"
for pair in "deploy.sh:$deploy_list" "internal/cli/setup/assets/deploy.sh:$embedded_list" \
            "internal/cli/setup/plugins.go CleanPlugins:$go_list" ".env.example:$example_list"; do
  where="${pair%%:*}" list="${pair#*:}"
  if [ -n "$list" ] && [ "$(sorted "$list")" = "$doc_set" ]; then
    ok "13) $where writes $list, the plugins SETUP.md's clean row names"
  else
    bad "13) $where writes '${list:-<nothing found>}', but SETUP.md's clean row resolves to $doc_set"
  fi
done

echo
harness_finish "clean-profile-schemas.test.sh"
