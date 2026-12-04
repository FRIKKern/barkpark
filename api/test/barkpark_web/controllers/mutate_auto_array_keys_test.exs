defmodule BarkparkWeb.MutateAutoArrayKeysTest do
  @moduledoc """
  `autoGenerateArrayKeys=true` (query or body), as @sanity/client sends it:
  every keyless object item in an array of a created document, or of a patch's
  set / setIfMissing / insert value, gets a unique `_key` before the batch
  runs. A key already sent is kept, a scalar item is never keyed, and without
  the flag nothing is added.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content

  @ds "production"

  setup do
    token = "barkpark-dev-token-autokeys-#{System.unique_integer([:positive])}"

    Auth.create_token(
      token,
      "dev",
      "mutate-auto-array-keys",
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    type = "autokeys_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => "Auto keys", "visibility" => "public", "fields" => []},
        @ds
      )

    %{token: token, type: type}
  end

  defp mutate(ctx, body, query \\ "") do
    ctx.conn
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@ds}#{query}", Jason.encode!(body))
  end

  defp create(ctx, id) do
    %{
      "mutations" => [
        %{
          "createOrReplace" => %{
            "_id" => id,
            "_type" => ctx.type,
            "items" => [%{"label" => "a"}, %{"_key" => "kept", "label" => "b"}, %{"label" => "c"}],
            "tags" => ["x", "y"],
            "rows" => [%{"cells" => [%{"text" => "hi"}]}]
          }
        }
      ]
    }
  end

  defp content(ctx, id) do
    {:ok, doc} = Content.get_document("drafts." <> id, ctx.type, @ds)
    doc.content
  end

  defp unknown_key_warnings(resp) do
    resp.resp_body
    |> Jason.decode!()
    |> Map.get("warnings", [])
    |> Enum.filter(&(&1["code"] == "mutate.unknown_key"))
  end

  defp keys(list), do: Enum.map(list, & &1["_key"])

  test "?autoGenerateArrayKeys=true keys keyless array objects and keeps sent keys", ctx do
    id = "autokeys-on-#{System.unique_integer([:positive])}"
    resp = mutate(ctx, create(ctx, id), "?autoGenerateArrayKeys=true")
    assert resp.status == 200
    assert unknown_key_warnings(resp) == []

    c = content(ctx, id)
    [k1, "kept", k3] = keys(c["items"])
    assert is_binary(k1) and is_binary(k3) and k1 != "" and k3 != ""
    assert Enum.uniq([k1, "kept", k3]) == [k1, "kept", k3]
    assert c["tags"] == ["x", "y"]
    [row] = c["rows"]
    assert is_binary(row["_key"])
    assert [%{"_key" => cell_key}] = row["cells"]
    assert is_binary(cell_key)
  end

  test "the body flag keys patch insert and set items too, with no unknown-key warning", ctx do
    id = "autokeys-patch-#{System.unique_integer([:positive])}"
    assert mutate(ctx, create(ctx, id), "?autoGenerateArrayKeys=true").status == 200
    before = keys(content(ctx, id)["items"])

    patch = %{
      "id" => id,
      "type" => ctx.type,
      "insert" => %{"after" => "items[-1]", "items" => [%{"label" => "d"}]},
      "set" => %{"links" => [%{"href" => "/a"}]}
    }

    resp = mutate(ctx, %{"mutations" => [%{"patch" => patch}], "autoGenerateArrayKeys" => true})
    assert resp.status == 200
    assert unknown_key_warnings(resp) == []

    c = content(ctx, id)
    [_, _, _, new_key] = keys(c["items"])
    assert Enum.take(keys(c["items"]), 3) == before
    assert is_binary(new_key) and new_key not in before
    assert [%{"_key" => link_key, "href" => "/a"}] = c["links"]
    assert is_binary(link_key)
  end

  test "without the flag nothing is keyed", ctx do
    id = "autokeys-off-#{System.unique_integer([:positive])}"
    assert mutate(ctx, create(ctx, id)).status == 200

    c = content(ctx, id)
    assert keys(c["items"]) == [nil, "kept", nil]
    refute Map.has_key?(hd(c["rows"]), "_key")
  end

  test "a flag that is not a boolean is refused", ctx do
    id = "autokeys-bad-#{System.unique_integer([:positive])}"
    resp = mutate(ctx, create(ctx, id), "?autoGenerateArrayKeys=yes")
    assert resp.status == 400
    assert %{"error" => %{"code" => "malformed"}} = Jason.decode!(resp.resp_body)
  end
end
