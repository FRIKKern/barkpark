defmodule BarkparkWeb.ActionsControllerTest do
  @moduledoc """
  Sanity's Actions API (`client.action()`): `POST /v{apiVersion}/data/actions/:dataset`
  maps each action onto the mutate batch's verbs and commits them together.
  Contract: docs/contracts/sanity-mutate.md.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @p "sanity.action.document."

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "actions-#{suffix}", name: "Actions"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "article",
          "title" => "Article",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    raw = "actions-token-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "actions writer", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, raw: raw, scope: scope}
  end

  defp post_json(ctx, path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> put_req_header("content-type", "application/json")
    |> post("/w/#{ctx.slug}/p/default/#{path}/#{@dataset}", Jason.encode!(body))
  end

  defp actions(ctx, actions, extra \\ %{}),
    do: post_json(ctx, "v2025-02-19/data/actions", Map.put(extra, "actions", actions))

  defp mutate!(ctx, mutations) do
    resp = post_json(ctx, "v1/data/mutate", %{"mutations" => mutations})
    assert resp.status == 200, "#{resp.status} #{resp.resp_body}"
  end

  defp draft!(ctx, id, title),
    do: mutate!(ctx, [%{"create" => %{"_id" => id, "_type" => "article", "title" => title}}])

  defp published!(ctx, id, title) do
    draft!(ctx, id, title)
    mutate!(ctx, [%{"publish" => %{"id" => id, "type" => "article"}}])
  end

  defp row(ctx, id) do
    case Content.get_document(id, "article", @dataset, ctx.scope) do
      {:ok, doc} -> doc
      _ -> nil
    end
  end

  test "publish publishes the draft and answers {transactionId}", ctx do
    draft!(ctx, "a1", "One")
    rev = row(ctx, "drafts.a1").rev

    resp =
      actions(ctx, [
        %{
          "actionType" => @p <> "publish",
          "draftId" => "drafts.a1",
          "publishedId" => "a1",
          "ifDraftRevisionId" => rev
        }
      ])

    assert %{"transactionId" => tx} = json_response(resp, 200)
    assert is_binary(tx)
    assert row(ctx, "a1").title == "One"
    assert row(ctx, "drafts.a1") == nil
  end

  test "a stale ifDraftRevisionId is refused and nothing is written", ctx do
    draft!(ctx, "a2", "Two")

    resp =
      actions(ctx, [
        %{
          "actionType" => @p <> "publish",
          "draftId" => "drafts.a2",
          "publishedId" => "a2",
          "ifDraftRevisionId" => "stale-rev"
        }
      ])

    assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
    assert row(ctx, "a2") == nil
    assert row(ctx, "drafts.a2")
  end

  test "unpublish takes the published version down and keeps a draft", ctx do
    published!(ctx, "u1", "Up")

    resp =
      actions(ctx, [
        %{"actionType" => @p <> "unpublish", "draftId" => "drafts.u1", "publishedId" => "u1"}
      ])

    assert json_response(resp, 200)["transactionId"]
    assert row(ctx, "u1") == nil
    assert row(ctx, "drafts.u1").title == "Up"
  end

  test "discard deletes the draft", ctx do
    draft!(ctx, "d1", "Gone")

    resp = actions(ctx, [%{"actionType" => @p <> "discard", "draftId" => "drafts.d1"}])

    assert json_response(resp, 200)["transactionId"]
    assert row(ctx, "drafts.d1") == nil
  end

  test "delete removes the published document and the draft it names", ctx do
    published!(ctx, "x1", "Old")

    mutate!(ctx, [
      %{"patch" => %{"id" => "x1", "type" => "article", "set" => %{"title" => "New"}}}
    ])

    assert row(ctx, "drafts.x1")

    unnamed = actions(ctx, [%{"actionType" => @p <> "delete", "publishedId" => "x1"}])
    assert json_response(unnamed, 409)["error"]["code"] == "conflict"
    assert row(ctx, "x1") && row(ctx, "drafts.x1")

    resp =
      actions(ctx, [
        %{"actionType" => @p <> "delete", "publishedId" => "x1", "includeDrafts" => ["drafts.x1"]}
      ])

    assert json_response(resp, 200)["transactionId"]
    assert row(ctx, "x1") == nil
    assert row(ctx, "drafts.x1") == nil
  end

  test "create writes the draft; ifExists fail refuses and ignore skips", ctx do
    create = fn if_exists, title ->
      actions(ctx, [
        %{
          "actionType" => @p <> "create",
          "publishedId" => "c1",
          "attributes" => %{"_type" => "article", "title" => title},
          "ifExists" => if_exists
        }
      ])
    end

    assert json_response(create.("fail", "First"), 200)["transactionId"]
    assert row(ctx, "drafts.c1").title == "First"

    assert json_response(create.("fail", "Second"), 409)["error"]["code"] == "conflict"
    assert json_response(create.("ignore", "Third"), 200)["transactionId"]
    assert row(ctx, "drafts.c1").title == "First"
  end

  test "edit patches a draft made from the published version", ctx do
    published!(ctx, "e1", "Live")

    resp =
      actions(ctx, [
        %{
          "actionType" => @p <> "edit",
          "draftId" => "drafts.e1",
          "publishedId" => "e1",
          "patch" => %{"set" => %{"title" => "Edited"}}
        }
      ])

    assert json_response(resp, 200)["transactionId"]
    assert row(ctx, "drafts.e1").title == "Edited"
    assert row(ctx, "e1").title == "Live"
  end

  test "an unknown actionType is 400 in the Sanity-shaped error envelope", ctx do
    for type <- ["sanity.action.document.frobnicate", @p <> "version.create", 42] do
      resp = actions(ctx, [%{"actionType" => type}])
      body = json_response(resp, 400)

      assert %{"code" => "malformed", "message" => message, "description" => message} =
               body["error"]

      assert body["statusCode"] == 400
      assert body["error"]["index"] == 0
    end
  end

  test "dryRun answers and writes nothing", ctx do
    draft!(ctx, "r1", "Dry")

    resp =
      actions(
        ctx,
        [%{"actionType" => @p <> "publish", "draftId" => "drafts.r1", "publishedId" => "r1"}],
        %{"dryRun" => true}
      )

    assert %{"transactionId" => _, "dryRun" => true} = json_response(resp, 200)
    assert row(ctx, "r1") == nil
    assert row(ctx, "drafts.r1")
  end

  test "a failing second action writes nothing from the first", ctx do
    draft!(ctx, "t1", "First")
    published!(ctx, "t2", "No draft")

    resp =
      actions(ctx, [
        %{"actionType" => @p <> "publish", "draftId" => "drafts.t1", "publishedId" => "t1"},
        %{"actionType" => @p <> "publish", "draftId" => "drafts.t2", "publishedId" => "t2"}
      ])

    assert json_response(resp, 404)
    assert row(ctx, "t1") == nil
    assert row(ctx, "drafts.t1").title == "First"
  end
end
