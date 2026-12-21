defmodule Barkpark.Content.ChangesFeedGapFreeTest do
  @moduledoc """
  The changed-since feed (`EventLog.changes_page/4`, barkpark#36447) misses no
  event and repeats none when writes commit out of id order while a client
  pages.

  The sandbox runs a whole test in one transaction, so it cannot show two
  writers committing in turn. These tests write on real connections
  (`Barkpark.Unboxed`) into a dataset of their own on the shared layer
  (`workspace_id IS NULL`, no tenancy rows), and delete what they wrote.

  The race: writer A inserts an event and holds its transaction open; writer
  B inserts a later event and commits. B's id is higher and B is visible,
  while A's lower id is not. A feed paged by `id > cursor` hands out B's id
  and never shows A. The feed must hold B back until A settles, then return
  A, then B, once each.

  Postgres's snapshot `xmin` is cluster-wide: an unrelated open transaction
  (another suite on the same server) can hold the feed back for a moment.
  That is latency, not loss, so the "after A commits" reads poll for a few
  seconds before they assert.
  """
  use Barkpark.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.{EventLog, MutationEvent}
  alias Barkpark.Unboxed

  @settle_ms 30_000

  setup do
    dataset = "gapfree_#{System.unique_integer([:positive])}"
    on_exit(fn -> Unboxed.run(fn -> delete_dataset(dataset) end) end)
    %{dataset: dataset}
  end

  test "an event that commits after a later id is held back, then listed once, in order",
       %{dataset: ds} do
    parent = self()

    writer_a =
      Task.async(fn ->
        Unboxed.run(fn ->
          Repo.transaction(fn ->
            a = insert_event!(ds, "a")
            send(parent, {:a_inserted, a})

            receive do
              :commit -> a
            after
              @settle_ms -> Repo.rollback(:timeout)
            end
          end)
        end)
      end)

    assert_receive {:a_inserted, a}, 10_000

    Unboxed.run(fn ->
      b = insert_event!(ds, "b")

      # The race is real: B has the higher id and is visible; A is not.
      assert a.id < b.id
      assert visible_ids(ds) == [b.id]

      # The feed hands out neither, and its cursor does not move past A.
      page = EventLog.changes_page(ds, {0, 0}, :shared_only, limit: 10)
      assert page.events == []
      assert page.cursor == {0, 0}
      assert page.has_more == false

      send(writer_a.pid, :commit)
      assert {:ok, %MutationEvent{id: a_id}} = Task.await(writer_a, @settle_ms)
      assert a_id == a.id

      # Resuming from that cursor: A, then B, once each.
      page = poll_until(ds, page.cursor, 10, &(length(&1.events) == 2))
      assert event_ids(page) == [a.id, b.id]
      assert page.has_more == false

      # Nothing after the cursor it returned.
      assert EventLog.changes_page(ds, page.cursor, :shared_only, limit: 10).events == []
    end)
  end

  test "paging one event at a time across a late commit lists every event exactly once",
       %{dataset: ds} do
    parent = self()

    Unboxed.run(fn -> for n <- 1..3, do: insert_event!(ds, "early-#{n}") end)

    # Page 1 before the race starts.
    page1 = Unboxed.run(fn -> poll_until(ds, {0, 0}, 1, &(length(&1.events) == 1)) end)
    seen = event_doc_ids(page1)

    writer_a =
      Task.async(fn ->
        Unboxed.run(fn ->
          Repo.transaction(fn ->
            insert_event!(ds, "late")
            send(parent, :late_inserted)

            receive do
              :commit -> :ok
            after
              @settle_ms -> Repo.rollback(:timeout)
            end
          end)
        end)
      end)

    assert_receive :late_inserted, 10_000

    # Meanwhile a later write commits, and the client keeps paging.
    Unboxed.run(fn -> insert_event!(ds, "after") end)

    {seen, cursor} =
      Unboxed.run(fn -> drain(ds, page1.cursor, seen, ["early-2", "early-3"]) end)

    # "after" is held back behind the open "late".
    assert seen == ["early-1", "early-2", "early-3"]

    send(writer_a.pid, :commit)
    assert {:ok, :ok} = Task.await(writer_a, @settle_ms)

    {seen, _cursor} = Unboxed.run(fn -> drain(ds, cursor, seen, ["late", "after"]) end)

    assert seen == ["early-1", "early-2", "early-3", "late", "after"]
  end

  # Page with `limit: 1` from `cursor` until `expected` has arrived (or the
  # settle window runs out), returning everything seen and the last cursor.
  defp drain(ds, cursor, seen, expected, deadline \\ nil) do
    deadline = deadline || System.monotonic_time(:millisecond) + @settle_ms
    page = EventLog.changes_page(ds, cursor, :shared_only, limit: 1)
    seen = seen ++ event_doc_ids(page)

    cond do
      Enum.all?(expected, &(&1 in seen)) and not page.has_more ->
        {seen, page.cursor}

      page.events == [] and not page.has_more and
          System.monotonic_time(:millisecond) > deadline ->
        flunk("feed stalled at #{inspect(page.cursor)}; seen #{inspect(seen)}")

      page.events == [] and not page.has_more ->
        Process.sleep(50)
        drain(ds, page.cursor, seen, expected, deadline)

      true ->
        drain(ds, page.cursor, seen, expected, deadline)
    end
  end

  defp poll_until(ds, cursor, limit, done?, deadline \\ nil) do
    deadline = deadline || System.monotonic_time(:millisecond) + @settle_ms
    page = EventLog.changes_page(ds, cursor, :shared_only, limit: limit)

    cond do
      done?.(page) ->
        page

      System.monotonic_time(:millisecond) > deadline ->
        flunk("feed never settled; last page #{inspect(page)}")

      true ->
        Process.sleep(50)
        poll_until(ds, cursor, limit, done?, deadline)
    end
  end

  defp insert_event!(ds, doc_id) do
    Repo.insert!(%MutationEvent{
      dataset: ds,
      type: "post",
      doc_id: doc_id,
      mutation: "create",
      rev: "rev-#{doc_id}",
      document: %{"_id" => doc_id},
      inserted_at: DateTime.utc_now()
    })
  end

  defp visible_ids(ds),
    do: Repo.all(from(e in MutationEvent, where: e.dataset == ^ds, order_by: e.id, select: e.id))

  defp delete_dataset(ds), do: Repo.delete_all(from(e in MutationEvent, where: e.dataset == ^ds))

  defp event_ids(page), do: Enum.map(page.events, fn {e, _pos} -> e.id end)
  defp event_doc_ids(page), do: Enum.map(page.events, fn {e, _pos} -> e.doc_id end)
end
