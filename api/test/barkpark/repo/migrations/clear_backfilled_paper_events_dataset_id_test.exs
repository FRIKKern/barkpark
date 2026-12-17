defmodule Barkpark.Repo.Migrations.ClearBackfilledPaperEventsDatasetIdTest do
  @moduledoc """
  task-36581225afea4b2a (#26225): the 2026-05 backfill stamped every
  `paper_events.dataset_id` with `production`, unchecked. Now that a bound
  token trusts the stamp, those values are cleared so the old rows fall back
  to the paper lookup instead of being placed in a dataset nobody checked.

  `async: false`: `apply_up/1` updates every row of the table.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Plugins.Bulldocs.{Event, EventDataset, Events}
  alias Barkpark.Repo

  @migration_file Path.expand(
                    "../../../../priv/repo/migrations/20261217132910_clear_backfilled_paper_events_dataset_id.exs",
                    __DIR__
                  )

  setup_all do
    Code.require_file(@migration_file)
    :ok
  end

  alias Barkpark.Repo.Migrations.ClearBackfilledPaperEventsDatasetId

  test "a backfilled stamp is cleared, so the row falls back to its paper" do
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

    slug = "cbp-#{n}"
    paper.("staging", slug)
    production = paper.("production", "cbp-other-#{n}")

    {:ok, intent} =
      Events.create_event(%{
        "event_type" => "action:build",
        "paper_slug" => slug,
        "workspace_id" => ws.id,
        "project_id" => project.id
      })

    # What the backfill did to every row: `production`, whatever the paper.
    {1, _} =
      Repo.update_all(from(e in Event, where: e.id == ^intent.id),
        set: [dataset_id: production.dataset_id]
      )

    assert [] = EventDataset.within([Events.get_event(intent.id)], "staging")

    ClearBackfilledPaperEventsDatasetId.apply_up(Repo)

    cleared = Events.get_event(intent.id)
    assert is_nil(cleared.dataset_id)
    assert [%Event{}] = EventDataset.within([cleared], "staging")
    assert [] = EventDataset.within([cleared], "production")
  end
end
