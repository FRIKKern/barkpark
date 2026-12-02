defmodule BarkparkWeb.GroqParamShapeTest do
  @moduledoc """
  A GROQ `$name` parameter must be JSON text. Plug reads `$a[b]=1` as a map
  and `$a[]=1&$a[]=2` as a list: the query route and listen answer 400
  naming `$a`, never a 500 or a silently joined value. A POST `params` that
  is there but not an object is a 400 naming `$params`, never a query run
  with no params.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "groq_shape_ds"
  @base "/w/groq-shape/p/site/v2025-02-19/data"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "groq-shape", name: "GROQ shape"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "post", "visibility" => "public", "fields" => []},
        @dataset,
        scope
      )

    {:ok, _} = Content.create_document("post", %{"_id" => "p1", "s" => "x"}, @dataset, scope)
    {:ok, _} = Content.publish_document("p1", "post", @dataset, scope)

    token = "groq-shape-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "groq shape", @dataset, ["read", "write"], ws.id)
    %{token: token}
  end

  defp get_raw(token, route, query_string) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("#{@base}/#{route}/#{@dataset}?" <> query_string)
  end

  defp post_query(token, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post("#{@base}/query/#{@dataset}", Jason.encode!(body))
  end

  @query URI.encode_www_form(~s(*[_type == "post" && s == $a]._id))

  for {label, shape} <- [{"a map", "%24a%5Bb%5D=1"}, {"a list", "%24a%5B%5D=1&%24a%5B%5D=2"}] do
    test "a $param sent as #{label} is a 400 naming $a on query and listen", %{token: t} do
      for route <- ["query", "listen"] do
        conn = get_raw(t, route, "query=#{@query}&" <> unquote(shape))
        body = json_response(conn, 400)
        assert body["error"]["details"]["parameter"] == "$a", route
      end
    end
  end

  test "a POST params that is not an object is a 400 naming $params", %{token: t} do
    for params <- [[1], 5, nil] do
      body = t |> post_query(%{query: "*[s == $s]._id", params: params}) |> json_response(400)
      assert body["error"]["details"]["parameter"] == "$params"
    end
  end

  test "a POST params object still runs", %{token: t} do
    body = t |> post_query(%{query: "*[s == $s]._id", params: %{s: "x"}}) |> json_response(200)
    assert body["result"] == ["p1"]
  end
end
