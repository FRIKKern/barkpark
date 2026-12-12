defmodule BarkparkWeb.SchemaLiveEditDeprecatedTest do
  @moduledoc """
  gh-27014 / gh-26682: the Sanity document-type keys `liveEdit` and
  `deprecated: {reason}` are stored and served back by `GET /v1/schemas`, so a
  studio can drop the Publish button and hide a deprecated type from "Create
  new". A schema without them serves exactly what it did before.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Auth

  @admin_token "barkpark-dev-token-schema-live-edit"

  setup do
    Auth.create_token(@admin_token, "dev", "schema-live-edit-test", ["read", "write", "admin"])
    %{name: "kampanje_#{System.unique_integer([:positive])}"}
  end

  defp conn_with_token,
    do: scoped_conn() |> put_req_header("authorization", "Bearer " <> @admin_token)

  defp post_schema(body) do
    conn_with_token()
    |> put_req_header("content-type", "application/json")
    |> post(~p"/v1/schemas/test", Jason.encode!(body))
  end

  defp get_schema(name),
    do: json_response(get(conn_with_token(), "/v1/schemas/test/#{name}"), 200)

  defp schema(name, extra),
    do:
      Map.merge(
        %{
          "name" => name,
          "title" => "Kampanje",
          "fields" => [%{"name" => "t", "type" => "string"}]
        },
        extra
      )

  defp served(body), do: body["schema"] || body

  test "liveEdit and deprecated are served back as posted, with no advisory", %{name: name} do
    resp =
      post_schema(
        schema(name, %{"liveEdit" => true, "deprecated" => %{"reason" => "Use kampanje_v2"}})
      )

    assert resp.status in [200, 201], resp.resp_body
    refute resp.resp_body =~ "liveEdit` is not"
    refute resp.resp_body =~ "deprecated` is not"

    got = served(get_schema(name))
    assert got["liveEdit"] == true
    assert got["deprecated"] == %{"reason" => "Use kampanje_v2"}
  end

  test "a schema without them serves neither key and keeps its hash", %{name: name} do
    assert post_schema(schema(name, %{})).status in [200, 201]
    before = served(get_schema(name))
    refute Map.has_key?(before, "liveEdit")
    refute Map.has_key?(before, "deprecated")

    # Setting the defaults explicitly changes nothing a reader sees.
    resp = post_schema(schema(name, %{"liveEdit" => false, "deprecated" => nil}))
    assert resp.status in [200, 201]
    assert served(get_schema(name))["schemaHash"] == before["schemaHash"]
  end

  test "the snake_case spelling is accepted; turning liveEdit off drops the key", %{name: name} do
    assert post_schema(schema(name, %{"live_edit" => true})).status in [200, 201]
    assert served(get_schema(name))["liveEdit"] == true

    assert post_schema(schema(name, %{"liveEdit" => false})).status in [200, 201]
    refute Map.has_key?(served(get_schema(name)), "liveEdit")
  end

  test "deprecated must be {reason: text}", %{name: name} do
    for bad <- [
          true,
          "old",
          %{},
          %{"reason" => "  "},
          %{"reason" => 1},
          %{"reason" => "x", "y" => 1}
        ] do
      resp = post_schema(schema(name, %{"deprecated" => bad}))
      assert resp.status == 422, "#{inspect(bad)}: #{resp.resp_body}"
      assert resp.resp_body =~ "deprecated"
    end
  end
end
