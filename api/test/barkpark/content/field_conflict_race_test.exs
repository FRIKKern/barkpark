defmodule Barkpark.Content.FieldConflictRaceTest do
  @moduledoc """
  task-826d977bfd0a6ad8 — two editors patch one document from the same rev, at
  the same time, on real PostgreSQL connections (decision record 0022).

  Both patches carry `ifRevisionID` and `"fence": "fields"`. On the same field,
  exactly one lands and the other is refused with `{:field_conflict, …}`
  naming the field; the stored value is the winner's, never the loser's and
  never a mix. On different fields both land and both edits survive.

  Before the fix the loser of a real race passed the field check on the rev
  both had read, then lost at the writer's `WHERE rev = expected`: a bare
  `{:rev_mismatch, …}` naming no field, for a different-field edit too. The
  sandbox cannot show this (it serialises every process onto one connection),
  so the case is `Barkpark.ConcurrencyCase`: own connections, committed rows,
  a per-test dataset purged and re-checked on exit.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.Document

  @type_name "conflict_race_post"
  @rounds 20

  setup %{dataset: dataset} do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Conflict race post",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "excerpt", "type" => "string"}
          ]
        },
        dataset,
        scope
      )

    id = "race-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.apply_mutations(
        [
          %{
            "createOrReplace" => %{
              "_id" => "drafts." <> id,
              "_type" => @type_name,
              "title" => "Base title",
              "excerpt" => "Base excerpt"
            }
          }
        ],
        dataset,
        scope
      )

    {:ok, scope: scope, id: id}
  end

  defp current(id, dataset, scope) do
    {:ok, %Document{} = doc} = Content.get_document("drafts." <> id, @type_name, dataset, scope)
    doc
  end

  defp fenced_patch(id, set, base_rev) do
    [
      %{
        "patch" => %{
          "id" => id,
          "type" => @type_name,
          "set" => set,
          "ifRevisionID" => base_rev,
          "fence" => "fields"
        }
      }
    ]
  end

  defp race(id, sets, base_rev, dataset, scope) do
    runs =
      run_concurrently(length(sets), fn index ->
        Content.apply_mutations(fenced_patch(id, Enum.at(sets, index), base_rev), dataset, scope)
      end)

    # The harness must have raced, or nothing below measured anything.
    report = overlap_report(runs)
    assert report.distinct_backends == length(sets), inspect(report)
    assert report.overlapping_pairs == report.total_pairs, inspect(report)

    Enum.map(runs, & &1.result)
  end

  test "#{@rounds} rounds on one field: one lands, the other is a field_conflict naming it",
       %{dataset: dataset, scope: scope, id: id} do
    for round <- 1..@rounds do
      base = current(id, dataset, scope)
      values = ["a-#{round}", "b-#{round}"]
      results = race(id, Enum.map(values, &%{"title" => &1}), base.rev, dataset, scope)

      {won, lost} = Enum.split_with(Enum.with_index(results), &match?({{:ok, _}, _}, &1))

      {winner, details} =
        case {won, lost} do
          {[{{:ok, _}, winner}], [{{:error, {:field_conflict, details}}, _loser}]} ->
            {winner, details}

          _ ->
            flunk("round #{round}: #{inspect(results)}")
        end

      stored = current(id, dataset, scope)
      assert details.fields == ["title"]
      assert details.expected == base.rev
      assert details.actual == stored.rev
      assert details.id == "drafts." <> id
      assert details.index == 0

      # The winner's value, whole: not the loser's, not the base, not a mix.
      assert stored.title == Enum.at(values, winner)
      assert stored.content["excerpt"] == "Base excerpt"
    end
  end

  test "#{@rounds} rounds on different fields: both land and both edits survive",
       %{dataset: dataset, scope: scope, id: id} do
    for round <- 1..@rounds do
      base = current(id, dataset, scope)
      title = "t-#{round}"
      excerpt = "e-#{round}"

      results =
        race(id, [%{"title" => title}, %{"excerpt" => excerpt}], base.rev, dataset, scope)

      assert match?([{:ok, _}, {:ok, _}], results), "round #{round}: #{inspect(results)}"

      stored = current(id, dataset, scope)
      assert stored.title == title
      assert stored.content["excerpt"] == excerpt
      refute stored.rev == base.rev
    end
  end

  # A writer that does not take the mutate door's per-document advisory lock
  # (`CreateDestination.lock_batch_destinations!/3`): a core
  # `Content.upsert_document/4`, as an in-process editor calls it. It writes
  # `title` and parks inside its transaction, before COMMIT, holding the row.
  defp park_unlocked_title_write(id, title, dataset, scope) do
    parent = self()
    base = current(id, dataset, scope)

    task =
      Task.async(fn ->
        Repo.transaction(fn ->
          {:ok, doc} =
            Content.upsert_document(
              @type_name,
              %{
                "doc_id" => "drafts." <> id,
                "title" => title,
                "status" => base.status,
                "content" => base.content
              },
              dataset,
              scope
            )

          send(parent, {:wrote, self()})

          receive do
            :commit -> doc
          after
            15_000 -> Repo.rollback(:never_released)
          end
        end)
      end)

    assert_receive {:wrote, pid}, 10_000
    assert pid == task.pid
    task
  end

  # B patches from the rev both read while A's write is uncommitted. B must
  # wait on A's row before it compares fields, so it compares against A's
  # committed write. Without that wait it passed the field check on the old
  # rev and lost at the writer's `WHERE rev = expected`: a bare rev_mismatch,
  # on a different field too.
  defp race_uncommitted_title_write(id, set, dataset, scope) do
    base = current(id, dataset, scope)
    a = park_unlocked_title_write(id, "A's title", dataset, scope)

    {b, backend} =
      Barkpark.LockWaiter.start(fn ->
        Content.apply_mutations(fenced_patch(id, set, base.rev), dataset, scope)
      end)

    Barkpark.LockWaiter.await_lock!(backend)
    send(a.pid, :commit)

    assert {:ok, %Document{}} = Task.await(a, 15_000)
    {base, Task.await(b, 15_000), current(id, dataset, scope)}
  end

  test "a fenced patch of the field another writer holds uncommitted waits, then is a field_conflict",
       %{dataset: dataset, scope: scope, id: id} do
    {base, result, stored} =
      race_uncommitted_title_write(id, %{"title" => "B's title"}, dataset, scope)

    assert {:error, {:field_conflict, details}} = result
    assert details.fields == ["title"]
    assert details.expected == base.rev
    assert details.actual == stored.rev
    assert stored.title == "A's title"
  end

  test "a fenced patch of another field than an uncommitted writer holds waits, then lands on top",
       %{dataset: dataset, scope: scope, id: id} do
    {base, result, stored} =
      race_uncommitted_title_write(id, %{"excerpt" => "B's excerpt"}, dataset, scope)

    assert {:ok, _} = result
    assert stored.title == "A's title"
    assert stored.content["excerpt"] == "B's excerpt"
    refute stored.rev == base.rev
  end
end
