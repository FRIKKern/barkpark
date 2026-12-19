defmodule Barkpark.Release.Recloak do
  @moduledoc """
  Re-encrypt every Cloak field under the current `BARKPARK_CLOAK_KEY`, the
  step between setting a new key and removing `BARKPARK_CLOAK_KEY_PREVIOUS`
  (docs/setup/SELF-HOST-OPERATIONS.md#cloak-key). `Barkpark.Release.recloak/0`
  is the operator entry point.

  `fields/0` lists each table and column it covers. A row is read raw,
  opened with whichever cipher of the vault its tag names, sealed again with
  the default cipher and written back only if the column still holds the bytes
  it read, so a concurrent write is never overwritten. A row already under the
  default cipher is only checked. A row no cipher opens is counted as failed
  and left as it was. Running it again is safe.
  """

  import Ecto.Query

  # {table, primary key, Cloak column, extra condition}. `secrets` rows with a
  # workspace_id are FieldCipher envelopes, not Cloak (Barkpark.Secrets).
  @fields [
    {"users", :id, :totp_secret, :all},
    {"oidc_connections", :id, :client_secret, :all},
    {"social_providers", :id, :client_secret, :all},
    {"plugin_settings", :plugin_name, :settings, :all},
    {"secrets", :id, :value, :global_only},
    {"login_tickets", :id, :api_token, :all},
    {"token_sessions", :id, :raw_token, :all},
    {"sso_flows", :id, :code_verifier, :all}
  ]

  @type counts :: %{
          recloaked: non_neg_integer(),
          current: non_neg_integer(),
          changed: non_neg_integer(),
          failed: non_neg_integer()
        }

  @doc "Each `{table, column}` holding Cloak ciphertext."
  @spec fields() :: [{String.t(), atom()}]
  def fields, do: Enum.map(@fields, fn {table, _pk, column, _scope} -> {table, column} end)

  @doc """
  Re-encrypt every listed column. Returns `{:ok, counts}` when no row failed,
  else `{:error, counts}`; counts are keyed `"table.column"`. `changed` counts
  rows written by someone else while this ran (they already carry a fresh
  ciphertext). Options: `:vault` (default `Barkpark.Vault`), `:repo`.
  """
  @spec run(keyword()) :: {:ok | :error, %{String.t() => counts()}}
  def run(opts \\ []) do
    vault = Keyword.get(opts, :vault, Barkpark.Vault)
    repo = Keyword.get(opts, :repo, Barkpark.Repo)
    header = default_header(vault)

    counts =
      Map.new(@fields, fn {table, _pk, column, _scope} = field ->
        {"#{table}.#{column}", recloak_field(repo, vault, header, field)}
      end)

    if Enum.all?(counts, fn {_field, c} -> c.failed == 0 end),
      do: {:ok, counts},
      else: {:error, counts}
  end

  defp recloak_field(repo, vault, header, {table, pk, column, scope}) do
    from(r in table,
      where: not is_nil(field(r, ^column)),
      select: {field(r, ^pk), field(r, ^column)}
    )
    |> scoped(scope)
    |> repo.all()
    |> Enum.reduce(%{recloaked: 0, current: 0, changed: 0, failed: 0}, fn {id, ciphertext}, acc ->
      outcome = recloak_row(repo, vault, header, {table, pk, column}, id, ciphertext)
      Map.update!(acc, outcome, &(&1 + 1))
    end)
  end

  defp scoped(query, :all), do: query
  defp scoped(query, :global_only), do: where(query, [r], is_nil(r.workspace_id))

  defp recloak_row(repo, vault, header, {table, pk, column}, id, ciphertext) do
    case decrypt(vault, ciphertext) do
      :error ->
        :failed

      {:ok, plaintext} ->
        if String.starts_with?(ciphertext, header),
          do: :current,
          else: write(repo, vault, {table, pk, column}, id, ciphertext, plaintext)
    end
  end

  defp write(repo, vault, {table, pk, column}, id, ciphertext, plaintext) do
    fresh = vault.encrypt!(plaintext)

    {n, _} =
      from(r in table, where: field(r, ^pk) == ^id and field(r, ^column) == ^ciphertext)
      |> repo.update_all(set: [{column, fresh}])

    if n == 1, do: :recloaked, else: :changed
  end

  # AES-GCM under the wrong key with a matching tag comes back as
  # `{:ok, :error}`, so only a binary counts as opened.
  defp decrypt(vault, ciphertext) do
    case vault.decrypt(ciphertext) do
      {:ok, plaintext} when is_binary(plaintext) -> {:ok, plaintext}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # The tag bytes every ciphertext of the vault's default cipher starts with.
  defp default_header(vault) do
    probe = vault.encrypt!("")
    %{remainder: remainder} = Cloak.Tags.Decoder.decode(probe)
    binary_part(probe, 0, byte_size(probe) - byte_size(remainder))
  end
end
