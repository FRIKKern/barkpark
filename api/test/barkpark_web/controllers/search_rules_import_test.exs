defmodule BarkparkWeb.SearchRulesImportTest do
  @moduledoc """
  #23006 [1] over HTTP — `POST …/synonyms/import` on the documents and media
  search surfaces, flat and workspace-scoped. Body
  `{"format": "csv" | "json", "content": "<file text>"}`.
  """
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.TenancyFixtures,
    only: [create_workspace!: 0, create_project!: 1, ensure_default_scope!: 0]

  alias Barkpark.Auth
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Repo
  alias Barkpark.Search.Synonyms

  @ds "production"
  @csv "kind,from,to\none_way,roman,bok\ndecompound,barnebok,barne+bok\n"

  setup do
    ensure_default_scope!()
    ws = create_workspace!()
    proj = create_project!(ws)
    raw = "rules-import-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(raw, "rules import admin", @ds, ["read", "write", "admin"], ws.id)

    %{ws: ws, proj: proj, token: raw}
  end

  defp conn_for(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp import!(token, path, body), do: post(conn_for(token), path, body)

  for {surface, flat} <- [
        {"documents", "/v1/data/search/production/synonyms/import"},
        {"media", "/v1/media/production/search/synonyms/import"}
      ] do
    test "#{surface}: a CSV file imports into that surface of the token's workspace", %{
      ws: ws,
      token: token
    } do
      body = import!(token, unquote(flat), %{"format" => "csv", "content" => @csv})

      assert %{"result" => %{"synonyms" => 1, "decompounds" => 1, "created" => 2}} =
               json_response(body, 200)

      assert length(Synonyms.list(unquote(surface), @ds, ws.id)) == 2
      other = if unquote(surface) == "media", do: "documents", else: "media"
      assert Synonyms.list(other, @ds, ws.id) == []
    end

    test "#{surface}: the workspace-scoped URL imports JSON into the URL's workspace", %{
      ws: ws,
      proj: proj,
      token: token
    } do
      json =
        Jason.encode!(%{
          "decompounds" => [%{"compound" => "krimroman", "parts" => ["krim", "roman"]}]
        })

      path = "/w/#{ws.slug}/p/#{proj.slug}" <> unquote(flat)
      body = import!(token, path, %{"format" => "json", "content" => json})

      assert %{"result" => %{"decompounds" => 1, "created" => 1}} = json_response(body, 200)

      assert [%{kind: "decompound", to: "krim roman"}] =
               Synonyms.list(unquote(surface), @ds, ws.id)
    end

    test "#{surface}: a bad row is a 422 that lists it and writes nothing", %{
      ws: ws,
      token: token
    } do
      csv = "kind,from,to\none_way,roman,bok\ndecompound,barnebok,bok\n"
      body = import!(token, unquote(flat), %{"format" => "csv", "content" => csv})

      assert %{
               "error" => %{"code" => "validation_failed", "details" => %{"problems" => problems}}
             } =
               json_response(body, 422)

      assert problems == [%{"row" => 3, "message" => "a compound needs at least two parts"}]
      assert Synonyms.list(unquote(surface), @ds, ws.id) == []
    end

    test "#{surface}: a format that is not a string is a 422, not a crash", %{
      ws: ws,
      token: token
    } do
      for format <- [%{}, ["csv"], 1] do
        body = import!(token, unquote(flat), %{"format" => format, "content" => @csv})

        assert %{
                 "error" => %{
                   "code" => "validation_failed",
                   "details" => %{"problems" => [%{"message" => "format must be csv or json"}]}
                 }
               } = json_response(body, 422)
      end

      assert Synonyms.list(unquote(surface), @ds, ws.id) == []
    end

    test "#{surface}: a token without a workspace is refused" do
      raw = "tok-" <> Ecto.UUID.generate()

      {:ok, _} =
        %ApiToken{}
        |> ApiToken.changeset(%{
          token_hash: ApiToken.hash_token(raw),
          label: "nil-ws-admin",
          dataset: @ds,
          permissions: ["read", "write", "admin"],
          workspace_id: nil
        })
        |> Repo.insert()

      body = import!(raw, unquote(flat), %{"format" => "csv", "content" => @csv})
      assert %{"error" => %{"code" => "unprocessable"}} = json_response(body, 422)
      assert Synonyms.list(unquote(surface), @ds, nil) == []
    end
  end
end
