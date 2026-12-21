defmodule BarkparkWeb.ChangesController do
  @moduledoc """
  The changed-since cursor per dataset (barkpark#36447, the server half of
  barkdown#7): `GET /v1/data/changes/:dataset?since=<cursor>&limit=N`, flat and
  under `/w/:workspace_slug/p/:project_slug`.

  It answers "which documents changed after cursor X" as one JSON page, for a
  client that syncs offline and cannot hold a listen stream open. A change is
  the document's LAST event in the page: its id, type, mutation, rev, previous
  rev, whether the row is gone (`deleted`), and the cursor just past it.
  With `?events=true`, the page keeps every mutation, including deletes.
  Fetch the document itself (or its history) through the existing reads.

  ## The cursor

  The cursor is opaque (`BarkparkWeb.ChangesCursor`): a position in the
  feed's order, signed for the scope the feed is read under (workspace,
  project URL or flat, dataset), so one edited by hand or minted under any
  other scope is a 400 `malformed`, never a silent skip. The scope is
  resolved before the cursor is read. Positions live
  in Postgres, so a cursor survives a restart. `since` absent or `0` starts
  at the beginning. The response's `cursor` is the position of the last
  event this page SCANNED, visible or not, so a page that shows nothing still
  moves the client on. `has_more` says another page is already waiting.

  The feed is gap-free under concurrent writes: it only returns events whose
  transaction has settled, in `(transaction id, event id)` order, so nothing
  can commit behind a cursor once it is handed out
  (`EventLog.changes_page/4`). A client resumes from the latest cursor; it
  needs no re-read window. Each change still carries its `event_id`, the
  listen stream's `Last-Event-ID`.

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
  alias BarkparkWeb.{ChangesCursor, ErrorResponse, ListenController, StrictReadParams}

  @default_limit 100
  @max_limit 200

  def index(conn, %{"dataset" => dataset} = params) do
    # The caller's scope first: the cursor is signed for it.
    scope = scope_opts(conn)
    workspace_id = Keyword.get(scope, :workspace_id)
    project_id = ListenController.project_path_project_id(conn, scope)
    cursor_scope = ChangesCursor.scope(workspace_id, project_id, dataset)

    with nil <- StrictReadParams.malformed_int(params, ["limit"]),
         {:ok, since} <- ChangesCursor.decode(cursor_scope, params["since"]) do
      limit = params |> Map.get("limit") |> to_int(@default_limit) |> min(@max_limit) |> max(1)

      page_opts =
        if is_binary(project_id),
          do: [limit: limit, project_id: project_id],
          else: [limit: limit]

      page_opts = Keyword.put(page_opts, :events, params["events"] == "true")
      page(conn, dataset, since, {scope, workspace_id, cursor_scope}, page_opts)
    else
      {_key, _value} = bad -> StrictReadParams.refuse_int(conn, bad)
      :error -> refuse_cursor(conn, params["since"])
    end
  end

  defp page(conn, dataset, since, {scope, workspace_id, cursor_scope}, page_opts) do
    caller_context = Keyword.get(scope, :caller_context)

    %{events: events, cursor: cursor, has_more: has_more} =
      EventLog.changes_page(dataset, since, workspace_id, page_opts)

    changes =
      for {ev, position} <- events,
          ListenController.redacted_result(ev, dataset, caller_context, scope) != :drop,
          do: render_change(ev, ChangesCursor.encode(cursor_scope, position))

    json(conn, %{
      changes: changes,
      count: length(changes),
      limit: Keyword.fetch!(page_opts, :limit),
      since: ChangesCursor.encode(cursor_scope, since),
      cursor: ChangesCursor.encode(cursor_scope, cursor),
      has_more: has_more
    })
  end

  defp refuse_cursor(conn, value) do
    ErrorResponse.emit_custom(
      conn,
      400,
      "malformed",
      "?since= is not a cursor this server issued for this dataset at this URL",
      %{parameter: "since", received: value, expected: "cursor"},
      "Send back a `cursor` from an earlier response for the same dataset at the same URL, or 0 to start over."
    )
  end

  defp render_change(ev, cursor) do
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
      cursor: cursor,
      # The listen stream's `Last-Event-ID` for the same event.
      event_id: Integer.to_string(ev.id),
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
