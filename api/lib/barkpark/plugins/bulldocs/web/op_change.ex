defmodule Barkpark.Plugins.Bulldocs.Web.OpChange do
  @moduledoc """
  The write opts a Bulldocs `ops` request adds so its change is recorded the
  way a core document update is (barkdown issue 218).

  An `ops` request (`POST /v1/plugins/bulldocs/papers/:slug/ops`) is one
  discrete write, never the Studio canvas's keystroke-grade autosave. So it
  asks for `change_event: :immediate`: its `mutation_events` row (which
  `/v1/data/changes` and listen read) and a `"bulldocs-ops"` history revision
  are written in the op's own transaction, one per request, whether it
  carries one op or a batch (`Barkpark.Content.Papers.ChangeEvents.write/3`).
  Without these opts the op fell to the canvas default: a settled event about
  10 s later from an Oban job, and no revision.

  The revision's actor is the calling credential. Only its stamp is passed,
  not a `:caller_context`: that would also arm the live-write and
  read-only-field gates on this route, which is a separate change.
  """

  alias Barkpark.Content.CallerContext

  @revision_action "bulldocs-ops"

  @doc "The change opts for a request on `conn`, plus `if_rev` when one was sent."
  @spec opts(Plug.Conn.t(), term()) :: keyword()
  def opts(conn, if_rev \\ nil) do
    ctx = CallerContext.from_conn(conn)

    [
      change_event: :immediate,
      revision_action: @revision_action,
      actor_stamp: CallerContext.actor_stamp(ctx),
      actor_user_id: ctx.user_id
    ] ++ if(is_nil(if_rev), do: [], else: [if_rev: if_rev])
  end
end
