defmodule BarkparkWeb.Studio.StudioSheetReplaceEditTest.HaltingDelete do
  @moduledoc false
  def lifecycle_hooks, do: %{before_delete: [&__MODULE__.halt/1]}
  def halt(_payload), do: {:halt, "kept on purpose"}
end

defmodule BarkparkWeb.Studio.StudioSheetReplaceEditTest do
  @moduledoc """
  Two people have one sheet open. One restores an older version, or deletes the
  sheet, and the other types a word in the middle of it. The one who typed is
  told that the word was not saved, with the word in the sentence.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @moduletag :requires_plugins

  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Plugins.Sheets.Session
  alias BarkparkWeb.EditorPost

  @dataset "production"

  setup %{conn: conn} do
    stop_all_sessions()

    on_exit(fn ->
      stop_all_sessions()
      Application.delete_env(:barkpark, Session)
    end)

    Application.put_env(:barkpark, Session, debounce_ms: 60_000, idle_stop_ms: 60_000)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "sheet",
          "title" => "Sheets",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    slug = "replace-ui-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => slug,
          "title" => "Untitled sheet",
          "content" => %{"tabs" => [%{"name" => "Sheet 1", "cells" => %{}}]}
        },
        @dataset
      )

    %{slug: slug, admin: with_default_workspace_admin(conn, @dataset), ordinary: editor(conn)}
  end

  defp stop_all_sessions do
    for {_, pid, _, _} <- Barkpark.SheetsSessionTestHelpers.session_children(), is_pid(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end
  end

  defp editor(conn) do
    raw = "sheet-editor-" <> Ecto.UUID.generate()
    ws = Barkpark.TenancyFixtures.default_workspace_id!()

    {:ok, _} =
      Barkpark.Auth.create_token(raw, "Sheet editor", @dataset, ~w(read write publish), ws)

    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  defp open!(conn, slug) do
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@dataset}/studio/sheet/#{slug}"))
    {view, with_target(view, "#sheet-grid-#{slug}")}
  end

  defp type_cell!(target, ref, value) do
    render_hook(target, "cell-click", %{"ref" => ref, "shift" => false})
    render_hook(target, "edit-commit", %{"value" => value, "move" => "down"})
  end

  # Runs `fun` once, in the middle of what `view` does: on its first query after
  # the open session has been held, or thrown away.
  defp in_the_middle(view, slug, fun, press) do
    {pid, once} = {view.pid, :atomics.new(1, [])}
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, _, _ ->
        # Not inside a transaction: the suite has one connection, and the other
        # page needs it.
        mine? =
          self() == pid and :atomics.get(once, 1) == 0 and not Barkpark.Repo.in_transaction?()

        if mine? and held?(slug) do
          :atomics.put(once, 1, 1)
          fun.()
        end
      end,
      nil
    )

    try do
      press.()
    after
      :telemetry.detach(id)
      assert :atomics.get(once, 1) == 1, "nobody typed in the middle"
    end
  end

  # Without `Session.whereis/2`: that one queries, and this runs on each query.
  defp held?(slug) do
    sessions =
      for {_, pid, _, _} <- Barkpark.SheetsSessionTestHelpers.session_children(),
          state = :sys.get_state(pid),
          state.slug == slug,
          do: state

    sessions == [] or Enum.any?(sessions, &Map.get(&1, :replacing))
  end

  defp notice(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s([data-test-id="sheet-notice"] span))
    |> LazyHTML.text()
    |> String.trim()
  end

  defp stored(slug, ref) do
    {:ok, doc} = Content.get_document(Content.draft_id(slug), "sheet", @dataset)
    get_in(doc.content, ["tabs", Access.at(0), "cells", ref, "v"])
  end

  for who <- [:admin, :ordinary] do
    @who who

    test "a word typed during a restore by an #{who} editor: said aloud, and the restore stands",
         c do
      {boss, boss_grid} = open!(c.admin, c.slug)
      {view, grid} = open!(Map.fetch!(c, @who), c.slug)

      type_cell!(boss_grid, "A1", "old")
      assert :ok = Session.flush(c.slug, @dataset, nil)
      type_cell!(boss_grid, "A1", "new")
      assert :ok = Session.flush(c.slug, @dataset, nil)

      old =
        Content.list_revisions(c.slug, "sheet", @dataset, limit: 30)
        |> Enum.find(
          &(get_in(&1.content || %{}, ["tabs", Access.at(0), "cells", "A1", "v"]) == "old")
        )

      render_click(boss, "show-history", %{})

      in_the_middle(boss, c.slug, fn -> type_cell!(grid, "C3", "Gulrot & løk") end, fn ->
        EditorPost.press(boss, "restore-revision", %{"id" => old.id})
      end)

      assert notice(view) ==
               "“Gulrot & løk” was not saved: an older version of this sheet is being restored. " <>
                 "Check the sheet and type it again."

      # The colleague's page shows the restored version, and the word typed again stays.
      assert has_element?(view, "#sheet-grid-#{c.slug}", "old")
      type_cell!(grid, "C3", "Gulrot & løk")
      assert notice(view) == ""
      assert :ok = Session.flush(c.slug, @dataset, nil)
      assert {stored(c.slug, "A1"), stored(c.slug, "C3")} == {"old", "Gulrot & løk"}
    end

    test "a word typed during a delete by an #{who} editor is said aloud, and still there after it",
         c do
      {boss, boss_grid} = open!(c.admin, c.slug)
      {view, grid} = open!(Map.fetch!(c, @who), c.slug)
      type_cell!(boss_grid, "A1", "x")
      EditorPost.press_on(boss, element(boss, ~s([data-test-id="sheet-delete"])))

      in_the_middle(boss, c.slug, fn -> type_cell!(grid, "C3", "<b>Gulrot</b>") end, fn ->
        EditorPost.press(boss, "confirm-delete", %{})
      end)

      # The grid has left the page by now.
      page = render(view)
      refute has_element?(view, "#sheet-grid-#{c.slug}")
      assert page =~ "“&lt;b&gt;Gulrot&lt;/b&gt;” was not saved: this sheet is being deleted."

      stop_all_sessions()

      assert {:error, :not_found} =
               Content.get_document(Content.draft_id(c.slug), "sheet", @dataset)
    end
  end

  test "a new name during a restore is said aloud, with the name", c do
    {boss, boss_grid} = open!(c.admin, c.slug)
    {view, grid} = open!(c.ordinary, c.slug)
    type_cell!(boss_grid, "A1", "old")
    assert :ok = Session.flush(c.slug, @dataset, nil)
    [old | _] = Content.list_revisions(c.slug, "sheet", @dataset, limit: 1)
    render_click(boss, "show-history", %{})

    rename = fn -> render_hook(grid, "title-rename", %{"title" => "Budsjett"}) end

    in_the_middle(boss, c.slug, rename, fn ->
      EditorPost.press(boss, "restore-revision", %{"id" => old.id})
    end)

    assert notice(view) =~ "The new name “Budsjett” was not saved"
  end

  test "a restore asked for before a colleague's waiting word: refused in plain words, then it works",
       c do
    {boss, boss_grid} = open!(c.admin, c.slug)
    type_cell!(boss_grid, "A1", "old")
    assert :ok = Session.flush(c.slug, @dataset, nil)
    [old | _] = Content.list_revisions(c.slug, "sheet", @dataset, limit: 1)
    type_cell!(boss_grid, "A1", "new")
    assert :ok = Session.flush(c.slug, @dataset, nil)

    ask = fn ->
      render_click(boss, "show-history", %{})
      EditorPost.press(boss, "ask-restore-revision", %{"id" => old.id})

      [button] =
        boss
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query(~s(#history-list button[phx-click="confirm-restore-revision"]))
        |> Enum.to_list()

      [rev] = LazyHTML.attribute(button, "phx-value-if_rev")
      %{"id" => old.id, "if_rev" => rev}
    end

    pressed = ask.()
    {_view, grid} = open!(c.admin, c.slug)
    type_cell!(grid, "B1", "waiting")

    assert EditorPost.press(boss, "confirm-restore-revision", pressed) =~
             "The document changed since you loaded it"

    assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"new", "waiting"}

    # The page has read it again: asked once more, it is restored.
    assert EditorPost.press(boss, "confirm-restore-revision", ask.()) =~ "Restored from history"
    assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"old", nil}
  end

  test "a delete that is refused keeps the words that were waiting", c do
    {boss, grid} = open!(c.admin, c.slug)
    type_cell!(grid, "B1", "waiting")
    assert stored(c.slug, "B1") == nil

    Barkpark.PluginEnv.run_with([__MODULE__.HaltingDelete, Barkpark.Plugins.Sheets], fn ->
      EditorPost.press_on(boss, element(boss, ~s([data-test-id="sheet-delete"])))
      assert EditorPost.press(boss, "confirm-delete", %{}) =~ "kept on purpose"
    end)

    assert :ok = Session.flush(c.slug, @dataset, nil)
    assert stored(c.slug, "B1") == "waiting"
  end
end
