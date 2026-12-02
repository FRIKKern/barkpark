defmodule BarkparkWeb.ActionsControllerTest do
  @moduledoc """
  Sanity's Actions API (`POST /v<apiVersion>/data/actions/<dataset>`): each
  action maps onto the mutations `/v<apiVersion>/data/mutate` runs, in one
  batch on the same pipeline, answering `{transactionId}`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @a "sanity.action.document."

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

  defp act(ctx, actions, extra \\ %{}) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/w/#{ctx.slug}/p/default/v2025-02-19/data/actions/#{@dataset}",
      Jason.encode!(Map.merge(%{"actions" => actions}, extra))
    )
  end

  defp row(ctx, id) do
    case Content.get_document(id, "note", @dataset, ctx.scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp create(id, title \\ "t", if_exists \\ "fail"),
    do: %{
      "actionType" => @a <> "create",
      "publishedId" => id,
      "attributes" => %{"_type" => "note", "title" => title},
      "ifExists" => if_exists
    }

  defp publish(id, extra \\ %{}),
    do:
      Map.merge(
        %{"actionType" => @a <> "publish", "draftId" => "drafts." <> id, "publishedId" => id},
        extra
      )

  defp ok!(resp) do
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)
  end

  test "the actions route rides exactly the mutate pipeline" do
    info = fn kind ->
      Phoenix.Router.route_info(
        BarkparkWeb.Router,
        "POST",
        "/w/a/p/b/v2025-02-19/data/#{kind}/ds",
        "localhost"
      )
    end

    assert info.("actions").pipe_through == info.("mutate").pipe_through
    assert info.("actions").plug == BarkparkWeb.ActionsController
  end

  test "create writes the draft; publish publishes it and answers {transactionId}", ctx do
    ok!(act(ctx, [create("p1", "one")]))
    assert row(ctx, "drafts.p1").title == "one"
    refute row(ctx, "p1")

    body = ok!(act(ctx, [publish("p1")]))
    assert Map.keys(body) == ["transactionId"]
    assert is_binary(body["transactionId"])
    assert row(ctx, "p1").title == "one"
    refute row(ctx, "drafts.p1")
  end

  test "create with ifExists ignore is a noop; fail is a conflict", ctx do
    ok!(act(ctx, [create("c1", "first")]))
    ok!(act(ctx, [create("c1", "again", "ignore")]))
    assert row(ctx, "drafts.c1").title == "first"
    assert act(ctx, [create("c1", "again")]).status == 409
  end

  test "unpublish leaves a draft and removes the published document", ctx do
    ok!(act(ctx, [create("u1", "pub"), publish("u1")]))

    ok!(
      act(ctx, [
        %{"actionType" => @a <> "unpublish", "draftId" => "drafts.u1", "publishedId" => "u1"}
      ])
    )

    refute row(ctx, "u1")
    assert row(ctx, "drafts.u1").title == "pub"
  end

  test "discard drops the draft only", ctx do
    ok!(act(ctx, [create("d1", "pub"), publish("d1")]))
    ok!(act(ctx, [create("d1", "edit")]))
    ok!(act(ctx, [%{"actionType" => @a <> "discard", "draftId" => "drafts.d1"}]))
    refute row(ctx, "drafts.d1")
    assert row(ctx, "d1").title == "pub"
  end

  test "delete with includeDrafts removes the published document and its draft", ctx do
    ok!(act(ctx, [create("x1", "pub"), publish("x1")]))
    ok!(act(ctx, [create("x1", "edit")]))

    ok!(
      act(ctx, [
        %{"actionType" => @a <> "delete", "publishedId" => "x1", "includeDrafts" => ["drafts.x1"]}
      ])
    )

    refute row(ctx, "x1")
    refute row(ctx, "drafts.x1")
  end

  test "edit patches the draft", ctx do
    ok!(act(ctx, [create("e1", "before")]))

    ok!(
      act(ctx, [
        %{
          "actionType" => @a <> "edit",
          "draftId" => "drafts.e1",
          "publishedId" => "e1",
          "patch" => %{"set" => %{"title" => "after"}}
        }
      ])
    )

    assert row(ctx, "drafts.e1").title == "after"
  end

  test "publish with a stale ifDraftRevisionId is refused and publishes nothing", ctx do
    ok!(act(ctx, [create("r1")]))
    rev = row(ctx, "drafts.r1").rev

    resp = act(ctx, [publish("r1", %{"ifDraftRevisionId" => "stale-rev"})])
    assert resp.status == 412, resp.resp_body
    refute row(ctx, "r1")

    ok!(act(ctx, [publish("r1", %{"ifDraftRevisionId" => rev})]))
    assert row(ctx, "r1")
  end

  test "an unknown actionType answers 400 in the Sanity-shaped envelope", ctx do
    resp = act(ctx, [create("k1"), %{"actionType" => "sanity.action.document.version.create"}])
    assert resp.status == 400
    body = Jason.decode!(resp.resp_body)
    assert body["statusCode"] == 400
    assert body["error"]["type"] == "validationError"
    assert body["error"]["description"] =~ "actions[1]"
    assert body["message"] =~ "sanity.action.document.version.create"
    refute row(ctx, "drafts.k1")
  end

  test "dryRun writes nothing", ctx do
    body = ok!(act(ctx, [create("y1")], %{"dryRun" => true}))
    assert body["dryRun"] == true
    refute row(ctx, "drafts.y1")
  end

  test "a request whose second action fails writes nothing", ctx do
    ok!(act(ctx, [create("t2", "taken")]))

    resp = act(ctx, [create("t1"), create("t2", "again")])
    assert resp.status == 409, resp.resp_body
    refute row(ctx, "drafts.t1")
    assert row(ctx, "drafts.t2").title == "taken"
  end
end
