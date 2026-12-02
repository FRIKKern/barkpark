defmodule BarkparkWeb.GroqParamShapeTest do
  @moduledoc """
  A GROQ `$name` sent as a map (`?$a[b]=1`) or a list (`?$a[]=1&$a[]=2`), and a
  POST `params` that is not an object, answer 400 on the query route and on
  listen: never a 500, a value read as joined text, or a query run with no
  params. Fixtures are synthetic.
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

    {:ok, _} = Content.upsert_document("post", %{"_id" => "p1"}, @dataset, scope)

    token = "groq-shape-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "groq shape", @dataset, ["read", "write"], ws.id)
    %{token: token}
  end

  defp get_raw(token, route, extra) do
    qs = URI.encode_query(%{"query" => ~s|*[_type == "post" && _id == $a]|}) <> "&" <> extra

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("#{@base}/#{route}/#{@dataset}?#{qs}")
  end

  defp post_query(token, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post("#{@base}/query/#{@dataset}", Jason.encode!(body))
  end

  for route <- ["query", "listen"], extra <- ["$a[b]=1", "$a[]=1&$a[]=2"] do
    test "#{route} refuses #{extra} with a 400 naming $a", %{token: token} do
      conn = get_raw(token, unquote(route), unquote(extra))

      assert conn.status == 400
      body = Jason.decode!(conn.resp_body)
      assert body["error"]["code"] == "malformed"
      assert body["error"]["details"]["parameter"] == "$a"
    end
  end

  for params <- [[1], 5, nil] do
    test "POST params #{inspect(params)} is a 400 naming $params", %{token: token} do
      body =
        token
        |> post_query(%{"query" => "*[_id == $s]", "params" => unquote(params)})
        |> json_response(400)

      assert body["error"]["details"]["parameter"] == "$params"
    end
  end

  test "POST params as an object still answers 200", %{token: token} do
    body =
      token
      |> post_query(%{"query" => "*[_id == $s]._id", "params" => %{"s" => "x"}})
      |> json_response(200)

    assert body["result"] == []
  end

  test "GET $a as a JSON string still answers 200", %{token: token} do
    assert token |> get_raw("query", "$a=%22p1%22") |> json_response(200)
  end
end
