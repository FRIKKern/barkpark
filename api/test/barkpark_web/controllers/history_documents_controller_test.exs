defmodule BarkparkWeb.HistoryDocumentsControllerTest do
  @moduledoc """
  Sanity's history API, `GET /v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=` or `?time=`: `{documents: [...]}`, each document as it was.

  The history rows are inserted with fixed times, so `?time=` answers are exact.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @dataset "history_docs_ds"
  @t1 ~U[2026-01-01 00:00:00.000000Z]
  @t2 ~U[2026-02-01 00:00:00.000000Z]
  @t3 ~U[2026-03-01 00:00:00.000000Z]

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hist-docs-#{suffix}", name: "History docs"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "hist-docs-p-#{suffix}", name: "P"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    admin = "hist-docs-admin-#{suffix}"
    reader = "hist-docs-reader-#{suffix}"
    {:ok, _} = Auth.create_token(admin, "admin", @dataset, ["read", "write", "admin"], ws.id)
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read", "write"], ws.id)

    schema = %{
      "name" => "post",
      "title" => "Post",
      "visibility" => "public",
      "fields" => [
        %{"name" => "body", "type" => "string"},
        %{"name" => "secret", "type" => "string", "private" => true}
      ]
    }

    {:ok, _} = Content.upsert_schema(schema, @dataset, scope)

    {:ok, _} =
      Content.create_document("post", %{"_id" => "live", "title" => "Live"}, @dataset, scope)

    rows = [
      row(scope, "a", "a-d1", "draft", "create", @t1, "A draft 1"),
      row(scope, "a", "a-d2", "draft", "update", @t2, "A draft 2"),
      row(scope, "a", "a-p1", "published", "publish", @t3, "A published"),
      row(scope, "b", "b-p1", "published", "publish", @t2, "B")
    ]

    {4, _} = Repo.insert_all(Revision, rows)

    {:ok, ws: ws, proj: proj, admin: admin, reader: reader}
  end

  defp row(scope, doc_id, rev, status, action, at, title) do
    %{
      id: Ecto.UUID.generate(),
      doc_id: doc_id,
      type: "post",
      dataset: @dataset,
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id],
      title: title,
      status: status,
      action: action,
      rev: rev,
      content: %{"body" => "#{title} body", "secret" => "#{title} secret"},
      inserted_at: at
    }
  end

  defp history(ctx, token, ids, query) do
    path =
      "/w/#{ctx.ws.slug}/p/#{ctx.proj.slug}/v2025-02-19/data/history/#{@dataset}/documents/" <>
        ids <> "?" <> URI.encode_query(query)

    ctx.conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> get(path)
  end

  defp documents(ctx, ids, query),
    do: ctx |> history(ctx.admin, ids, query) |> json_response(200) |> Map.fetch!("documents")

  defp titles(ctx, ids, query), do: ctx |> documents(ids, query) |> Enum.map(& &1["title"])

  test "?revision= answers the document as it was at that revision", ctx do
    assert [doc] = documents(ctx, "drafts.a", %{"revision" => "a-d1"})

    assert doc["_id"] == "drafts.a"
    assert doc["_type"] == "post"
    assert doc["_rev"] == "a-d1"
    assert doc["_createdAt"] == "2026-01-01T00:00:00.000000Z"
    assert doc["_updatedAt"] == "2026-01-01T00:00:00.000000Z"
    assert doc["title"] == "A draft 1"
    assert doc["body"] == "A draft 1 body"
    refute Map.has_key?(doc, "_draft")
    refute Map.has_key?(doc, "_publishedId")

    assert titles(ctx, "a", %{"revision" => "a-p1"}) == ["A published"]
  end

  test "?revision= of another document or the other twin leaves the id out", ctx do
    assert documents(ctx, "a", %{"revision" => "a-d1"}) == []
    assert documents(ctx, "b", %{"revision" => "a-p1"}) == []
    assert documents(ctx, "a", %{"revision" => "no-such-rev"}) == []
  end

  test "?time= answers the newest revision at or before that time", ctx do
    assert titles(ctx, "drafts.a", %{"time" => "2026-01-15T00:00:00Z"}) == ["A draft 1"]
    assert titles(ctx, "drafts.a", %{"time" => "2026-02-01T00:00:00Z"}) == ["A draft 2"]

    [doc] = documents(ctx, "drafts.a", %{"time" => "2026-02-15T12:00:00+01:00"})
    assert doc["_rev"] == "a-d2"
    assert doc["_createdAt"] == "2026-01-01T00:00:00.000000Z"
    assert doc["_updatedAt"] == "2026-02-01T00:00:00.000000Z"
  end

  test "?time= leaves out an id with no revision by then, or one its newest ended", ctx do
    assert documents(ctx, "drafts.a", %{"time" => "2025-12-01T00:00:00Z"}) == []
    assert documents(ctx, "a", %{"time" => "2026-02-15T00:00:00Z"}) == []
    assert titles(ctx, "a", %{"time" => "2026-03-15T00:00:00Z"}) == ["A published"]
    # The publish ended the draft.
    assert documents(ctx, "drafts.a", %{"time" => "2026-03-15T00:00:00Z"}) == []
  end

  test "several ids answer in order, and an id with no history is left out", ctx do
    docs = documents(ctx, "drafts.a,missing,b", %{"time" => "2026-02-15T00:00:00Z"})
    assert Enum.map(docs, & &1["_id"]) == ["drafts.a", "b"]
    assert Enum.map(docs, & &1["title"]) == ["A draft 2", "B"]
  end

  test "a bad time answers 400", ctx do
    resp = history(ctx, ctx.admin, "a", %{"time" => "last tuesday"})
    assert json_response(resp, 400)["error"]["code"] == "malformed"

    resp = history(ctx, ctx.admin, "a", %{})
    assert json_response(resp, 400)["error"]["code"] == "malformed"
  end

  test "a field the caller may not read stays redacted", ctx do
    [doc] =
      ctx
      |> history(ctx.reader, "drafts.a", %{"revision" => "a-d1"})
      |> json_response(200)
      |> Map.fetch!("documents")

    assert doc["body"] == "A draft 1 body"
    refute Map.has_key?(doc, "secret")

    # The control: an admin reads the same revision with the field.
    assert [%{"secret" => "A draft 1 secret"}] =
             documents(ctx, "drafts.a", %{"revision" => "a-d1"})
  end
end
