#!/usr/bin/env bash
# cp-ops-fleet-operator-token-ids.remote.sh — the remote bodies of cp-ops'
# fleet-list-cloud-admin-token arm. scripts/cp-ops.sh streams this ONE file over
# ssh stdin; it never runs on the runner. `$0` picks the role, and the runner
# passes only one of five fixed words, so no dispatch input reaches the file:
#
#   fleet-list-cloud-admin-token  on the CONTROL PLANE, run by `bash -c "$(cat)"`:
#       the fan-out below, one row per live registry row.
#   guerrilla-hash                on the CONTROL PLANE, run by `bash -c "$(cat)"`:
#       prints ONE line, the sha256 of the admin token Cloud holds for
#       guerrilla.barkpark.cloud, or a fixed word. The runner reads it into a
#       variable and never prints it.
#   guerrilla-box                 on GUERRILLA, run by
#       `bash -c 'IFS= read -r H || H=""; eval "$(cat)"' guerrilla-box`: stdin
#       line 1 is the hash (read into the unexported H, so it is in no argv, ps
#       line or file), the rest is this file. It runs the box body (oti_box).
#   fleet-plan-cloud-admin-token, guerrilla-box-plan: the fan-out and the
#       guerrilla box, in PLAN MODE (below): every read, no write. (The CP word
#       is not the operation's name: 33 name bytes in a row would trip the
#       secret guard's 32-run rule wherever the word is echoed.)
#
# WHAT A BOX GETS. BARKPARK_OPERATOR_TOKEN_IDS=<id> in the env sources the app
# reads at boot, where <id> is the api_tokens.id of the admin token CLOUD holds
# for that box. Cloud stores no token id, only the Vault-encrypted token, so the
# id is resolved ON THE BOX by token hash, as cloud-admin-token-match does.
# On a KEEP-OWN box (OTI_KEEP_OWN_ADMIN_IDS below) the value is that id, then
# the ids of the box's own other admin tokens used within 14 days (3b):
#
# 1. THE BOX LIST is the fleet inventory's: every Registry.all_barkparks/0 row
#    with `host` set, read with one rpc in the running release (the rpc ends
#    with the row count, so a truncated read is caught). Each box is reached the
#    way that inventory reaches one (CP -> box as root over barkpark_indx, every
#    ssh BatchMode under `timeout`, first-seen host keys saved to the CP root's
#    known_hosts and a changed key refused, a budget over the whole fan-out
#    after which the remaining rows print `unknown`).
# 2. PER BOX, ON THE CP: an rpc loads the row (Registry.get_barkpark/1, the id
#    already forced through ^[a-z0-9-]{1,63}$) and decrypts its token through
#    Registry.reveal_admin_token/1 (the withholding rule every instance call
#    obeys). The BEAM emits only the sha256, lowercase hex, exactly as
#    ApiToken.hash_token/1 computes it; the token never leaves the BEAM. The
#    hash lives in a shell variable and goes to the box as stdin line 1.
# 3. PER BOX, ON THE BOX (oti_box):
#    a. Each running barkpark unit's environ (/proc/<pid>/environ, read the
#       inventory's newline-safe way). If BARKPARK_OPERATOR_TOKEN_IDS has an
#       entry there (runtime.exs: split on ",", trim, drop blanks) ->
#       `already-set` and NO env source changes. No unit running, or one whose
#       environ cannot be read -> `unknown`, nothing changes.
#    b. One read-only SQL session (a read-only session AND BEGIN READ ONLY,
#       statement logging off, as the match arm), run whenever the database
#       name is known, so also for an `already-set` box and one refused later,
#       holds two SELECTs:
#       - the api_tokens row with that token_hash that is not revoked, not
#         expired and has `admin` in its permissions. Not exactly one row ->
#         `refused:no-unique-row` (an `already-set` box ignores it);
#       - a COUNT, never a row: the non-revoked, non-expired admin rows whose
#         token_hash is NOT Cloud's (so neither the row above nor any other row
#         holding Cloud's token) and whose last_used_at is within 14 days. It is
#         an UPPER BOUND on the other admin tokens that could need the operator
#         routes once the list is set: last_used_at does not say which route.
#       A failed read -> the count is `unknown` (and `refused:psql-failed` where
#       the row was still needed).
#       KEEP-OWN BOXES (OTI_KEEP_OWN_ADMIN_IDS on the CP; the payload carries
#       OTI_KEEP_OWN=1 as one fixed line) add a third SELECT to that session:
#       the ids of exactly the rows the COUNT counts (the same WHERE, built
#       once), ORDER BY id. Each must be a uuid and their number must equal
#       the count, else the read failed. The value written is then Cloud's id
#       followed by those ids (`<cloud id>,<id>,...`), so the list always
#       starts with Cloud's id. A failed read on such a box -> `unknown`,
#       nothing written. The ids stay in the box shell like Cloud's id.
#    c. The env sources, all checked BEFORE any is written: /opt/barkpark/.env
#       (api/start.sh sources it at every boot of every unit, after the unit's
#       EnvironmentFile, so it is the value that boots), plus .slots/blue.env and
#       .slots/green.env where the slot layout has them (the slot units'
#       EnvironmentFile=, deploy/systemd/barkpark-slot@.service). A symlink, an
#       `export` form, a duplicate or any other line naming the key, a value
#       that is not blank and not this id -> `refused:<word>`, nothing written.
#       Then, under the deploy lock (flock -n on instance-deploy.sh's lock file,
#       when that file exists), each source that needs it is backed up next to
#       itself (<file>.pre-operator-token-ids.<UTC stamp>, cp -p) and gets the
#       ONE line set or replaced; every other line stays byte-identical (checked
#       before the write lands), and the file is written back through itself
#       (`cat > file`, as instance-deploy.sh does), so its mode and owner stay.
#       A failed write puts every file already written back from its backup.
#       A source that already holds exactly this id is left alone, so a second
#       run writes nothing. NOTHING RESTARTS: the id takes effect at the next
#       restart or update.
#    d. The id stays in the box shell. The box answers three fixed lines,
#       `oti-result=<word>`, `oti-other=<N|unknown>` and `oti-end`, and its
#       stderr goes to /dev/null. No token id, label or hash ever leaves it.
#       A keep-own box answers four: `oti-kept=<N|unknown>` (how many of its
#       own ids the list holds or would hold) before `oti-end`.
#
# PLAN MODE (the operation fleet-list-cloud-admin-token-plan). The roles
# `fleet-plan-cloud-admin-token` and `guerrilla-box-plan` run EVERY step
# above, the same functions in the same order, with OTI_PLAN=1 (a constant the
# role word sets; on a fleet box the payload carries it as one fixed line). The
# box body then stops right after the check pass of (c): no lock is opened or
# taken, no backup made, no env source written. Where a write run would answer
# `added` (whether it would write, or the id is already in every source), a
# plan run answers `would-add`; every other answer, and the count, is the one a
# write run reads. The parsers accept `would-add` only in plan mode and `added`
# only in write mode, so a box that ran the other mode prints `unknown`.
# 4. OUTPUT, one fixed-shape line per live row, never skipping one:
#      instance=<registry id, forced ^[a-z0-9-]{1,63}$, else ?> result=<added|already-set|unknown|refused:<word>> other_admin_tokens_used_14d=<N|unknown>
#    and on a keep-own box the same line with ` kept_own=<N|unknown>` after it.
#    `added` means this id is now in every boot env source (written by this run,
#    or by an earlier one); in plan mode `would-add` stands in its place. The count is `unknown` wherever the box's database
#    was not read (never dialled, unreachable, no unit, a failed read, a
#    malformed answer). The runner appends guerrilla's row and the summary.
#    A failure before the fan-out prints ONE line and no rows.
#
# CP_OPS_OTI_ROOT prefixes the CP-side key paths and CP_OPS_OTI_BUDGET overrides
# the fan-out budget; on a box CP_OPS_INV_ROOT prefixes every filesystem path (as
# in the inventory). All are unset in production (ssh forwards no such
# variable); scripts/cp-ops.test.sh (clause H) sets them to run on fixtures.
# shellcheck disable=SC2329 # the oti_* box functions run on the box, shipped by declare -f
{ set +x; } 2>/dev/null
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-fleet-operator-token-ids.remote.sh: needs bash" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "cp-ops-fleet-operator-token-ids.remote.sh: refuses to run in POSIX mode" >&2; exit 2 ;;
esac
set -uo pipefail

