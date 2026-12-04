defmodule BarkparkWeb.MutateAutoArrayKeysTest do
  @moduledoc """
  `autoGenerateArrayKeys=true` on the Sanity mutate route: every keyless object
  item of an array in a created document, or in a patch's `set`,
  `setIfMissing` and `insert` items, is stored with a unique `_key`. An
  existing `_key` is kept, a scalar item never gets one, and without the flag
  nothing is added.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @row %{"type" => "object", "fields" => [%{"name" => "label", "type" => "string"}]}

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "maak-ws-#{suffix}", name: "Array keys"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "note",
          "title" => "Note",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "rows", "type" => "array", "of" => [@row]},
            %{"name" => "extra", "type" => "array", "of" => [@row]},
            %{"name" => "more", "type" => "array", "of" => [@row, %{"type" => "string"}]},
            %{"name" => "tags", "type" => "array", "of" => [%{"type" => "string"}]}
          ]
        },
        @dataset,
        scope
      )

    raw = "maak-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "maak", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, scope: scope, raw: raw}
  end

  defp mutate(ctx, body, query \\ "") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/w/#{ctx.slug}/p/default/v2025-02-19/data/mutate/#{@dataset}#{query}",
      Jason.encode!(body)
    )
  end

  defp stored(id, scope) do
    {:ok, doc} = Content.get_document(id, "note", @dataset, scope)
    doc.content
  end

  defp unknown_key_warnings(resp) do
    resp.resp_body
    |> Jason.decode!()
    |> Map.get("warnings", [])
    |> Enum.filter(&(&1["code"] == "mutate.unknown_key"))
  end

  defp doc(id) do
    %{
      "_id" => id,
      "_type" => "note",
      "title" => "t",
      "rows" => [%{"label" => "a"}, %{"label" => "b"}, %{"_key" => "kept", "label" => "c"}],
      "tags" => ["x", "y"]
    }
  end

  test "?autoGenerateArrayKeys=true keys every keyless array object of a create", ctx do
    body = %{"mutations" => [%{"create" => doc("k1")}]}
    resp = mutate(ctx, body, "?autoGenerateArrayKeys=true")

    assert resp.status == 200, resp.resp_body
    assert unknown_key_warnings(resp) == []

    content = stored("k1", ctx.scope)
    keys = Enum.map(content["rows"], & &1["_key"])
    assert Enum.all?(keys, &(is_binary(&1) and &1 != ""))
    assert length(Enum.uniq(keys)) == 3
    assert List.last(keys) == "kept"
    assert content["tags"] == ["x", "y"]
  end

  test "the body flag keys createOrReplace and gives no unknown-key warning", ctx do
    body = %{"mutations" => [%{"createOrReplace" => doc("k2")}], "autoGenerateArrayKeys" => true}
    resp = mutate(ctx, body)

    assert resp.status == 200, resp.resp_body
    assert unknown_key_warnings(resp) == []
    assert Enum.all?(stored("k2", ctx.scope)["rows"], &is_binary(&1["_key"]))
  end

  test "patch set, setIfMissing and insert items are keyed; existing keys kept", ctx do
    seed = Map.put(doc("k3"), "rows", [%{"_key" => "r0", "label" => "first"}])
    assert mutate(ctx, %{"mutations" => [%{"create" => seed}]}).status == 200

    patch = %{
      "id" => "k3",
      "insert" => %{"after" => "rows[-1]", "items" => [%{"label" => "i1"}, %{"label" => "i2"}]},
      "setIfMissing" => %{"extra" => [%{"label" => "e"}]},
      "set" => %{"more" => [%{"label" => "m"}, "plain"]}
    }

    resp = mutate(ctx, %{"mutations" => [%{"patch" => patch}]}, "?autoGenerateArrayKeys=true")
    assert resp.status == 200, resp.resp_body

    content = stored("k3", ctx.scope)
    [first | inserted] = content["rows"]
    assert first["_key"] == "r0"
    assert Enum.map(inserted, & &1["label"]) == ["i1", "i2"]
    assert inserted |> Enum.map(& &1["_key"]) |> Enum.uniq() |> length() == 2
    assert Enum.all?(inserted, &is_binary(&1["_key"]))
    assert [%{"_key" => k}] = content["extra"]
    assert is_binary(k)
    assert [%{"_key" => m}, "plain"] = content["more"]
    assert is_binary(m)
  end

  test "control: without the flag no _key is added", ctx do
    resp = mutate(ctx, %{"mutations" => [%{"create" => doc("k4")}]})

    assert resp.status == 200, resp.resp_body

    assert Enum.map(stored("k4", ctx.scope)["rows"], & &1["_key"]) == [nil, nil, "kept"]
  end
end
