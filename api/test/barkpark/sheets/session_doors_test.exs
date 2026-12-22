defmodule Barkpark.Sheets.SessionDoorsTest do
  @moduledoc """
  A sheet that is deleted stays deleted, and one that is restored stays restored,
  whichever door it goes through, also while somebody has it open
  (`Barkpark.Content.DocumentHold`). A file import: `ImportControllerTest`.
  """
  use Barkpark.DataCase, async: false

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @moduletag :requires_plugins

  import Barkpark.TenancyFixtures
  import ExUnit.CaptureLog

  alias Barkpark.{Content, Tenancy}
  alias Barkpark.Content.DocumentHold
  alias Barkpark.Plugins.Sheets.{Session, SessionHold}
  alias Barkpark.Tenancy.DatasetDelete

  defmodule HaltingPersist do
    @moduledoc false
    def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}
    def halt(%{ctx: %{source: "sheets_session"}}), do: {:halt, "no room"}
    def halt(_payload), do: :ok
  end

  defmodule BrokenHolder do
    @moduledoc false
    @behaviour DocumentHold
    def take(_target, _kind), do: raise("broken")
    def release(_hold, _outcome), do: raise("broken")
  end

  setup do
    stop_all_sessions()

    on_exit(fn ->
      stop_all_sessions()
      Application.delete_env(:barkpark, Session)
    end)

    Application.put_env(:barkpark, Session, debounce_ms: 60_000, idle_stop_ms: 600_000)
    tenant() |> sheet("a")
  end

  defp stop_all_sessions do
    for {_, pid, _, _} <- Barkpark.SheetsSessionTestHelpers.session_children(), is_pid(pid) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}, 5_000
    end
  end

  defp tenant do
    ws = create_workspace!()
    proj = create_project!(ws)
    {:ok, ds} = Tenancy.create_dataset(proj, %{slug: "doors", name: "Doors"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "sheet", "title" => "S", "visibility" => "private", "fields" => []},
        "doors",
        scope
      )

    %{ws: ws, ds: ds, scope: scope}
  end

  defp sheet(c, id) do
    {:ok, _} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => id,
          "title" => id,
          "content" => %{"tabs" => [%{"name" => "1", "cells" => %{}}]}
        },
        "doors",
        c.scope
      )

    c
  end

  defp edit(c, id, ref, word) do
    ops = [%{"op" => "set_cell", "tab" => 0, "ref" => ref, "raw" => word}]
    Session.apply_ops(id, "doors", ops, nil, c.scope)
  end

  defp rows(c, id) do
    for row <- [Content.draft_id(id), id],
        {:ok, doc} <- [Content.get_document(row, "sheet", "doors", c.scope)],
        do: {row, get_in(doc.content, ["tabs", Access.at(0), "cells"]) |> Map.keys()}
  end

  defp pid(c, id), do: Session.whereis(id, "doors", c.scope)
  defp mutate(c, ms), do: Content.apply_mutations(ms, "doors", c.scope)
  defp delete_op(id), do: %{"delete" => %{"id" => id, "type" => "sheet"}}
  defp colleague(fun), do: fun |> Task.async() |> Task.await(10_000)

  doors = [
    {"API delete", quote(do: &mutate(&1, [delete_op("a")]))},
    {"API delete that names no type", quote(do: &mutate(&1, [%{"delete" => %{"id" => "a"}}]))},
    {"the old API, and sync",
     quote(do: &Content.delete_document("a", "sheet", "doors", &1.scope))},
    {"dataset delete", quote(do: &DatasetDelete.delete(&1.ds))},
    {"emptying a dataset", quote(do: &DatasetDelete.empty(&1.ds))},
    {"workspace delete", quote(do: &Tenancy.delete_workspace(&1.ws))}
  ]

  for {name, door} <- doors do
    test "#{name}: the open sheet stays gone, and the next word is refused", c do
      {:ok, _} = edit(c, "a", "A1", "waiting")
      session = Process.monitor(pid(c, "a"))

      assert {:ok, _} = unquote(door).(c)

      assert_receive {:DOWN, ^session, _, _, :normal}
      assert {:error, :not_found} = edit(c, "a", "B1", "late")
      assert :ok = Session.flush("a", "doors", c.scope)
      assert rows(c, "a") == []
    end
  end

  test "a draft that is discarded: the published version is what opens again", c do
    {:ok, _} = Content.publish_document("a", "sheet", "doors", c.scope)
    {:ok, _} = edit(c, "a", "A1", "waiting")
    assert {:ok, _} = mutate(c, [%{"discardDraft" => %{"id" => "a", "type" => "sheet"}}])
    assert rows(c, "a") == [{"a", []}]
    assert {:ok, _} = edit(c, "a", "B1", "next")
    assert :ok = Session.flush("a", "doors", c.scope)
    assert rows(c, "a") == [{"drafts.a", ["B1"]}, {"a", []}]
  end

  describe "the API restore" do
    setup c do
      for word <- ["old", "new"] do
        {:ok, _} = edit(c, "a", "A1", word)
        :ok = Session.flush("a", "doors", c.scope)
      end

      old = Enum.find(versions(c), &(word(&1.content, "A1") == "old"))
      {:ok, _} = edit(c, "a", "B1", "waiting")
      %{old: old.id}
    end

    defp versions(c),
      do: Content.list_revisions("drafts.a", "sheet", "doors", c.scope ++ [limit: 50])

    defp word(content, ref), do: get_in(content, ["tabs", Access.at(0), "cells", ref, "v"])

    defp draft(c) do
      {:ok, doc} = Content.get_document("drafts.a", "sheet", "doors", c.scope)
      doc
    end

    defp restore(c, fence \\ []),
      do: Content.restore_revision(c.old, "sheet", "doors", c.scope ++ fence)

    test "stands, the next word lands on it, and what was waiting is in the history", c do
      session = Process.monitor(pid(c, "a"))
      assert {:ok, _} = restore(c)
      assert_receive {:DOWN, ^session, _, _, :normal}

      assert {:ok, _} = edit(c, "a", "C1", "next")
      assert :ok = Session.flush("a", "doors", c.scope)
      now = draft(c).content
      assert {word(now, "A1"), word(now, "B1"), word(now, "C1")} == {"old", nil, "next"}
      assert Enum.any?(versions(c), &(word(&1.content, "B1") == "waiting"))
    end

    test "that names a rev is refused when edits were waiting, and they are saved", c do
      assert {:error, {:rev_mismatch, _}} = restore(c, if_rev: draft(c).rev)
      assert {word(draft(c).content, "A1"), word(draft(c).content, "B1")} == {"new", "waiting"}
      assert {:ok, _} = edit(c, "a", "C1", "next")
      assert :ok = Session.flush("a", "doors", c.scope)

      assert {:ok, _} = restore(c, if_rev: draft(c).rev)
      assert word(draft(c).content, "A1") == "old"
    end

    test "is refused when what is waiting cannot be saved, and it is kept", c do
      assert {{:error, {:halted, reason}}, _} = cannot_save(fn -> restore(c) end)
      assert reason =~ "could not be saved first"
      assert :ok = Session.flush("a", "doors", c.scope)
      assert {word(draft(c).content, "A1"), word(draft(c).content, "B1")} == {"new", "waiting"}
    end
  end

  test "a batch holds every sheet to its end, and one that is rolled back leaves them as they were",
       c do
    sheet(c, "b")
    for id <- ["a", "b"], do: {:ok, _} = edit(c, id, "A1", "waiting")
    pids = {pid(c, "a"), pid(c, "b")}

    assert {:error, _} =
             mutate(c, [
               delete_op("b"),
               delete_op("a"),
               %{"patch" => %{"id" => "none", "type" => "sheet", "set" => %{}}}
             ])

    assert {pid(c, "a"), pid(c, "b")} == pids
    for id <- ["a", "b"], do: assert({:ok, _} = edit(c, id, "B1", "next"))

    assert {:ok, _} = mutate(c, [delete_op("b"), delete_op("a")])
    for id <- ["a", "b"], do: assert({:error, :not_found} = edit(c, id, "C1", "late"))
    assert {rows(c, "a"), rows(c, "b")} == {[], []}
  end

  test "two batches in opposite order never wait for each other", c do
    sheet(c, "b")
    for id <- ["a", "b"], do: {:ok, _} = edit(c, id, "A1", "x")
    targets = for id <- ["a", "b"], do: DocumentHold.document("sheet", id, "doors", c.scope)
    me = self()

    hold = fn name, order ->
      Task.async(fn ->
        DocumentHold.run(order, :delete, fn ->
          send(me, {:in, name})
          assert_receive :go, 5_000
          {:error, :rolled_back}
        end)
      end)
    end

    tasks = [hold.(1, targets), hold.(2, Enum.reverse(targets))]
    # Both are inside at once: no hold waits for another.
    assert_receive {:in, 1}, 4_000
    assert_receive {:in, 2}, 4_000

    [first, second] = tasks
    send(first.pid, :go)
    Task.await(first)
    assert {:error, {:being_replaced, :delete}} = edit(c, "a", "B1", "still held by the other")
    send(second.pid, :go)
    Task.await(second)
    assert {:ok, _} = edit(c, "a", "B1", "free")
  end

  describe "one hold on a whole dataset" do
    test "covers a sheet that somebody opens halfway, and nothing outside it", c do
      sheet(c, "b")
      other = tenant() |> sheet("a")
      {:ok, _} = edit(other, "a", "A1", "mine")
      target = {:dataset, "doors", c.ws.id, c.scope[:project_id]}

      DocumentHold.run([target], :delete, fn ->
        assert pid(c, "b") == nil
        assert {:error, {:being_replaced, :delete}} = colleague(fn -> edit(c, "b", "A1", "x") end)
        assert {:ok, _} = colleague(fn -> edit(other, "a", "B1", "also mine") end)
        {:ok, :deleted}
      end)

      assert pid(other, "a")
      assert :ok = Session.flush("a", "doors", other.scope)
      assert rows(other, "a") == [{"drafts.a", ["A1", "B1"]}]
    end

    test "is let go when the process that deletes dies", c do
      {:ok, _} = edit(c, "a", "A1", "waiting")
      me = self()

      deleter =
        spawn(fn ->
          DocumentHold.run([{:workspace, c.ws.id}], :delete, fn ->
            send(me, :held)
            Process.sleep(:infinity)
          end)
        end)

      assert_receive :held, 5_000
      assert {:error, {:being_replaced, :delete}} = edit(c, "a", "B1", "x")
      session = Process.monitor(pid(c, "a"))
      Process.exit(deleter, :kill)
      assert_receive {:DOWN, ^session, _, _, :normal}, 5_000

      assert {:ok, _} = edit(c, "a", "B1", "next")
      assert :ok = Session.flush("a", "doors", c.scope)
      assert rows(c, "a") == [{"drafts.a", ["A1", "B1"]}]
    end

    test "is one entry, however many documents go", c do
      for n <- 1..30, do: sheet(c, "s#{n}")
      holder = self()
      id = {__MODULE__, make_ref()}
      seen = :counters.new(1, [])

      :telemetry.attach(
        id,
        [:barkpark, :repo, :query],
        fn _, _, _, _ ->
          if self() == holder do
            now = length(Registry.keys(Barkpark.Plugins.Sheets.SessionHoldRegistry, holder))
            :counters.put(seen, 1, max(now, :counters.get(seen, 1)))
          end
        end,
        nil
      )

      assert {:ok, _} = DatasetDelete.delete(c.ds)
      :telemetry.detach(id)
      assert :counters.get(seen, 1) == 1
      assert Registry.keys(Barkpark.Plugins.Sheets.SessionHoldRegistry, holder) == []
      assert Barkpark.SheetsSessionTestHelpers.session_children() == []
    end
  end

  describe "waiting edits that cannot be saved first" do
    setup c do
      {:ok, _} = edit(c, "a", "A1", "waiting")
      :ok
    end

    defp cannot_save(fun) do
      {result, log} =
        with_log(fn ->
          Barkpark.PluginEnv.run_with([HaltingPersist, Barkpark.Plugins.Sheets], fun)
        end)

      {result, log}
    end

    test "one sheet is not deleted, and keeps them", c do
      assert {{:error, {:halted, reason}}, _} = cannot_save(fn -> mutate(c, [delete_op("a")]) end)
      assert reason =~ "could not be saved first"
      assert {:ok, _} = edit(c, "a", "B1", "next")
      assert :ok = Session.flush("a", "doors", c.scope)
      assert rows(c, "a") == [{"drafts.a", ["A1", "B1"]}]
    end

    test "a whole dataset is deleted, and it is logged", c do
      assert {{:ok, _}, log} = cannot_save(fn -> DatasetDelete.delete(c.ds) end)
      assert log =~ "doors/a is deleted with edits it could not save"
      assert {:error, :not_found} = edit(c, "a", "B1", "late")
    end
  end

  test "a holder that breaks does not stop a delete" do
    log =
      capture_log(fn ->
        assert DocumentHold.run([{:workspace, "w"}], :delete, fn -> {:ok, 1} end,
                 holders: [BrokenHolder]
               ) == {:ok, 1}
      end)

    assert log =~ "the write goes on"
  end

  test "Sheets is asked, and no other plugin", _c do
    assert :persistent_term.get({DocumentHold, :holders}) == [SessionHold]
  end

  test "a document that is no sheet is not held", c do
    target = DocumentHold.document("post", "a", "doors", c.scope)
    assert SessionHold.take(target, :delete) == nil
  end
end
