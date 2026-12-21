defmodule BarkparkWeb.V1.MediaCollectionsControllerTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Accounts, AccountsFixtures, Content, Tenancy, TenancyFixtures}

  test "New folder publishes a fresh collection as the signed-in member" do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    user = AccountsFixtures.register_user("folder-#{Ecto.UUID.generate()}@example.com")
    {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "member", "user")
    {:ok, session} = Accounts.create_user_session_token(user)
    path = "/w/#{ws.slug}/p/#{project.slug}/v1/media/production/collections"

    response =
      scoped_conn()
      |> Plug.Test.init_test_session(%{"user_session" => session})
      |> put_req_header("x-requested-with", "bp-studio")
      |> put_req_header("content-type", "application/json")
      |> post(path, Jason.encode!(%{"title" => "Havlys"}))

    assert %{"result" => %{"id" => id}} = json_response(response, 200)
    assert BarkparkWeb.ScopeHelpers.scope_opts(response)[:caller_context].user_id == user.id
    opts = [workspace_id: ws.id, project_id: project.id]

    assert {:ok, %{status: "published", title: "Havlys", content: %{"kind" => "folder"}}} =
             Content.get_document(id, "mediaCollection", "production", opts)

    assert {:error, :not_found} =
             Content.get_document(Content.draft_id(id), "mediaCollection", "production", opts)
  end
end
