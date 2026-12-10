defmodule Barkpark.Sso.Flow do
  @moduledoc """
  Single-use server-side state for sign-in. OIDC and social flows expire after
  10 minutes. SAML requests and the browser binding cookie expire after 5
  minutes. SAML finish rows expire after 60 seconds. Both SAML row types store
  sealed context including the browser cookie's hash. Finish checks the cookie
  before minting a session. `Barkpark.Sso.FlowSweeper` removes expired rows.

  The PKCE `code_verifier` is encrypted at rest. State, SAML request IDs and SAML
  finish handles are stored as hashes.
  """
  use Ecto.Schema
  import Ecto.Query

  alias Barkpark.Repo

  @primary_key {:id, :binary_id, autogenerate: true}
  @ttl_seconds 600
  @saml_finish_ttl_seconds 60
  @saml_request_ttl_seconds 300

  @type t :: %__MODULE__{}

  schema "sso_flows" do
    field :state_hash, :binary
    field :provider, :string
    field :nonce, :string
    field :code_verifier, Barkpark.EncryptedBinary, redact: true
    field :studio, :map
    field :saml_finish, :string, redact: true
    field :expires_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Store a started flow for `provider` under `state`. Drops expired flows."
  @spec put(String.t(), String.t(), map()) :: :ok | {:error, term()}
  def put(provider, state, attrs \\ %{}) when is_binary(provider) and is_binary(state) do
    store(
      %__MODULE__{
        state_hash: hash(state),
        provider: provider,
        nonce: attrs[:nonce],
        code_verifier: attrs[:code_verifier],
        studio: attrs[:studio]
      },
      @ttl_seconds
    )
  end

  @doc "The lifetime in seconds of a SAML finish row and its sealed payload."
  def saml_finish_ttl_seconds, do: @saml_finish_ttl_seconds

  @doc "Store the sealed SAML finish context for this organization's slug."
  def put_saml_finish(slug, handle, sealed) do
    store(
      %__MODULE__{state_hash: hash(handle), provider: "saml:" <> slug, saml_finish: sealed},
      @saml_finish_ttl_seconds
    )
  end

  @doc "Take the SAML finish context once for the slug that issued it."
  def take_saml_finish(slug, handle) do
    with {:ok, flow} <- take("saml:" <> slug, handle), do: {:ok, flow.saml_finish}
  end

  @doc "The lifetime in seconds of a SAML request row, its payload and binding cookie."
  def saml_request_ttl_seconds, do: @saml_request_ttl_seconds

  @doc "Store the sealed SAML request context for this organization's slug."
  def put_saml_request(slug, request_id, sealed) do
    store(
      %__MODULE__{
        state_hash: hash(request_id),
        provider: "saml-req:" <> slug,
        saml_finish: sealed
      },
      @saml_request_ttl_seconds
    )
  end

  @doc "Take the SAML request context once for the slug that issued it."
  def take_saml_request(slug, request_id) do
    with {:ok, flow} <- take("saml-req:" <> slug, request_id), do: {:ok, flow.saml_finish}
  end

  defp store(flow, ttl_seconds) do
    now = DateTime.utc_now()
    Repo.delete_all(from f in __MODULE__, where: f.expires_at < ^now)

    %{flow | expires_at: DateTime.add(now, ttl_seconds)}
    |> Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  @doc """
  Take the flow for `provider` and `state`, once. A second take of the same
  state finds nothing. Returns `{:error, :unknown_state}` for a used or unknown
  state and `{:error, :state_expired}` for an expired one.
  """
  @spec take(String.t(), String.t()) :: {:ok, t()} | {:error, :unknown_state | :state_expired}
  def take(provider, state) when is_binary(provider) and is_binary(state) do
    h = hash(state)

    case Repo.delete_all(
           from(f in __MODULE__,
             where: f.state_hash == ^h and f.provider == ^provider,
             select: f
           )
         ) do
      {1, [flow]} ->
        if DateTime.compare(flow.expires_at, DateTime.utc_now()) == :gt,
          do: {:ok, flow},
          else: {:error, :state_expired}

      _ ->
        {:error, :unknown_state}
    end
  end

  def take(_provider, _state), do: {:error, :unknown_state}

  @sweep_batch_limit 5_000

  @doc """
  Delete at most `limit` expired flows, oldest first. Returns the number
  deleted. `Barkpark.Sso.FlowSweeper` calls this on a schedule, so a flow
  started and never finished does not stay in the table after it expires.
  """
  @spec sweep_expired_batch(DateTime.t(), pos_integer()) :: non_neg_integer()
  def sweep_expired_batch(now \\ DateTime.utc_now(), limit \\ @sweep_batch_limit) do
    victims =
      from(f in __MODULE__,
        where: f.expires_at <= ^now,
        order_by: [asc: f.expires_at],
        limit: ^limit,
        select: f.id
      )

    {n, _} = Repo.delete_all(from(f in __MODULE__, where: f.id in subquery(victims)))
    n
  end

  defp hash(state), do: :crypto.hash(:sha256, state)
end
