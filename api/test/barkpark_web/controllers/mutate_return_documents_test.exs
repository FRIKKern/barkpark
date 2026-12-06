defmodule BarkparkWeb.MutateReturnDocumentsTest do
  @moduledoc """
  `returnDocuments=false` (@sanity/client's flag) answers each mutate result as
  `{id, operation}` without the rendered document, on `/v1` and on the dated
  Sanity route, from the query string or the body. Without the flag, or with
  `true`, the document stays. The write happens either way.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "mrd-ws-#{suffix}", name: "Return docs"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "note",
          "title" => "Note",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    raw = "mrd-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "mrd", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, scope: scope, token: raw}
  end

  defp post_m(ctx, version, id, query, extra \\ %{}) do
    body = Map.merge(%{"mutations" => [%{"create" => note(id)}]}, extra)

    resp =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> ctx.token)
      |> put_req_header("content-type", "application/json")
      |> post(
        "/w/#{ctx.slug}/p/default/v#{version}/data/mutate/#{@dataset}#{query}",
        Jason.encode!(body)
      )

    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)["results"]
  end

  defp note(id), do: %{"_type" => "note", "_id" => id, "title" => "t"}

  defp written?(id, scope) do
    Enum.any?([id, "drafts." <> id], fn doc_id ->
      match?({:ok, %{doc_id: ^doc_id}}, Content.get_document(doc_id, "note", @dataset, scope))
    end)
  end

  defp uid(tag), do: "mrd-#{tag}-#{System.unique_integer([:positive])}"

  for version <- ["1", "2025-02-19"] do
    test "v#{version}: ?returnDocuments=false answers id and operation, no document", ctx do
      id = uid("off")

      assert [result] = post_m(ctx, unquote(version), id, "?returnDocuments=false")
      assert Map.keys(result) |> Enum.sort() == ["id", "operation"]
      assert result["operation"] == "create"
      assert result["id"] =~ id
      assert written?(id, ctx.scope)
    end

    test "v#{version}: returnDocuments false in the body drops the document too", ctx do
      id = uid("body")

      assert [result] = post_m(ctx, unquote(version), id, "", %{"returnDocuments" => false})
      refute Map.has_key?(result, "document")
      assert written?(id, ctx.scope)
    end

    test "v#{version}: without the flag or with true the document is present", ctx do
      for query <- ["", "?returnDocuments=true"] do
        id = uid("on")

        assert [result] = post_m(ctx, unquote(version), id, query)
        assert result["document"]["_id"] == result["id"], "query #{inspect(query)}"
        assert written?(id, ctx.scope)
      end
    end
  end
end
