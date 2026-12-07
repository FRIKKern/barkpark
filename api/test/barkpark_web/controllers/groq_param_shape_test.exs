defmodule BarkparkWeb.GroqParamShapeTest do
  @moduledoc """
  A GROQ `$name` parameter Plug read as a map (`$a[b]=1`) or a list
  (`$a[]=1&$a[]=2`) is refused with a 400 naming `$a`, on the query route and
  on listen (before the stream opens); a POST `params` that is not an object
  is refused naming `$params`, never run as no params.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "groq_shape_ds"
  @base "/w/groq-shape/p/site/v2025-02-19/data"
  @query ~s'*[_type == "post" && title == $a]._id'

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "groq-shape", name: "GROQ shape"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    token = "groq-shape-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "groq shape", @dataset, ["read", "write"], ws.id)
    %{token: token}
  end

  defp get_raw(token, route, extra) do
    qs = Plug.Conn.Query.encode(%{"query" => @query}) <> "&" <> extra

    accept = if route == "listen", do: "text/event-stream", else: "application/json"

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("accept", accept)
    |> get("#{@base}/#{route}/#{@dataset}?#{qs}")
  end

  defp post_json(token, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post("#{@base}/query/#{@dataset}", body)
  end

  for {label, extra} <- [{"a map", "$a[b]=1"}, {"a list", "$a[]=1&$a[]=2"}],
      route <- ["query", "listen"] do
    test "#{route}: a $a sent as #{label} is a 400 naming $a", %{token: t} do
      conn = get_raw(t, unquote(route), unquote(extra))

      assert conn.status == 400
      assert [type | _] = get_resp_header(conn, "content-type")
      assert type =~ "application/json"
      assert Jason.decode!(conn.resp_body)["error"]["details"]["parameter"] == "$a"
    end
  end

  for {label, params} <- [{"a list", "[1]"}, {"a number", "5"}, {"null", "null"}] do
    test "POST params as #{label} is a 400 naming $params", %{token: t} do
      body = ~s'{"query": #{Jason.encode!(@query)}, "params": #{unquote(params)}}'
      bad = t |> post_json(body) |> json_response(400)
      assert bad["error"]["details"]["parameter"] == "$params"
    end
  end

  test "POST params as an object still runs", %{token: t} do
    body = Jason.encode!(%{"query" => @query, "params" => %{"a" => "x"}})
    assert t |> post_json(body) |> json_response(200) |> Map.get("result") == []
  end
end
