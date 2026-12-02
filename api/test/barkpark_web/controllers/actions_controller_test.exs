defmodule BarkparkWeb.ActionsControllerTest do
  @moduledoc """
  Sanity's Actions API (`client.action()`): `POST /v<apiVersion>/data/actions/<dataset>`
  maps each document action onto the mutation `/v1/data/mutate` runs, and the
  actions of one request commit together or not at all.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @v "2025-02-19"

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "act-ws-#{suffix}", name: "Actions"})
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

    raw = "act-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "act", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, scope: scope, raw: raw}
  end

  defp post_json(ctx, path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> put_req_header("content-type", "application/json")
    |> post("/w/#{ctx.slug}/p/default/v#{@v}/data/#{path}/#{@dataset}", Jason.encode!(body))
  end

  defp act(ctx, actions, extra \\ %{}),
    do: post_json(ctx, "actions", Map.merge(%{"actions" => actions}, extra))

  # Seeds through the Sanity mutate route: a bare id is the published row,
  # `drafts.<id>` the draft.
  defp seed!(ctx, id, title) do
    m = [%{"createOrReplace" => %{"_type" => "note", "_id" => id, "title" => title}}]
    assert post_json(ctx, "mutate", %{"mutations" => m}).status == 200
  end

  defp row(ctx, id) do
    case Content.get_document(id, "note", @dataset, ctx.scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp a(kind, fields), do: Map.put(fields, "actionType", "sanity.action.document." <> kind)

  test "the actions route runs the data/mutate pipeline" do
    info = fn path ->
      Phoenix.Router.route_info(
        BarkparkWeb.Router,
        "POST",
        "/w/a/p/b/v#{@v}/data/#{path}/ds",
        "x"
      )
    end

    assert info.("actions").pipe_through == info.("mutate").pipe_through
    assert info.("actions").plug == BarkparkWeb.ActionsController
  end

  test "publish publishes the draft and answers {transactionId}", ctx do
    seed!(ctx, "drafts.p1", "draft")

    resp = act(ctx, [a("publish", %{"draftId" => "drafts.p1", "publishedId" => "p1"})])

    assert resp.status == 200, resp.resp_body
    assert %{"transactionId" => tx} = Jason.decode!(resp.resp_body)
    assert is_binary(tx)
    assert row(ctx, "p1").title == "draft"
    refute row(ctx, "drafts.p1")
  end

  test "a stale ifDraftRevisionId is refused and nothing is published", ctx do
    seed!(ctx, "drafts.p2", "draft")
    fresh = row(ctx, "drafts.p2").rev

    stale =
      a("publish", %{
        "draftId" => "drafts.p2",
        "publishedId" => "p2",
        "ifDraftRevisionId" => "not-the-rev"
      })

    assert act(ctx, [stale]).status == 412
    refute row(ctx, "p2")

    current = Map.put(stale, "ifDraftRevisionId", fresh)
    assert act(ctx, [current]).status == 200
    assert row(ctx, "p2")
  end

  test "unpublish takes the published row down and keeps a draft", ctx do
    seed!(ctx, "u1", "live")

    resp = act(ctx, [a("unpublish", %{"draftId" => "drafts.u1", "publishedId" => "u1"})])

    assert resp.status == 200, resp.resp_body
    refute row(ctx, "u1")
    assert row(ctx, "drafts.u1").title == "live"
  end

  test "discard deletes the draft and leaves the published row", ctx do
    seed!(ctx, "d1", "live")
    seed!(ctx, "drafts.d1", "edit")

    assert act(ctx, [a("discard", %{"draftId" => "drafts.d1"})]).status == 200
    refute row(ctx, "drafts.d1")
    assert row(ctx, "d1").title == "live"
  end

  test "delete with includeDrafts deletes both rows", ctx do
    seed!(ctx, "x1", "live")
    seed!(ctx, "drafts.x1", "edit")

    resp = act(ctx, [a("delete", %{"publishedId" => "x1", "includeDrafts" => ["drafts.x1"]})])

    assert resp.status == 200, resp.resp_body
    refute row(ctx, "x1") || row(ctx, "drafts.x1")
  end

  test "create writes the draft; ifExists fail is a conflict, ignore a noop", ctx do
    create = fn title, if_exists ->
      a("create", %{
        "publishedId" => "c1",
        "attributes" => %{"_type" => "note", "title" => title},
        "ifExists" => if_exists
      })
    end

    assert act(ctx, [create.("first", "fail")]).status == 200
    assert row(ctx, "drafts.c1").title == "first"
    refute row(ctx, "c1")

    assert act(ctx, [create.("again", "fail")]).status == 409
    assert act(ctx, [create.("again", "ignore")]).status == 200
    assert row(ctx, "drafts.c1").title == "first"
  end

  test "edit patches a draft made from the published document", ctx do
    seed!(ctx, "e1", "live")

    edit =
      a("edit", %{
        "draftId" => "drafts.e1",
        "publishedId" => "e1",
        "patch" => %{"set" => %{"title" => "edited"}}
      })

    resp = act(ctx, [edit])

    assert resp.status == 200, resp.resp_body
    assert row(ctx, "drafts.e1").title == "edited"
    assert row(ctx, "e1").title == "live"
  end

  test "an unknown actionType is a 400 in the Sanity error envelope", ctx do
    resp = act(ctx, [%{"actionType" => "sanity.action.document.version.create"}])

    assert resp.status == 400
    body = Jason.decode!(resp.resp_body)
    assert body["statusCode"] == 400
    assert body["error"]["type"] == "validationError"
    assert body["error"]["description"] =~ "sanity.action.document.version.create"
  end

  test "dryRun answers a transactionId and writes nothing", ctx do
    seed!(ctx, "drafts.r1", "draft")

    resp =
      act(ctx, [a("publish", %{"draftId" => "drafts.r1", "publishedId" => "r1"})], %{
        "dryRun" => true
      })

    assert resp.status == 200, resp.resp_body
    assert %{"transactionId" => _} = Jason.decode!(resp.resp_body)
    refute row(ctx, "r1")
    assert row(ctx, "drafts.r1")
  end

  test "a request whose second action fails writes nothing", ctx do
    seed!(ctx, "drafts.t2", "taken")

    create = fn id ->
      a("create", %{"publishedId" => id, "attributes" => %{"_type" => "note", "title" => id}})
    end

    assert act(ctx, [create.("t1"), create.("t2")]).status == 409
    refute row(ctx, "drafts.t1")
    assert row(ctx, "drafts.t2").title == "taken"
  end
end
