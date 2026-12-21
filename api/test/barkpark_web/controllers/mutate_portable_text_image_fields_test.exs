defmodule BarkparkWeb.MutatePortableTextImageFieldsTest do
  @moduledoc """
  task-96415bc1647c4330: an `image` (or `file`) field's declared `fields` are
  checked like a composite's (schema-v2), so `/v1` refuses a plain string in a
  Portable Text `richText` field declared there, naming its patch path
  (`pic.caption`), and the `html_rich_text` census counts the same field. The
  schema, text and URLs are made up.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias Barkpark.Content.ShapeMigrations.HtmlRichText

  @dataset "test"
  @token "barkpark-test-pt-image-writer"
  @type_name "ptImagePost"
  @url "https://example.com/made-up.jpg"
  @blocks [
    %{
      "_type" => "block",
      "_key" => "b1",
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => "s1", "text" => "cap", "marks" => []}]
    }
  ]

  @fields [
    %{"name" => "title", "type" => "string"},
    %{
      "name" => "pic",
      "type" => "image",
      "fields" => [
        %{"name" => "alt", "type" => "string"},
        %{"name" => "caption", "type" => "richText"}
      ]
    },
    %{
      "name" => "attachment",
      "type" => "file",
      "fields" => [%{"name" => "note", "type" => "richText"}]
    },
    %{
      "name" => "gallery",
      "type" => "arrayOf",
      "of" => %{"type" => "image", "fields" => [%{"name" => "caption", "type" => "richText"}]}
    }
  ]

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(@token, "pt-image-writer", @dataset, ["read", "write"], ws_id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "PT image",
          "visibility" => "public",
          "fields" => @fields
        },
        @dataset,
        workspace_id: ws_id
      )

    %{ws_id: ws_id, id: "pt-image-#{System.unique_integer([:positive])}"}
  end

  defp mutate(mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp create(id, content),
    do: mutate([%{"create" => Map.merge(%{"_id" => id, "_type" => @type_name}, content)}])

  defp set(id, set),
    do: mutate([%{"patch" => %{"id" => "drafts." <> id, "type" => @type_name, "set" => set}}])

  defp stored(id, ws_id) do
    case Content.get_document("drafts." <> id, @type_name, @dataset, workspace_id: ws_id) do
      {:ok, doc} -> doc.content
      _ -> nil
    end
  end

  defp refused_paths(resp) do
    assert resp.status == 422, "expected 422, got #{resp.status} #{resp.resp_body}"
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "validation_failed"

    for {path, messages} <- error["details"] do
      assert is_list(messages) and length(messages) == 1, "details: #{inspect(error["details"])}"
      assert hd(messages) =~ "array of blocks"
      path
    end
    |> Enum.sort()
  end

  defp assert_ok(resp), do: assert(resp.status == 200, "got #{resp.status} #{resp.resp_body}")

  test "create with a string in an image's richText caption is refused, naming pic.caption", c do
    assert refused_paths(create(c.id, %{"pic" => %{"url" => @url, "caption" => "<p>x</p>"}})) ==
             ["pic.caption"]

    assert stored(c.id, c.ws_id) == nil
  end

  test "a string in a file's richText or a gallery image's caption is refused by path", c do
    content = %{
      "attachment" => %{"url" => @url, "note" => "<p>n</p>"},
      "gallery" => [%{"_key" => "g1", "url" => @url, "caption" => "<p>g</p>"}]
    }

    assert refused_paths(create(c.id, content)) ==
             ["attachment.note", ~s(gallery[_key=="g1"].caption)]
  end

  test "patch set refuses a string caption, by path or by the whole image", c do
    assert_ok(create(c.id, %{"pic" => %{"url" => @url, "caption" => @blocks}}))

    assert refused_paths(set(c.id, %{"pic.caption" => "<p>x</p>"})) == ["pic.caption"]

    assert refused_paths(set(c.id, %{"pic" => %{"url" => @url, "caption" => "<p>x</p>"}})) ==
             ["pic.caption"]

    assert stored(c.id, c.ws_id)["pic"]["caption"] == @blocks
  end

  test "Portable Text blocks, a plain alt string and a bare image URL are kept", c do
    content = %{
      "pic" => %{"url" => @url, "alt" => "<b>alt</b>", "caption" => @blocks},
      "attachment" => @url
    }

    assert_ok(create(c.id, content))
    assert Map.take(stored(c.id, c.ws_id), ["pic", "attachment"]) == content
  end

  test "a string caption stored before the rule is counted by the census as pic.caption", c do
    {:ok, _} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "Old",
          "pic" => %{"url" => @url, "caption" => "<p>legacy</p>"}
        },
        @dataset,
        workspace_id: c.ws_id
      )

    assert_ok(set(c.id, %{"title" => "New"}))

    counted = for %{type: @type_name, field: field} <- HtmlRichText.census(), do: field
    assert counted == ["pic.caption"]

    rows = for %{doc_id: "drafts." <> id} = row <- HtmlRichText.dry_run(), id == c.id, do: row
    assert Enum.map(rows, &{&1.field, &1.path}) == [{"pic.caption", "pic.caption"}]
    assert Enum.all?(rows, &match?([%{"_type" => "block"} | _], &1.to))
  end
end
