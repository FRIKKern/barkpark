defmodule BarkparkWeb.ActionsControllerTest do
  @moduledoc """
  Sanity's Actions API (`POST /v<apiVersion>/data/actions/<dataset>`): each
  action runs as the mutations of the `data/mutate` door, all in one batch.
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

  defp row(id, scope) do
    case Content.get_document(id, "note", @dataset, scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp draft!(scope, title \\ "draft") do
    id = "act-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document("note", %{"doc_id" => id, "title" => title}, @dataset, scope)

    id
  end

  defp published!(scope) do
    id = draft!(scope, "published")
    {:ok, _} = Content.publish_document(id, "note", @dataset, scope)
    id
  end

  defp publish(id),
    do: %{"actionType" => @a <> "publish", "draftId" => "drafts." <> id, "publishedId" => id}

  test "the route rides the data/mutate pipeline" do
    info = fn path ->
      Phoenix.Router.route_info(BarkparkWeb.Router, "POST", "/w/a/p/b" <> path, "localhost")
    end

    assert info.("/v2025-02-19/data/actions/ds").pipe_through ==
             info.("/v2025-02-19/data/mutate/ds").pipe_through
  end

  test "publish publishes the draft and answers {transactionId}", %{scope: scope} = ctx do
    id = draft!(scope)

    body = json_response(act(ctx, [publish(id)]), 200)
    assert is_binary(body["transactionId"])
    assert Map.keys(body) == ["transactionId"]
    assert row(id, scope).title == "draft"
    assert row("drafts." <> id, scope) == nil
  end

  test "a stale ifDraftRevisionId is refused and nothing is published", %{scope: scope} = ctx do
    id = draft!(scope)
    action = Map.put(publish(id), "ifDraftRevisionId", "stale-rev")

    body = json_response(act(ctx, [action]), 412)
    assert body["error"]["code"] == "precondition_failed"
    assert row(id, scope) == nil

    current = row("drafts." <> id, scope).rev
    json_response(act(ctx, [Map.put(publish(id), "ifDraftRevisionId", current)]), 200)
    assert row(id, scope)
  end

  test "unpublish removes the published row and leaves a draft", %{scope: scope} = ctx do
    id = published!(scope)

    action = %{
      "actionType" => @a <> "unpublish",
      "draftId" => "drafts." <> id,
      "publishedId" => id
    }

    json_response(act(ctx, [action]), 200)
    assert row(id, scope) == nil
    assert row("drafts." <> id, scope)
  end

  test "discard removes the draft and keeps the published row", %{scope: scope} = ctx do
    id = published!(scope)

    {:ok, _} =
      Content.create_document("note", %{"doc_id" => id, "title" => "edit"}, @dataset, scope)

    assert row("drafts." <> id, scope)

    json_response(
      act(ctx, [%{"actionType" => @a <> "discard", "draftId" => "drafts." <> id}]),
      200
    )

    assert row("drafts." <> id, scope) == nil
    assert row(id, scope).title == "published"
  end

  test "delete takes the published row and the drafts it names", %{scope: scope} = ctx do
    id = published!(scope)

    {:ok, _} =
      Content.create_document("note", %{"doc_id" => id, "title" => "edit"}, @dataset, scope)

    delete = %{"actionType" => @a <> "delete", "publishedId" => id}

    body = json_response(act(ctx, [delete]), 409)
    assert body["error"]["message"] =~ "includeDrafts"
    assert row(id, scope) && row("drafts." <> id, scope)

    json_response(act(ctx, [Map.put(delete, "includeDrafts", ["drafts." <> id])]), 200)
    assert row(id, scope) == nil
    assert row("drafts." <> id, scope) == nil
  end

  test "create writes the draft; ifExists ignore leaves an existing one", %{scope: scope} = ctx do
    id = "act-#{System.unique_integer([:positive])}"

    create = %{
      "actionType" => @a <> "create",
      "publishedId" => id,
      "attributes" => %{"_id" => "drafts." <> id, "_type" => "note", "title" => "new"}
    }

    json_response(act(ctx, [create]), 200)
    assert row("drafts." <> id, scope).title == "new"
    assert row(id, scope) == nil

    again = put_in(create, ["attributes", "title"], "again")
    json_response(act(ctx, [Map.put(again, "ifExists", "ignore")]), 200)
    assert row("drafts." <> id, scope).title == "new"
    assert act(ctx, [again]).status == 409
  end

  test "edit patches a draft forked from the published document", %{scope: scope} = ctx do
    id = published!(scope)

    edit = %{
      "actionType" => @a <> "edit",
      "draftId" => "drafts." <> id,
      "publishedId" => id,
      "patch" => %{"set" => %{"title" => "edited"}}
    }

    json_response(act(ctx, [edit]), 200)
    assert row("drafts." <> id, scope).title == "edited"
    assert row(id, scope).title == "published"
  end

  test "an unknown actionType is 400 in the Sanity-shaped envelope", ctx do
    action = %{"actionType" => "sanity.action.document.version.create", "publishedId" => "x"}
    body = json_response(act(ctx, [action]), 400)

    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] =~ "unsupported actionType"
    assert body["statusCode"] == 400
    assert body["message"] == body["error"]["message"]
  end

  test "dryRun answers and writes nothing", %{scope: scope} = ctx do
    id = draft!(scope)

    assert %{"transactionId" => _} =
             json_response(act(ctx, [publish(id)], %{"dryRun" => true}), 200)

    assert row(id, scope) == nil
    assert row("drafts." <> id, scope)
  end

  # The second action is refused by the batch itself (a create over an
  # existing draft), after the first one has published inside it.
  test "a request whose second action fails writes nothing", %{scope: scope} = ctx do
    id = draft!(scope)
    taken = draft!(scope, "taken")

    create = %{
      "actionType" => @a <> "create",
      "publishedId" => taken,
      "attributes" => %{"_type" => "note", "title" => "again"}
    }

    assert act(ctx, [publish(id), create]).status == 409
    assert row(id, scope) == nil
    assert row("drafts." <> id, scope)
    assert row("drafts." <> taken, scope).title == "taken"
  end
end
