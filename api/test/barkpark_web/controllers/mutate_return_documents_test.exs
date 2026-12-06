defmodule BarkparkWeb.MutateReturnDocumentsTest do
  @moduledoc """
  `returnDocuments=false` (@sanity/client's flag) on the mutate door answers
  each result with `id` and `operation` only, no rendered `document`, on `/v1`
  and on the dated Sanity route. The write still happens. Without the flag, or
  with `true`, every result carries its document as before.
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

    base = "/w/#{ws.slug}/p/default"

    {:ok,
     raw: raw,
     scope: scope,
     urls: [
       "#{base}/v1/data/mutate/#{@dataset}",
       "#{base}/v2025-02-19/data/mutate/#{@dataset}"
     ]}
  end

  defp post_m(raw, url, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post(url, Jason.encode!(body))
  end

  defp create(id), do: [%{"create" => %{"_type" => "note", "_id" => id, "title" => "t"}}]

  # /v1 writes the draft; the dated route writes exactly the id it names.
  defp written?(id, scope) do
    Enum.any?([id, "drafts." <> id], fn doc_id ->
      match?({:ok, %{doc_id: ^doc_id}}, Content.get_document(doc_id, "note", @dataset, scope))
    end)
  end

  defp results(resp) do
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)["results"]
  end

  defp unknown_key_warnings(resp) do
    resp.resp_body
    |> Jason.decode!()
    |> Map.get("warnings", [])
    |> Enum.filter(&(&1["code"] == "mutate.unknown_key"))
  end

  test "?returnDocuments=false answers id and operation without the document, and writes",
       %{raw: raw, scope: scope, urls: urls} do
    for url <- urls do
      id = "mrd-off-#{System.unique_integer([:positive])}"

      resp = post_m(raw, url <> "?returnDocuments=false", %{"mutations" => create(id)})

      assert [result] = results(resp)
      assert Map.keys(result) |> Enum.sort() == ["id", "operation"], "#{url}: #{inspect(result)}"
      assert result["operation"] == "create"
      assert result["id"] in [id, "drafts." <> id]
      assert written?(id, scope), "#{url}: nothing was written"
    end
  end

  test "returnDocuments false in the body drops the document and is not warned as unknown",
       %{raw: raw, scope: scope, urls: urls} do
    for url <- urls do
      id = "mrd-body-#{System.unique_integer([:positive])}"
      body = %{"mutations" => create(id), "returnDocuments" => false, "returnIds" => true}
      resp = post_m(raw, url, body)

      assert [result] = results(resp)
      refute Map.has_key?(result, "document"), "#{url}: #{inspect(result)}"
      assert [] = unknown_key_warnings(resp)
      assert written?(id, scope)
    end
  end

  test "control: without the flag, or with true, every result carries its document",
       %{raw: raw, scope: scope, urls: urls} do
    for url <- urls, query <- ["", "?returnDocuments=true"] do
      id = "mrd-on-#{System.unique_integer([:positive])}"

      assert [result] = results(post_m(raw, url <> query, %{"mutations" => create(id)}))

      assert match?(%{"_type" => "note"}, result["document"]),
             "#{url}#{query}: #{inspect(result)}"

      assert written?(id, scope)
    end
  end
end
