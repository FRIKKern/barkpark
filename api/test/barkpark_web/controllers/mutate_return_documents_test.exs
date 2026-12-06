defmodule BarkparkWeb.MutateReturnDocumentsTest do
  @moduledoc """
  `returnDocuments=false` (@sanity/client's flag) answers each mutate result
  with `id` and `operation` only, no rendered document; without the flag, or
  with `true`, the document stays. The write happens either way. Checked on
  `/v1` and on the dated Sanity route.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "mrd-ws-#{suffix}", name: "Return documents"})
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

    {:ok, slug: ws.slug, scope: scope, raw: raw}
  end

  defp post_m(ctx, version, body, query) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/w/#{ctx.slug}/p/default/v#{version}/data/mutate/#{@dataset}#{query}",
      Jason.encode!(body)
    )
  end

  defp create(id), do: [%{"create" => %{"_type" => "note", "_id" => id, "title" => "t"}}]

  defp written?(id, scope) do
    Enum.any?([id, "drafts." <> id], fn doc_id ->
      match?({:ok, %{doc_id: ^doc_id}}, Content.get_document(doc_id, "note", @dataset, scope))
    end)
  end

  defp results(resp) do
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)["results"]
  end

  for version <- ["1", "2025-02-19"] do
    test "v#{version}: returnDocuments=false answers id and operation, no document", ctx do
      id = "mrd-off-#{System.unique_integer([:positive])}"

      body = %{"mutations" => create(id)}

      assert [result] = post_m(ctx, unquote(version), body, "?returnDocuments=false") |> results()

      assert Map.keys(result) |> Enum.sort() == ["id", "operation"]
      assert result["operation"] == "create"
      assert written?(id, ctx.scope)
    end

    test "v#{version}: returnDocuments false in the body drops the document too", ctx do
      id = "mrd-body-#{System.unique_integer([:positive])}"
      body = %{"mutations" => create(id), "returnDocuments" => false}

      assert [result] = post_m(ctx, unquote(version), body, "") |> results()
      refute Map.has_key?(result, "document")
      assert written?(id, ctx.scope)
    end

    test "v#{version}: without the flag, or with true, the document is present", ctx do
      for query <- ["", "?returnDocuments=true"] do
        id = "mrd-on-#{System.unique_integer([:positive])}"

        body = %{"mutations" => create(id)}
        assert [result] = post_m(ctx, unquote(version), body, query) |> results()

        assert get_in(result, ["document", "_type"]) == "note", "query #{inspect(query)}"
        assert written?(id, ctx.scope)
      end
    end
  end
end
