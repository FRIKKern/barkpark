defmodule BarkparkWeb.MutateReturnDocumentsTest do
  @moduledoc """
  `returnDocuments=false` (query or body), as @sanity/client sends it: each
  result is `{id, operation}` with no rendered document, on `/v1` and on the
  dated Sanity route. Without the flag, or with `true`, the document stays.
  The write happens either way. `returnDocuments` and `returnIds` are known
  body keys, so neither draws an unknown-key warning.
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

    {:ok, slug: ws.slug, scope: scope, token: raw}
  end

  # version "1" is the /v1 door; a date is the Sanity-shaped one.
  defp post_m(ctx, version, body, query) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.token)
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

  defp decode(resp) do
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)
  end

  defp unknown_key_warnings(body),
    do: body |> Map.get("warnings", []) |> Enum.filter(&(&1["code"] == "mutate.unknown_key"))

  for version <- ["1", "2025-02-19"] do
    test "v#{version}: returnDocuments=false answers id and operation only, and writes", ctx do
      id = "rd-off-#{System.unique_integer([:positive])}"

      resp = post_m(ctx, unquote(version), %{"mutations" => create(id)}, "?returnDocuments=false")
      assert [result] = decode_results(resp)
      assert result["id"] in [id, "drafts." <> id]
      assert result["operation"] == "create"
      refute Map.has_key?(result, "document")
      assert written?(id, ctx.scope)
    end

    test "v#{version}: returnDocuments false in the body also drops the document", ctx do
      id = "rd-body-#{System.unique_integer([:positive])}"

      body =
        decode(
          post_m(
            ctx,
            unquote(version),
            %{"mutations" => create(id), "returnDocuments" => false, "returnIds" => true},
            ""
          )
        )

      assert [result] = body["results"]
      refute Map.has_key?(result, "document")
      assert [] = unknown_key_warnings(body)
      assert written?(id, ctx.scope)
    end

    test "v#{version}: without the flag, or with true, the document is present", ctx do
      for query <- ["", "?returnDocuments=true"] do
        id = "rd-on-#{System.unique_integer([:positive])}"

        resp = post_m(ctx, unquote(version), %{"mutations" => create(id)}, query)
        assert [result] = decode_results(resp)

        assert result["operation"] == "create"
        assert result["document"]["title"] == "t", "query #{inspect(query)}"
        assert written?(id, ctx.scope)
      end
    end
  end

  defp decode_results(resp), do: decode(resp)["results"]
end
