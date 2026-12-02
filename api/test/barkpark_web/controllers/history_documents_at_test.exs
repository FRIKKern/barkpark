defmodule BarkparkWeb.HistoryDocumentsAtTest do
  @moduledoc """
  Sanity's history API, `GET …/v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=` or `?time=`: `{"documents": [...]}`, each document as it
  stood then, shaped as GROQ renders a raw document, with the revision read's
  scope and field redaction.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @ds "hda_ds"

  # One author, three revisions on fixed days: the first draft (Jan 1), its
  # publish (Jan 2), and a new draft over the published copy (Jan 3).
  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hda", name: "hda"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "author",
          "title" => "Author",
          "fields" => [
            %{"name" => "name", "type" => "string"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        @ds,
        scope
      )

    {:ok, _} =
      Content.create_document(
        "author",
        %{"_id" => "alan", "name" => "v1", "secret" => "s"},
        @ds,
        scope
      )

    {:ok, _} = Content.publish_document("alan", "author", @ds, scope)

    {:ok, _} =
      Content.upsert_document(
        "author",
        %{"_id" => "alan", "name" => "v2", "secret" => "s"},
        @ds,
        scope
      )

    rows =
      Repo.all(
        from r in Revision,
          where: r.doc_id == "alan" and r.workspace_id == ^ws.id,
          order_by: [asc: r.inserted_at, asc: r.id]
      )

    first = Enum.find(rows, &(&1.status == "draft"))
    publish = Enum.find(rows, &(&1.action == "publish"))
    second = rows |> Enum.filter(&(&1.status == "draft")) |> List.last()
    refute first.id == second.id

    for {rev, at} <- [
          {first, ~U[2026-01-01 00:00:00.000000Z]},
          {publish, ~U[2026-01-02 00:00:00.000000Z]},
          {second, ~U[2026-01-03 00:00:00.000000Z]}
        ] do
      Repo.update_all(from(r in Revision, where: r.id == ^rev.id), set: [inserted_at: at])
    end

    token = "hda-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "hda", @ds, ["read"], ws.id)

    {:ok, token: token, first: first, publish: publish, second: second}
  end

  defp history(ctx, ids, params) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> get("/w/hda/p/site/v2025-02-19/data/history/#{@ds}/documents/#{ids}", params)
  end

  defp by_id(conn),
    do: conn |> json_response(200) |> Map.fetch!("documents") |> Map.new(&{&1["_id"], &1})

  test "?revision= answers the draft as that revision left it", ctx do
    doc =
      ctx
      |> history("drafts.alan", %{"revision" => ctx.first.rev})
      |> by_id()
      |> Map.fetch!("drafts.alan")

    assert doc["name"] == "v1"
    assert doc["_type"] == "author"
    assert doc["_rev"] == ctx.first.rev
    assert doc["_createdAt"] == "2026-01-01T00:00:00.000000Z"
    assert doc["_updatedAt"] == "2026-01-01T00:00:00.000000Z"
    refute Map.has_key?(doc, "_draft")
    refute Map.has_key?(doc, "_publishedId")
  end

  test "?revision= of a published revision reads under the published id only", ctx do
    docs = ctx |> history("alan,drafts.alan", %{"revision" => ctx.publish.rev}) |> by_id()

    assert Map.keys(docs) == ["alan"]
    assert docs["alan"]["name"] == "v1"
  end

  test "?time= answers the newest revision at or before it, and leaves out an id with none",
       ctx do
    jan1 = ctx |> history("alan,drafts.alan", %{"time" => "2026-01-01T12:00:00Z"}) |> by_id()
    assert Map.keys(jan1) == ["drafts.alan"]
    assert jan1["drafts.alan"]["name"] == "v1"

    # The publish ended the first draft, so only the published copy stood.
    jan2 = ctx |> history("alan,drafts.alan", %{"time" => "2026-01-02T12:00:00Z"}) |> by_id()
    assert Map.keys(jan2) == ["alan"]
    assert jan2["alan"]["name"] == "v1"

    jan3 = ctx |> history("alan,drafts.alan", %{"time" => "2026-01-03T12:00:00Z"}) |> by_id()
    assert jan3["alan"]["name"] == "v1"
    assert jan3["drafts.alan"]["name"] == "v2"
    assert jan3["drafts.alan"]["_rev"] == ctx.second.rev

    before =
      ctx
      |> history("alan,drafts.alan", %{"time" => "2025-12-31T00:00:00Z"})
      |> json_response(200)

    assert before == %{"documents" => []}
  end

  test "a field the caller may not read stays redacted", ctx do
    assert ctx.second.content["secret"] == "s"

    docs = ctx |> history("alan,drafts.alan", %{"time" => "2026-01-03T12:00:00Z"}) |> by_id()

    assert map_size(docs) == 2
    for {_id, doc} <- docs, do: refute(Map.has_key?(doc, "secret"))
  end

  test "a bad time, both parameters, or neither is a 400", ctx do
    for params <- [
          %{"time" => "yesterday"},
          %{"time" => "2026-01-02"},
          %{"time" => "2026-01-02T00:00:00Z", "revision" => ctx.first.rev},
          %{}
        ] do
      assert %{"error" => %{"code" => "malformed"}} =
               ctx |> history("alan", params) |> json_response(400)
    end
  end
end
