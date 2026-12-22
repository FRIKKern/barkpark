defmodule Barkpark.Plugins.Sheets.SessionReplaceTest.HaltingPersist do
  @moduledoc false
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}
  def halt(%{ctx: %{source: "sheets_session"}}), do: {:halt, "no room"}
  def halt(_payload), do: :ok
end

defmodule Barkpark.Plugins.Sheets.SessionReplaceTest do
  @moduledoc """
  An edit during a restore or a delete is answered truthfully
  (`Session.replace/5`): kept, or refused with the reason.

  Each case runs as an admin's edit, which waits in the session before it is
  saved, and as an ordinary editor's, which is saved at once
  (`desk_field_locks`). The debounce is 60 s, so nothing is saved by itself.
  """
  use Barkpark.DataCase, async: false

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @moduletag :requires_plugins

  alias Barkpark.Content
  alias Barkpark.Plugins.Sheets.Session

  @dataset "sheets_replace_test"

  setup do
    stop_all_sessions()

    on_exit(fn ->
      stop_all_sessions()
      Application.delete_env(:barkpark, Session)
    end)

    Application.put_env(:barkpark, Session, debounce_ms: 60_000, idle_stop_ms: 60_000)
    slug = "replace-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "sheet", "title" => "Sheets", "visibility" => "private", "fields" => []},
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => slug,
          "title" => "S",
          "content" => %{"tabs" => [%{"name" => "Sheet 1", "cells" => %{}}]}
        },
        @dataset
      )

    # Two saved versions: A1 = old, then A1 = new.
    :ok = saved!(slug, "A1", "old")
    old = Enum.find(versions(slug), &(cell(&1.content, "A1") == "old"))
    :ok = saved!(slug, "A1", "new")
    %{slug: slug, old: old.id}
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

  defp edit(slug, ref, word, editor \\ :admin, request_id \\ nil) do
    ops = [%{"op" => "set_cell", "tab" => 0, "ref" => ref, "raw" => word}]
    Session.apply_ops(slug, @dataset, ops, request_id, desk_field_locks: editor == :ordinary)
  end

  defp saved!(slug, ref, word) do
    {:ok, _} = edit(slug, ref, word)
    Session.flush(slug, @dataset, nil)
  end

  defp versions(slug),
    do: Content.list_revisions(Content.draft_id(slug), "sheet", @dataset, limit: 50)

  defp cell(content, ref), do: get_in(content, ["tabs", Access.at(0), "cells", ref, "v"])

  defp shown(slug, ref) do
    {:ok, content} = Session.peek(slug, @dataset)
    cell(content, ref)
  end

  defp stored(slug, ref) do
    case Content.get_document(Content.draft_id(slug), "sheet", @dataset) do
      {:ok, doc} -> cell(doc.content, ref)
      {:error, :not_found} -> :no_sheet
    end
  end

  defp write(:restore, _slug, old) do
    assert {:ok, _} = got = Content.restore_revision(old, "sheet", @dataset, [])
    got
  end

  defp write(:delete, slug, _old),
    do: Content.delete_document(Content.draft_id(slug), "sheet", @dataset, [])

  defp replace(slug, :restore, fun), do: Session.restore(slug, @dataset, nil, fun)
  defp replace(slug, :delete, fun), do: Session.replace(slug, @dataset, nil, :delete, fun)

  # Another process, as a colleague is.
  defp colleague(fun), do: fun |> Task.async() |> Task.await(10_000)

  for kind <- [:restore, :delete], who <- [:admin, :ordinary] do
    @kind kind
    @who who

    test "#{kind}: an edit by an #{who} editor before the write and after it is refused", c do
      result =
        replace(c.slug, @kind, fn ->
          send(self(), {:before, colleague(fn -> edit(c.slug, "B1", "early", @who) end)})
          got = write(@kind, c.slug, c.old)
          send(self(), {:after, colleague(fn -> edit(c.slug, "C1", "late", @who) end)})
          got
        end)

      assert {:ok, _} = result
      assert_received {:before, {:error, {:being_replaced, @kind}}}
      assert_received {:after, {:error, {:being_replaced, @kind}}}

      # The write stands, also after everything still alive has saved.
      stop_all_sessions()
      expected = if @kind == :restore, do: "old", else: :no_sheet
      assert stored(c.slug, "A1") == expected
      if @kind == :restore, do: assert({stored(c.slug, "B1"), stored(c.slug, "C1")} == {nil, nil})
    end

    test "#{kind} that is refused: the edits of an #{who} editor before it are all kept", c do
      {:ok, _} = edit(c.slug, "B1", "waiting", @who)
      pid = Session.whereis(c.slug, @dataset)

      assert {:error, :no} =
               replace(c.slug, @kind, fn ->
                 send(self(), {:during, colleague(fn -> edit(c.slug, "C1", "during", @who) end)})
                 {:error, :no}
               end)

      assert_received {:during, {:error, {:being_replaced, @kind}}}
      assert Session.whereis(c.slug, @dataset) == pid
      assert {:ok, _} = edit(c.slug, "D1", "next", @who)
      assert :ok = Session.flush(c.slug, @dataset, nil)

      assert {stored(c.slug, "A1"), stored(c.slug, "B1"), stored(c.slug, "D1")} ==
               {"new", "waiting", "next"}
    end
  end

  for who <- [:admin, :ordinary] do
    @who who
    test "an edit by an #{who} editor right after a restore lands on the restored version", c do
      assert {:ok, _} = replace(c.slug, :restore, fn -> write(:restore, c.slug, c.old) end)
      assert {:ok, _} = edit(c.slug, "B1", "mine", @who)
      assert {shown(c.slug, "A1"), shown(c.slug, "B1")} == {"old", "mine"}
      assert :ok = Session.flush(c.slug, @dataset, nil)
      assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"old", "mine"}
    end
  end

  test "a new name is refused too, and somebody else's restore", c do
    replace(c.slug, :restore, fn ->
      send(self(), {:name, Session.set_title(c.slug, @dataset, "T", nil)})
      other = colleague(fn -> replace(c.slug, :delete, fn -> flunk("both ran") end) end)
      send(self(), {:second, other})
      write(:restore, c.slug, c.old)
    end)

    assert_received {:name, {:error, {:being_replaced, :restore}}}
    assert_received {:second, {:error, {:halted, reason}}}
    assert reason =~ "somebody else"
  end

  test "a refused batch leaves no trace: the same request applies afterwards", c do
    replace(c.slug, :restore, fn ->
      assert {:error, _} = edit(c.slug, "B1", "x", :admin, "req-1")
      write(:restore, c.slug, c.old)
    end)

    assert {:ok, reply} = edit(c.slug, "B1", "x", :admin, "req-1")
    refute Map.has_key?(reply, :replayed)
    assert shown(c.slug, "B1") == "x"
  end

  for kind <- [:restore, :delete] do
    @kind kind
    test "#{kind}: what is waiting becomes a version in the history first", c do
      {:ok, _} = edit(c.slug, "B1", "waiting")
      refute Enum.any?(versions(c.slug), &(cell(&1.content, "B1") == "waiting"))

      assert {:ok, _} = replace(c.slug, @kind, fn -> write(@kind, c.slug, c.old) end)

      version = Enum.find(versions(c.slug), &(cell(&1.content, "B1") == "waiting"))
      assert cell(version.content, "A1") == "new"

      # And it can be brought back.
      assert {:ok, _} = replace(c.slug, :restore, fn -> write(:restore, c.slug, version.id) end)
      assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"new", "waiting"}
    end

    test "#{kind}: refused when what is waiting cannot be saved, and nothing is lost", c do
      {:ok, _} = edit(c.slug, "B1", "waiting")

      ExUnit.CaptureLog.capture_log(fn ->
        Barkpark.PluginEnv.run_with([__MODULE__.HaltingPersist, Barkpark.Plugins.Sheets], fn ->
          assert {:error, {:halted, reason}} = replace(c.slug, @kind, fn -> flunk("it ran") end)
          assert reason =~ "could not be saved first"
        end)
      end)

      assert {:ok, _} = edit(c.slug, "C1", "next")
      assert :ok = Session.flush(c.slug, @dataset, nil)
      assert {stored(c.slug, "B1"), stored(c.slug, "C1")} == {"waiting", "next"}
    end
  end

  test "a held sheet is not saved or stopped by its timers, and publish is refused with nothing waiting",
       c do
    replace(c.slug, :restore, fn ->
      assert {:error, {:being_replaced, :restore}} = Session.flush(c.slug, @dataset, nil)
      pid = Session.whereis(c.slug, @dataset)
      send(pid, :flush_debounce)
      send(pid, :idle_stop)
      assert {:ok, _} = Session.peek(c.slug, @dataset)
      assert Session.whereis(c.slug, @dataset) == pid
      {:error, :no}
    end)

    assert :ok = Session.flush(c.slug, @dataset, nil)
  end

  test "whatever the write answers, the sheet is let go", c do
    for odd <- [:ok, nil, :error, {:ok}] do
      assert replace(c.slug, :restore, fn -> odd end) == odd
      assert {:ok, _} = edit(c.slug, "B1", "free")
    end
  end

  test "a session that dies in the middle: nobody starts from the old version", c do
    assert {:ok, _} =
             replace(c.slug, :restore, fn ->
               pid = Session.whereis(c.slug, @dataset)
               ref = Process.monitor(pid)
               Process.exit(pid, :kill)
               assert_receive {:DOWN, ^ref, _, _, _}
               eventually(fn -> Session.whereis(c.slug, @dataset) == nil end)
               early = colleague(fn -> edit(c.slug, "B1", "early") end)
               assert early == {:error, {:being_replaced, :restore}}
               write(:restore, c.slug, c.old)
             end)

    {:ok, _} = edit(c.slug, "C1", "mine")
    assert {shown(c.slug, "A1"), shown(c.slug, "B1"), shown(c.slug, "C1")} == {"old", nil, "mine"}
  end

  test "a session too busy to answer: a restore is refused, and it is not held afterwards", c do
    pid = Session.whereis(c.slug, @dataset)
    {:ok, _} = edit(c.slug, "B1", "waiting")
    :sys.suspend(pid)
    on_exit(fn -> if Process.alive?(pid), do: :sys.resume(pid) end)

    me = self()

    spawn_link(fn ->
      send(me, {:answer, replace(c.slug, :restore, fn -> flunk("it ran") end)})
      Process.sleep(:infinity)
    end)

    # It asks for 5 s, then lets go for 5 s: both messages wait in the mailbox.
    assert_receive {:answer, {:error, {:halted, reason}}}, 15_000
    assert reason =~ "busy"
    :sys.resume(pid)
    assert {:ok, _} = edit(c.slug, "C1", "next")
    assert {shown(c.slug, "B1"), shown(c.slug, "C1")} == {"waiting", "next"}
  end

  test "the database does not answer when the one restoring has died: held, and it tries again",
       c do
    {:ok, _} = edit(c.slug, "B1", "waiting")
    pid = Session.whereis(c.slug, @dataset)
    me = self()

    holder =
      spawn(fn ->
        replace(c.slug, :restore, fn ->
          send(me, :held)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :held, 5_000

    # With no slug its next database call raises.
    slug = c.slug
    :sys.replace_state(pid, &%{&1 | slug: nil})

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Process.exit(holder, :kill)
        eventually(fn -> not Process.alive?(holder) end)
        Process.sleep(100)
        assert %{replacing: %{kind: :restore}} = :sys.get_state(pid)
      end)

    assert log =~ "still held"
    :sys.replace_state(pid, &%{&1 | slug: slug})
    eventually(fn -> not Process.alive?(pid) end)
    assert {:ok, _} = edit(c.slug, "C1", "next")
    assert {shown(c.slug, "B1"), shown(c.slug, "C1")} == {"waiting", "next"}
  end

  describe "a write that never answers" do
    test "it raised before it wrote: every edit is kept", c do
      {:ok, _} = edit(c.slug, "B1", "waiting")
      assert_raise RuntimeError, fn -> replace(c.slug, :restore, fn -> raise "no" end) end
      assert {:ok, _} = edit(c.slug, "C1", "next")
      assert {shown(c.slug, "B1"), shown(c.slug, "C1")} == {"waiting", "next"}
    end

    test "it raised after it wrote: the restored version stands", c do
      {:ok, _} = edit(c.slug, "B1", "waiting")

      assert_raise RuntimeError, fn ->
        replace(c.slug, :restore, fn -> write(:restore, c.slug, c.old) && raise("late") end)
      end

      stop_all_sessions()
      assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"old", nil}
    end

    for wrote? <- [false, true] do
      @wrote wrote?
      test "whoever restores dies, wrote: #{wrote?}", c do
        {:ok, _} = edit(c.slug, "B1", "waiting")
        session = Session.whereis(c.slug, @dataset)
        me = self()

        {pid, ref} =
          spawn_monitor(fn ->
            replace(c.slug, :restore, fn ->
              if @wrote, do: write(:restore, c.slug, c.old)
              send(me, :held)
              Process.sleep(:infinity)
            end)
          end)

        assert_receive :held, 10_000
        gone = Process.monitor(session)
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^ref, _, _, _}, 5_000
        assert_receive {:DOWN, ^gone, _, _, :normal}, 5_000

        if @wrote do
          assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"old", nil}
        else
          eventually(fn -> match?({:ok, _}, edit(c.slug, "C1", "next")) end)
          assert {shown(c.slug, "B1"), shown(c.slug, "C1")} == {"waiting", "next"}
        end
      end
    end

    test "Barkpark stops in the middle: waiting edits are saved only if nothing was written", c do
      {:ok, _} = edit(c.slug, "B1", "waiting")

      replace(c.slug, :restore, fn ->
        GenServer.stop(Session.whereis(c.slug, @dataset), :shutdown)
        {:error, :no}
      end)

      assert stored(c.slug, "B1") == "waiting"
      {:ok, _} = edit(c.slug, "C1", "waiting")

      replace(c.slug, :restore, fn ->
        got = write(:restore, c.slug, c.old)
        GenServer.stop(Session.whereis(c.slug, @dataset), :shutdown)
        got
      end)

      assert {stored(c.slug, "A1"), stored(c.slug, "C1")} == {"old", nil}
    end
  end

  test "a sheet that is not there: the write runs, and nothing is held", _c do
    assert {:error, :nope} = replace("no-such-sheet", :delete, fn -> {:error, :nope} end)
  end

  defp eventually(fun, left \\ 500) do
    cond do
      fun.() -> :ok
      left == 0 -> flunk("it never happened")
      true -> Process.sleep(10) && eventually(fun, left - 1)
    end
  end
end
