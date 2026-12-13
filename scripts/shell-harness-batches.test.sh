#!/usr/bin/env bash
# shell-harness-batches.test.sh — prove the batched shape of shell-harnesses.yml
# runs every leg, exactly once, and reports every red.
#
#   A  the committed .github/shell-harness-batches.json carries every leg of
#      .github/shell-harness-legs.json exactly once and equals a regeneration
#   B  mutations of it — a dropped leg, a doubled leg, an unknown leg, a moved
#      leg — each red the check by name, and the matrix script REFUSES to
#      dispatch a full roster from a file missing a leg
#   C  the matrix script's shapes: all legs -> the static batches whole (their
#      union is the roster); one leg -> per-leg, own name; two small legs ->
#      one "selected legs" job; none -> nothing; never both shapes at once
#   D  scripts/shell-harness-batch-run.sh runs every leg after a red one, exits
#      1 naming each failed leg, and refuses (2) zero or unknown legs
#
# Hermetic: mktemp copies, no network, no git writes to this checkout.
# Exit 0 all arms pass; 1 an arm failed; 2 cannot measure (or too few arms ran).

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
GEN="scripts/shell-harness-batches.py"
MATRIX="scripts/shell-harness-matrix.py"
BRUN="scripts/shell-harness-batch-run.sh"
LEGS=".github/shell-harness-legs.json"
BATCHES=".github/shell-harness-batches.json"
for f in "$GEN" "$MATRIX" "$BRUN" "$LEGS" "$BATCHES"; do
  [ -f "$f" ] || { echo "CANNOT MEASURE: $f is missing" >&2; exit 2; }
done
command -v python3 >/dev/null 2>&1 || { echo "CANNOT MEASURE: python3 missing" >&2; exit 2; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/shbt.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok - $*"; }
bad() { FAIL=$((FAIL + 1)); echo "not ok - $*"; }

# ── A: the committed file ─────────────────────────────────────────────────────
if out="$(python3 "$GEN" --check 2>&1)"; then ok "A check: $out"
else bad "A check: $out"; fi

# Independent count, not the generator's own word for it.
read -r NLEGS NPLACED NUNIQ NB <<<"$(python3 - "$LEGS" "$BATCHES" <<'PY'
import json, sys
legs = [l["slug"] for l in json.load(open(sys.argv[1]))]
b = json.load(open(sys.argv[2]))["batches"]
placed = [s for x in b for s in x["legs"]]
print(len(legs), len(placed), len(set(placed) & set(legs)), len(b))
PY
)"
if [ "$NLEGS" -gt 0 ] && [ "$NLEGS" = "$NPLACED" ] && [ "$NLEGS" = "$NUNIQ" ] && [ "$NB" -ge 6 ] && [ "$NB" -le 8 ]; then
  ok "A count: $NLEGS legs, $NPLACED placements, $NUNIQ distinct, $NB batches"
else bad "A count: legs=$NLEGS placements=$NPLACED distinct=$NUNIQ batches=$NB"; fi

# ── B: mutations ──────────────────────────────────────────────────────────────
mutate() { # <name> <python body acting on doc d>
  python3 - "$BATCHES" "$TMP/$1.json" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
exec(sys.argv[3])
open(sys.argv[2], "w").write(json.dumps(d, indent=2) + "\n")
PY
}
FIRST="$(python3 -c 'import json;print(json.load(open(".github/shell-harness-batches.json"))["batches"][0]["legs"][0])')"
mutate drop    'd["batches"][0]["legs"].pop(0)'
mutate double  'd["batches"][1]["legs"].append(d["batches"][0]["legs"][0])'
mutate unknown 'd["batches"][0]["legs"].append("no-such-leg")'
mutate moved   'd["batches"][1]["legs"].append(d["batches"][0]["legs"].pop(0))'
expect_red() { # <mutation> <grep pattern> <label>
  out="$(SHELL_HARNESS_BATCHES="$TMP/$1.json" python3 "$GEN" --check 2>&1)"; rc=$?
  if [ "$rc" -eq 1 ] && grep -q -- "$2" <<<"$out"; then ok "B $3: --check exit 1 ($(grep -m1 -- "$2" <<<"$out"))"
  else bad "B $3: expected exit 1 matching '$2', got exit $rc: $out"; fi
}
expect_red drop    "leg '$FIRST' is in no batch" "dropped leg"
expect_red double  "leg '$FIRST' is in 2 batches" "doubled leg"
expect_red unknown "'no-such-leg' is not a leg" "unknown leg"
expect_red moved   "is not what --write produces" "moved leg (coverage intact, drift)"

ALL="$(python3 -c 'import json;print(json.dumps({l["slug"]:"true" for l in json.load(open(".github/shell-harness-legs.json"))}))')"
out="$(SHELL_HARNESS_BATCHES="$TMP/drop.json" python3 "$MATRIX" "$ALL" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -q "missing: $FIRST" <<<"$out"; then ok "B matrix refuses a full roster from a file missing '$FIRST' (exit 2)"
else bad "B matrix with a dropped leg: expected exit 2 naming $FIRST, got $rc: $out"; fi

