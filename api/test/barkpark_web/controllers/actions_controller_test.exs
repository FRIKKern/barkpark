defmodule BarkparkWeb.ActionsControllerTest do
  @moduledoc """
  Sanity's Actions API, `POST /v<apiVersion>/data/actions/<dataset>`: each
  action runs as a mutation of one `/v1/data/mutate` batch, so a request
  commits whole or not at all, and answers `{transactionId}`.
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

    {:ok, slug: ws.slug, raw: raw, scope: scope}
  end

  defp act(ctx, actions, extra \\ %{}) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/w/#{ctx.slug}/p/default/v2025-02-19/data/actions/#{@dataset}",
      Jason.encode!(Map.put(extra, "actions", actions))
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

  defp publish(id),
    do: %{"actionType" => @a <> "publish", "draftId" => "drafts." <> id, "publishedId" => id}

  defp published!(ctx, id, title \\ "t") do
    assert act(ctx, [create(id, title), publish(id)]).status == 200
    assert row(ctx, id)
  end

  test "the route rides the data/mutate pipeline" do
    info = fn path -> Phoenix.Router.route_info(BarkparkWeb.Router, "POST", path, "localhost") end
    actions = info.("/w/a/p/b/v2025-02-19/data/actions/ds")
    mutate = info.("/w/a/p/b/v2025-02-19/data/mutate/ds")

    assert actions.plug == BarkparkWeb.ActionsController
    assert actions.pipe_through == mutate.pipe_through
  end

  test "create writes the draft; publish publishes it and answers {transactionId}", ctx do
    assert act(ctx, [create("p1")]).status == 200
    assert row(ctx, "drafts.p1")
    refute row(ctx, "p1")

    resp = act(ctx, [publish("p1")])
    assert resp.status == 200
    assert %{"transactionId" => tx} = Jason.decode!(resp.resp_body)
    assert is_binary(tx)
    assert row(ctx, "p1")
    refute row(ctx, "drafts.p1")
  end

  test "create with ifExists ignore keeps an existing draft; fail refuses it", ctx do
    assert act(ctx, [create("c1", "first")]).status == 200
    assert act(ctx, [create("c1", "again", "ignore")]).status == 200
    assert act(ctx, [create("c1", "again")]).status == 409
    assert row(ctx, "drafts.c1").title == "first"
  end

  test "edit patches the draft, starting from the published document", ctx do
    published!(ctx, "e1", "pub")

    edit = %{
      "actionType" => @a <> "edit",
      "draftId" => "drafts.e1",
      "publishedId" => "e1",
      "patch" => %{"set" => %{"title" => "changed"}}
    }

    assert act(ctx, [edit]).status == 200
    assert row(ctx, "drafts.e1").title == "changed"
    assert row(ctx, "e1").title == "pub"
  end

  test "unpublish removes the published document and keeps a draft", ctx do
    published!(ctx, "u1")

    unpublish = %{
      "actionType" => @a <> "unpublish",
      "draftId" => "drafts.u1",
      "publishedId" => "u1"
    }

    assert act(ctx, [unpublish]).status == 200
    refute row(ctx, "u1")
    assert row(ctx, "drafts.u1")
  end

  test "discard removes the draft only", ctx do
    published!(ctx, "d1")

    assert act(ctx, [
             %{
               "actionType" => @a <> "edit",
               "publishedId" => "d1",
               "patch" => %{"set" => %{"title" => "x"}}
             }
           ]).status == 200

    assert row(ctx, "drafts.d1")

    assert act(ctx, [%{"actionType" => @a <> "discard", "draftId" => "drafts.d1"}]).status == 200
    refute row(ctx, "drafts.d1")
    assert row(ctx, "d1")
  end

  test "delete takes the published document and the drafts it lists, never an unlisted one",
       ctx do
    published!(ctx, "x1")
    assert act(ctx, [create("x1", "draft")]).status == 200
    delete = %{"actionType" => @a <> "delete", "publishedId" => "x1"}

    assert act(ctx, [delete]).status == 409
    assert row(ctx, "x1") && row(ctx, "drafts.x1")

    assert act(ctx, [Map.put(delete, "includeDrafts", ["drafts.x1"])]).status == 200
    refute row(ctx, "x1") || row(ctx, "drafts.x1")
  end

  test "a stale ifDraftRevisionId is refused and nothing is published", ctx do
    assert act(ctx, [create("r1")]).status == 200
    stale = Map.put(publish("r1"), "ifDraftRevisionId", "not-the-rev")

    assert act(ctx, [stale]).status == 412
    assert row(ctx, "drafts.r1")
    refute row(ctx, "r1")

    current = Map.put(publish("r1"), "ifDraftRevisionId", row(ctx, "drafts.r1").rev)
    assert act(ctx, [current]).status == 200
    assert row(ctx, "r1")
  end

  test "an unknown actionType answers 400 in the Sanity-shaped envelope", ctx do
    resp = act(ctx, [%{"actionType" => "sanity.action.release.create", "releaseId" => "r"}])
    assert resp.status == 400
    body = Jason.decode!(resp.resp_body)
    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] =~ "unknown actionType"
    assert body["statusCode"] == 400
    assert body["message"] == body["error"]["message"]
  end

  test "a request over the mutate door's batch cap is refused before any action runs", ctx do
    over = BarkparkWeb.Plugs.RequireWithinQuota.max_mutations() + 1
    resp = act(ctx, Enum.map(1..over, &create("b#{&1}")))

    assert resp.status == 422
    assert Jason.decode!(resp.resp_body)["error"]["code"] == "batch_too_large"
    refute row(ctx, "drafts.b1")
  end

  test "dryRun writes nothing", ctx do
    resp = act(ctx, [create("n1"), publish("n1")], %{"dryRun" => true})
    assert resp.status == 200
    assert %{"transactionId" => _} = Jason.decode!(resp.resp_body)
    refute row(ctx, "n1") || row(ctx, "drafts.n1")
  end

  test "a request whose second action fails writes nothing", ctx do
    published!(ctx, "t1", "pub")
    assert act(ctx, [create("t2")]).status == 200

    edit = %{
      "actionType" => @a <> "edit",
      "publishedId" => "t1",
      "patch" => %{"set" => %{"title" => "lost"}}
    }

    # The create meets the existing drafts.t2 inside the batch: 409, and the
    # edit before it rolls back with it.
    assert act(ctx, [edit, create("t2")]).status == 409
    refute row(ctx, "drafts.t1")
    assert row(ctx, "t1").title == "pub"
  end
end
