defmodule BarkparkWeb.HistoryDocumentsControllerTest do
  @moduledoc """
  Sanity's history read, `GET /v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=` or `?time=`: the document as it was, `{documents: [...]}`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @ds "hdc_ds"

  # Each write's revisions are pinned to its own hour, so `?time=` has fixed
  # instants to ask between: create 10:00, publish 11:00, draft edit 12:00.
  @t1 ~U[2019-01-01 10:00:00.000000Z]
  @t2 ~U[2019-01-01 11:00:00.000000Z]
  @t3 ~U[2019-01-01 12:00:00.000000Z]
  # A revision written by this run, not pinned yet, is later than this.
  @unpinned_after ~U[2020-01-01 00:00:00.000000Z]

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hdc-ws", name: "hdc"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "author",
          "title" => "Author",
          "visibility" => "public",
          "fields" => [
            %{"name" => "name", "type" => "string"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        @ds,
        scope
      )

    {:ok, created} =
      Content.create_document(
        "author",
        %{"_id" => "alan", "name" => "Alan v1", "secret" => "s1"},
        @ds,
        scope
      )

    pin!(ws, @t1)
    {:ok, published} = Content.publish_document("alan", "author", @ds, scope)
    pin!(ws, @t2)

    {:ok, edited} =
      Content.upsert_document("author", %{"_id" => "alan", "name" => "Alan v2"}, @ds, scope)

    pin!(ws, @t3)

    token = "hdc-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "hdc", @ds, ["read"], ws.id)

    {:ok, token: token, created: created, published: published, edited: edited}
  end

  defp pin!(ws, at) do
    {n, _} =
      Revision
      |> where([r], r.doc_id == "alan" and r.workspace_id == ^ws.id)
      |> where([r], r.inserted_at > ^@unpinned_after)
      |> Repo.update_all(set: [inserted_at: at])

    assert n > 0, "the write left no revision to pin"
  end

  defp read(token, ids, params) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/w/hdc-ws/p/site/v2025-02-19/data/history/#{@ds}/documents/#{ids}", params)
  end

  defp docs(conn), do: json_response(conn, 200)["documents"]

  describe "?revision=" do
    test "answers the published document as it was at that revision", c do
      assert [doc] = c.token |> read("alan", %{"revision" => c.published.rev}) |> docs()

      assert doc["_id"] == "alan"
      assert doc["_type"] == "author"
      assert doc["_rev"] == c.published.rev
      assert doc["name"] == "Alan v1"
      assert doc["_createdAt"] =~ "2019-01-01T10:00:00"
      assert doc["_updatedAt"] =~ "2019-01-01T11:00:00"
      refute Map.has_key?(doc, "_draft")
      refute Map.has_key?(doc, "_publishedId")
    end

    test "a drafts. id reads the draft's revisions", c do
      assert [doc] = c.token |> read("drafts.alan", %{"revision" => c.created.rev}) |> docs()
      assert doc["_id"] == "drafts.alan"
      assert doc["name"] == "Alan v1"

      assert [doc] = c.token |> read("drafts.alan", %{"revision" => c.edited.rev}) |> docs()
      assert doc["name"] == "Alan v2"
    end

    test "a revision of the other twin, or an unknown one, leaves the id out", c do
      assert [] = c.token |> read("alan", %{"revision" => c.edited.rev}) |> docs()
      assert [] = c.token |> read("drafts.alan", %{"revision" => c.published.rev}) |> docs()
      assert [] = c.token |> read("alan", %{"revision" => "no-such-rev"}) |> docs()
    end
  end

  describe "?time=" do
    test "answers the newest revision at or before the time", c do
      at = "2019-01-01T11:30:00Z"
      assert [doc] = c.token |> read("alan", %{"time" => at}) |> docs()
      assert doc["name"] == "Alan v1"
      assert doc["_rev"] == c.published.rev

      # Exactly at a write's instant counts as at or before it.
      assert [doc] = c.token |> read("drafts.alan", %{"time" => "2019-01-01T12:00:00Z"}) |> docs()
      assert doc["name"] == "Alan v2"
    end

    test "an id with no revision by then is left out", c do
      assert [] = c.token |> read("alan", %{"time" => "2019-01-01T10:30:00Z"}) |> docs()
      assert [] = c.token |> read("alan", %{"time" => "2018-06-01T00:00:00Z"}) |> docs()
    end

    test "a draft is gone once it was published", c do
      assert [doc] = c.token |> read("drafts.alan", %{"time" => "2019-01-01T10:30:00Z"}) |> docs()
      assert doc["name"] == "Alan v1"

      assert [] = c.token |> read("drafts.alan", %{"time" => "2019-01-01T11:30:00Z"}) |> docs()
    end

    test "several ids answer in the order asked, a missing one left out", c do
      ids = "drafts.alan,nobody,alan"

      assert [draft, published] =
               c.token |> read(ids, %{"time" => "2019-01-01T12:30:00Z"}) |> docs()

      assert {draft["_id"], draft["name"]} == {"drafts.alan", "Alan v2"}
      assert {published["_id"], published["name"]} == {"alan", "Alan v1"}
    end

    test "a bad time is 400 malformed", c do
      conn = read(c.token, "alan", %{"time" => "yesterday"})
      assert %{"error" => %{"code" => "malformed"} = err} = json_response(conn, 400)
      assert err["details"]["fields"] == ["time"]
    end
  end

  test "neither revision nor time, or both, is 400", c do
    assert json_response(read(c.token, "alan", %{}), 400)["error"]["code"] == "malformed"

    both = %{"revision" => c.published.rev, "time" => "2019-01-01T11:30:00Z"}
    assert json_response(read(c.token, "alan", both), 400)["error"]["code"] == "malformed"
  end

  test "a field the caller may not read stays redacted", c do
    # The stored snapshot holds `secret` in the clear; a read token sees it gone.
    assert Repo.exists?(
             from(r in Revision,
               where: r.doc_id == "alan" and r.rev == ^c.published.rev,
               where: fragment("? ->> 'secret' = 's1'", r.content)
             )
           )

    for params <- [%{"revision" => c.published.rev}, %{"time" => "2019-01-01T11:30:00Z"}] do
      assert [doc] = c.token |> read("alan", params) |> docs()
      assert doc["name"] == "Alan v1"
      refute Map.has_key?(doc, "secret")
    end
  end
end
