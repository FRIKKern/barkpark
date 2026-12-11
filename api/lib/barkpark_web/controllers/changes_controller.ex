defmodule BarkparkWeb.ChangesController do
  @moduledoc """
  The changed-since cursor per dataset (barkpark#36447, the server half of
  barkdown#7): `GET /v1/data/changes/:dataset?since=<cursor>&limit=N`, flat and
  under `/w/:workspace_slug/p/:project_slug`.

  It answers "which documents changed after cursor X" as one JSON page, for a
  client that syncs offline and cannot hold a listen stream open. A change is
  the document's LAST event in the page: its id, type, mutation, rev, previous
  rev, whether the row is gone (`deleted`), and the cursor just past it.
  Fetch the document itself (or its history) through the existing reads.

  ## The cursor

  The cursor is a `mutation_events.id` sent as a string. It lives in Postgres,
  so it survives a server restart, and it is the same id space as a listen
  stream's `Last-Event-ID`. `since` absent or `0` starts at the beginning.
  The response's `cursor` is the id of the last event this page SCANNED,
  visible or not, so a page that shows nothing still moves the client on.
  `has_more` says another page is already waiting.

  Ids come from a sequence assigned inside each write's transaction, so two
  concurrent writes can commit out of id order. That is the same property a
  listen `Last-Event-ID` resume has. A client that must not miss a write that
  committed late can re-read from a slightly older cursor: a change is the
  document's current state, so reading it twice is harmless.

  ## Scoping

  No new gate. The route rides the pipelines listen rides (the token, the
  workspace, the dataset binding and the grant fold all refuse before this
  module runs), the page reads `EventLog.changes_page/4` under the same
  workspace and project filter as listen's replay, and each document passes
  `ListenController.redacted_result/4`, the chokepoint listen's replay uses.
  A document the caller cannot read (owner row, out of grant, sibling project,
  plugin-managed) is left out, never reported as deleted; that includes the
  tombstone of another owner's `owner_scoped` row, and every tombstone for a
  grant-scoped caller.
  """

  use BarkparkWeb, :controller

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  alias Barkpark.Content.EventLog
  alias BarkparkWeb.{ListenController, StrictReadParams}

  @default_limit 100
  @max_limit 200

  # The largest `mutation_events.id` (bigint). A larger `since` is no cursor
  # this server ever minted; past it Postgres would raise, so it is a 400.
  @max_cursor 9_223_372_036_854_775_807

  def index(conn, %{"dataset" => dataset} = params) do
    case StrictReadParams.malformed_int(params, ["since", "limit"]) do
      nil ->
        if to_int(params["since"], 0) > @max_cursor,
          do: StrictReadParams.refuse_int(conn, {"since", params["since"]}),
          else: page(conn, dataset, params)

      bad ->
        StrictReadParams.refuse_int(conn, bad)
    end
  end

  defp page(conn, dataset, params) do
    since = params |> Map.get("since") |> to_int(0) |> max(0)
    limit = params |> Map.get("limit") |> to_int(@default_limit) |> min(@max_limit) |> max(1)

    scope = scope_opts(conn)
    caller_context = Keyword.get(scope, :caller_context)

    page_opts =
      case ListenController.project_path_project_id(conn, scope) do
        project_id when is_binary(project_id) -> [limit: limit, project_id: project_id]
        _ -> [limit: limit]
      end

    %{events: events, cursor: cursor, has_more: has_more} =
      EventLog.changes_page(dataset, since, Keyword.get(scope, :workspace_id), page_opts)

    changes =
      for ev <- events,
          ListenController.redacted_result(ev, dataset, caller_context, scope) != :drop,
          do: render_change(ev)

    json(conn, %{
      changes: changes,
      count: length(changes),
      limit: limit,
      since: Integer.to_string(since),
      cursor: Integer.to_string(cursor),
      has_more: has_more
    })
  end

  defp render_change(ev) do
    %{
      doc_id: ev.doc_id,
      type: ev.type,
      # The project the document lives in: a flat feed spans the workspace, and
      # the same id may live in two projects.
      project_id: ev.project_id,
      mutation: ev.mutation,
      rev: ev.rev,
      previous_rev: ev.previous_rev,
      # Row gone (same id, type, workspace, project and dataset leaf): a
      # delete, a discarded draft, or a draft folded into its published twin.
      # Unreadable rows never get here.
      deleted: not EventLog.event_document_present?(ev),
      cursor: Integer.to_string(ev.id),
      timestamp: ev.inserted_at
    }
  end

  defp to_int(nil, default), do: default
  defp to_int(v, _default) when is_integer(v), do: v

  defp to_int(v, default) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> default
    end
  end

  defp to_int(_v, default), do: default
end
