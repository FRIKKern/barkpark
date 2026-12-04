defmodule BarkparkWeb.ExportSanityTest do
  @moduledoc """
  `GET /w/:ws/p/:proj/v{apiVersion}/data/export/:dataset`, Sanity's export
  (read by `@sanity/export` and `sanity dataset export`): one Sanity-shaped
  document per line, drafts included, `?types=a,b` narrowing, the /v1 export's
  field redaction, and a dataset larger than one 500-row chunk.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Document

  @dataset "sanityexp"
  @version "v2025-02-19"

  setup do
    slug = "sx-#{System.unique_integer([:positive])}"
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug, name: "Sanity export"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "body", "type" => "string"},
            %{"name" => "secret_note", "type" => "string", "visibility" => "private"}
          ]
        },
        @dataset,
        scope
      )

    for type <- ["author", "bulk"] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => type, "title" => type, "visibility" => "public", "fields" => []},
          @dataset,
          scope
        )
    end

    attrs = %{"_id" => "p1", "title" => "P1", "body" => "hello", "secret_note" => "hush"}
    {:ok, _} = Content.create_document("post", attrs, @dataset, scope)
    {:ok, _} = Content.publish_document("p1", "post", @dataset, scope)

    {:ok, _} = Content.create_document("post", %{attrs | "_id" => "drafts.p1"}, @dataset, scope)

    {:ok, _} =
      Content.create_document("author", %{"_id" => "a1", "name" => "Ada"}, @dataset, scope)

    {:ok, _} = Content.publish_document("a1", "author", @dataset, scope)

    reader = "sx-read-#{System.unique_integer([:positive])}"
    admin = "sx-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read"], ws.id)
    {:ok, _} = Auth.create_token(admin, "admin", @dataset, ["read", "write", "admin"], ws.id)

    {:ok, ws: ws, proj: proj, slug: slug, reader: reader, admin: admin}
  end

  defp export(slug, token, query \\ "") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/w/#{slug}/p/site/#{@version}/data/export/#{@dataset}#{query}")
  end

  defp lines(conn) do
    assert conn.status == 200, conn.resp_body
    assert conn |> get_resp_header("content-type") |> hd() =~ "application/x-ndjson"
    conn.resp_body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
  end

  test "streams one Sanity-shaped document per line, drafts included", %{
    slug: slug,
    admin: admin
  } do
    docs = lines(export(slug, admin))

    assert docs |> Enum.map(& &1["_id"]) |> Enum.sort() == ["a1", "drafts.p1", "p1"]

    draft = Enum.find(docs, &(&1["_id"] == "drafts.p1"))
    assert draft["_type"] == "post"
    assert draft["body"] == "hello"
    assert draft["title"] == "P1"

    for doc <- docs do
      assert is_binary(doc["_rev"])
      assert is_binary(doc["_createdAt"])
      assert is_binary(doc["_updatedAt"])

      refute Map.has_key?(doc, "_draft")
      refute Map.has_key?(doc, "_publishedId")
    end
  end

  test "a field the caller may not read stays redacted", %{
    slug: slug,
    reader: reader,
    admin: admin
  } do
    for doc <- lines(export(slug, reader)), doc["_type"] == "post" do
      assert doc["body"] == "hello"
      refute Map.has_key?(doc, "secret_note")
    end

    admin_p1 = slug |> export(admin) |> lines() |> Enum.find(&(&1["_id"] == "p1"))
    assert admin_p1["secret_note"] == "hush"
  end

  test "?types narrows to the named types", %{slug: slug, admin: admin} do
    assert slug |> export(admin, "?types=author") |> lines() |> Enum.map(& &1["_id"]) == ["a1"]

    types = slug |> export(admin, "?types=post,author") |> lines() |> Enum.map(& &1["_type"])
    assert Enum.sort(Enum.uniq(types)) == ["author", "post"]
    assert length(types) == 3
  end

  test "?types refuses more than 50 names or an invalid name with a 400", %{
    slug: slug,
    admin: admin
  } do
    many = Enum.map_join(1..51, ",", &"t#{&1}")
    assert export(slug, admin, "?types=#{many}").status == 400
    assert export(slug, admin, "?types=post,a%20b").status == 400
    assert export(slug, admin, "?types[]=post").status == 400
  end

  test "a dataset larger than one chunk streams every document", %{
    ws: ws,
    proj: proj,
    slug: slug,
    admin: admin
  } do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    rows =
      for i <- 1..1_201 do
        %{
          id: Ecto.UUID.generate(),
          doc_id: "bulk-#{i}",
          type: "bulk",
          dataset: @dataset,
          title: "Bulk #{i}",
          status: "published",
          content: %{"n" => i},
          workspace_id: ws.id,
          project_id: proj.id,
          inserted_at: now,
          updated_at: now,
          rev: "r#{i}"
        }
      end

    {1_201, nil} = Repo.insert_all(Document, rows)

    docs = slug |> export(admin, "?types=bulk") |> lines()

    assert length(docs) == 1_201
    assert docs |> Enum.map(& &1["n"]) |> Enum.sort() == Enum.to_list(1..1_201)
  end
end
