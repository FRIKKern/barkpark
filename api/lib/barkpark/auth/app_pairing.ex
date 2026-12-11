defmodule Barkpark.Auth.AppPairing do
  @moduledoc """
  One phone-app pairing (`Barkpark.Auth.AppPairings`): a short code the app
  shows, which its user approves in Studio, and a poll secret only the app
  holds.

  Every field is written by `AppPairings` from server-side values. There is no
  changeset that casts request params: the device name is cleaned and the code
  and secret are hashed before a row is built.

  Status moves one way: `pending` → `approved` → `collected`, or `pending` /
  `approved` → `locked` after too many failed attempts. A row past
  `expires_at` is dead whatever its status.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @statuses ~w(pending approved collected locked)

  schema "app_pairings" do
    field :code_hash, :string, redact: true
    field :secret_hash, :string, redact: true
    field :device_name, :string
    # The starting request's network, coarse (`AppPairings.Network.coarse/1`):
    # an IPv4 /24 or an IPv6 /48, never the full address.
    field :started_network, :string
    field :status, :string, default: "pending"
    field :failed_attempts, :integer, default: 0
    belongs_to :approved_by_user, Barkpark.Accounts.User
    # The approver's login session; a collect mints only while it is live.
    field :approved_session_id, :binary_id
    field :approved_workspace_id, :binary_id
    field :api_token_id, :binary_id
    field :expires_at, :utc_datetime_usec
    field :approved_at, :utc_datetime_usec
    field :collected_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "Every status a row can hold (the `app_pairings_status` check constraint)."
  @spec statuses() :: [String.t()]
  def statuses, do: @statuses
end
