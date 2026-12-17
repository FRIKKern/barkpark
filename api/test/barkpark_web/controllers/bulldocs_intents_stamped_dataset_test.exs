defmodule BarkparkWeb.BulldocsIntentsStampedDatasetTest do
  @moduledoc """
  task-36581225afea4b2a (#26225): an intent carries its dataset from the
  moment it is written, so a dataset-bound token's list and mark read it off
  the row instead of guessing from the paper documents.

  Guessing failed two ways: an intent whose paper was deleted fell back to the
  paper default dataset, and an intent on a slug that exists in two datasets
  was shown to no bound token at all. A stamped row answers both.

  Rows with no stamp (legacy) keep the paper lookup, and a stamp can never
  name a dataset of another project. The migration that clears the old,
  unchecked backfill stamp has its own test
  (`ClearBackfilledPaperEventsDatasetIdTest`).
  """
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Plugins.Bulldocs.{Event, Events}
  alias Barkpark.Repo

  @index_path "/v1/plugins/bulldocs/intents"
  @staging "staging"
  @default "production"

  setup do
    ws = create_workspace!()
    project = create_project!(ws)
    n = System.unique_integer([:positive])
    perms = ["read", "write", "admin"]

    staging = "bis-staging-#{n}"
    default = "bis-default-#{n}"
    unbound = "bis-unbound-#{n}"

    {:ok, _} = Auth.create_token(staging, "bis-s", @staging, perms, ws.id, dataset_bound: true)
    {:ok, _} = Auth.create_token(default, "bis-d", @default, perms, ws.id, dataset_bound: true)
    {:ok, _} = Auth.create_token(unbound, "bis-u", @staging, perms, ws.id)

    %{ws: ws, project: project, n: n, staging: staging, default: default, unbound: unbound}
  end

  defp paper!(ctx, dataset, slug, extra \\ %{}) do
    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(
          Map.merge(
            %{
              "slug" => slug,
              "dataset" => dataset,
              "blocks" => [%{"id" => "p", "type" => "paragraph", "text" => "Body"}],
              "workspace_id" => ctx.ws.id,
              "project_id" => ctx.project.id
            },
            extra
          )
        )
      )

    assert paper.dataset == dataset
    assert is_binary(paper.dataset_id)
    paper
  end

  # An intent stamped the way every writer now stamps one: the paper's own
  # workspace, project and dataset_id. `dataset_id: nil` writes a legacy row.
  defp intent!(ctx, slug, dataset_id) do
    {:ok, intent} =
      Events.create_event(%{
        "event_type" => "action:build",
        "goal_id" => "bis-goal-#{ctx.n}",
        "paper_slug" => slug,
        "payload_html" => "<p>PAYLOAD-#{slug}-#{ctx.n}</p>",
        "workspace_id" => ctx.ws.id,
        "project_id" => ctx.project.id,
        "dataset_id" => dataset_id
      })

    intent
  end

  defp paper_rows(ctx, slug) do
    from(d in Document,
      where:
        d.type == "paper" and d.workspace_id == ^ctx.ws.id and
          d.doc_id in [^slug, ^("drafts." <> slug)]
    )
  end

  defp bearer(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
  end

  defp listed_ids(token) do
    bearer(token)
    |> get(@index_path)
    |> json_response(200)
    |> Map.fetch!("intents")
    |> Enum.map(& &1["id"])
  end

  defp assert_hidden(token, intent) do
    refute intent.id in listed_ids(token)

    body = json_response(bearer(token) |> post("#{@index_path}/#{intent.id}/processed"), 404)
    assert body["error"] == "not_found"
    assert is_nil(Events.get_event(intent.id).processed_at)
  end

  defp assert_drains(token, intent) do
    assert intent.id in listed_ids(token)

    body = json_response(bearer(token) |> post("#{@index_path}/#{intent.id}/processed"), 200)
    assert body["ok"] == true
    refute is_nil(Events.get_event(intent.id).processed_at)
  end

  describe "writers stamp the dataset" do
    test "a paper upsert's event carries the paper's dataset_id", ctx do
      slug = "bis-upsert-#{ctx.n}"

      paper =
        paper!(ctx, @staging, slug, %{
          "event_type" => "action:build",
          "goal_id" => "bis-goal-#{ctx.n}"
        })

      assert [%Event{} = event] = Events.list_for_paper(slug, workspace_id: ctx.ws.id)
      assert event.dataset_id == paper.dataset_id
    end

    test "a decision carries its request's dataset_id, whatever the caller sends", ctx do
      slug = "bis-decide-#{ctx.n}"
      staging = paper!(ctx, @staging, slug)
      default = paper!(ctx, @default, "bis-decide-other-#{ctx.n}")

      {:ok, request} =
        Events.create_event(%{
          "event_type" => "simplify-request",
          "goal_id" => "bis-goal-#{ctx.n}",
          "paper_slug" => slug,
          "branch" => "simplified-1",
          "workspace_id" => ctx.ws.id,
          "project_id" => ctx.project.id,
          "dataset_id" => staging.dataset_id,
          "actor_kind" => "user",
          "actor_id" => "bis-user"
        })

      assert request.dataset_id == staging.dataset_id

      {:ok, decision} =
        Events.record_decision(%{
          "event_type" => "simplify-accept",
          "request_event_id" => request.id,
          "paper_slug" => slug,
          "workspace_id" => ctx.ws.id,
          "project_id" => ctx.project.id,
          "dataset_id" => default.dataset_id,
          "actor_kind" => "user",
          "actor_id" => "bis-user"
        })

      assert decision.dataset_id == staging.dataset_id
    end

    test "a stamp naming another project's dataset is refused", ctx do
      other_project = create_project!(ctx.ws)

      {:ok, foreign} =
        Barkpark.Tenancy.create_dataset(other_project, %{slug: @staging, name: @staging})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Events.create_event(%{
                 "event_type" => "action:build",
                 "paper_slug" => "bis-foreign-#{ctx.n}",
                 "workspace_id" => ctx.ws.id,
                 "project_id" => ctx.project.id,
                 "dataset_id" => foreign.id
               })

      assert {"does not exist", _} = changeset.errors[:dataset_id]
    end
  end

  describe "a bound token reads the stamp" do
    test "deleted paper: the intent stays in its own dataset", ctx do
      slug = "bis-gone-#{ctx.n}"
      paper = paper!(ctx, @staging, slug)
      intent = intent!(ctx, slug, paper.dataset_id)

      {deleted, _} = Repo.delete_all(paper_rows(ctx, slug))
      assert deleted >= 1

      assert_hidden(ctx.default, intent)
      assert_drains(ctx.staging, intent)
    end

    test "twin slug: each intent drains only with its own dataset's token", ctx do
      slug = "bis-twin-#{ctx.n}"
      on_staging = paper!(ctx, @staging, slug)
      on_default = paper!(ctx, @default, slug)

      staging_intent = intent!(ctx, slug, on_staging.dataset_id)
      default_intent = intent!(ctx, slug, on_default.dataset_id)

      assert_hidden(ctx.default, staging_intent)
      assert_hidden(ctx.staging, default_intent)
      assert_drains(ctx.staging, staging_intent)
      assert_drains(ctx.default, default_intent)
    end

    test "control: the unbound token still drains stamped intents of both", ctx do
      slug = "bis-twin-#{ctx.n}"
      on_staging = paper!(ctx, @staging, slug)
      on_default = paper!(ctx, @default, slug)

      assert_drains(ctx.unbound, intent!(ctx, slug, on_staging.dataset_id))
      assert_drains(ctx.unbound, intent!(ctx, slug, on_default.dataset_id))
    end
  end

  describe "legacy rows with no stamp keep the paper lookup" do
    test "a twin slug with no stamp is hidden from both bound tokens", ctx do
      slug = "bis-legacy-twin-#{ctx.n}"
      paper!(ctx, @staging, slug)
      paper!(ctx, @default, slug)
      intent = intent!(ctx, slug, nil)

      assert is_nil(intent.dataset_id)
      assert_hidden(ctx.staging, intent)
      assert_hidden(ctx.default, intent)
      assert_drains(ctx.unbound, intent)
    end

    test "a single paper with no stamp still places the intent", ctx do
      slug = "bis-legacy-#{ctx.n}"
      paper!(ctx, @staging, slug)
      intent = intent!(ctx, slug, nil)

      assert_hidden(ctx.default, intent)
      assert_drains(ctx.staging, intent)
    end
  end
end
