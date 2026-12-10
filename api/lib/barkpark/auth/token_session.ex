defmodule Barkpark.Auth.TokenSession do
  @moduledoc """
  A revocable browser session bound to an `ApiToken` (ruling #16 rework half,
  task-57f23825b18ab55d). A token sign-in (`POST /login`, or a consumed login
  ticket) mints one of these and the cookie carries only its opaque session
  id — never the raw api_token. Hash-at-rest for the session id itself
  (`session_hash`, SHA-256, mirrors `ApiToken.hash_token/1` /
  `Accounts.UserSession.hash_token/1`); the raw bearer the client still needs
  for a Web Component `data-token=` attribute is held Cloak-encrypted at rest
  (`Barkpark.EncryptedBinary`), the same scheme `Barkpark.Auth.LoginTicket`
  uses for the same reason.

  Logout DELETES the row (see the creating migration's note) rather than only
  flagging `revoked_at` — a live row is a live, decryptable credential. The
  flag is kept as a second, idempotent kill switch for revocation paths that
  don't want a hard delete (e.g. a future cascade off `Auth.revoke_token/1`).
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "token_sessions" do
    field :session_hash, :string
    field :raw_token, Barkpark.EncryptedBinary
    field :expires_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    field :last_used_at, :utc_datetime_usec

    belongs_to :api_token, Barkpark.Auth.ApiToken

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc false
  def changeset(session, attrs) do
    session
    |> cast(attrs, [
      :session_hash,
      :raw_token,
      :expires_at,
      :revoked_at,
      :last_used_at,
      :api_token_id
    ])
    |> validate_required([:session_hash, :raw_token, :api_token_id])
    |> assoc_constraint(:api_token)
    |> unique_constraint(:session_hash)
  end

  @doc "LiveView sign-out topic for the browser's effective token credential."
  @spec sign_out_topic(term(), term()) :: binary() | nil
  def sign_out_topic(session_id, _legacy_raw) when is_binary(session_id) and session_id != "",
    do: session_topic(hash_token(session_id))

  def sign_out_topic(_session_id, legacy_raw) when is_binary(legacy_raw) and legacy_raw != "",
    do: "live_auth:legacy_token:" <> Barkpark.Auth.ApiToken.hash_token(legacy_raw)

  def sign_out_topic(_session_id, _legacy_raw), do: nil

  @doc false
  def disconnect_legacy(raw) do
    if topic = sign_out_topic(nil, raw), do: broadcast_sign_out(topic)
    :ok
  end

  @doc false
  def delete_and_disconnect(query) do
    {count, hashes} =
      Barkpark.Repo.delete_all(from session in query, select: session.session_hash)

    Enum.each(hashes, &broadcast_sign_out(session_topic(&1)))
    count
  end

  # The LiveView sends its redirect before closing its channel. Disconnecting
  # the transport here could drop that redirect and its flash.
  defp broadcast_sign_out(topic) do
    Barkpark.Repo.after_commit(fn ->
      try do
        BarkparkWeb.Endpoint.broadcast(topic, "signed_out", %{})
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end
    end)
  end

  defp session_topic(hash), do: "live_auth:token_session:" <> hash

  @doc "Hash an opaque session id for storage / lookup (SHA-256, lowercase hex)."
  @spec hash_token(binary()) :: String.t()
  def hash_token(raw) when is_binary(raw) do
    :crypto.hash(:sha256, raw) |> Base.encode16(case: :lower)
  end
end
