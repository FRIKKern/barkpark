defmodule BarkparkWeb.MutateReturnDocumentsTest do
  @moduledoc """
  `returnDocuments=false` (query or body), as @sanity/client sends it: each
  result is `{id, operation}` without the rendered document, so a large batch
  does not echo every body. Without the flag, or with `true`, the document is
  there as before. The write happens either way. Both the `/v1` and the dated
  Sanity route share `MutateController.mutate/2`; both are driven here.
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

  defp urls(slug) do
    for version <- ["1", "2025-02-19"],
        do: "/w/#{slug}/p/default/v#{version}/data/mutate/#{@dataset}"
  end

  defp post_m(raw, url, ids, extra \\ %{}) do
    mutations =
      for id <- ids, do: %{"create" => %{"_type" => "note", "_id" => id, "title" => "t"}}

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post(url, Jason.encode!(Map.put(extra, "mutations", mutations)))
  end

  defp results(resp) do
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)["results"]
  end

  # `/v1` writes the draft, the dated route the id it names.
  defp written?(id, scope) do
    Enum.any?([id, "drafts." <> id], fn doc_id ->
      match?({:ok, %{doc_id: ^doc_id}}, Content.get_document(doc_id, "note", @dataset, scope))
    end)
  end

  defp ids(tag), do: for(n <- 1..2, do: "#{tag}-#{n}-#{System.unique_integer([:positive])}")

  test "?returnDocuments=false answers id and operation only, and still writes",
       %{slug: slug, scope: scope, raw: raw} do
    for url <- urls(slug) do
      ids = ids("q-false")
      results = post_m(raw, url <> "?returnDocuments=false", ids) |> results()

      assert length(results) == 2, url
      assert Enum.all?(results, &(Map.keys(&1) |> Enum.sort() == ["id", "operation"])), url
      assert Enum.all?(results, &(&1["operation"] == "create")), url
      assert Enum.all?(ids, &written?(&1, scope)), "#{url}: the batch was not written"
    end
  end

  test "returnDocuments: false in the body answers without documents too",
       %{slug: slug, scope: scope, raw: raw} do
    for url <- urls(slug) do
      ids = ids("b-false")
      extra = %{"returnDocuments" => false, "returnIds" => true}
      resp = post_m(raw, url, ids, extra)

      assert Enum.all?(results(resp), &(not Map.has_key?(&1, "document"))), url
      warnings = Jason.decode!(resp.resp_body) |> Map.get("warnings", [])
      refute Enum.any?(warnings, &(&1["code"] == "mutate.unknown_key")), url
      assert Enum.all?(ids, &written?(&1, scope)), url
    end
  end

  test "control: without the flag, or with true, every result carries its document",
       %{slug: slug, raw: raw} do
    for url <- urls(slug), query <- ["", "?returnDocuments=true"] do
      results = post_m(raw, url <> query, ids("keep")) |> results()

      assert length(results) == 2, url <> query
      assert Enum.all?(results, &match?(%{"document" => %{"_type" => "note"}}, &1)), url <> query
    end
  end
end