# ── the box body: shipped to each box with declare -f, run there ──────────────
OTI_KEY=BARKPARK_OPERATOR_TOKEN_IDS
# oti_unit_pid UNIT — 2: not active; 3: active but its MainPID or environ is
# unusable; 0: the pid on stdout. (The inventory's fbi_unit_pid.)
oti_unit_pid() {
  local st pid
  st=$(systemctl is-active "$1" 2>/dev/null)
  [ "$st" = active ] || return 2
  pid=$(systemctl show -p MainPID --value "$1" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" != 0 ] && [ -f "$R/proc/$pid/environ" ] && [ -r "$R/proc/$pid/environ" ] || return 3
  printf '%s' "$pid"
}
# oti_env PID KEY — KEY's value in the process environ (captured, never echoed);
# 1: no such key; 2: unreadable. Each newline in a value is read as the byte
# 0x01, so a value is never cut short at one. (The inventory's fbi_env.)
oti_env() {
  local line g=0
  line=$(LC_ALL=C tr '\n\0' '\001\n' < "$R/proc/$1/environ" | LC_ALL=C grep -E "^$2=") || g=$?
  [ "$g" = 0 ] || { [ "$g" = 1 ] && return 1; return 2; }
  line=${line%%$'\n'*}
  printf '%s' "${line#*=}"
}
# oti_listed VALUE — 0 when VALUE holds an entry runtime.exs keeps (split on
# ",", trimmed, blanks dropped): any byte that is not a comma or whitespace.
oti_listed() {
  local v="${1//,/}"
  v="${v//[[:space:]]/}"
  [ -n "$v" ]
}
# oti_ro_sql DB — the SQL on stdin against DB, read-only twice over (the
# session default AND BEGIN READ ONLY) and with statement logging off for the
# session, so the hash in the SQL text cannot reach the Postgres log.
oti_ro_sql() {
  { echo "BEGIN READ ONLY;"; cat; echo "COMMIT;"; } \
    | sudo -u postgres env PGOPTIONS="-c default_transaction_read_only=on -c log_statement=none -c log_min_duration_statement=-1 -c log_min_error_statement=panic" \
        psql -X -q -A -t -v ON_ERROR_STOP=1 -d "$1"
}
# oti_check FILE ID — what FILE needs, as one word on stdout, writing nothing:
#   set (no line for the key: append one), replace (one blank line: replace it),
#   same (one line holding exactly ID), or a refusal word.
oti_check() {
  local f="$1" id="$2" n_all n_exact n_export n_comment g line v
  [ ! -L "$f" ] || { echo symlink; return; }
  [ -e "$f" ] || { echo missing; return; }
  [ -f "$f" ] || { echo not-regular; return; }
  [ -r "$f" ] && [ -w "$f" ] || { echo unreadable; return; }
  # Counts only (FILE into a count, never -q on a pipe). grep exit 2 = unread.
  g=0; n_all=$(LC_ALL=C grep -ac "$OTI_KEY" "$f") || g=$?
  [ "$g" -le 1 ] || { echo unreadable; return; }
  g=0; n_exact=$(LC_ALL=C grep -ac "^$OTI_KEY=" "$f") || g=$?
  [ "$g" -le 1 ] || { echo unreadable; return; }
  g=0; n_export=$(LC_ALL=C grep -acE "^[[:space:]]*export[[:space:]].*$OTI_KEY" "$f") || g=$?
  [ "$g" -le 1 ] || { echo unreadable; return; }
  g=0; n_comment=$(LC_ALL=C grep -acE "^[[:space:]]*#.*$OTI_KEY" "$f") || g=$?
  [ "$g" -le 1 ] || { echo unreadable; return; }
  [ "$n_export" = 0 ] || { echo export-form; return; }
  [ "$n_exact" -le 1 ] || { echo duplicate; return; }
  # Any other line naming the key (indented, `KEY =`, a longer name holding it)
  # is a form this arm does not write around.
  [ $((n_all - n_comment - n_exact)) = 0 ] || { echo odd-form; return; }
  [ "$n_exact" = 1 ] || { echo set; return; }
  line=$(LC_ALL=C grep -a "^$OTI_KEY=" "$f") || { echo unreadable; return; }
  v=${line#*=}
  # A byte outside printable ASCII (a CR, a tab) is not a value this arm reads.
  # grep into /dev/null, never -q on a pipe: its own exit is the one read.
  g=0; printf '%s\n' "$v" | LC_ALL=C grep '[^ -~]' > /dev/null || g=$?
  [ "$g" = 1 ] || { echo odd-form; return; }
  case "$v" in \"*\") v=${v#\"}; v=${v%\"} ;; \'*\') v=${v#\'}; v=${v%\'} ;; esac
  if [ "$v" = "$id" ]; then echo same; return; fi
  if oti_listed "$v"; then echo pending-value; return; fi
  echo replace
}
# oti_write FILE ID STAMP — back FILE up, then set the one line. Returns 1 on
# any failure, with FILE as it was (put back from the backup when needed).
oti_write() {
  local f="$1" id="$2" bak="$1.pre-operator-token-ids.$3" tmp="$1.oti-tmp.$3" k
  [ ! -e "$bak" ] && [ ! -L "$bak" ] && [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || return 1
  if ! cp -p "$f" "$bak" || ! cmp -s "$f" "$bak"; then rm -f "$bak"; return 1; fi
  k=$(LC_ALL=C grep -an "^$OTI_KEY=" "$f") || k=""
  k=${k%%:*}
  if [ -n "$k" ]; then
    # head, printf, tail: the lines around it are copied as bytes, not re-read.
    { { [ "$k" = 1 ] || head -n "$((k - 1))" "$f"; } && printf '%s=%s\n' "$OTI_KEY" "$id" \
        && tail -n "+$((k + 1))" "$f"; } > "$tmp" || { rm -f "$tmp"; return 1; }
  else
    # Appended after a line feed: one is added only when the file's last byte
    # is not one ($(…) drops a trailing line feed, so a file ending in one reads
    # as empty here).
    { cat "$f" && { [ -z "$(tail -c 1 "$f")" ] || printf '\n'; } \
        && printf '%s=%s\n' "$OTI_KEY" "$id"; } > "$tmp" || { rm -f "$tmp"; return 1; }
  fi
  # Before it lands: exactly one line for the key, holding the id, and every
  # other line byte-identical to the file's.
  if [ "$(LC_ALL=C grep -ac "^$OTI_KEY=" "$tmp")" != 1 ] \
     || [ "$(LC_ALL=C grep -a "^$OTI_KEY=" "$tmp")" != "$OTI_KEY=$id" ] \
     || ! cmp -s <(LC_ALL=C grep -av "^$OTI_KEY=" "$f") <(LC_ALL=C grep -av "^$OTI_KEY=" "$tmp"); then
    rm -f "$tmp"; return 1
  fi
  if cat "$tmp" > "$f" && cmp -s "$tmp" "$f"; then
    rm -f "$tmp"; return 0
  fi
  cat "$bak" > "$f"
  rm -f "$tmp"
  return 1
}
# OTI_PLAN — 1 in plan mode (set from the role word, or by the payload's fixed
# line on a fleet box), else 0. Never read from any input.
OTI_PLAN=0
# OTI_KEEP_OWN — 1 on a keep-own box (the payload's fixed line, chosen by the
# CP from OTI_KEEP_OWN_ADMIN_IDS), else 0. Never read from any input.
OTI_KEEP_OWN=0
# oti_say WORD — the box answer. The counts are oti_box's locals `oth` and
# `kept` (bash's dynamic scope), `unknown` until the read in (b) sets them; it
# also empties oti_box's `own` and `val`, which hold token ids.
oti_say() {
  own="" val=""
  printf 'oti-result=%s\noti-other=%s\n' "$1" "${oth:-unknown}"
  [ "${OTI_KEEP_OWN:-0}" != 1 ] || printf 'oti-kept=%s\n' "${kept:-unknown}"
  printf 'oti-end\n'
}
oti_box() {
  { set +x; } 2>/dev/null
  # A dropped ssh must not cut a write in half: the body runs to its end.
  trap '' HUP PIPE
  local R="${CP_OPS_INV_ROOT:-}" h="${H:-}" APP u pid rc v running=0 db="" ids n id line
  local files="" f w todo="" done_files="" stamp lock word="" oth=unknown c sql_ok=0 ok=added
  local pred sql own="" val="" k=0 kept=unknown own_ok=0
  [ "${OTI_PLAN:-0}" != 1 ] || ok=would-add
  H=""
  APP="$R/opt/barkpark"
  cd / 2>/dev/null || true
  umask 077
  [[ "$h" =~ ^[0-9a-f]{64}$ ]] || { h=""; oti_say refused:hash-malformed; return 0; }
  # (a) the running units: already set anywhere -> no env source is touched
  # (the count in (b) is still read). The first unit that decides it wins.
  for u in barkpark-slot@blue barkpark-slot@green barkpark; do
    rc=0; pid=$(oti_unit_pid "$u") || rc=$?
    [ "$rc" = 2 ] && continue
    [ "$rc" = 0 ] || { word=unknown; break; }
    running=1
    rc=0; v=$(oti_env "$pid" "$OTI_KEY") || rc=$?
    case "$rc" in
      0) if oti_listed "$v"; then word=already-set; fi ;;
      1) ;;
      *) word=unknown; break ;;
    esac
    if [ -z "$db" ]; then
      rc=0; v=$(oti_env "$pid" DATABASE_URL) || rc=$?
      if [ "$rc" = 0 ]; then db=${v##*/}; db=${db%%\?*}; fi
    fi
    v=""
    [ -z "$word" ] || break
  done
  v=""
  [ "$running" = 1 ] || word=unknown
  # (b) ONE read-only session, two SELECTs: the one live admin row with this
  # hash, and the COUNT of other live admin rows used within 14 days (no id,
  # label or hash of theirs is selected). Read whenever the database is known.
  # A keep-own box adds a third: the ids of exactly the rows that COUNT counts
  # (`pred` is their one WHERE), which stay in this shell.
  if [[ "$db" =~ ^[A-Za-z0-9_]{1,63}$ ]]; then
    rc=0
    pred="token_hash <> \$h\$${h}\$h\$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND 'admin' = ANY(permissions) AND last_used_at > now() - interval '14 days'"
    sql="SELECT id::text FROM api_tokens WHERE token_hash = \$h\$${h}\$h\$ AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now()) AND 'admin' = ANY(permissions) LIMIT 2;
SELECT 'oti-other ' || count(*)::text FROM api_tokens WHERE $pred;"
    [ "${OTI_KEEP_OWN:-0}" != 1 ] || sql="$sql
SELECT 'oti-own ' || id::text FROM api_tokens WHERE $pred ORDER BY id;"
    ids=$(printf '%s\n' "$sql" | oti_ro_sql "$db" 2>/dev/null) || rc=$?
    h=""; pred=""; sql=""
    n=0; id=""; c=""; sql_ok=1; own_ok=1
    [ "$rc" = 0 ] || sql_ok=0
    while IFS= read -r line; do
      case "$line" in
        "") ;;
        "oti-other "*) if [ -z "$c" ]; then c=${line#oti-other }; else sql_ok=0; fi ;;
        "oti-own "*)
          v=${line#oti-own }
          if [ "${OTI_KEEP_OWN:-0}" = 1 ] && [[ "$v" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
            own="${own:+$own,}$v"; k=$((k + 1))
          else
            own_ok=0
          fi
          v="" ;;
        *) n=$((n + 1)); id=$line ;;
      esac
    done < <(printf '%s\n' "$ids")
    ids=""; line=""
    # The count only as plain digits, from a read that ended well.
    if [ "$sql_ok" = 1 ] && [[ "$c" =~ ^[0-9]{1,6}$ ]]; then oth=$c; else sql_ok=0; fi
    # The own ids: a keep-own box only, from that same read, exactly as many
    # as the count.
    if [ "${OTI_KEEP_OWN:-0}" = 1 ] && [ "$sql_ok" = 1 ] && [ "$own_ok" = 1 ] && [ "$k" = "$oth" ]; then
      kept=$k
    else
      own_ok=0; own=""
    fi
    c=""
  fi
  h=""
  [ -z "$word" ] || { id=""; oti_say "$word"; return 0; }
  [[ "$db" =~ ^[A-Za-z0-9_]{1,63}$ ]] || { id=""; oti_say refused:db-unresolved; return 0; }
  # A keep-own box whose own ids were not read writes nothing: never a list
  # without them, never one without Cloud's id.
  [ "${OTI_KEEP_OWN:-0}" != 1 ] || [ "$own_ok" = 1 ] || { id=""; oti_say unknown; return 0; }
  [ "$sql_ok" = 1 ] || { id=""; oti_say refused:psql-failed; return 0; }
  [ "$n" = 1 ] || { id=""; oti_say refused:no-unique-row; return 0; }
  [[ "$id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
    || { id=""; oti_say refused:id-malformed; return 0; }
  # The value: Cloud's id, then (a keep-own box) its own ids. From here on
  # every check and write uses `val`; it always starts with Cloud's id.
  val=$id
  [ -z "$own" ] || val="$id,$own"
  own=""
  case "$val" in "$id"|"$id",*) ;; *) id=""; oti_say unknown; return 0 ;; esac
  # (c) the boot env sources, every one checked before any is written.
  # .env must be there (oti_check names a symlink or any other odd file).
  [ -e "$APP/.env" ] || [ -L "$APP/.env" ] || { id=""; oti_say refused:no-env-file; return 0; }
  files="$APP/.env"
  if [ -d "$APP/.slots" ]; then
    for f in "$APP/.slots/blue.env" "$APP/.slots/green.env"; do
      [ -e "$f" ] || [ -L "$f" ] && files="$files
$f"
    done
  fi
  while IFS= read -r f; do
    w=$(oti_check "$f" "$val")
    case "$w" in
      set|replace) todo="$todo
$f" ;;
      same) ;;
      *) id=""; oti_say "refused:$w"; return 0 ;;
    esac
  done < <(printf '%s\n' "$files")
  if [ -z "$todo" ]; then id=""; oti_say "$ok"; return 0; fi
  # PLAN MODE stops here: every source was checked above exactly as a write
  # run checks it; no lock, no backup, no write.
  if [ "$ok" = would-add ]; then id=""; oti_say would-add; return 0; fi
  # The deploy lock: instance-deploy.sh rewrites .env and the slot files; never
  # race it. Opened for reading, and only when the file exists (no new file).
  lock="$R/var/lock/barkpark-instance-deploy.lock"
  if [ -e "$lock" ]; then
    command -v flock > /dev/null 2>&1 || { id=""; oti_say refused:no-flock; return 0; }
    exec 9< "$lock" || { id=""; oti_say refused:lock-unreadable; return 0; }
    flock -n 9 || { exec 9<&-; id=""; oti_say refused:deploy-running; return 0; }
  fi
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    # Re-checked under the lock: a deploy may have run since the first pass.
    w=$(oti_check "$f" "$val")
    case "$w" in set|replace) ;; same) continue ;; *) w=fail ;; esac
    if [ "$w" = fail ] || ! oti_write "$f" "$val" "$stamp"; then
      # Put back every file this run already wrote.
      while IFS= read -r v; do
        [ -n "$v" ] || continue
        cat "$v.pre-operator-token-ids.$stamp" > "$v"
      done < <(printf '%s\n' "$done_files")
      v=""; id=""; exec 9<&- 2>/dev/null
      oti_say refused:write-failed; return 0
    fi
    done_files="$done_files
