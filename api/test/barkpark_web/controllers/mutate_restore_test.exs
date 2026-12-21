defmodule BarkparkWeb.MutateRestoreTest do
  @moduledoc """
  task-419052f535f92f4b. A gyl to staging copy through `bp export` and
  `bp import` changed 24,448 of 56,967 documents: every created document got
  its schema's `initial_values` (product `isHidden: false` and others), and
  titleless types got a title derived from `list_preview.title`. A restore
  must write the exported document as it was.

  `restore: true` on the mutate door turns both off for that request. It is
  off by default, so every other caller keeps the defaults.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content

  @ds "production"

  setup do
    token = "barkpark-dev-token-restore-#{System.unique_integer([:positive])}"

    Auth.create_token(
      token,
      "dev",
      "mutate-restore",
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    type = "restoreprod_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Restore product",
          "fields" => [
            %{"name" => "name", "type" => "string"},
            %{"name" => "isHidden", "type" => "boolean"}
          ],
          "initial_values" => %{"isHidden" => false},
          "list_preview" => %{"title" => "name"}
        },
        @ds
      )

    %{token: token, type: type}
  end

  defp mutate(ctx, body) do
    ctx.conn
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@ds}", Jason.encode!(body))
  end

  defp create_body(ctx, id) do
    %{
      "mutations" => [
        %{"createOrReplace" => %{"_id" => id, "_type" => ctx.type, "name" => "Exported name"}}
      ]
    }
  end

  defp stored(ctx, id) do
    {:ok, doc} = Content.get_document("drafts." <> id, ctx.type, @ds)
    doc
  end

  test "without restore, a create gets initial values and a derived title", ctx do
    id = "restore-off-#{System.unique_integer([:positive])}"
    assert mutate(ctx, create_body(ctx, id)).status == 200

    doc = stored(ctx, id)
    assert doc.content["isHidden"] == false
    assert doc.title == "Exported name"
  end

  test "restore: true writes the document as sent", ctx do
    id = "restore-on-#{System.unique_integer([:positive])}"
    resp = mutate(ctx, Map.put(create_body(ctx, id), "restore", true))
    assert resp.status == 200
    refute Map.has_key?(Jason.decode!(resp.resp_body), "warnings")

    doc = stored(ctx, id)
    refute Map.has_key?(doc.content, "isHidden")
    assert doc.content["name"] == "Exported name"
    assert doc.title in [nil, ""]
  end

  test "import keeps an empty Paper body separate from the exported title", ctx do
    id = "import-empty-#{System.unique_integer([:positive])}"
    paper = %{"_id" => id, "_type" => "paper", "title" => "Old heading", "blocks" => []}

    resp = mutate(ctx, %{"restore" => true, "mutations" => [%{"createOrReplace" => paper}]})
    assert resp.status == 200, resp.resp_body

    doc = stored(%{ctx | type: "paper"}, id)
    assert doc.title == "Old heading"
    assert doc.content["blocks"] == []
    assert doc.content["body_html"] == ""
    refute Map.has_key?(doc.content, "style")
  end

  test "import leaves blocks absent on an HTML-only Paper", ctx do
    id = "import-html-#{System.unique_integer([:positive])}"
    paper = %{"_id" => id, "_type" => "paper", "body_html" => "<p>Original</p>"}

    resp = mutate(ctx, %{"restore" => true, "mutations" => [%{"createOrReplace" => paper}]})
    assert resp.status == 200, resp.resp_body

    doc = stored(%{ctx | type: "paper"}, id)
    refute Map.has_key?(doc.content, "blocks")
    assert doc.content["body_html"] == "<p>Original</p>"
  end

  test "a flat restore keeps authored status before its destination schema is updated", ctx do
    id = "restored-authored-status"

    body = %{
      "restore" => true,
      "mutations" => [
        %{"createOrReplace" => %{"_id" => id, "_type" => ctx.type, "status" => "in_stock"}}
      ]
    }

    assert mutate(ctx, body).status == 200
    assert %{status: "draft", content: %{"status" => "in_stock"}} = stored(ctx, id)

    assert mutate(ctx, %{
             "mutations" => [
               %{"patch" => %{"id" => "drafts." <> id, "type" => ctx.type, "unset" => ["status"]}}
             ]
           }).status == 200

    assert %{status: "draft", content: content} = stored(ctx, id)
    refute Map.has_key?(content, "status")
  end

  for value <- ["archived", "in_stock"] do
    test "restores an exported object named content and authored status #{value}", ctx do
      value = unquote(value)
      ctx = %{ctx | type: ctx.type <> "_order"}
      id = "exported-order"
      object = %{"body" => "Notes"}

      assert {:ok, _} =
               Content.upsert_schema(
                 %{
                   "name" => ctx.type,
                   "title" => "Restore product",
                   "fields" => [
                     %{
                       "name" => "content",
                       "type" => "object",
                       "fields" => [%{"name" => "body", "type" => "string"}]
                     },
                     %{"name" => "status", "type" => "string"}
                   ]
                 },
                 @ds
               )

      assert {:ok, _} =
               Content.create_document(
                 ctx.type,
                 %{"doc_id" => id, "content" => %{"content" => object, "status" => value}},
                 @ds
               )

      export =
        ctx.conn
        |> put_req_header("authorization", "Bearer " <> ctx.token)
        |> get("/v1/data/export/#{@ds}", type: ctx.type, perspective: "raw")
        |> response(200)

      assert [%{"content" => ^object, "status" => ^value, "_draft" => true} = exported] =
               export |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)

      for {doc, copy_id} <- [
            {exported, "restored-export"},
            {Map.drop(exported, ~w(_rev _draft _publishedId _createdAt _updatedAt)), "bp-import"}
          ] do
        resp =
          mutate(ctx, %{
            "restore" => true,
            "mutations" => [%{"createOrReplace" => %{doc | "_id" => "drafts." <> copy_id}}]
          })

        assert resp.status == 200, resp.resp_body

        assert %{status: "draft", content: %{"content" => ^object, "status" => ^value}} =
                 stored(ctx, copy_id)
      end
    end
  end

  test "a restore value that is not a boolean is refused", ctx do
    id = "restore-bad-#{System.unique_integer([:positive])}"
    resp = mutate(ctx, Map.put(create_body(ctx, id), "restore", "yes"))
    assert resp.status == 400
    assert %{"error" => %{"code" => "malformed"}} = Jason.decode!(resp.resp_body)
    assert {:error, _} = Content.get_document("drafts." <> id, ctx.type, @ds)
  end
end
