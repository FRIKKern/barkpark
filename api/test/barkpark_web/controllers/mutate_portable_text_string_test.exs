defmodule BarkparkWeb.MutatePortableTextStringTest do
  @moduledoc """
  Owner 2026-12-06 (task-d15c95c3588a7105): `POST /v1/data/mutate` refuses a
  plain string (HTML) in a Portable Text `richText` field with a 422 that
  names the field. Before, `create`, `createOrReplace` and a `patch` `set`
  stored the string as it came, and a `set` replaced stored blocks with it.

  The arms:

    * REFUSED — a create, createOrReplace or patch set of `"<p>hi</p>"` in
      a Portable Text field: 422 `validation_failed`, `details.<field>`, and
      the stored row is unchanged.
    * KEPT — blocks in the field, a string in a `string` / `text` field, a
      blank string, and a field the schema declares PortableDoc.
    * LEGACY — a document that already holds an HTML string (written before
      this rule) can still be patched on its other fields, and re-sent whole
      with the same string.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, TenancyFixtures}

  @dataset "test"
  @token "barkpark-test-pt-string-writer"
  @type_name "ptStringPost"
  @blocks [
    %{
      "_type" => "block",
      "_key" => "b1",
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => "s1", "text" => "hi", "marks" => []}]
    }
  ]

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(@token, "pt-string-writer", @dataset, ["read", "write"], ws_id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "PT string post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "kicker", "type" => "string"},
            %{"name" => "summary", "type" => "text"},
            %{"name" => "intro", "type" => "richText"},
            %{"name" => "canvas", "type" => "richText", "format" => "portableDoc"}
          ]
        },
        @dataset,
        workspace_id: ws_id
      )

    %{ws_id: ws_id, id: "pt-string-#{System.unique_integer([:positive])}"}
  end

  defp mutate(mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp doc(id, content), do: Map.merge(%{"_id" => id, "_type" => @type_name}, content)

  defp set(id, set),
    do: mutate([%{"patch" => %{"id" => "drafts." <> id, "type" => @type_name, "set" => set}}])

  defp stored(id, ws_id) do
    case Content.get_document("drafts." <> id, @type_name, @dataset, workspace_id: ws_id) do
      {:ok, doc} -> doc.content
      _ -> nil
    end
  end

  defp assert_refused(resp, field) do
    assert resp.status == 422, "expected 422, got #{resp.status} #{resp.resp_body}"
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "validation_failed"
    messages = error["details"][field]
    assert is_list(messages) and length(messages) == 1, "details: #{inspect(error["details"])}"
    [message] = messages
    assert message =~ "Portable Text"
    assert message =~ "array of blocks"
  end

  defp assert_ok(resp), do: assert(resp.status == 200, "got #{resp.status} #{resp.resp_body}")

  test "create with a string in a Portable Text field is refused; with blocks it is stored", c do
    assert_refused(mutate([%{"create" => doc(c.id, %{"intro" => "<p>hi</p>"})}]), "intro")
    assert stored(c.id, c.ws_id) == nil

    assert_ok(mutate([%{"create" => doc(c.id, %{"intro" => @blocks})}]))
    assert stored(c.id, c.ws_id)["intro"] == @blocks
  end

  test "createOrReplace with a string in a Portable Text field is refused", c do
    assert_refused(
      mutate([%{"createOrReplace" => doc(c.id, %{"intro" => "<p>hi</p>"})}]),
      "intro"
    )

    assert stored(c.id, c.ws_id) == nil
  end

  test "patch set of a string over stored blocks is refused and the blocks stay", c do
    assert_ok(mutate([%{"create" => doc(c.id, %{"intro" => @blocks})}]))

    assert_refused(set(c.id, %{"intro" => "<p>hi</p>"}), "intro")
    assert stored(c.id, c.ws_id)["intro"] == @blocks
  end

  test "strings in other fields, a blank string and a PortableDoc field are kept", c do
    content = %{
      "kicker" => "<b>T</b>",
      "summary" => "<p>plain text field</p>",
      "intro" => "",
      "canvas" => "<p>not Portable Text</p>"
    }

    assert_ok(mutate([%{"create" => doc(c.id, content)}]))
    assert Map.take(stored(c.id, c.ws_id), Map.keys(content)) == content
  end

  test "a document that already holds an HTML string still takes other writes", c do
    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => "drafts." <> c.id, "title" => "Old", "intro" => "<p>legacy</p>"},
        @dataset,
        workspace_id: c.ws_id
      )

    assert_ok(set(c.id, %{"title" => "New"}))
    assert_ok(mutate([%{"createOrReplace" => doc(c.id, %{"intro" => "<p>legacy</p>"})}]))
    assert stored(c.id, c.ws_id)["intro"] == "<p>legacy</p>"

    assert_refused(set(c.id, %{"intro" => "<p>changed</p>"}), "intro")
  end

  # A bound block (`fieldName` + `value`) in `blocks` is copied into its
  # field when the document is stored, so its string is the field's.
  test "a string sent as a bound block's value is refused, on create and on patch set", c do
    bound = %{"id" => "k1", "type" => "field-text", "fieldName" => "intro", "value" => "<p>x</p>"}

    assert_refused(mutate([%{"create" => doc(c.id, %{"blocks" => [bound]})}]), "intro")
    assert stored(c.id, c.ws_id) == nil

    assert_ok(mutate([%{"create" => doc(c.id, %{"title" => "t"})}]))
    assert_refused(set(c.id, %{"blocks" => [bound]}), "intro")
    refute is_binary(stored(c.id, c.ws_id)["intro"])

    assert_ok(set(c.id, %{"blocks" => [%{bound | "value" => @blocks}]}))
    assert stored(c.id, c.ws_id)["intro"] == @blocks
  end

  test "the document block ops door answers the same 422, naming the field", c do
    bound = %{"id" => "k1", "type" => "field-text", "fieldName" => "intro", "value" => @blocks}
    assert_ok(mutate([%{"create" => doc(c.id, %{"blocks" => [bound]})}]))

    {:ok, draft} =
      Content.get_document("drafts." <> c.id, @type_name, @dataset, workspace_id: c.ws_id)

    op = %{"op" => "patch-block", "id" => "k1", "patch" => %{"value" => "<p>via ops</p>"}}

    resp =
      scoped_conn()
      |> put_req_header("authorization", "Bearer #{@token}")
      |> put_req_header("content-type", "application/json")
      |> post(
        "/v1/data/doc/#{@dataset}/#{@type_name}/#{c.id}/ops",
        Jason.encode!(%{"op" => op, "ifRev" => draft.rev})
      )

    assert_refused(resp, "intro")
    assert stored(c.id, c.ws_id)["intro"] == @blocks
  end
end
