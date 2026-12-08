defmodule BarkparkWeb.MutatePortableTextNestedTest do
  @moduledoc """
  task-9dabc249e8881015: `/v1` refuses a plain string in a Portable Text
  `richText` field nested in a `composite` or an `arrayOf`, as it does at the
  top (`Barkpark.Content.PortableTextStrings`), with a 422 whose `details`
  key is the field's patch path. The census counts the same nested fields
  (`Barkpark.Content.ShapeMigrations.HtmlRichText`).
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.ShapeMigrations.HtmlRichText

  @dataset "test"
  @token "barkpark-test-pt-nested-writer"
  @type_name "ptNestedPost"
  @blocks [
    %{
      "_type" => "block",
      "_key" => "b1",
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => "s1", "text" => "hi", "marks" => []}]
    }
  ]

  @fields [
    %{"name" => "title", "type" => "string"},
    %{
      "name" => "meta",
      "type" => "composite",
      "fields" => [
        %{"name" => "label", "type" => "string"},
        %{"name" => "inner", "type" => "richText"}
      ]
    },
    %{
      "name" => "items",
      "type" => "arrayOf",
      "of" => %{"type" => "composite", "fields" => [%{"name" => "inner", "type" => "richText"}]}
    },
    %{
      "name" => "cards",
      "type" => "arrayOf",
      "of" => [
        %{
          "name" => "card",
          "type" => "composite",
          "fields" => [%{"name" => "text", "type" => "richText"}]
        }
      ]
    }
  ]

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(@token, "pt-nested-writer", @dataset, ["read", "write"], ws_id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "PT nested",
          "visibility" => "public",
          "fields" => @fields
        },
        @dataset,
        workspace_id: ws_id
      )

    %{ws_id: ws_id, id: "pt-nested-#{System.unique_integer([:positive])}"}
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

  test "create with a string in a richText nested in an object is refused, naming meta.inner",
       c do
    assert refused_paths(create(c.id, %{"meta" => %{"label" => "L", "inner" => "<p>x</p>"}})) ==
             ["meta.inner"]

    assert stored(c.id, c.ws_id) == nil
  end

  test "a string in an array item's richText is refused, naming the item by _key or index", c do
    content = %{
      "items" => [%{"_key" => "k1", "inner" => "<p>x</p>"}, %{"inner" => "<p>y</p>"}],
      "cards" => [%{"_type" => "card", "_key" => "c1", "text" => "<p>z</p>"}]
    }

    assert refused_paths(create(c.id, content)) ==
             [~s(cards[_key=="c1"].text), "items[1].inner", ~s(items[_key=="k1"].inner)]
  end

  test "patch set refuses a nested string, by path or by the whole object", c do
    assert_ok(create(c.id, %{"meta" => %{"inner" => @blocks}}))

    assert refused_paths(set(c.id, %{"meta.inner" => "<p>x</p>"})) == ["meta.inner"]
    assert refused_paths(set(c.id, %{"meta" => %{"inner" => "<p>x</p>"}})) == ["meta.inner"]
    assert stored(c.id, c.ws_id)["meta"]["inner"] == @blocks
  end

  test "blocks, a string in a nested string field and a blank string are kept", c do
    content = %{
      "meta" => %{"label" => "<b>label</b>", "inner" => @blocks},
      "items" => [%{"_key" => "k1", "inner" => @blocks}, %{"_key" => "k2", "inner" => " "}]
    }

    assert_ok(create(c.id, content))
    assert Map.take(stored(c.id, c.ws_id), ["meta", "items"]) == content
  end

  test "a nested string stored before the rule stays writable; the census counts it", c do
    {:ok, _} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "Old",
          "meta" => %{"inner" => "<p>legacy</p>"},
          "items" => [%{"_key" => "k1", "inner" => "<p>item</p>"}]
        },
        @dataset,
        workspace_id: c.ws_id
      )

    assert_ok(set(c.id, %{"title" => "New"}))
    assert_ok(set(c.id, %{"meta.label" => "L"}))
    assert refused_paths(set(c.id, %{"meta.inner" => "<p>changed</p>"})) == ["meta.inner"]

    # The census names the fields the rule names, by their schema path.
    counted =
      for %{type: @type_name, field: field} <- HtmlRichText.census(), do: field

    assert Enum.sort(counted) == ["items[].inner", "meta.inner"]

    rows = for %{doc_id: "drafts." <> id} = row <- HtmlRichText.dry_run(), id == c.id, do: row
    assert Enum.sort(Enum.map(rows, & &1.path)) == [~s(items[_key=="k1"].inner), "meta.inner"]
    assert Enum.all?(rows, &match?([%{"_type" => "block"} | _], &1.to))
  end

  test "the convert turns nested strings into blocks and leaves the rest", c do
    {:ok, before} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => "drafts." <> c.id,
          "meta" => %{"label" => "<b>keep</b>", "inner" => "<p>Hello</p>"},
          "items" => [%{"_key" => "k1", "inner" => @blocks}]
        },
        @dataset,
        workspace_id: c.ws_id
      )

    assert HtmlRichText.run(apply: true).applied?

    content = stored(c.id, c.ws_id)

    assert content["meta"] == %{
             "label" => "<b>keep</b>",
             "inner" => PortableText.from_html("<p>Hello</p>")
           }

    assert content["items"] == before.content["items"]
  end
end
