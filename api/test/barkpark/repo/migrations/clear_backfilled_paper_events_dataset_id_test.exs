defmodule Barkpark.Repo.Migrations.ClearBackfilledPaperEventsDatasetIdTest do
  @moduledoc """
  task-36581225afea4b2a (#26225): the 2026-05 backfill stamped every
  `paper_events.dataset_id` with `production`, unchecked. Now that a bound
  token trusts the stamp, a legacy stamp its paper does not confirm is cleared
  so the row falls back to the paper lookup. A legacy stamp the paper confirms,
  and every stamp written by this release, is kept, through a rollback and a
  re-run too.

  `async: false`: `apply_up/1` and `apply_down/1` scan the whole table.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Plugins.Bulldocs.{Event, EventDataset, Events}
  alias Barkpark.Repo

  @migration_file Path.expand(
                    "../../../../priv/repo/migrations/20261217132910_clear_backfilled_paper_events_dataset_id.exs",
                    __DIR__
                  )

  # Before the migration's version: only a migration could have stamped a row
  # this old.
  @legacy_at ~U[2026-05-28 12:00:00.000000Z]

  setup_all do
    Code.require_file(@migration_file)
    :ok
  end

  alias Barkpark.Repo.Migrations.ClearBackfilledPaperEventsDatasetId, as: Migration

  setup do
    ws = create_workspace!()
    project = create_project!(ws)
    n = System.unique_integer([:positive])

    paper = fn dataset, slug ->
      {:ok, paper} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            "slug" => slug,
            "dataset" => dataset,
            "blocks" => [%{"id" => "p", "type" => "paragraph", "text" => "Body"}],
            "workspace_id" => ws.id,
            "project_id" => project.id
          })
        )

      paper
    end

    intent = fn slug, attrs ->
      {:ok, intent} =
        Events.create_event(
          Map.merge(
            %{
              "event_type" => "action:build",
              "paper_slug" => slug,
              "workspace_id" => ws.id,
              "project_id" => project.id
            },
            attrs
          )
        )

      intent
    end

    %{n: n, paper: paper, intent: intent}
  end

  # What a 2026-05 migration did to an old row: a stamp no writer checked.
  defp legacy!(event, dataset_id) do
    {1, _} =
      Repo.update_all(from(e in Event, where: e.id == ^event.id),
        set: [dataset_id: dataset_id, inserted_at: @legacy_at]
      )

    Events.get_event(event.id)
  end

  defp stamp(event), do: Events.get_event(event.id).dataset_id

  test "a backfilled production on a staging paper is cleared, so the row falls back to its paper",
       %{n: n, paper: paper, intent: intent} do
    slug = "cbp-#{n}"
    paper.("staging", slug)
    production = paper.("production", "cbp-other-#{n}")

    row = legacy!(intent.(slug, %{}), production.dataset_id)
    assert [] = EventDataset.within([row], "staging")

    Migration.apply_up(Repo)

    cleared = Events.get_event(row.id)
    assert is_nil(cleared.dataset_id)
    assert [%Event{}] = EventDataset.within([cleared], "staging")
    assert [] = EventDataset.within([cleared], "production")
  end

  test "a legacy binding its paper confirms is kept, a non-production one included",
       %{n: n, paper: paper, intent: intent} do
    staging = paper.("staging", "cbp-stg-#{n}")
    production = paper.("production", "cbp-prd-#{n}")

    on_staging = legacy!(intent.("cbp-stg-#{n}", %{}), staging.dataset_id)
    on_production = legacy!(intent.("cbp-prd-#{n}", %{}), production.dataset_id)

    Migration.apply_up(Repo)

    assert stamp(on_staging) == staging.dataset_id
    assert stamp(on_production) == production.dataset_id
  end

  test "a legacy stamp on a deleted paper, a twin slug or a goal-only row is cleared",
       %{n: n, paper: paper, intent: intent} do
    production = paper.("production", "cbp-del-#{n}")
    paper.("staging", "cbp-twin-#{n}")
    twin = paper.("production", "cbp-twin-#{n}")

    deleted = legacy!(intent.("cbp-del-#{n}", %{}), production.dataset_id)
    Repo.delete_all(from(d in Document, where: d.doc_id == ^"cbp-del-#{n}"))

    on_twin = legacy!(intent.("cbp-twin-#{n}", %{}), twin.dataset_id)

    {:ok, goal_only} =
      Events.create_event(%{
        "event_type" => "plan-written",
        "goal_id" => "cbp-goal-#{n}",
        "workspace_id" => production.workspace_id,
        "project_id" => production.project_id
      })

    goal_only = legacy!(goal_only, production.dataset_id)

    Migration.apply_up(Repo)

    assert is_nil(stamp(deleted))
    assert is_nil(stamp(on_twin))
    assert is_nil(stamp(goal_only))
  end

  test "rollback restores the cleared values; re-running clears them again and keeps every new stamp",
       %{n: n, paper: paper, intent: intent} do
    slug = "cbp-rb-#{n}"
    staging = paper.("staging", slug)
    production = paper.("production", "cbp-rb-other-#{n}")
    gone = paper.("staging", "cbp-rb-gone-#{n}")

    blind = legacy!(intent.(slug, %{}), production.dataset_id)
    kept = legacy!(intent.(slug, %{}), staging.dataset_id)

    # Written by this release: a stamped intent whose staging paper is then
    # deleted. Its stamp is the only thing keeping it from production tokens.
    fresh = intent.("cbp-rb-gone-#{n}", %{"dataset_id" => gone.dataset_id})
    Repo.delete_all(from(d in Document, where: d.doc_id == ^"cbp-rb-gone-#{n}"))

    Migration.apply_up(Repo)
    assert is_nil(stamp(blind))
    assert stamp(kept) == staging.dataset_id
    assert stamp(fresh) == gone.dataset_id

    # A second up before any rollback keeps the first run's backup.
    Migration.apply_up(Repo)

    Migration.apply_down(Repo)
    assert stamp(blind) == production.dataset_id
    assert stamp(kept) == staging.dataset_id
    assert stamp(fresh) == gone.dataset_id

    %{rows: [[backup?]]} =
      Repo.query!("SELECT to_regclass('public.paper_events_dataset_clear_backup') IS NOT NULL")

    refute backup?

    Migration.apply_up(Repo)
    assert is_nil(stamp(blind))
    assert stamp(kept) == staging.dataset_id
    assert stamp(fresh) == gone.dataset_id

    fresh = Events.get_event(fresh.id)
    assert [%Event{}] = EventDataset.within([fresh], "staging")
    assert [] = EventDataset.within([fresh], "production")

    # Down with no backup (already rolled back) is a no-op.
    Migration.apply_down(Repo)
    Migration.apply_down(Repo)
    assert stamp(fresh) == gone.dataset_id
  end

  test "a repeated up keeps a legacy binding corrected since the first up",
       %{n: n, paper: paper, intent: intent} do
    slug = "cbp-fix-#{n}"
    staging = paper.("staging", slug)
    production = paper.("production", "cbp-fix-other-#{n}")

    row = legacy!(intent.(slug, %{}), production.dataset_id)

    Migration.apply_up(Repo)
    assert is_nil(stamp(row))

    # Corrected to the paper's real dataset; the row stays legacy and backed up.
    {1, _} =
      Repo.update_all(from(e in Event, where: e.id == ^row.id),
        set: [dataset_id: staging.dataset_id]
      )

    Migration.apply_up(Repo)
    assert stamp(row) == staging.dataset_id

    Migration.apply_down(Repo)
    assert stamp(row) == staging.dataset_id
  end
end
