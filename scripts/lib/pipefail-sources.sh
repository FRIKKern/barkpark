# shellcheck shell=bash
# Loaded by pipefail-sigpipe-scan.sh. Resolve only local shell modules. Never
# execute the input, expand a glob or count a wiring declaration as a call.

# The wiring census names the literal array behind a computed basename,
# e.g. test-<ARMS>.sh. Match the source command's prefix and extension, then
# expand only the words in that array. A similarly named orphan stays out.
declared_modules() {
  local pattern='^([A-Za-z0-9_.-]*)[$][{]?[A-Za-z_][A-Za-z_0-9]*[}]?([.][a-z]+)$'
  [[ "$1" =~ $pattern ]] || return 0
  awk -v dir="$2" -v pre="${BASH_REMATCH[1]}" -v ext="${BASH_REMATCH[2]}" '
    /^# selftest-wiring-census: sources scripts\/[A-Za-z0-9_.-]*<[A-Za-z_][A-Za-z_0-9]*>\.[a-z]+$/ {
      split($4, parts, /[<>]/)
      if (parts[1] == "scripts/" pre && parts[3] == ext) name = parts[2]
    }
    name && !inside && $0 ~ "^" name "=\\(" { inside = 1; sub("^" name "=\\(", "") }
    inside {
      sub(/#.*/, "")
      last = sub(/\).*/, "")
      for (i = 1; i <= NF; i++) if ($i ~ /^[A-Za-z0-9_.-]+$/)
        print dir "/" pre $i ext
      if (last) exit
    }' "$3"
}

source_paths() {
  local dir="$1" line="$2" path
  case "$line" in
    *'$(dirname '*')/'*) path="${line#*)/}"; path="${path%%[[:space:]]*}" ;;
    *) read -r _ path _ <<<"$line" ;;
  esac
  path="${path%;}"
  path="${path//\"/}"
  path="${path//\'/}"
  case "$path" in
    ./*) path="${path#./}" ;;
    '$ROOT/scripts/'*|'$REPO_ROOT/scripts/'*|scripts/*) path="${path#*scripts/}" ;;
    '$'*_DIR/*|'$'*'_DIR}/'*|'$DIR/'*|'$HERE/'*|'${DIR}/'*|'${HERE}/'*) path="${path#*/}" ;;
    "$dir"/*) path="${path#"$dir"/}" ;;
  esac
  case "/$path/" in */../*|*//*|*/./*) return 0 ;; esac
  case "$path" in *.sh|*.bash) ;; *) return 0 ;; esac
  case "$path" in
    *'$'*) declared_modules "$path" "$dir" "$3" ;;
    *[!a-zA-Z0-9_./-]*) return 0 ;;
    *) printf '%s/%s\n' "$dir" "$path" ;;
  esac
}

# A queue entry carries both options as they stood at the source line. Record
# each (path, mode) once so nested and circular sources terminate on Bash 3.2.
queued=$'\n'
modes=()
queue_source() {
  local dir="${1%/*}" module key paths
  [ "$dir" != "$1" ] || dir=.
  paths="$(source_paths "$dir" "$2" "$1")" || { cannot_read "$1 (source resolution failed)"; return; }
  while IFS= read -r module; do
    [ -f "$module" ] || continue
    key="$3:$module"
    case "$queued" in *$'\n'"$key"$'\n'*) continue ;; esac
    queued+="$key"$'\n'
    # shellcheck disable=SC2034  # The scanner consumes modes alongside files.
    modes[${#files[@]}]="$3"
    files+=("$module")
  done <<<"$paths"
}

# A module can also be a direct input or set its own mode partway through.
# Deduplicate after filtering so another entry mode cannot hide a real site.
reported=$'\n'
new_site() {
  local key="${1#./}:$2"
  case "$reported" in *$'\n'"$key"$'\n'*) return 1 ;; esac
  reported+="$key"$'\n'
}

source_case() {
  local label="$1" want="$2" output rc=0
  shift 2
  output="$(bash "$scanner" --min-confidence high --fail-on-finding "$@")" || rc=$?
  if [ "$rc" -eq "$want" ] && [[ "$output" == *": $want finding(s)"* ]] &&
     { [ "$want" = 0 ] || [[ "$output" == *'/arm-one.sh:'*': [high]'* ]]; }; then
    sok "$label (findings=$want, exit=$rc)"
  else
    sno "$label expected findings=$want and exit=$want, got exit=$rc: $output"
  fi
}

source_selftest() {
  local scanner="$1" d="$2/modules"
  mkdir -p "$d"
  cat >"$d/entry.sh" <<'ENTRY'
# selftest-wiring-census: sources scripts/arm-<ARMS>.sh
set -euo pipefail
DIR="$(dirname "$0")"
ARMS=(one
      two)
for ARM in "${ARMS[@]}"; do
  . "$DIR/arm-$ARM.sh"
done
set +o pipefail
source ./off.sh
ENTRY
  printf '%s\n' 'git ls-files | head -1' >"$d/arm-one.sh"
  printf '%s\n' ':' >"$d/arm-two.sh"
  cp -f "$d/arm-one.sh" "$d/arm-orphan.sh"
  cp -f "$d/arm-one.sh" "$d/off.sh"
  source_case "sourced arm inherits both options, orphan and disabled source stay quiet" 1 "$d"
  printf '%s\n' 'git ls-files | sed -n "1p"' >"$d/arm-one.sh"
  source_case "reader drains the pipe" 0 "$d"
  printf '%s\n' 'set -euo pipefail' 'source ./arm-one.sh' '. ./arm-one.sh' >"$d/entry.sh"
  printf '%s\n' 'git ls-files | head -1' 'set +o pipefail' 'git ls-files | head -1' >"$d/arm-one.sh"
  source_case "repeated source and local mode reset" 1 "$d/entry.sh"
  printf '%s\n' 'git ls-files | head -1' >"$d/arm-one.sh"
  printf '%s\n' 'set -o pipefail' 'source ./arm-one.sh' >"$d/entry.sh"
  source_case "pipefail alone does not imply errexit" 0 "$d"
  printf '%s\n' 'set -o pipefail' 'source ./arm-two.sh' >"$d/entry.sh"
  printf '%s\n' 'source ./arm-one.sh' >"$d/arm-two.sh"
  printf '%s\n' 'if git ls-files | head -1; then :; fi' >"$d/arm-one.sh"
  source_case "condition consumes status without errexit" 1 "$d/entry.sh"
  printf '%s\n' 'git ls-files | head -1' >"$d/arm-one.sh"
  printf '%s\n' 'set -euo pipefail' 'source ./arm-one.sh' >"$d/entry.sh"
  printf '%s\n' 'source ./entry.sh' >>"$d/arm-one.sh"
  source_case "cyclic source" 1 "$d/entry.sh"
  printf '%s\n' 'set -euo pipefail' 'set +e' 'source ./arm-one.sh' >"$d/entry.sh"
  printf '%s\n' 'git ls-files | head -1' >"$d/arm-one.sh"
  source_case "errexit disabled before source" 0 "$d"
  printf '%s\n' 'set -euo pipefail' 'source ./arm-one.sh' >"$d/entry.sh"
  printf '%s\n' 'set -euo pipefail' 'git ls-files | head -1' >"$d/arm-one.sh"
  source_case "direct and inherited scans report one site" 1 "$d"
}