$f"
  done < <(printf '%s\n' "$todo")
  exec 9<&- 2>/dev/null
  id=""
  oti_say added
}
# oti_payload KEEP — what one box receives on stdin after the hash line: the
# functions and the call. KEEP (0|1, the CP's choice) becomes OTI_KEEP_OWN.
oti_payload() {
  echo "set -uo pipefail"
  echo "OTI_KEY=$OTI_KEY"
  echo "OTI_PLAN=$OTI_PLAN"
  if [ "${1:-0}" = 1 ]; then echo "OTI_KEEP_OWN=1"; else echo "OTI_KEEP_OWN=0"; fi
  declare -f oti_unit_pid oti_env oti_listed oti_ro_sql oti_check oti_write oti_say oti_box
  echo "oti_box"
}
# oti_parse FILE KEEP — the box answer: exactly `oti-result=<word>`, then
# `oti-other=<N|unknown>`, then (KEEP=1 only) `oti-kept=<N|unknown>`, then
# `oti-end`; echoes `<word> <N|unknown>` (KEEP=1: and ` <N|unknown>`). The
# success word is OTI_OK: `added` in write mode, `would-add` in plan mode.
# Anything else (a timeout's truncation, a garbled or hostile answer, a kept
# count that is not the other count) is `unknown unknown` (` unknown`): the
# counts pass only as 1-6 digits.
oti_parse() {
  local l nl=0 r="" o="" k="" e="" want=3
  [ "${2:-0}" != 1 ] || want=4
  while IFS= read -r l; do
    nl=$((nl + 1))
    case "$nl" in
      1) [[ "$l" =~ ^oti-result=($OTI_OK|already-set|unknown|refused:[a-z-]{1,32})$ ]] && r=${BASH_REMATCH[1]} ;;
      2) [[ "$l" =~ ^oti-other=([0-9]{1,6}|unknown)$ ]] && o=${BASH_REMATCH[1]} ;;
      "$want") [ "$l" = oti-end ] && e=1 ;;
      3) [[ "$l" =~ ^oti-kept=([0-9]{1,6}|unknown)$ ]] && k=${BASH_REMATCH[1]} ;;
    esac
  done < "$1"
  if [ "$want" = 4 ]; then
    # The kept ids are the counted rows: two numbers that differ are garbled.
    [ "$k" = unknown ] || [ "$k" = "$o" ] || k=""
    if [ "$nl" = 4 ] && [ -n "$r" ] && [ -n "$o" ] && [ -n "$k" ] && [ -n "$e" ]; then echo "$r $o $k"; else echo "unknown unknown unknown"; return 1; fi
  elif [ "$nl" = 3 ] && [ -n "$r" ] && [ -n "$o" ] && [ -n "$e" ]; then
    echo "$r $o"
  else
    echo "unknown unknown"; return 1
  fi
}
# oti_hash_rpc CONTAINER ROW-EXPR — the sha256 of the admin token Cloud holds
# for the row ROW-EXPR loads, or NO-BARKPARK-ROW / NO-ADMIN-TOKEN /
# TOKEN-WITHHELD / RPC-FAILED / RPC-MALFORMED. The token never leaves the BEAM.
oti_hash_rpc() {
  local out
  out=$(timeout 60 docker exec "$1" bin/barkpark_cloud rpc "
    bp = $2
    answer =
      case bp && BarkparkCloud.Registry.reveal_admin_token(bp) do
        nil -> ~s(NO-BARKPARK-ROW)
        {:ok, t} when is_binary(t) and t != ~s() -> Base.encode16(:crypto.hash(:sha256, t), case: :lower)
        {:ok, _} -> ~s(NO-ADMIN-TOKEN)
        _ -> ~s(TOKEN-WITHHELD)
      end
    IO.puts(answer)
    :ok
  " 2>/dev/null) || { out=""; echo RPC-FAILED; return; }
  case "$out" in
    NO-BARKPARK-ROW|NO-ADMIN-TOKEN|TOKEN-WITHHELD) echo "$out"; out=""; return ;;
  esac
  if [[ "$out" =~ ^[0-9a-f]{64}$ ]]; then printf '%s\n' "$out"; else echo RPC-MALFORMED; fi
  out=""
}
# oti_hash_word ANSWER — oti_hash_rpc's fixed words as a row result.
oti_hash_word() {
  case "$1" in
    NO-BARKPARK-ROW) echo refused:cloud-no-row ;;
    NO-ADMIN-TOKEN) echo refused:cloud-no-token ;;
    TOKEN-WITHHELD) echo refused:cloud-token-withheld ;;
    *) echo unknown ;;
  esac
}

