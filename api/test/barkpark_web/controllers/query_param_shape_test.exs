defmodule BarkparkWeb.QueryParamShapeTest do
  @moduledoc """
  A list-shaped `?fields[]=` or `?order[]=` on the document read routes is a
  400 `malformed` naming the parameter, like `?limit[]=` (owner ruling #53).
  Before, the list was ignored: whole documents came back, sorted by update
  time, as if the parameter had worked.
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
            %{"name" => "body", "type" => "text"}
          ]
        },
        @ds
      )

    {:ok, _} =
      Content.create_document(
        "post",
        %{"_id" => "p1", "title" => "Hello", "body" => "Words"},
        @ds
      )

    {:ok, _} = Content.publish_document("p1", "post", @ds)
    :ok
  end

  defp error!(resp), do: json_response(resp, 400)["error"]

  describe "GET /v1/data/query" do
    test "fields[]=title is a 400 naming fields", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?fields[]=title") |> error!()
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "fields"
      assert err["details"]["received"] == ["title"]
    end

    test "order[]=title:asc is a 400 naming order", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?order[]=title:asc") |> error!()
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "order"
    end

    test "a map-shaped fields is refused too", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?fields[a]=title") |> error!()
      assert err["details"]["parameter"] == "fields"
    end

    test "fields=title still projects", %{conn: conn} do
      %{"result" => %{"documents" => [doc]}} =
        conn |> get("/v1/data/query/#{@ds}/post?fields=title") |> json_response(200)

      assert doc["title"] == "Hello"
      refute Map.has_key?(doc, "body")
    end

    test "order=title:asc still sorts", %{conn: conn} do
      assert %{"result" => %{"documents" => [_]}} =
               conn |> get("/v1/data/query/#{@ds}/post?order=title:asc") |> json_response(200)
    end
  end

  describe "GET /v1/data/doc" do
    test "fields[]=title is a 400 naming fields", %{conn: conn} do
      err = conn |> get("/v1/data/doc/#{@ds}/post/p1?fields[]=title") |> error!()
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "fields"
    end

    test "fields=title still projects", %{conn: conn} do
      %{"result" => doc} =
        conn |> get("/v1/data/doc/#{@ds}/post/p1?fields=title") |> json_response(200)

      assert doc["title"] == "Hello"
      refute Map.has_key?(doc, "body")
    end
  end
end
