defmodule BarkparkWeb.MutatePortableTextNestedBodyTest do
  @moduledoc """
  task-c96429380a5d589e: the legacy `body` / `blocks` name rule
  (`Barkpark.Content.RichTextFormat`) is for top-level fields only. A nested
  `richText` named `body` or `blocks` with no declared format is Portable
  Text: `/v1` refuses a plain string there with a 422 naming its path, and
  the `html_rich_text` census counts it. A top-level `body` keeps its legacy
  behaviour.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias Barkpark.Content.ShapeMigrations.HtmlRichText

  @dataset "test"
  @token "barkpark-test-pt-nested-body-writer"
  @type_name "ptNestedBodyPost"

  @fields [
    %{"name" => "title", "type" => "string"},
    %{"name" => "body", "type" => "richText"},
    %{
      "name" => "meta",
      "type" => "composite",
      "fields" => [
        %{"name" => "body", "type" => "richText"},
        %{"name" => "blocks", "type" => "richText"},
        %{"name" => "doc", "type" => "richText", "editor" => "blocks"}
      ]
    },
    %{
      "name" => "sections",
      "type" => "arrayOf",
      "of" => %{"type" => "composite", "fields" => [%{"name" => "body", "type" => "richText"}]}
    },
    %{
      "name" => "cards",
      "type" => "arrayOf",
      "of" => [
        %{
          "name" => "card",
          "type" => "composite",
          "fields" => [%{"name" => "blocks", "type" => "richText"}]
        }
      ]
    },
    %{
      "name" => "pic",
      "type" => "image",
      "fields" => [%{"name" => "body", "type" => "richText"}]
    }
  ]

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(@token, "pt-nested-body", @dataset, ["read", "write"], ws_id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "PT nested body",
          "visibility" => "public",
          "fields" => @fields
        },
        @dataset,
        workspace_id: ws_id
      )

    %{ws_id: ws_id, id: "pt-nested-body-#{System.unique_integer([:positive])}"}
  end

  defp create(id, content) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post(
      "/v1/data/mutate/#{@dataset}",
      Jason.encode!(%{
        "mutations" => [%{"create" => Map.merge(%{"_id" => id, "_type" => @type_name}, content)}]
      })
    )
  end

  defp refused_paths(resp) do
    assert resp.status == 422, "expected 422, got #{resp.status} #{resp.resp_body}"
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "validation_failed"
    Enum.sort(Map.keys(error["details"]))
  end

  test "a string in a nested body or blocks richText is refused, naming its path", c do
    content = %{
      "meta" => %{"body" => "<p>a</p>", "blocks" => "<p>b</p>"},
      "sections" => [%{"_key" => "s1", "body" => "<p>c</p>"}],
      "cards" => [%{"_type" => "card", "_key" => "c1", "blocks" => "<p>d</p>"}],
      "pic" => %{"url" => "https://example.test/a.png", "body" => "<p>e</p>"}
    }

    assert refused_paths(create(c.id, content)) == [
             ~s(cards[_key=="c1"].blocks),
             "meta.blocks",
             "meta.body",
             "pic.body",
             ~s(sections[_key=="s1"].body)
           ]
  end

  test "a top-level body keeps the legacy rule; a nested block-editor field is not PT", c do
    resp = create(c.id, %{"body" => "<p>legacy</p>", "meta" => %{"doc" => "<p>pd</p>"}})
    assert resp.status == 200, "got #{resp.status} #{resp.resp_body}"
  end

  test "the census counts the nested body and blocks fields the rule refuses", c do
    {:ok, _} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => "drafts." <> c.id,
          "body" => "<p>top</p>",
          "meta" => %{"body" => "<p>a</p>", "blocks" => "<p>b</p>", "doc" => "<p>pd</p>"},
          "sections" => [%{"_key" => "s1", "body" => "<p>c</p>"}],
          "cards" => [%{"_type" => "card", "_key" => "c1", "blocks" => "<p>d</p>"}],
          "pic" => %{"url" => "https://example.test/a.png", "body" => "<p>e</p>"}
        },
        @dataset,
        workspace_id: c.ws_id
      )

    counted = for %{type: @type_name, field: field} <- HtmlRichText.census(), do: field

    assert Enum.sort(counted) ==
             ["cards[].blocks", "meta.blocks", "meta.body", "pic.body", "sections[].body"]
  end
end
