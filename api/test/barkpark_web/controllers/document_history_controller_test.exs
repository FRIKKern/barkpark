defmodule BarkparkWeb.DocumentHistoryControllerTest do
  # Sanity's history API, `…/v{apiVersion}/data/history/:dataset/documents/:ids`.
  # `p1` is drafted as "one" (January), published (February), then drafted
  # again as "two" (March); revision times are set by hand.
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @dataset "doc_history_ds"

  setup do
    slug = "doc-history-#{System.unique_integer([:positive])}"
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug, name: "Doc history"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    fields = [
      %{"name" => "slug", "type" => "string"},
      %{"name" => "secret", "type" => "string", "private" => true}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "page", "title" => "Page", "visibility" => "public", "fields" => fields},
        @dataset,
        scope
      )

    page = fn title, slug, secret ->
      %{"_id" => "p1", "title" => title, "content" => %{"slug" => slug, "secret" => secret}}
    end

    {:ok, draft} = Content.create_document("page", page.("one", "a", "S1"), @dataset, scope)
    {:ok, _} = Content.publish_document("p1", "page", @dataset, scope)
    {:ok, _} = Content.upsert_document("page", page.("two", "b", "S2"), @dataset, scope)

    rows = from(r in Revision, where: r.doc_id == "p1" and r.workspace_id == ^ws.id)
    Repo.update_all(rows, set: [inserted_at: ~U[2026-01-01 00:00:00.000000Z]])
    feb = [inserted_at: ~U[2026-02-01 00:00:00.000000Z]]
    {1, _} = rows |> where([r], r.action == "publish") |> Repo.update_all(set: feb)
    mar = [inserted_at: ~U[2026-03-01 00:00:00.000000Z]]
    {1, _} = rows |> where([r], r.title == "two") |> Repo.update_all(set: mar)

    reader = "doc-history-reader-#{System.unique_integer([:positive])}"
    admin = "doc-history-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read"], ws.id)
    {:ok, _} = Auth.create_token(admin, "admin", @dataset, ["admin"], ws.id)

    {:ok, slug: slug, reader: reader, admin: admin, first_rev: draft.rev}
  end

  defp history(ctx, ids, query, token \\ nil) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> (token || ctx.reader))
    |> get("/w/#{ctx.slug}/p/site/v2025-02-19/data/history/#{@dataset}/documents/#{ids}?#{query}")
  end

  defp at(ctx, ids, time, token \\ nil),
    do: ctx |> history(ids, URI.encode_query(%{"time" => time}), token) |> json_response(200)

  test "?revision= answers the document as it was at that revision", ctx do
    assert %{"documents" => [doc]} =
             ctx |> history("drafts.p1", "revision=#{ctx.first_rev}") |> json_response(200)

    assert %{"_id" => "drafts.p1", "_type" => "page", "title" => "one", "slug" => "a"} = doc
    assert doc["_rev"] == ctx.first_rev
    assert doc["_createdAt"] == "2026-01-01T00:00:00.000000Z"
    assert doc["_updatedAt"] == "2026-01-01T00:00:00.000000Z"
    # Shaped as the GROQ API's raw document: no Barkpark-only keys.
    refute Map.has_key?(doc, "_draft") or Map.has_key?(doc, "_publishedId")

    # A rev of another document, or none at all, leaves the id out.
    assert %{"documents" => []} =
             ctx |> history("p2", "revision=#{ctx.first_rev}") |> json_response(200)

    assert %{"documents" => []} = ctx |> history("p1", "revision=nope") |> json_response(200)
  end

  test "?time= answers the newest revision at or before it, else leaves the id out", ctx do
    assert %{"documents" => [%{"_id" => "p1", "title" => "one"}]} =
             at(ctx, "p1", "2026-02-01T00:00:00Z")

    assert %{"documents" => [%{"title" => "one"}]} = at(ctx, "p1", "2026-03-15T00:00:00+02:00")
    assert %{"documents" => []} = at(ctx, "p1", "2026-01-15T00:00:00Z")
  end

  test "a drafts. id reads the draft's revisions, gone while published", ctx do
    assert %{"documents" => [%{"_id" => "drafts.p1", "title" => "one"}]} =
             at(ctx, "drafts.p1", "2026-01-15T00:00:00Z")

    assert %{"documents" => []} = at(ctx, "drafts.p1", "2026-02-15T00:00:00Z")

    assert %{"documents" => [%{"title" => "two", "slug" => "b"}]} =
             at(ctx, "drafts.p1", "2026-03-15T00:00:00Z")
  end

  test "several ids answer in order, an unknown one left out", ctx do
    assert %{"documents" => [%{"_id" => "p1"}, %{"_id" => "drafts.p1", "title" => "two"}]} =
             at(ctx, "p1,nope,drafts.p1", "2026-03-15T00:00:00Z")
  end

  test "a field the caller may not read stays redacted", ctx do
    assert %{"documents" => [doc]} = at(ctx, "drafts.p1", "2026-03-15T00:00:00Z")
    refute Map.has_key?(doc, "secret")

    assert %{"documents" => [%{"secret" => "S2"}]} =
             at(ctx, "drafts.p1", "2026-03-15T00:00:00Z", ctx.admin)
  end

  test "a bad time, or neither or both of revision and time, is a 400", ctx do
    body = ctx |> history("p1", "time=yesterday") |> json_response(400)
    assert %{"code" => "malformed", "details" => %{"fields" => ["time"]}} = body["error"]

    assert ctx |> history("p1", "") |> json_response(400)
    both = "revision=#{ctx.first_rev}&time=2026-03-15T00:00:00Z"
    assert ctx |> history("p1", both) |> json_response(400)
  end
end
