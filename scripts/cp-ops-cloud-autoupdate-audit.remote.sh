#!/usr/bin/env bash
# cp-ops-cloud-autoupdate-audit.remote.sh — the CONTROL-PLANE body of cp-ops'
# cloud-autoupdate-audit arm. scripts/cp-ops.sh streams this file over ssh
# stdin to the CP, where `bash -c "$(cat)" cloud-autoupdate-audit box=<x>` runs
# it. Its one input is that `box=` word: empty, a lowercase UUID, or a slug of
# [a-z0-9-]. The runner checks the shape before any ssh; this file checks it
# again.
#
# THE QUESTION. Who paused or unpaused autoupdate on a Cloud box, and when?
# `bp cloud status` looks the same for both kinds of pause. The audit trail
# tells them apart:
#   barkpark.autoupdate_paused   the rollout paused the box itself; actor nil,
#                                metadata reason `did_not_settle`
#                                (Registry.pause_autoupdate_unsettled/2)
#   barkpark.autoupdate_changed  a person changed the policy; actor that user,
#                                metadata `paused` true|false: the flag AFTER
#                                the change, also when only the pin or
#                                `enabled` changed
#                                (router.ex set_autoupdate_with_audit/3)
# So a changed row prints reason=paused or unpaused only when its flag differs
# from the box's row before it, and reason=pause_unchanged when it is the same.
# The console reads the same rows with
# GET /v1/audit?target_id=<id>&action_prefix=barkpark.autoupdate.
#
# HOW IT READS. One `bin/barkpark_cloud rpc` in the running Cloud container,
# the read path the fleet arms use. The rpc opens ONE transaction and makes it
# read-only (`SET TRANSACTION READ ONLY` as its first statement), so any write
# would fail in Postgres. Every Repo call, the transaction too, passes
# `log: false`, so Ecto logs no statement. The SQL carries only fixed text and the bound box id or slug.
# Per box (every `barkparks` row, or the rows the input names) it reads the
# newest ROWS audit_events with target_type `barkpark`, that box's id, and an
# action starting with `barkpark.autoupdate` (one more is read, never printed:
# the flag before the oldest shown row).
#
# WHAT LEAVES THE BEAM. The rpc forces every value to a shape before printing:
# the action's last part and the reason as a word ^[a-z][a-z0-9_]{0,31}$ (else
# `other`), the actor as `none`, `system` or `user:<first 8 of the id>`, the
# time as UTC seconds. No email, name, token, hash, metadata text or full
# user id. Its lines go to a file here, never printed; this file parses them
# again, field by field, and prints only:
#   box=<id8> slug=<slug> action=<word> actor=<none|system|user:<id8>|unknown> reason=<word|none|other> at=<YYYY-MM-DDTHH:MM:SSZ|unknown>
#   box=<id8> slug=<slug> rows=0
#   boxes=<N> rows=<N>
# A field off its shape prints as `other`/`unknown` and the run ends red with
# `cloud-autoupdate-audit: ROW-UNPARSED`. A slug longer than 30 characters
# prints as its first 30 and `~`. Any failure prints ONE fixed line
# `cloud-autoupdate-audit: <WORD>` and exits 1. A box with no rows is
# `rows=0`, not an error. The runner (scripts/cp-ops.sh) holds every line to
# these shapes again and passes the rest through its secret guard.
#
# READ-ONLY: docker ps, one docker exec of the rpc, a temp dir removed on exit.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "cp-ops-cloud-autoupdate-audit.remote.sh: needs bash" >&2; exit 2
fi
set -uo pipefail
cd /tmp 2>/dev/null || cd /
ROWS=5
fail() { echo "cloud-autoupdate-audit: $1"; exit 1; }
B="${1:-}"
case "$B" in box=*) B=${B#box=} ;; *) fail BAD-BOX-INPUT ;; esac
if [ -n "$B" ] && ! [[ "$B" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] \
   && ! [[ "$B" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
  fail BAD-BOX-INPUT
fi
T=$(mktemp -d) || fail NO-TEMP-DIR
trap 'rm -rf "$T"' EXIT
# No pipe into head (SIGPIPE under pipefail): docker writes a FILE, head reads it.
docker ps -q --filter ancestor=cloud-control_plane:latest > "$T/cid" 2>/dev/null
c=$(head -1 "$T/cid")
[[ "$c" =~ ^[0-9a-f]{12,64}$ ]] || fail NO-CONTROL-PLANE-CONTAINER
# The rpc. Single-quoted: nothing in it expands here. __WANT__ and __ROWS__ are
# replaced below (once each) by the shape-checked box word and the constant.
RPC='import Ecto.Query
alias BarkparkCloud.Repo
alias BarkparkCloud.Registry.Barkpark
alias BarkparkCloud.Accounts.AuditEvent
want = "__WANT__"
n = __ROWS__
word = fn v -> if is_binary(v) and Regex.match?(~r/\A[a-z][a-z0-9_]{0,31}\z/, v), do: v, else: "other" end
slugw = fn v -> if is_binary(v) and Regex.match?(~r/\A[a-z0-9-]{1,63}\z/, v), do: v, else: "?" end
at = fn
  %DateTime{} = d -> d |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  %NaiveDateTime{} = d -> (d |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_iso8601()) <> "Z"
  _ -> "unknown"
end
actor = fn
  nil, "barkpark.autoupdate_paused" -> "system"
  nil, _ -> "none"
  u, _ -> "user:" <> String.slice(to_string(u), 0, 8)
end
# The pause flag a row left behind: true after a rollout pause, the stored
# paused after a change by a person, nil when unknown.
state = fn
  "barkpark.autoupdate_paused", _ -> true
  "barkpark.autoupdate_changed", %{"paused" => p} when is_boolean(p) -> p
  _, _ -> nil
end
# A changed row stores the flag AFTER the change, whatever was changed. So it
# says paused/unpaused only when the flag differs from the row before it, and
# pause_unchanged when that row left the same flag (a pin or enabled change).
reason = fn a, md, prev ->
  md = if is_map(md), do: md, else: %{}
  now = state.(a, md)
  cond do
    Map.has_key?(md, "reason") -> word.(md["reason"])
    a == "barkpark.autoupdate_changed" and is_boolean(now) and prev == now -> "pause_unchanged"
    a == "barkpark.autoupdate_changed" and now == true -> "paused"
    a == "barkpark.autoupdate_changed" and now == false -> "unpaused"
    true -> "none"
  end
end
result =
  try do
    Repo.transaction(fn ->
      Repo.query!("SET TRANSACTION READ ONLY", [], log: false)
      q = from(b in Barkpark, order_by: [asc: b.inserted_at, asc: b.id], select: {b.id, b.slug})
      q =
        cond do
          want == "" -> q
          Regex.match?(~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/, want) -> where(q, [b], b.id == ^want)
          true -> where(q, [b], b.slug == ^want)
        end
      boxes = Repo.all(q, log: false)
      lines =
        Enum.flat_map(boxes, fn {id, slug} ->
          tid = to_string(id)
          rows =
            Repo.all(
              from(e in AuditEvent,
                where: e.target_type == "barkpark" and e.target_id == ^tid and like(e.action, "barkpark.autoupdate%"),
                order_by: [desc: e.inserted_at, desc: e.id],
                limit: ^(n + 1),
                select: {e.action, e.actor_user_id, e.metadata, e.inserted_at}
              ),
              log: false
            )
          # One row past n, read only for the flag the n-th row changed from.
          shown = Enum.take(rows, n)
          prevs =
            Enum.map(Enum.drop(rows, 1) ++ [nil], fn
              {a, _, md, _} -> state.(a, md)
              nil -> nil
            end)
          head = "cpa-box " <> tid <> " " <> slugw.(slug) <> " " <> Integer.to_string(length(shown))
          body =
            Enum.map(Enum.zip(shown, prevs), fn {{a, u, md, t}, prev} ->
              "cpa-row " <> tid <> " " <> word.(String.replace_prefix(a, "barkpark.autoupdate_", "")) <> " " <>
                actor.(u, a) <> " " <> reason.(a, md, prev) <> " " <> at.(t)
            end)
          [head | body]
        end)
      lines ++ ["cpa-count " <> Integer.to_string(length(boxes))]
    end, log: false)
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end
case result do
  {:ok, lines} -> Enum.each(lines, &IO.puts/1)
  _ -> IO.puts("cpa-error")
end
:ok'
RPC=${RPC/__WANT__/$B}
RPC=${RPC/__ROWS__/$ROWS}
timeout 120 docker exec "$c" bin/barkpark_cloud rpc "$RPC" > "$T/rpc" 2>/dev/null || fail AUDIT-UNREADABLE
grep -qx 'cpa-error' "$T/rpc" && fail AUDIT-UNREADABLE
want=$(sed -n 's/^cpa-count \([0-9][0-9]*\)$/\1/p' "$T/rpc")
[[ "$want" =~ ^[0-9]+$ ]] || fail AUDIT-UNREADABLE

# The rpc's lines, field by field. A box line opens a box and says how many row
# lines follow; each row line must carry that box's id. Anything else, or a
# count that does not add up, ends red.
AT_RE='^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z|unknown)$'
nb=0; nr=0; bad=0; cur=""; left=0
out() { printf '%s\n' "$1" >> "$T/out"; }
: > "$T/out"
while IFS=' ' read -r tag f1 f2 f3 f4 f5 extra; do
  case "$tag" in
    cpa-box)
      [ "$left" = 0 ] || bad=1
      nb=$((nb + 1))
      id=$f1; slug=$f2
      [[ "$id" =~ ^[a-z0-9-]{1,63}$ ]] || { id="?"; bad=1; }
      [[ "$slug" =~ ^([a-z0-9-]{1,63}|[?])$ ]] || { slug="?"; bad=1; }
      [ "${#slug}" -le 30 ] || slug="${slug:0:30}~"
      if [[ "$f3" =~ ^[0-9]{1,4}$ ]] && [ -z "$f4$f5$extra" ]; then left=$((10#$f3)); else left=0; bad=1; fi
      [ "$left" -le "$ROWS" ] || { left=0; bad=1; }
      cur=$f1
      [ "$left" != 0 ] || out "box=${id:0:8} slug=$slug rows=0"
      ;;
    cpa-row)
      if [ "$left" -le 0 ] || [ "$f1" != "$cur" ]; then bad=1; continue; fi
      left=$((left - 1)); nr=$((nr + 1))
      a=$f2; u=$f3; r=$f4; t=$f5
      if [ -n "$extra" ]; then a=other; u=unknown; r=other; t=unknown; bad=1; fi
      [[ "$a" =~ ^[a-z][a-z0-9_]{0,31}$ ]] || { a=other; bad=1; }
      [[ "$u" =~ ^(none|system|user:[0-9a-f]{8})$ ]] || { u=unknown; bad=1; }
      [[ "$r" =~ ^[a-z][a-z0-9_]{0,31}$ ]] || { r=other; bad=1; }
      [[ "$t" =~ $AT_RE ]] || { t=unknown; bad=1; }
      out "box=${id:0:8} slug=$slug action=$a actor=$u reason=$r at=$t"
      ;;
    cpa-count) ;;
    *) ;;   # rpc noise (a warning, a banner): never printed, never parsed
  esac
done < "$T/rpc"
[ "$left" = 0 ] || bad=1
[ "$nb" = "$want" ] || fail AUDIT-UNPARSED
if [ "$nb" = 0 ]; then
  [ -n "$B" ] && fail BOX-NOT-FOUND
  fail NO-REGISTRY-BOXES
fi
cat "$T/out"
echo "boxes=$nb rows=$nr"
[ "$bad" = 0 ] || fail ROW-UNPARSED
exit 0