case "$0" in
  guerrilla-box) oti_box; exit 0 ;;
  guerrilla-box-plan) OTI_PLAN=1; oti_box; exit 0 ;;
  fleet-plan-cloud-admin-token) OTI_PLAN=1 ;;
  guerrilla-hash|fleet-list-cloud-admin-token) ;;
  *) echo "cp-ops-fleet-operator-token-ids.remote.sh: unknown role"; exit 2 ;;
esac

# ── the CP side ───────────────────────────────────────────────────────────────
OTI_OK=added
[ "$OTI_PLAN" != 1 ] || OTI_OK=would-add
KEY="${CP_OPS_OTI_ROOT:-}/root/.ssh/barkpark_indx"
KNOWN="${CP_OPS_OTI_ROOT:-}/root/.ssh/known_hosts"
BUDGET="${CP_OPS_OTI_BUDGET:-1200}"
PER_BOX=45
cd /tmp 2>/dev/null || cd /
T=$(mktemp -d) || { echo "fleet-list-cloud-admin-token: NO-TEMP-DIR"; exit 1; }
trap 'rm -rf "$T"' EXIT
fail() { echo "fleet-list-cloud-admin-token: $1"; exit 1; }
# No pipe into head (SIGPIPE under pipefail): docker writes a FILE, head reads it.
docker ps -q --filter ancestor=cloud-control_plane:latest > "$T/cid" 2>/dev/null
c=$(head -1 "$T/cid")
if [ "$0" = guerrilla-hash ]; then
  [[ "$c" =~ ^[0-9a-f]{12,64}$ ]] || { echo NO-CONTAINER; exit 1; }
  ans=$(oti_hash_rpc "$c" 'BarkparkCloud.Registry.get_barkpark_by_public_host(~s(guerrilla.barkpark.cloud))')
  printf '%s\n' "$ans"; ans=""
  exit 0
