defmodule BarkparkWeb.QueryParamShapeTest do
  @moduledoc """
  A list- or map-shaped `?fields` or `?order` on the document read routes is
  a `malformed` 400 naming the parameter, as owner ruling #53 already does for
  `?expand`, `?limit` and `?offset`. Before, `?fields[]=title` answered whole
  documents and `?order[]=title:asc` sorted by update time.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content

  @ds "query_param_shape_test"

  setup do
    Auth.create_token("barkpark-dev-token", "dev", "test", ["read", "write", "admin"])

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "string"}
          ]
        },
        @ds
      )

    {:ok, _} =
      Content.create_document("post", %{"_id" => "p1", "title" => "Hello", "body" => "Long"}, @ds)

    {:ok, _} = Content.publish_document("p1", "post", @ds)
    :ok
  end

  defp error!(resp, status), do: json_response(resp, status)["error"]

  describe "GET /v1/data/query" do
    test "fields[]=title is a 400 naming fields", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?fields[]=title") |> error!(400)
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "fields"
      assert err["details"]["received"] == ["title"]
    end

    test "order[]=title:asc is a 400 naming order", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?order[]=title:asc") |> error!(400)
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "order"
    end

    test "a map-shaped order is refused too", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?order[title]=asc") |> error!(400)
      assert err["details"]["parameter"] == "order"
    end

    test "fields=title still projects", %{conn: conn} do
      body = conn |> get("/v1/data/query/#{@ds}/post?fields=title") |> json_response(200)
      [doc] = body["result"]["documents"]
      assert doc["title"] == "Hello"
      refute Map.has_key?(doc, "body")
    end
  end

  describe "GET /v1/data/doc" do
    test "fields[]=title is a 400 naming fields", %{conn: conn} do
      err = conn |> get("/v1/data/doc/#{@ds}/post/p1?fields[]=title") |> error!(400)
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "fields"
    end

    test "fields=title still projects", %{conn: conn} do
      body = conn |> get("/v1/data/doc/#{@ds}/post/p1?fields=title") |> json_response(200)
      assert body["result"]["title"] == "Hello"
      refute Map.has_key?(body["result"], "body")
    end
  end
end
