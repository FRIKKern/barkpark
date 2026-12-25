defmodule BarkparkWeb.MutateAutoArrayKeysTest do
  @moduledoc """
  `autoGenerateArrayKeys=true` (query or body), as @sanity/client sends it:
  every keyless object in an array of a created document, or of a patch's
  set/setIfMissing/insert value, gets a random `_key`. Sent keys stay, scalars
  are never keyed, and without the flag nothing is added. Both mutate routes
  share `MutateController.mutate/2`; this drives the `/v1` door.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Content

  @dataset "test"

  setup %{conn: conn} do
    # This test's own token: a shared one queues the async files (gh-36553).
    token = "auto-array-keys-#{System.unique_integer([:positive])}"

    Barkpark.Auth.create_token(
      token,
      "dev",
      "test",
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    Content.upsert_schema(
      %{"name" => "post", "title" => "Post", "visibility" => "public", "fields" => []},
      @dataset
    )

    {:ok, conn: put_req_header(conn, "authorization", "Bearer " <> token)}
  end

  defp mutate(conn, body, query \\ "") do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}#{query}", Jason.encode!(body))
  end

  defp content(id) do
    {:ok, doc} = Content.get_document("drafts." <> id, "post", @dataset)
    doc.content
  end

  defp unknown_key_warnings(resp) do
    resp.resp_body
    |> Jason.decode!()
    |> Map.get("warnings", [])
    |> Enum.filter(&(&1["code"] == "mutate.unknown_key"))
  end

  defp new_id, do: "auto-keys-#{System.unique_integer([:positive])}"

  defp create(id) do
    %{
      "create" => %{
        "_id" => id,
        "_type" => "post",
        "title" => "T",
        "links" => [
          %{"label" => "a", "tags" => [%{"name" => "x"}]},
          %{"_key" => "keep", "label" => "b"},
          %{"label" => "c"}
        ],
        "words" => ["one", "two"]
      }
    }
  end

  defp assert_keyed(items) do
    keys = Enum.map(items, & &1["_key"])
    assert Enum.all?(keys, &(is_binary(&1) and &1 != "")), inspect(items)
    assert keys == Enum.uniq(keys)
    keys
  end

  test "?autoGenerateArrayKeys=true keys every keyless array object of a create", %{conn: conn} do
    id = new_id()
    resp = mutate(conn, %{"mutations" => [create(id)]}, "?autoGenerateArrayKeys=true")

    assert resp.status == 200, resp.resp_body
    assert unknown_key_warnings(resp) == []

    stored = content(id)
    assert [_, "keep", _] = assert_keyed(stored["links"])
    assert_keyed(hd(stored["links"])["tags"])
    assert stored["words"] == ["one", "two"]
  end

  test "the body flag keys patch set, setIfMissing and insert items, and is no unknown key",
       %{conn: conn} do
    id = new_id()
    assert mutate(conn, %{"mutations" => [create(id)]}).status == 200

    patch = %{
      "id" => id,
      "type" => "post",
      "set" => %{"gallery" => [%{"url" => "a.png"}, %{"url" => "b.png"}]},
      "setIfMissing" => %{"related" => [%{"ref" => "r1"}]},
      "insert" => %{"after" => "links[-1]", "items" => [%{"label" => "new"}, "plain"]}
    }

    resp = mutate(conn, %{"mutations" => [%{"patch" => patch}], "autoGenerateArrayKeys" => true})

    assert resp.status == 200, resp.resp_body
    assert unknown_key_warnings(resp) == []

    stored = content(id)
    assert_keyed(stored["gallery"])
    assert_keyed(stored["related"])
    assert %{"label" => "new", "_key" => key} = Enum.at(stored["links"], 3)
    assert is_binary(key) and key != ""
    assert List.last(stored["links"]) == "plain"
    assert Enum.at(stored["links"], 1)["_key"] == "keep"
  end

  test "control: without the flag no _key is added", %{conn: conn} do
    id = new_id()
    assert mutate(conn, %{"mutations" => [create(id)]}).status == 200

    stored = content(id)
    assert Enum.map(stored["links"], & &1["_key"]) == [nil, "keep", nil]
    refute Map.has_key?(hd(hd(stored["links"])["tags"]), "_key")
  end
end
