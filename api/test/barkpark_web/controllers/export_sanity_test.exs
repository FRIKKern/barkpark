defmodule BarkparkWeb.ExportSanityTest do
  @moduledoc """
  Sanity's export, `GET /w/:ws/p/:proj/v{apiVersion}/data/export/:dataset`, as
  `@sanity/export` and `sanity dataset export` read it: one document per line
  in GROQ's raw shape (no `_draft` / `_publishedId`), drafts included for an
  editor, `?types=a,b` narrowing, the /v1 export's field redaction, and a
  dataset larger than one 500-row cursor chunk.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Document

  @ds "sanity_export_ds"

  setup do
    slug = "sx-#{System.unique_integer([:positive])}"
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug, name: slug})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]
    text = fn name -> %{"name" => name, "type" => "string"} end

    card = %{"type" => "composite", "name" => "card", "fields" => [text.("label")]}

    schemas = [
      {"post",
       [
         text.("body"),
         %{"name" => "ssn", "type" => "string", "private" => true},
         %{"name" => "cards", "type" => "arrayOf", "of" => card}
       ]},
      {"author", [text.("name")]},
      {"tag", [text.("label")]}
    ]

    for {name, fields} <- schemas do
      schema = %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields}
      {:ok, _} = Content.upsert_schema(schema, @ds, scope)
    end

    post = %{
      "_id" => "p1",
      "title" => "Hello",
      "body" => "b",
      "ssn" => "123-45-6789",
      "cards" => [%{"label" => "x"}]
    }

    {:ok, _} = Content.create_document("post", post, @ds, scope)
    {:ok, _} = Content.publish_document("p1", "post", @ds, scope)
    draft = %{"_id" => "drafts.p1", "title" => "Hello", "body" => "b2"}
    {:ok, _} = Content.create_document("post", draft, @ds, scope)
    {:ok, _} = Content.create_document("author", %{"_id" => "a1", "name" => "Ada"}, @ds, scope)
    {:ok, _} = Content.publish_document("a1", "author", @ds, scope)
    {:ok, _} = Content.create_document("tag", %{"_id" => "t1", "label" => "news"}, @ds, scope)
    {:ok, _} = Content.publish_document("t1", "tag", @ds, scope)

    admin = "sx-admin-#{System.unique_integer([:positive])}"
    reader = "sx-read-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "sx admin", @ds, ["read", "write", "admin"], ws.id)
    {:ok, _} = Auth.create_token(reader, "sx read", @ds, ["read"], ws.id)

    %{slug: slug, admin: admin, reader: reader}
  end

  defp export(ctx, token, query \\ "") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/w/#{ctx.slug}/p/site/v2025-02-19/data/export/#{@ds}#{query}")
  end

  defp lines(conn) do
    assert conn.status == 200, conn.resp_body
    assert conn.resp_body |> String.ends_with?("\n")
    conn.resp_body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
  end

  defp ids(docs), do: docs |> Enum.map(& &1["_id"]) |> Enum.sort()

  test "streams one Sanity-shaped document per line, drafts included", ctx do
    docs = lines(export(ctx, ctx.admin))
    assert ids(docs) == ["a1", "drafts.p1", "p1", "t1"]

    p1 = Enum.find(docs, &(&1["_id"] == "p1"))
    assert p1["_type"] == "post"
    assert p1["title"] == "Hello"
    assert p1["body"] == "b"
    assert is_binary(p1["_rev"]) and is_binary(p1["_createdAt"]) and is_binary(p1["_updatedAt"])
    # GROQ's raw document: no Barkpark envelope keys, array items carry `_type`.
    refute Map.has_key?(p1, "_draft")
    refute Map.has_key?(p1, "_publishedId")
    assert [%{"_type" => "card", "label" => "x"}] = p1["cards"]
  end

  test "?types=post,author streams only those types", ctx do
    docs = lines(export(ctx, ctx.admin, "?types=post,author"))
    assert ids(docs) == ["a1", "drafts.p1", "p1"]
    assert docs |> Enum.map(& &1["_type"]) |> Enum.uniq() |> Enum.sort() == ["author", "post"]

    assert ids(lines(export(ctx, ctx.admin, "?types=tag"))) == ["t1"]
  end

  test "a field the caller may not read stays redacted", ctx do
    reader = lines(export(ctx, ctx.reader, "?perspective=raw"))
    p1 = Enum.find(reader, &(&1["_id"] == "p1"))
    assert p1["body"] == "b"
    refute Map.has_key?(p1, "ssn")

    # The control: the field is there for a caller who may read it.
    admin = lines(export(ctx, ctx.admin))
    assert Enum.find(admin, &(&1["_id"] == "p1"))["ssn"] == "123-45-6789"
  end

  test "a bad ?types is a 400 before the stream opens", ctx do
    too_many = Enum.map_join(1..51, ",", &"t#{&1}")

    for query <- ["?types=#{too_many}", "?types=post,no%20space", "?types[]=post"] do
      conn = export(ctx, ctx.admin, query)
      assert conn.status == 400, query
      assert Jason.decode!(conn.resp_body)["error"]["code"] == "invalid_filter"
    end
  end

  test "a dataset larger than one 500-row chunk streams every document", ctx do
    seed = Repo.get_by!(Document, doc_id: "t1", dataset: @ds)
    now = DateTime.utc_now()

    rows =
      for i <- 1..600 do
        %{
          id: Ecto.UUID.generate(),
          doc_id: "bulk-#{i}",
          type: "tag",
          dataset: @ds,
          dataset_id: seed.dataset_id,
          title: "bulk #{i}",
          status: "published",
          content: %{"label" => "l#{i}"},
          workspace_id: seed.workspace_id,
          project_id: seed.project_id,
          inserted_at: now,
          updated_at: now,
          rev: "bulk-#{i}"
        }
      end

    {600, nil} = Repo.insert_all(Document, rows)

    docs = lines(export(ctx, ctx.admin, "?types=tag"))
    assert length(docs) == 601
    assert docs |> Enum.map(& &1["_id"]) |> Enum.uniq() |> length() == 601
  end
end
