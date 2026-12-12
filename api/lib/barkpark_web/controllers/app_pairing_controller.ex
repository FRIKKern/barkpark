defmodule BarkparkWeb.AppPairingController do
  @moduledoc """
  The app's half of pairing with a code approved in Studio
  (`Barkpark.Auth.AppPairings`). No bearer is needed: the app may have none
  yet, and one it sends is ignored. The approval is the Studio half
  (`BarkparkWeb.Studio.PairDeviceLive`).

    * `POST /v1/auth/app-pairings` — body `{"device_name": string,
      "secret": string}`, the secret at least 32 bytes the app generated and
      keeps. 201 `{"pairing_id", "code", "expires_at", "poll_interval"}`.
      Metered per network: an IPv4 address, or an IPv6 /64
      (`AppPairings.Network.start_key/1`).
    * `POST /v1/auth/app-pairings/:id/collect` — body `{"secret": string}`.
      202 `{"status": "pending"}` until the code is approved; then 201
      `{"token", "workspace_id", "permissions", "expires_at"}` exactly
      once; then 410 `pairing_expired`, as for an expired or locked pairing.
      An unknown id or a wrong secret is the same 404, and a wrong secret
      counts against the pairing.

  The token appears only in that one 201 body. It is never logged or audited.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Auth.AppPairings
  alias Barkpark.RateLimiter
  alias BarkparkWeb.ErrorResponse

  @retry_after_seconds 60

  def start(conn, params) do
    ip = RateLimiter.client_ip(conn)

    if AppPairings.allow?(:start, conn, AppPairings.Network.start_key(ip)) do
      case AppPairings.start(params["device_name"], params["secret"], ip) do
        {:ok, %{pairing: pairing, code: code}} ->
          conn
          |> put_status(:created)
          |> json(%{
            pairing_id: pairing.id,
            code: code,
            expires_at: pairing.expires_at,
            poll_interval: AppPairings.poll_interval_seconds()
          })

        {:error, :invalid_device_name} ->
          unprocessable(conn, "device_name must be a non-empty string")

        {:error, :invalid_secret} ->
          unprocessable(conn, "secret must be a string of 32 to 512 bytes")

        {:error, :busy} ->
          rate_limited(conn)
      end
    else
      rate_limited(conn)
    end
  end

  def collect(conn, %{"id" => id} = params) do
    if AppPairings.allow?(:collect, conn, RateLimiter.client_ip(conn)) do
      case AppPairings.collect(id, params["secret"]) do
        :pending ->
          conn |> put_status(:accepted) |> json(%{status: "pending"})

        {:ok, %{token: raw, api_token: token}} ->
          conn
          |> put_resp_header("cache-control", "no-store")
          |> put_status(:created)
          |> json(%{
            token: raw,
            workspace_id: token.workspace_id,
            permissions: token.permissions,
            expires_at: token.expires_at
          })

        {:error, :not_found} ->
          ErrorResponse.emit(conn, {:error, :not_found})

        {:error, _gone} ->
          ErrorResponse.emit_fields(conn, :gone, %{
            code: "pairing_expired",
            message: "this pairing has expired or was already used; start a new one"
          })
      end
    else
      rate_limited(conn)
    end
  end

  defp unprocessable(conn, message),
    do:
      ErrorResponse.emit_fields(conn, :unprocessable_entity, %{
        code: "unprocessable",
        message: message
      })

  defp rate_limited(conn) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(@retry_after_seconds))
    |> ErrorResponse.emit({:error, :rate_limited, %{retry_after: @retry_after_seconds}})
  end
end
