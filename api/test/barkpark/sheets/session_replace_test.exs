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

  test "a new name is refused too, and a second restore", c do
    replace(c.slug, :restore, fn ->
      send(self(), {:name, Session.set_title(c.slug, @dataset, "T", nil)})
      send(self(), {:second, replace(c.slug, :delete, fn -> flunk("both ran") end)})
      write(:restore, c.slug, c.old)
    end)

    assert_received {:name, {:error, {:being_replaced, :restore}}}
    assert_received {:second, {:error, {:being_replaced, :restore}}}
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

  test "waiting edits are not saved while the sheet is held, and publish is told so", c do
    {:ok, _} = edit(c.slug, "B1", "waiting")

    replace(c.slug, :restore, fn ->
      assert {:error, {:being_replaced, :restore}} = Session.flush(c.slug, @dataset, nil)
      send(Session.whereis(c.slug, @dataset), :flush_debounce)
      send(Session.whereis(c.slug, @dataset), :idle_stop)
      assert {:ok, _} = Session.peek(c.slug, @dataset)
      assert stored(c.slug, "B1") == nil
      {:error, :no}
    end)

    assert :ok = Session.flush(c.slug, @dataset, nil)
    assert stored(c.slug, "B1") == "waiting"
  end

  describe "a write nobody can answer for: the stored row decides" do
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

        if @wrote do
          assert_receive {:DOWN, ^gone, _, _, :normal}, 5_000
          assert {stored(c.slug, "A1"), stored(c.slug, "B1")} == {"old", nil}
        else
          # The session reads the DOWN before this call: both come from here on.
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

  defp eventually(fun, left \\ 200) do
    cond do
      fun.() -> :ok
      left == 0 -> flunk("it never happened")
      true -> Process.sleep(10) && eventually(fun, left - 1)
    end
  end
end
