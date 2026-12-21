defmodule Barkpark.Auth.LoginTicket do
  @moduledoc """
  A single-use, short-TTL login handoff ticket (dwb-7 "Studio one-click entry").

  Minted from a valid api_token by `POST /v1/auth/login-tickets` and consumed
  exactly once by `GET /login/ticket/:ticket`, which drops the bound raw
  api_token into the browser session (same effect as `POST /login`, no paste).

  Hygiene mirrors `Barkpark.Auth.ApiToken`: the opaque ticket is stored only as
  its SHA-256 hash (`ticket_hash`), never raw. The bound `api_token` is the RAW
  bearer value — LiveAuth verifies the raw token — held encrypted-at-rest via
  `Barkpark.EncryptedBinary` (Cloak AES-GCM) for the ticket's 60s life, and then
  the winning consume DELETES the row: the bearer stops being recoverable from
  this table at the consume, not at the next sweeper tick. Single-use is
  enforced by an atomic `DELETE ... WHERE used_at IS NULL` claim (RETURNING
  hands the winner the row it removed), not a read-then-write.

  `used_at` therefore has no writer on the live path any more. It is retained
  because rows stamped by the pre-#16555 consume exist in deployed databases
  and both `Auth.consume_login_ticket/1` (which refuses them) and
  `Barkpark.Auth.LoginTicketSweeper` (which removes them) still read it.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "login_tickets" do
    field :ticket_hash, :string
    field :api_token, Barkpark.EncryptedBinary
    # cloud-identity-studio-handoff: non-nil makes this a USER-shaped ticket —
    # consuming it JIT-provisions this email (Default-workspace owner) and
    # mints a user_session. Only an admin-permission bearer may mint one.
    field :user_email, :string
    # Owner ruling #26: the Cloud team role the handoff carries ("owner" |
    # "admin" | "member"). NULL = a pre-ruling ticket (older control plane).
    field :user_role, :string
    # "Sign in with Barkpark Cloud" for an external Studio. nil = a BROWSER
    # ticket (`GET /login/ticket/:t`); "exchange" = a ticket only the
    # server-to-server `POST /v1/auth/login-tickets/exchange` accepts, and only
    # when it names this `audience` (the Studio origin) and answers this PKCE
    # S256 `code_challenge` with its `code_verifier`. Neither door takes the
    # other's ticket.
    field :purpose, :string
    field :audience, :string
    field :code_challenge, :string
    field :expires_at, :utc_datetime_usec
    field :used_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  # BYTE-IDENTICAL to `Barkpark.Accounts.User`'s `@email_format` (a private
  # module attribute there, so it cannot be imported across the boundary).
  # Keep the two in lockstep: the mint must refuse EXACTLY what registration
  # would refuse, or a ticket mints for an address that can never be
  # provisioned. See the note on `user_email` below.
  @email_format ~r/^[^\s\p{Z}\p{Cc}\p{Cf}@]+@[^\s\p{Z}\p{Cc}\p{Cf}@]+$/u
  @email_format_message "must have the @ sign and no spaces"

  @doc """
  The one seat every mint passes through (`Auth.mint_login_ticket/2` is the
  sole caller). `user_email` is validated HERE, not at the consume, because
  `Auth.consume_login_ticket/1` burns the single-use row BEFORE the caller
  provisions the account: an address `Accounts.register_user` rejects made
  `Sso.find_or_create_user/1` raise (500) with the ticket already spent. A
  changeset error surfaces as the mint's existing `{:error, :unauthorized}` —
  the same no-oracle shape the controller already renders. `validate_format`
  is a no-op when `user_email` is absent (a token-shaped ticket).
  """
  def changeset(ticket, attrs) do
    ticket
    |> cast(attrs, [
      :ticket_hash,
      :api_token,
      :user_email,
      :user_role,
      :purpose,
      :audience,
      :code_challenge,
      :expires_at,
      :used_at
    ])
    |> validate_required([:ticket_hash, :api_token, :expires_at])
    |> validate_inclusion(:user_role, ~w(owner admin member))
    |> validate_inclusion(:purpose, ["exchange", "sso"])
    |> validate_exchange()
    |> validate_user_email_format()
    |> unique_constraint(:ticket_hash)
  end

  # An exchange ticket is always USER-shaped (it signs a person in, never drops
  # the admin bearer anywhere) and always carries both bindings: an exchange
  # ticket without an audience or a challenge would be redeemable by whoever
  # holds it, which is exactly what the bindings exist to prevent. An SSO ticket
  # (`Auth.mint_sso_ticket/4`) carries the same bindings. Its audience is a
  # Studio origin, or "bp-cli" for `bp login --sso`.
  defp validate_exchange(changeset) do
    purpose = get_field(changeset, :purpose)

    if purpose in ["exchange", "sso"] do
      changeset
      |> validate_required([:user_email, :audience, :code_challenge])
      |> validate_change(:audience, fn :audience, audience ->
        if (purpose == "sso" and audience == "bp-cli") or
             Regex.match?(~r{\Ahttps?://[^/?#\s@]+\z}, audience),
           do: [],
           else: [audience: "must be an origin"]
      end)
      |> validate_format(:code_challenge, ~r/\A[A-Za-z0-9_-]{43}\z/,
        message: "must be a base64url S256 challenge"
      )
    else
      changeset
    end
  end

  # Mirrors `Barkpark.Accounts.User`'s `validate_email_format/1`: the `u`
  # regex needs valid UTF-8, so other bytes are refused before it runs.
  defp validate_user_email_format(changeset) do
    case get_change(changeset, :user_email) do
      email when is_binary(email) ->
        if String.valid?(email),
          do:
            validate_format(changeset, :user_email, @email_format, message: @email_format_message),
          else: add_error(changeset, :user_email, @email_format_message, validation: :format)

      _ ->
        changeset
    end
  end
end
