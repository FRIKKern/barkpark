defmodule BarkparkWeb.SanityActionsTest do
  @moduledoc """
  Sanity's Actions API (`client.action()`):
  `POST /v<apiVersion>/data/actions/<dataset>` maps each action onto the
  mutate batch, so one request commits whole or not at all.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "sa-ws-#{suffix}", name: "Sanity actions"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "note",
          "title" => "Note",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "string"},
            %{"name" => "website", "type" => "url"}
          ]
        },
        @dataset,
        scope
      )

    raw = "sa-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "sa", @dataset, ~w(read write publish))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, scope: scope, writer: raw}
  end

  defp act(ctx, actions, extra \\ %{}) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.writer)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/w/#{ctx.slug}/p/default/v2025-02-19/data/actions/#{@dataset}",
      Jason.encode!(Map.merge(%{"actions" => actions, "transactionId" => "client-tx"}, extra))
    )
  end

  defp approved(ctx, attrs) do
    op =
      BarkparkWeb.PublishReviewTestHelpers.approve_token(
        ctx.writer,
        @dataset,
        attrs["publishedId"],
        "note"
      )

    a("publish", Map.put(attrs, "publishApproval", op["publishApproval"]))
  end

  defp row(id, scope) do
    case Content.get_document(id, "note", @dataset, scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp draft!(id, title, scope) do
    {:ok, doc} =
      Content.create_document("note", %{"doc_id" => id, "title" => title}, @dataset, scope)

    doc
  end

  defp published!(id, title, scope) do
    draft!(id, title, scope)
    {:ok, doc} = Content.publish_document(id, "note", @dataset, scope)
    doc
  end

  defp a(type, fields), do: Map.put(fields, "actionType", "sanity.action.document." <> type)

  test "the route rides the dated mutate route's pipeline" do
    info = fn path ->
      Phoenix.Router.route_info(BarkparkWeb.Router, "POST", "/w/a/p/b/v2025-02-19" <> path, "x")
    end

    assert info.("/data/actions/ds").pipe_through == info.("/data/mutate/ds").pipe_through
    assert info.("/data/actions/ds").plug == BarkparkWeb.SanityActionsController
  end

  test "publish publishes the draft at its revision and answers {transactionId}", ctx do
    draft = draft!("p1", "hello", ctx.scope)

    resp =
      act(ctx, [
        approved(ctx, %{
          "draftId" => "drafts.p1",
          "publishedId" => "p1",
          "ifDraftRevisionId" => draft.rev
        })
      ])

    assert %{"transactionId" => tx} = json_response(resp, 200)
    assert is_binary(tx) and tx != "client-tx"
    assert row("p1", ctx.scope).title == "hello"
    refute row("drafts.p1", ctx.scope)
  end

  test "publish refuses a URL fragment and keeps the draft", ctx do
    id = "bad-action-url"
    attrs = %{"doc_id" => id, "title" => "hello", "website" => "#top"}
    assert {:ok, draft} = Content.create_document("note", attrs, @dataset, ctx.scope)

    resp = act(ctx, [approved(ctx, %{"publishedId" => id})])

    assert %{"code" => "validation_failed", "details" => %{"website" => ["Not a valid URL"]}} =
             json_response(resp, 422)["error"]

    refute row(id, ctx.scope)
    assert row(draft.doc_id, ctx.scope).rev == draft.rev
  end

  test "a stale ifDraftRevisionId is refused 412 and nothing is published", ctx do
    draft!("p2", "hello", ctx.scope)

    resp =
      act(ctx, [
        approved(ctx, %{
          "draftId" => "drafts.p2",
          "publishedId" => "p2",
          "ifDraftRevisionId" => "stale"
        })
      ])

    assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
    assert row("drafts.p2", ctx.scope)
    refute row("p2", ctx.scope)
  end

  test "unpublish leaves a draft, discard drops only the draft", ctx do
    published!("u1", "live", ctx.scope)
    published!("d1", "live", ctx.scope)
    draft!("d1", "edit", ctx.scope)
    assert row("drafts.d1", ctx.scope)

    resp =
      act(ctx, [
        a("unpublish", %{"draftId" => "drafts.u1", "publishedId" => "u1"}),
        a("discard", %{"draftId" => "drafts.d1"})
      ])

    assert json_response(resp, 200)["transactionId"]
    refute row("u1", ctx.scope)
    assert row("drafts.u1", ctx.scope).title == "live"
    refute row("drafts.d1", ctx.scope)
    assert row("d1", ctx.scope).title == "live"
  end

  test "delete takes the draft only when includeDrafts names it", ctx do
    for id <- ["x1", "x2"] do
      published!(id, "live", ctx.scope)
      draft!(id, "edit", ctx.scope)
    end

    resp =
      act(ctx, [
        a("delete", %{"publishedId" => "x1", "includeDrafts" => ["drafts.x1"]}),
        a("delete", %{"publishedId" => "x2"})
      ])

    assert json_response(resp, 200)["transactionId"]
    refute row("x1", ctx.scope) || row("drafts.x1", ctx.scope)
    refute row("x2", ctx.scope)
    assert row("drafts.x2", ctx.scope).title == "edit"
  end

  test "unpublish refuses a strong reference and accepts an explicit force override", ctx do
    published!("target", "Target", ctx.scope)

    {:ok, _} =
      Content.create_document(
        "note",
        %{
          "doc_id" => "referrer",
          "title" => "Referrer",
          "content" => %{"link" => %{"_ref" => "target"}}
        },
        @dataset,
        ctx.scope
      )

    {:ok, _} = Content.publish_document("referrer", "note", @dataset, ctx.scope)
    action = a("unpublish", %{"publishedId" => "target"})

    assert json_response(act(ctx, [action]), 409)["error"]["code"] == "document_referenced"
    assert json_response(act(ctx, [Map.put(action, "force", true)]), 200)["transactionId"]
    refute row("target", ctx.scope)
    assert row("drafts.target", ctx.scope).title == "Target"
  end

  test "create writes the draft; ifExists ignore is a noop, fail a 409", ctx do
    create = fn if_exists, title ->
      act(ctx, [
        a("create", %{
          "publishedId" => "c1",
          "attributes" => %{"_type" => "note", "title" => title},
          "ifExists" => if_exists
        })
      ])
    end

    assert create.("fail", "first").status == 200
    assert row("drafts.c1", ctx.scope).title == "first"
    refute row("c1", ctx.scope)

    assert create.("ignore", "again").status == 200
    assert create.("fail", "again").status == 409
    assert row("drafts.c1", ctx.scope).title == "first"
  end

  test "edit patches a new draft made from the published document", ctx do
    published!("e1", "live", ctx.scope)

    resp =
      act(ctx, [
        a("edit", %{
          "draftId" => "drafts.e1",
          "publishedId" => "e1",
          "patch" => %{"set" => %{"title" => "edited"}}
        })
      ])

    assert json_response(resp, 200)["transactionId"]
    assert row("drafts.e1", ctx.scope).title == "edited"
    assert row("e1", ctx.scope).title == "live"
  end

  test "replaceDraft makes the draft exactly its attributes, or makes a missing one", ctx do
    replace = fn attrs ->
      act(ctx, [
        a("replaceDraft", %{
          "publishedId" => "rd1",
          "attributes" => Map.put(attrs, "_type", "note")
        })
      ])
    end

    assert json_response(replace.(%{"title" => "first", "body" => "old"}), 200)["transactionId"]
    assert row("drafts.rd1", ctx.scope).content["body"] == "old"

    assert json_response(replace.(%{"title" => "second"}), 200)["transactionId"]
    draft = row("drafts.rd1", ctx.scope)
    assert draft.title == "second"
    refute Map.has_key?(draft.content || %{}, "body")
    refute row("rd1", ctx.scope)
  end

  test "replaceDraft refuses an attributes._id that is not the draft, nothing written", ctx do
    resp =
      act(ctx, [
        a("replaceDraft", %{
          "publishedId" => "rd2",
          "attributes" => %{"_id" => "rd2", "_type" => "note", "title" => "x"}
        })
      ])

    body = json_response(resp, 400)
    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] =~ "attributes._id"
    refute row("drafts.rd2", ctx.scope) || row("rd2", ctx.scope)
  end

  test "replaceDraft needs a fresh publish review and a stale batch rolls back", ctx do
    draft!("rd3", "old", ctx.scope)

    resp =
      act(ctx, [
        a("replaceDraft", %{
          "publishedId" => "rd3",
          "attributes" => %{"_type" => "note", "title" => "new"}
        }),
        approved(ctx, %{"draftId" => "drafts.rd3", "publishedId" => "rd3"})
      ])

    assert json_response(resp, 409)["error"]["code"] == "publish_review_stale"
    assert row("drafts.rd3", ctx.scope).title == "old"
    refute row("rd3", ctx.scope)

    assert json_response(
             act(ctx, [
               a("replaceDraft", %{
                 "publishedId" => "rd3",
                 "attributes" => %{"_type" => "note", "title" => "new"}
               })
             ]),
             200
           )

    assert json_response(act(ctx, [approved(ctx, %{"publishedId" => "rd3"})]), 200)[
             "transactionId"
           ]

    assert row("rd3", ctx.scope).title == "new"
    refute row("drafts.rd3", ctx.scope)
  end

  test "an unknown actionType is 400 in the Sanity-shaped envelope, nothing written", ctx do
    draft!("k1", "hello", ctx.scope)

    resp =
      act(ctx, [
        approved(ctx, %{"draftId" => "drafts.k1", "publishedId" => "k1"}),
        a("version.create", %{"publishedId" => "k1"})
      ])

    body = json_response(resp, 400)
    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] =~ "sanity.action.document.version.create"
    assert body["error"]["description"] == body["error"]["message"]
    assert body["statusCode"] == 400
    refute row("k1", ctx.scope)
  end

  test "dryRun answers without writing", ctx do
    draft!("r1", "hello", ctx.scope)

    resp =
      act(ctx, [approved(ctx, %{"draftId" => "drafts.r1", "publishedId" => "r1"})], %{
        "dryRun" => true
      })

    assert %{"transactionId" => _, "dryRun" => true} = json_response(resp, 200)
    assert row("drafts.r1", ctx.scope)
    refute row("r1", ctx.scope)
  end

  test "when the second action fails, the first is not written either", ctx do
    draft!("t1", "one", ctx.scope)
    draft!("t2", "two", ctx.scope)

    resp =
      act(ctx, [
        approved(ctx, %{"draftId" => "drafts.t1", "publishedId" => "t1"}),
        a("create", %{"publishedId" => "t2", "attributes" => %{"_type" => "note"}})
      ])

    assert resp.status == 409
    assert row("drafts.t1", ctx.scope)
    refute row("t1", ctx.scope)
  end
end
