defmodule BarkparkWeb.Integration.MutateAuditTokenActorTest do
  @moduledoc """
  A document edit made with an API token writes a `content_mutation` audit row
  naming that token as actor (#26620, task-da3b54691fdfc160).

  `Broadcast.emit_audit` only set an actor from `actor_user_id`, so every
  token write logged `actor_type: nil, actor_id: nil` and the Activity page
  showed "Not recorded". The token kind is `"api_token"`, the same kind
  `CallerContext.actor_stamp/1` stamps on the revision and the Activity page
  labels "Token".
  """

  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Accounts, Audit, Auth, Content, Repo}
  alias Barkpark.Content.CallerContext

  @dataset "test"

  setup do
    {:ok, _schema} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "Post", "visibility" => "public", "fields" => []},
        @dataset
      )

    :ok
  end

  defp audit_actors(id) do
    from(e in Audit.Event,
      where: e.category == "content_mutation" and e.subject == ^id,
      select: {e.action, e.actor_type, e.actor_id}
    )
    |> Repo.all()
  end

  test "an edit made with an API token names that token as actor", %{conn: conn} do
    raw = "audit-token-actor-#{System.unique_integer([:positive])}"

    {:ok, token} =
      Auth.create_token(
        raw,
        "editor app token",
        @dataset,
        ["read", "write"],
        Barkpark.TenancyFixtures.default_workspace_id!()
      )

    id = "token-edit-#{System.unique_integer([:positive])}"
    {:ok, _} = Content.create_document("post", %{"_id" => id, "title" => "before"}, @dataset)

    body = %{
      "mutations" => [%{"patch" => %{"id" => "drafts." <> id, "set" => %{"title" => "after"}}}]
    }

    resp =
      conn
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("content-type", "application/json")
      |> post(~p"/v1/data/mutate/#{@dataset}", Jason.encode!(body))

    assert resp.status == 200, resp.resp_body

    assert {"document.update", "api_token", token.id} in audit_actors("drafts." <> id),
           "the token edit's audit row does not name the token: #{inspect(audit_actors("drafts." <> id))}"
  end

  test "a signed-in user's edit still names the user" do
    {:ok, user} =
      Accounts.register_user(%{
        email: "audit-actor-#{System.unique_integer([:positive])}@example.com",
        password: "a-long-enough-password-1"
      })

    id = "user-edit-#{System.unique_integer([:positive])}"
    {:ok, _} = Content.create_document("post", %{"_id" => id, "title" => "before"}, @dataset)

    ctx = %CallerContext{principal_type: :user, user_id: user.id}

    assert {:ok, _} =
             Content.apply_mutations(
               [%{"patch" => %{"id" => "drafts." <> id, "set" => %{"title" => "after"}}}],
               @dataset,
               user_id: user.id,
               workspace_id: Barkpark.TenancyFixtures.default_workspace_id!(),
               caller_context: ctx
             )

    assert {"document.update", "user", user.id} in audit_actors("drafts." <> id)
  end
end