fi
[ -f "$KEY" ] || fail "WARM-POOL-KEY-MISSING (the CP has no barkpark_indx)"
[[ "$c" =~ ^[0-9a-f]{12,64}$ ]] || fail "NO-CONTROL-PLANE-CONTAINER"
# The fleet inventory's registry read, verbatim: `cp-ops-box <id> <host>` per
# live row, then the row count. Its output holds hosts: a file in $T, never printed.
RPC='rows = Enum.filter(BarkparkCloud.Registry.all_barkparks(), fn b -> is_binary(b.host) and b.host != "" and b.mode != "self_hosted" end); Enum.each(rows, fn b -> IO.puts("cp-ops-box " <> to_string(b.id) <> " " <> b.host) end); IO.puts("cp-ops-box-count " <> Integer.to_string(length(rows)))'
timeout 120 docker exec "$c" bin/barkpark_cloud rpc "$RPC" > "$T/registry" 2>/dev/null \
  || fail "REGISTRY-RPC-FAILED"
want=$(sed -n 's/^cp-ops-box-count \([0-9][0-9]*\)$/\1/p' "$T/registry")
[[ "$want" =~ ^[0-9]+$ ]] || fail "REGISTRY-UNPARSED (no row count)"

# KEEP-OWN boxes: their list is Cloud's id plus the box's own other admin
# tokens used within 14 days (see 3b), read and kept on the box. A constant
# here, never an input.
OTI_KEEP_OWN_ADMIN_IDS="e587de28-2071-4844-82cb-8f3a35dd933b b1ed9b5d-247f-4122-98ea-f4af7f317576"
# PLAN MODE exits 78 (declined) when every hop worked and the only findings
# are rows that are not would-add/already-set; a box answer that does not
# parse (garbled, or the other mode's word) is a failure, exit 1, and so is
# the CP's own hash rpc failing for a row (RPC-FAILED or RPC-MALFORMED: the
# CP, not the fleet). A box that answers nothing (unreachable, timed out) is a
# finding, its row says unknown, unless NO dialled box answered at all: then
# the CP's reach is what failed (NO-BOX-ANSWERED, exit 1).
n=0; rc=0; spent=0; declined=0; dialled=0; answered=0
while IFS=' ' read -r tag id host extra; do
  [ "$tag" = cp-ops-box ] || continue
  n=$((n + 1))
  [[ "$id" =~ ^[a-z0-9-]{1,63}$ ]] || id="?"
  keep=0
  case " $OTI_KEEP_OWN_ADMIN_IDS " in *" $id "*) keep=1 ;; esac
  res=unknown oth=unknown kept=unknown
  left=$((BUDGET - SECONDS))
  if [ "$id" = "?" ] || [ -n "$extra" ] || ! [[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.:_-]{0,252}$ ]]; then
    :   # no id to look the token up by, or not an address @host_format admits: never dialled
  elif [ "$left" -le 5 ]; then
    spent=1; rc=1  # budget spent: remaining rows print unknown
  else
    h=$(oti_hash_rpc "$c" "BarkparkCloud.Registry.get_barkpark(~s($id))")
    if [[ "$h" =~ ^[0-9a-f]{64}$ ]]; then
      left=$((BUDGET - SECONDS))
      if [ "$left" -le 5 ]; then
        spent=1; rc=1
      else
        [ "$left" -lt "$PER_BOX" ] || left=$PER_BOX
        dialled=$((dialled + 1))
        # The hash is stdin line 1 (printf is a builtin: in no argv), the payload
        # follows; the box reads line 1 into H and evals the rest.
        # shellcheck disable=SC2016 # the remote command expands on the box, not here
        { printf '%s\n' "$h"; oti_payload "$keep"; } | timeout -k 5 "$left" ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 \
          -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$KNOWN" -o UpdateHostKeys=no \
          -o LogLevel=ERROR "root@$host" 'bash -c '\''IFS= read -r H || H=""; eval "$(cat)"'\'' oti-box' > "$T/answer" 2>/dev/null
        pr=0; parsed=$(oti_parse "$T/answer" "$keep") || pr=1
        read -r res oth kept <<< "$parsed"
        [ "$pr" = 0 ] || [ ! -s "$T/answer" ] || [ "$OTI_PLAN" != 1 ] || rc=1
        [ "$pr" != 0 ] || answered=$((answered + 1))
        [ "$keep" = 1 ] || kept=unknown
        rm -f "$T/answer"
      fi
    else
      res=$(oti_hash_word "$h")
      [ "$res" != unknown ] || [ "$OTI_PLAN" != 1 ] || rc=1
    fi
    h=""
  fi
  if [ "$res" != "$OTI_OK" ] && [ "$res" != already-set ]; then
    if [ "$OTI_PLAN" = 1 ]; then declined=1; else rc=1; fi
  fi
  if [ "$keep" = 1 ]; then
    echo "instance=$id result=$res other_admin_tokens_used_14d=$oth kept_own=$kept"
  else
    echo "instance=$id result=$res other_admin_tokens_used_14d=$oth"
  fi
done < "$T/registry"
unset host
if [ "$n" != "$want" ]; then
  echo "fleet-list-cloud-admin-token: REGISTRY-INCOMPLETE (rows read $n, row count says $want)"; rc=1
fi
[ "$n" -gt 0 ] || { echo "fleet-list-cloud-admin-token: NO-LIVE-INSTANCES (nothing to check)"; rc=1; }
[ "$spent" = 0 ] || echo "fleet-list-cloud-admin-token: BUDGET-SPENT (${BUDGET}s; the rows after it print unknown)"
if [ "$OTI_PLAN" = 1 ] && [ "$dialled" -gt 0 ] && [ "$answered" = 0 ]; then
  echo "fleet-list-cloud-admin-token: NO-BOX-ANSWERED ($dialled dialled, none answered)"; rc=1
fi
[ "$rc" != 0 ] || [ "$declined" = 0 ] || rc=78
exit "$rc"
