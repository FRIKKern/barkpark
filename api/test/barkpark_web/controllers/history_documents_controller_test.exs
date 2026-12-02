defmodule BarkparkWeb.HistoryDocumentsControllerTest do
  @moduledoc """
  Sanity's history read, `GET …/v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=` or `?time=`: each document as it was, redacted as the
  revision read redacts it.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @dataset "hist_docs_ds"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hist-docs", name: "History docs"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "note",
          "title" => "Note",
          "visibility" => "public",
          "fields" => [
            %{"name" => "body", "type" => "string"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    # n1: a draft at 10:00 and 11:00, published at 12:00. n2: a draft at 10:15.
    for {doc_id, status, rev, at, title, body} <- [
          {"n1", "draft", "rev-d1", ~U[2026-01-01 10:00:00.000000Z], "One", "first"},
          {"n1", "draft", "rev-d2", ~U[2026-01-01 11:00:00.000000Z], "Two", "second"},
          {"n1", "published", "rev-p1", ~U[2026-01-01 12:00:00.000000Z], "Two", "second"},
          {"n2", "draft", "rev-n2", ~U[2026-01-01 10:15:00.000000Z], "Other", "other"}
        ] do
      Repo.insert!(%Revision{
        doc_id: doc_id,
        type: "note",
        dataset: @dataset,
        workspace_id: ws.id,
        project_id: proj.id,
        status: status,
        rev: rev,
        title: title,
        action: if(status == "published", do: "publish", else: "update"),
        content: %{"body" => body, "secret" => "S-" <> rev},
        inserted_at: at
      })
    end

    token = "hist-docs-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "hist", @dataset, ["read", "write"], ws.id)
    {:ok, token: token}
  end

  defp history(token, ids, query) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/w/hist-docs/p/site/v2025-02-19/data/history/#{@dataset}/documents/#{ids}?#{query}")
  end

  defp documents(token, ids, query),
    do: history(token, ids, query) |> json_response(200) |> Map.fetch!("documents")

  test "?revision= answers the draft as it was at that revision", %{token: token} do
    assert [doc] = documents(token, "drafts.n1", "revision=rev-d1")

    assert doc["_id"] == "drafts.n1"
    assert doc["_type"] == "note"
    assert doc["_rev"] == "rev-d1"
    assert doc["title"] == "One"
    assert doc["body"] == "first"
    assert doc["_createdAt"] =~ "2026-01-01T10:00:00"
    assert doc["_updatedAt"] =~ "2026-01-01T10:00:00"
    refute Map.has_key?(doc, "_draft")
  end

  test "a published id reads the published revisions, a drafts. id the draft's", %{token: token} do
    assert [doc] = documents(token, "n1", "revision=rev-p1")
    assert doc["_id"] == "n1"
    assert doc["_createdAt"] =~ "2026-01-01T12:00:00"

    assert documents(token, "n1", "revision=rev-d1") == []
    assert documents(token, "drafts.n1", "revision=rev-p1") == []
  end

  test "?time= answers the newest revision at or before it, and leaves out an id with none",
       %{token: token} do
    assert [%{"_rev" => "rev-d1"}] = documents(token, "drafts.n1", "time=2026-01-01T10:30:00Z")
    assert [%{"_rev" => "rev-d2"}] = documents(token, "drafts.n1", "time=2026-01-01T11:00:00Z")

    assert [%{"_rev" => "rev-d2"}] =
             documents(token, "drafts.n1", "time=2026-01-01T12:30:00%2B01:00")

    assert documents(token, "n1", "time=2026-01-01T11:30:00Z") == []
    assert documents(token, "drafts.n1", "time=2025-12-31T23:59:59Z") == []
  end

  test "several comma-separated ids answer in the order asked", %{token: token} do
    docs = documents(token, "drafts.n2,drafts.n1,drafts.nope", "time=2026-01-01T11:30:00Z")

    assert Enum.map(docs, &{&1["_id"], &1["_rev"]}) == [
             {"drafts.n2", "rev-n2"},
             {"drafts.n1", "rev-d2"}
           ]
  end

  test "a time that is not ISO 8601 is a 400", %{token: token} do
    for bad <- ["time=yesterday", "time=2026-01-01T10:00:00", "time=2026-13-01T10:00:00Z"] do
      body = history(token, "drafts.n1", bad) |> json_response(400)
      assert body["error"]["code"] == "malformed"
    end
  end

  test "a private field stays redacted for a caller who may not read it", %{token: token} do
    stored = Repo.get_by!(Revision, rev: "rev-d1")
    assert stored.content["secret"] == "S-rev-d1"

    assert [doc] = documents(token, "drafts.n1", "revision=rev-d1")
    assert doc["body"] == "first"
    refute Map.has_key?(doc, "secret")
  end
end
