defmodule BarkparkWeb.Studio.SheetGrid.RequestMemoResetTest do
  @moduledoc """
  A `SheetGrid` event starts with a fresh request memo (#33671).

  Studio empties `WriteScope.request_memo/4` at the top of every parent
  callback (`StudioLive`'s `:read_memo_reset_*` hooks). A `phx-target`ed event
  runs the COMPONENT's lifecycle instead, which never passes those hooks, so
  before the fix a SheetGrid write event read whatever the previous parent
  callback had memoized.

  The probe: a memoized read of the sheet's row is made in the Studio process,
  the row changes underneath it, a SheetGrid write event runs, and the SAME
  read is repeated right after that event's callback — inside the LiveView
  process, from the `[:phoenix, :live_component, :handle_event, :stop]`
  telemetry handler, so no later parent callback can reset the memo first.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :requires_plugins

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Content.WriteScope
  alias Barkpark.Repo

  @dataset "production"

  setup do
    stop_all_sessions()
    on_exit(&stop_all_sessions/0)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "sheet",
          "title" => "Sheets",
          "icon" => "grid",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    :ok
  end

  defp stop_all_sessions do
    for {_, pid, _, _} <- Barkpark.SheetsSessionTestHelpers.session_children(), is_pid(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  # The memoized read: the sheet row's title, through the per-callback memo.
  defp memo_title(slug) do
    WriteScope.request_memo([], {:sheet_memo_probe, slug}, fn ->
      Repo.one(
        from d in Document,
          where: d.doc_id in [^slug, ^"drafts.#{slug}"],
          select: d.title,
          limit: 1
      )
    end)
  end

  defp set_title!(slug, title) do
    {n, _} =
      Repo.update_all(from(d in Document, where: d.doc_id in [^slug, ^"drafts.#{slug}"]),
        set: [title: title]
      )

    assert n > 0
    :ok
  end

  test "a SheetGrid write event reads a value changed since the last parent callback",
       %{conn: conn} do
    slug = "sg-memo-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => slug,
          "content" => %{"locale" => "nb-NO", "tabs" => [%{"name" => "Data", "cells" => %{}}]}
        },
        @dataset
      )

    set_title!(slug, "before")
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@dataset}/studio/sheet/#{slug}"))
    target = with_target(view, "#sheet-grid-#{slug}")
    render_hook(target, "cell-click", %{"ref" => "A1", "shift" => false})

    # A read the Studio process memoized (the memo is on: a connected Studio).
    test_pid = self()

    assert :sys.replace_state(view.pid, fn state ->
             send(test_pid, {:memo_read, memo_title(slug)})
             state
           end)

    assert_receive {:memo_read, "before"}

    assert Process.info(view.pid, :dictionary)
           |> elem(1)
           |> Keyword.has_key?(:barkpark_process_memo)

    set_title!(slug, "after")

    handler = "sheet-memo-probe-#{slug}"

    :telemetry.attach(
      handler,
      [:phoenix, :live_component, :handle_event, :stop],
      fn _event, _measure, %{event: event}, _cfg ->
        if self() == view.pid, do: send(test_pid, {:read_after, event, memo_title(slug)})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    render_hook(target, "edit-commit", %{"value" => "42", "move" => "down"})

    assert_receive {:read_after, "edit-commit", read}

    assert read == "after",
           "the SheetGrid event read #{inspect(read)}: a value memoized in the Studio process " <>
             "before the row changed: the component event never reset the request memo"
  end
end
