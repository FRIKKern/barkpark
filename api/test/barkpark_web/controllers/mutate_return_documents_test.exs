defmodule BarkparkWeb.MutateReturnDocumentsTest do
  @moduledoc """
  `returnDocuments=false` (@sanity/client's flag, query string or body) makes
  each mutate result only its id and operation, with no rendered document, on
  `/v1` and on the dated Sanity route. Without the flag, or with it true, the
  document is still there. The write happens either way.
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
    {:ok, token} = Auth.create_token(raw, "mrd", @dataset, ~w(read write publish))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, scope: scope, token: raw}
  end

  defp post_m(ctx, version, id, query, extra \\ %{}) do
    body =
      Map.merge(
        %{"mutations" => [%{"create" => %{"_type" => "note", "_id" => id, "title" => "t"}}]},
        extra
      )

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

  defp written?(id, scope),
    do: match?({:ok, _}, Content.get_document(id, "note", @dataset, scope))

  defp uid(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  describe "/v1" do
    test "?returnDocuments=false answers id and operation only, and the draft is written", ctx do
      id = uid("v1-off")

      assert [result] = post_m(ctx, "1", id, "?returnDocuments=false")
      assert result == %{"id" => "drafts." <> id, "operation" => "create"}
      assert written?("drafts." <> id, ctx.scope)
    end

    test "returnDocuments false in the body drops the document too", ctx do
      id = uid("v1-body")

      assert [result] = post_m(ctx, "1", id, "", %{"returnDocuments" => false})
      assert result == %{"id" => "drafts." <> id, "operation" => "create"}
      assert written?("drafts." <> id, ctx.scope)
    end

    test "control: without the flag, or with it true, the document is present", ctx do
      for query <- ["", "?returnDocuments=true"] do
        id = uid("v1-on")

        assert [%{"id" => rid, "operation" => "create", "document" => doc}] =
                 post_m(ctx, "1", id, query)

        assert rid == "drafts." <> id
        assert doc["title"] == "t"
      end
    end
  end

  describe "dated Sanity route" do
    # A create on a bare id writes the published document there, through the
    # direct-publish createOrReplace, so the result names that operation.
    test "?returnDocuments=false answers id and operation only, and the write happens", ctx do
      id = uid("sanity-off")

      assert [result] = post_m(ctx, "2025-02-19", id, "?returnDocuments=false")
      assert result == %{"id" => id, "operation" => "createOrReplace"}
      assert written?(id, ctx.scope)
    end

    test "control: without the flag, or with it true, the document is present", ctx do
      for query <- ["", "?returnDocuments=true"] do
        id = uid("sanity-on")

        assert [%{"id" => ^id, "operation" => "createOrReplace", "document" => doc}] =
                 post_m(ctx, "2025-02-19", id, query)

        assert doc["title"] == "t"
      end
    end
  end

  test "returnDocuments and returnIds are known body keys: no unknown-key warning", ctx do
    resp =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> ctx.token)
      |> put_req_header("content-type", "application/json")
      |> post(
        "/w/#{ctx.slug}/p/default/v2025-02-19/data/mutate/#{@dataset}",
        Jason.encode!(%{
          "mutations" => [
            %{"create" => %{"_type" => "note", "_id" => uid("keys"), "title" => "t"}}
          ],
          "returnDocuments" => false,
          "returnIds" => true
        })
      )

    assert resp.status == 200, resp.resp_body

    codes = resp.resp_body |> Jason.decode!() |> Map.get("warnings", []) |> Enum.map(& &1["code"])
    refute "mutate.unknown_key" in codes
  end
end
