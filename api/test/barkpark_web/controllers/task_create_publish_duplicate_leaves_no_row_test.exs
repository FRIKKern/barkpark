defmodule BarkparkWeb.TaskCreatePublishDuplicateLeavesNoRowTest do
  @moduledoc """
  A `duplicate_of` REFUSAL FROM `bp task create --publish` LEAVES NO ROW UNDER
  ANY doc_id (task-f4bce37848f42477).

  The CLI and MCP supply a fresh task id and the complete document in one
  create + publish batch. Count all task rows to catch residue under any id.
  """
  use BarkparkWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.LabelFixtures
  alias Barkpark.Repo

  @dataset "test"

  # DedupWall scores Jaccard over title + tag NAME tokens and needs >= 3 shared
  # tokens; the near-duplicate differs from the incumbent by one trailing word.
  @incumbent_title "Reconcile the orphaned openModal scenario gaps in the console drive harness"
  @near_dup_title "Reconcile the orphaned openModal scenario gaps in the console drive harness again"

  setup %{conn: conn} do
    # This test's own token: a shared one queues the async files (gh-36553).
    token = "create-publish-duplicate-#{System.unique_integer([:positive])}"

    Barkpark.Auth.create_token(
      token,
      "dev",
      @dataset,
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    register_task_schemas!()
    LabelFixtures.register_tags!(@dataset)
    {:ok, conn: put_req_header(conn, "authorization", "Bearer " <> token)}
  end

  test "a near-duplicate refused as duplicate_of leaves the task row count unchanged",
       %{conn: conn} do
    incumbent = bp_create_publish!(conn, @incumbent_title)
    before = task_rows()

    publish = bp_create_publish(conn, @near_dup_title)
    assert publish.status == 409
    body = Jason.decode!(publish.resp_body)
    assert body["error"]["code"] == "duplicate_of"
    assert body["error"]["details"]["duplicate_of"] == incumbent

    # THE GHOST CHECK: no new row under ANY doc_id, draft or published.
    after_refusal = task_rows()

    assert after_refusal == before,
           "the refused publish left rows behind: #{inspect(after_refusal -- before)}"

    refute Enum.any?(after_refusal, fn {_id, title, _status} -> title == @near_dup_title end)
  end

  test "positive control: a non-duplicate through the same path creates exactly one row",
       %{conn: conn} do
    _incumbent = bp_create_publish!(conn, @incumbent_title)
    before = task_rows()

    title = "Rotate the Postfix DKIM relay sidecar keys before the quarterly audit window"
    published = bp_create_publish!(conn, title)

    after_publish = task_rows()
    new_rows = after_publish -- before

    assert [{^published, ^title, "published"}] = new_rows
    assert length(after_publish) == length(before) + 1
  end

  # ── the bp call sequence ────────────────────────────────────────────────────

  defp bp_create_publish!(conn, title) do
    response = bp_create_publish(conn, title)

    assert %{
             "results" => [
               %{"id" => draft},
               %{
                 "id" => id,
                 "operation" => "publish",
                 "document" => %{"_draft" => false, "_id" => id}
               }
             ]
           } =
             json_response(response, 200)

    assert draft == "drafts." <> id
    id
  end

  defp bp_create_publish(conn, title) do
    id = "task-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    create = put_in(create_op(title), ["create", "_id"], id)
    publish = %{"publish" => %{"id" => id, "type" => "task"}}

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("idempotency-key", Ecto.UUID.generate())
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => [create, publish]}))
  end

  defp create_op(title) do
    labels = LabelFixtures.weighted_labels()

    %{
      "create" => %{
        "_type" => "task",
        "title" => title,
        "description" => labels["description"],
        "tags" => labels["tags"],
        "kind" => "task",
        "lifecycle_status" => "open",
        "priority" => 2,
        "brief" => Barkpark.TaskBriefFixtures.brief(),
        "acceptance_criteria" => [%{"criterion" => "the fixture is closeable", "met" => false}]
      }
    }
  end

  # Every type:task row in the dataset, drafts and published alike, sorted.
  defp task_rows do
    Repo.all(
      from(d in Document,
        where: d.type == "task" and d.dataset == ^@dataset,
        select: {d.doc_id, d.title, d.status},
        order_by: d.doc_id
      )
    )
  end

  defp register_task_schemas! do
    for schema_def <- Barkpark.Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset)
    end

    :ok
  end
end
