defmodule BarkparkWeb.LoginLinkController do
  @moduledoc """
  `POST /v1/auth/login-links` (`bp auth login-link <email>`): a platform
  operator mints a one-time sign-in link for an account and hands it over
  in person. It is how someone signs in on a box with no mail server.

  The link is `/auth/magic/<token>`, the magic-link landing, and the token is
  the magic-link `"login"` token (`Accounts.build_operator_login_token/2`):
  single-use, short-lived, bound to the account, stored only as its hash.
  Signing in through it still meets the account's second factor and its
  organization's sign-in policy. A used, expired or unknown link gets one
  generic refusal, so the landing says nothing about the account.

  Who may mint: an admin bearer that the operator allowlist admits
  (`RequirePlatformOperator.permits?/1`), the gate of the email form of
  `/v1/auth/login-tickets`. A workspace-admin seat token is refused before
  that (`RefuseScopedAdminToken`).

  Answers `201 {"url", "expires_at", "email"}` with `Cache-Control:
  no-store`. `404` for an unknown address, `409 account_unconfirmed` for an
  account nobody has vouched for (seat it first: the plain seat reclaims and
  confirms it, so the link is then the only way in), and
  `409 auth_method_blocked` when its organization closes the magic-link door.
  """
  use BarkparkWeb, :controller

  plug(BarkparkWeb.Plugs.RefuseScopedAdminToken)

  alias Barkpark.{Accounts, Auth}
  alias Barkpark.Accounts.User
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  def create(conn, params) do
    token = conn.assigns[:api_token]
    conn = put_resp_header(conn, "cache-control", "no-store")

    cond do
      not Auth.has_permission?(token, "admin") ->
        ErrorResponse.emit(conn, {:error, :unauthorized})

      not RequirePlatformOperator.permits?(token) ->
        ErrorResponse.emit_fields(conn, :forbidden, %{
          code: "forbidden",
          required: "platform_operator",
          message: "minting a sign-in link needs a platform operator token"
        })

      not (is_binary(params["email"]) and String.contains?(params["email"], "@")) ->
        ErrorResponse.emit_fields(conn, :unprocessable_entity, %{
          code: "unprocessable",
          message: "email is required and must be an address"
        })

      true ->
        mint(conn, token, Accounts.get_user_by_email(String.trim(params["email"])))
    end
  end

  defp mint(conn, _token, nil),
    do:
      ErrorResponse.emit_fields(conn, :not_found, %{
        code: "not_found",
        message: "no account with that email"
      })

  defp mint(conn, _token, %User{confirmed_at: nil}) do
    conflict(
      conn,
      "account_unconfirmed",
      "this account's email was never confirmed: seat it first with " <>
        "bp workspace member-add (it reclaims the account), then mint the link"
    )
  end

  defp mint(conn, token, %User{} = user) do
    if BarkparkWeb.SessionIssuer.auth_method_blocked?(user, "magic_link") do
      conflict(
        conn,
        "auth_method_blocked",
        "this account's organization does not allow sign-in links"
      )
    else
      {:ok, plaintext, expires_at} = Accounts.build_operator_login_token(user, token)

      conn
      |> put_status(:created)
      |> json(%{
        url: BarkparkWeb.Endpoint.url() <> "/auth/magic/" <> plaintext,
        expires_at: expires_at,
        email: user.email
      })
    end
  end

  defp conflict(conn, code, message),
    do: ErrorResponse.emit_fields(conn, :conflict, %{code: code, message: message})
end
