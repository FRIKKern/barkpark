defmodule BarkparkWeb.BrowserTokenSessionFixtures do
  @moduledoc false

  import Ecto.Query, only: [from: 2]
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn
  import BarkparkWeb.ConnCase, only: [recycle_scoped: 1]

  alias Barkpark.{Auth, Repo, TenancyFixtures}
  alias Barkpark.Auth.TokenSession

  @endpoint BarkparkWeb.Endpoint

  def sign_in_with_browser_token(conn) do
    {workspace, _project} = TenancyFixtures.ensure_default_scope!()
    raw = "browser-sign-in-" <> Ecto.UUID.generate()

    {:ok, _token} =
      Auth.create_token(raw, "browser-sign-in", "production", ["read"], workspace.id)

    signed_in = post(conn, "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    assert session_id = get_session(signed_in, "api_token_session")
    assert {:ok, _, _} = Auth.verify_token_session(session_id)

    {recycle_scoped(signed_in), session_id}
  end

  def assert_browser_signed_in_as_user(conn, previous_token_session, email) do
    hash = TokenSession.hash_token(previous_token_session)
    refute Repo.exists?(from s in TokenSession, where: s.session_hash == ^hash)

    me =
      conn
      |> recycle_scoped()
      |> put_req_header("accept", "application/json")
      |> get("/v1/auth/me")

    assert %{"user" => %{"email" => ^email}} = json_response(me, 200)
    refute get_session(me, "api_token_session")
    refute get_session(me, "api_token")
  end
end
