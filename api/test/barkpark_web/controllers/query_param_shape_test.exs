defmodule BarkparkWeb.QueryParamShapeTest do
  @moduledoc """
  A list-shaped `?fields[]=title` or `?order[]=title:asc` on the document
  read routes is a 400 `malformed` naming the parameter (owner ruling #53,
  as for `?limit`, `?offset` and `?expand`). Before, the query route dropped
  both silently: whole documents instead of the projection, and the default
  update-time sort instead of the one asked for.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Content

  @ds "query_param_shape_test"

  setup do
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
      Content.upsert_schema(
        %{"name" => "secret", "title" => "Secret", "visibility" => "private", "fields" => []},
        @ds
      )

    {:ok, _} =
      Content.create_document("post", %{"_id" => "p1", "title" => "Hello", "body" => "b"}, @ds)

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
      assert err["message"] =~ "fields"
    end

    test "order[]=title:asc is a 400 naming order", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?order[]=title:asc") |> error!()
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "order"
      assert err["details"]["received"] == ["title:asc"]
    end

    test "the order hint gives an example the same endpoint accepts", %{conn: conn} do
      path = "/v1/data/query/#{@ds}/post"

      for query <- ["?order[]=title:asc", "?order[title]=asc"] do
        err = conn |> get(path <> query) |> error!()
        assert err["details"]["parameter"] == "order"
        assert [example] = Regex.run(~r/\?order=[\w:,]+/, err["hint"])

        body = conn |> get(path <> example) |> json_response(200)
        assert [%{"_id" => "p1"}] = body["result"]["documents"]
      end
    end

    test "a map-shaped fields is refused too", %{conn: conn} do
      err = conn |> get("/v1/data/query/#{@ds}/post?fields[a]=title") |> error!()
      assert err["details"]["parameter"] == "fields"
    end

    test "fields=title still projects and order=title:asc still sorts", %{conn: conn} do
      body =
        conn
        |> get("/v1/data/query/#{@ds}/post?fields=title&order=title:asc")
        |> json_response(200)

      [doc] = body["result"]["documents"]
      assert doc["title"] == "Hello"
      refute Map.has_key?(doc, "body")
    end

    test "an anonymous caller on a private type still gets 404, not the 400", %{conn: conn} do
      assert conn |> get("/v1/data/query/#{@ds}/secret?fields[]=title") |> json_response(404)
    end
  end

  describe "GET /v1/data/doc" do
    test "fields[]=title is a 400 naming fields", %{conn: conn} do
      err = conn |> get("/v1/data/doc/#{@ds}/post/p1?fields[]=title") |> error!()
      assert err["code"] == "malformed"
      assert err["details"]["parameter"] == "fields"
    end

    test "fields=title still projects", %{conn: conn} do
      doc = conn |> get("/v1/data/doc/#{@ds}/post/p1?fields=title") |> json_response(200)
      assert doc["result"]["title"] == "Hello"
      refute Map.has_key?(doc["result"], "body")
    end
  end
end