# ── C: matrix shapes ──────────────────────────────────────────────────────────
shape() { # <selection json> -> "<n per-leg> <n batch jobs> <legs in batches, sorted, comma> <batch names|>"
  python3 "$MATRIX" "$1" 2>/dev/null | python3 -c '
import json, sys
o = dict(l.rstrip("\n").split("=", 1) for l in sys.stdin if "=" in l)
m, b = json.loads(o["matrix"]), json.loads(o["batches"])
assert (o["any"] == "true") == bool(m) and (o["any-batch"] == "true") == bool(b), o
legs = sorted(s for x in b for s in x["legs"].split())
print(len(m), len(b), ",".join(legs) or "-", "|".join(x["name"] for x in b) or "-")'
}
SLUGS_SORTED="$(python3 -c 'import json;print(",".join(sorted(l["slug"] for l in json.load(open(".github/shell-harness-legs.json")))))')"
STATIC_NAMES="$(python3 -c 'import json;print("|".join(b["name"] for b in json.load(open(".github/shell-harness-batches.json"))["batches"]))')"
read -r m b legs names <<<"$(shape "$ALL")"
if [ "$m" = 0 ] && [ "$b" = "$NB" ] && [ "$legs" = "$SLUGS_SORTED" ] && [ "$names" = "$STATIC_NAMES" ]; then
  ok "C full roster: 0 per-leg jobs, $b batch jobs = the static batches, union of their legs = all $NLEGS legs"
else bad "C full roster: per-leg=$m batches=$b names=$names legs-match=$([ "$legs" = "$SLUGS_SORTED" ] && echo yes || echo no)"; fi

sel() { python3 -c 'import json,sys;w=set(sys.argv[1:]);print(json.dumps({l["slug"]:("true" if l["slug"] in w else "false") for l in json.load(open(".github/shell-harness-legs.json"))}))' "$@"; }
read -r m b legs names <<<"$(shape "$(sel doctor-matrix)")"
if [ "$m" = 1 ] && [ "$b" = 0 ]; then ok "C one leg: per-leg job under its own name, no batch"
else bad "C one leg: per-leg=$m batches=$b"; fi
read -r m b legs names <<<"$(shape "$(sel doctor-matrix merge-verb-table)")"
if [ "$m" = 0 ] && [ "$b" = 1 ] && [ "$legs" = "doctor-matrix,merge-verb-table" ] && [ "$names" = "shell-harness selected legs" ]; then
  ok "C two small legs: one 'shell-harness selected legs' job carrying both"
else bad "C two legs: per-leg=$m batches=$b legs=$legs names=$names"; fi
read -r m b legs names <<<"$(shape "$(sel)")"
if [ "$m" = 0 ] && [ "$b" = 0 ]; then ok "C no legs: neither job runs (any=false, any-batch=false)"
else bad "C no legs: per-leg=$m batches=$b"; fi
NOB="$TMP/absent.json"
read -r m b _ _ <<<"$(SHELL_HARNESS_BATCHES="$NOB" shape "$ALL")"
if [ "$m" = "$NLEGS" ] && [ "$b" = 0 ]; then ok "C no batches file at this head: all $NLEGS legs run per-leg (nothing skipped)"
else bad "C absent batches file: per-leg=$m batches=$b"; fi

# ── D: the batch runner ───────────────────────────────────────────────────────
cat >"$TMP/legs.json" <<'JSON'
[
 {"slug": "one",   "name": "one",   "timeout": 1, "fetch_depth": 1, "node": "", "arms": [{"name": "a", "run": "echo RAN-one", "env": {}}]},
 {"slug": "two",   "name": "two",   "timeout": 1, "fetch_depth": 1, "node": "", "arms": [{"name": "b", "run": "echo RAN-two; exit 3", "env": {}}]},
 {"slug": "three", "name": "three", "timeout": 1, "fetch_depth": 1, "node": "", "arms": [{"name": "c", "run": "echo RAN-three; exit 1", "env": {}}]},
 {"slug": "four",  "name": "four",  "timeout": 1, "fetch_depth": 1, "node": "", "arms": [{"name": "d", "run": "echo RAN-four", "env": {}}]}
]
JSON
out="$(cd "$TMP" && GITHUB_ACTIONS='' SHELL_HARNESS_LEGS="$TMP/legs.json" bash "$ROOT/$BRUN" one two three four 2>&1)"; rc=$?
ran="$(grep -c '^RAN-' <<<"$out")"
if [ "$rc" -eq 1 ] && [ "$ran" -eq 4 ] && grep -q -- '- two (exit 1' <<<"$out" && grep -q -- '- three (exit 1' <<<"$out" \
   && ! grep -q -- '- one (' <<<"$out" && ! grep -q -- '- four (' <<<"$out"; then
  ok "D two red legs of four: all 4 ran, exit 1, both 'two' and 'three' named, the greens not"
else bad "D red legs: exit $rc, ran $ran: $out"; fi
out="$(cd "$TMP" && SHELL_HARNESS_LEGS="$TMP/legs.json" bash "$ROOT/$BRUN" one four 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q "all 2 leg(s) of this batch passed" <<<"$out"; then ok "D all green: exit 0"
else bad "D all green: exit $rc: $out"; fi
out="$(cd "$TMP" && SHELL_HARNESS_LEGS="$TMP/legs.json" bash "$ROOT/$BRUN" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ]; then ok "D zero legs: refused (exit 2), never a green over nothing"
else bad "D zero legs: exit $rc: $out"; fi
out="$(cd "$TMP" && SHELL_HARNESS_LEGS="$TMP/legs.json" bash "$ROOT/$BRUN" one nope 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -q "nope" <<<"$out"; then ok "D unknown leg: refused (exit 2), named"
else bad "D unknown leg: exit $rc: $out"; fi

echo "── $PASS passed / $FAIL failed ──"
[ "$PASS" -ge 15 ] || { echo "only $PASS assertions ran — the harness shrank" >&2; exit 2; }
[ "$FAIL" -eq 0 ]
