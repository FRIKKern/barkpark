defmodule BarkparkWeb.HistoryDocumentsControllerTest do
  @moduledoc """
  Sanity's history document read,
  `GET /v{apiVersion}/data/history/:dataset/documents/:ids?revision=|time=`:
  each document as it was at a revision or a time, rendered as a raw document.

  The revision rows are inserted with fixed times, so `?time=` is exact. One
  document, `h1`: a draft at 10:00, published at 10:01, a new draft at 10:02.
  A second, `h2`, published at 10:00:40.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @dataset "history_docs_test"
  @t0 ~U[2026-01-01 10:00:00.000000Z]

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hd-ws-#{suffix}", name: "History docs"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "hd-proj-#{suffix}", name: "History docs"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "hdoc",
          "title" => "History doc",
          "visibility" => "public",
          "fields" => [
            %{"name" => "name", "type" => "string"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    rows = [
      row(scope, "h1", 0, "draft", "create", "r1", "one"),
      row(scope, "h1", 60, "published", "publish", "r2", "two"),
      row(scope, "h1", 120, "draft", "update", "r3", "three"),
      row(scope, "h2", 30, "draft", "create", "q1", "h2 draft"),
      row(scope, "h2", 40, "published", "publish", "q2", "h2 published")
    ]

    Repo.insert_all(Revision, rows)

    admin = "hd-admin-#{suffix}"
    reader = "hd-reader-#{suffix}"
    {:ok, _} = Auth.create_token(admin, "hd admin", @dataset, ["read", "write", "admin"], ws.id)
    {:ok, _} = Auth.create_token(reader, "hd reader", @dataset, ["read"], ws.id)

    {:ok, ws: ws, proj: proj, admin: admin, reader: reader}
  end

  defp row(scope, doc_id, seconds, status, action, rev, name) do
    %{
      id: Ecto.UUID.generate(),
      doc_id: doc_id,
      type: "hdoc",
      dataset: @dataset,
      title: "T #{name}",
      status: status,
      content: %{"name" => name, "secret" => "s-#{name}"},
      action: action,
      rev: rev,
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id],
      inserted_at: at(seconds)
    }
  end

  defp at(seconds), do: DateTime.add(@t0, seconds, :second)
  defp iso(seconds), do: seconds |> at() |> DateTime.to_iso8601()

  defp read(ctx, ids, query, token \\ nil) do
    path =
      "/w/#{ctx.ws.slug}/p/#{ctx.proj.slug}/v2025-02-19/data/history/#{@dataset}/documents/#{ids}?#{query}"

    ctx.conn
    |> put_req_header("authorization", "Bearer " <> (token || ctx.admin))
    |> get(path)
  end

  defp documents(ctx, ids, query, token \\ nil),
    do: ctx |> read(ids, query, token) |> json_response(200) |> Map.fetch!("documents")

  test "?revision= answers the document as it was at that revision", ctx do
    assert [doc] = documents(ctx, "h1", "revision=r2")

    assert %{"_id" => "h1", "_type" => "hdoc", "_rev" => "r2", "name" => "two"} = doc
    assert doc["_createdAt"] == iso(0)
    assert doc["_updatedAt"] == iso(60)
  end

  test "?time= answers the newest revision at or before it, or leaves the id out", ctx do
    assert [%{"_rev" => "r2", "name" => "two"}] = documents(ctx, "h1", "time=#{iso(90)}")
    assert [%{"_rev" => "r2"}] = documents(ctx, "h1", "time=#{iso(60)}")
    # Before the publish there was no published h1, only its draft.
    assert [] = documents(ctx, "h1", "time=#{iso(30)}")
  end

  test "a drafts. id reads the draft's revisions", ctx do
    assert [%{"_id" => "drafts.h1", "_rev" => "r1", "name" => "one"}] =
             documents(ctx, "drafts.h1", "revision=r1")

    # The publish at 10:01 ended that draft; the next one began at 10:02.
    assert [] = documents(ctx, "drafts.h1", "time=#{iso(90)}")
    assert [%{"_rev" => "r3"}] = documents(ctx, "drafts.h1", "time=#{iso(150)}")
    # A draft's revision is not the published document's.
    assert [] = documents(ctx, "h1", "revision=r1")
  end

  test "several ids answer in the order asked, leaving out the ones with no revision", ctx do
    docs = documents(ctx, "h2,missing,h1", "time=#{iso(90)}")
    assert Enum.map(docs, & &1["_rev"]) == ["q2", "r2"]
  end

  test "a bad time, or neither revision nor time, is a 400", ctx do
    queries = ["time=yesterday", "time=2026-01-01T10:00:00", "", "revision=r2&time=#{iso(0)}"]

    for query <- queries do
      body = ctx |> read("h1", query) |> json_response(400)
      assert body["error"]["code"] == "malformed", "#{query}: #{inspect(body)}"
    end
  end

  test "a field the caller may not read stays redacted", ctx do
    assert [doc] = documents(ctx, "h1", "revision=r2", ctx.reader)
    assert doc["name"] == "two"
    refute Map.has_key?(doc, "secret")

    assert [%{"secret" => "s-two"}] = documents(ctx, "h1", "revision=r2", ctx.admin)
  end
end
