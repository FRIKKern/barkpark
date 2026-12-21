defmodule Barkpark.Release.Recloak do
  @moduledoc """
  Re-encrypt every Cloak field under the current `BARKPARK_CLOAK_KEY`, the
  step between setting a new key and removing `BARKPARK_CLOAK_KEY_PREVIOUS`
  (docs/setup/SELF-HOST-OPERATIONS.md#cloak-key). `Barkpark.Release.recloak/0`
  is the operator entry point.

  `fields/0` lists each table and column it covers. Rows are read raw in
  primary-key order, `:batch_size` at a time, so memory stays bounded however
  large a table is. Each is opened with whichever cipher of the vault its tag
  names, sealed again with the default cipher and written back only if the
  column still holds the bytes it read, so a concurrent write is never
  overwritten. When it no longer does, the row is read again: a value already
  under the default cipher counts as changed, one still under an older cipher
  is re-encrypted again, up to three attempts in all, and is counted as failed
  if it never settles. A row already under the default cipher is only checked.
  A row no cipher opens is counted as failed and left as it was. Running it
  again is safe.
  """

  import Ecto.Query

  @batch_size 500
  @attempts 3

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
  rows written by someone else while this ran with a value already under the
  default cipher. Options: `:vault` (default `Barkpark.Vault`), `:repo`
  (default `Barkpark.Repo`), `:batch_size` (rows read per query, default
  #{@batch_size}).
  """
  @spec run(keyword()) :: {:ok | :error, %{String.t() => counts()}}
  def run(opts \\ []) do
    vault = Keyword.get(opts, :vault, Barkpark.Vault)
    repo = Keyword.get(opts, :repo, Barkpark.Repo)
    batch_size = Keyword.get(opts, :batch_size, @batch_size)

    unless is_integer(batch_size) and batch_size > 0,
      do:
        raise(
          ArgumentError,
          ":batch_size must be a positive integer, got: #{inspect(batch_size)}"
        )

    ctx = %{repo: repo, vault: vault, header: default_header(vault), batch_size: batch_size}

    counts =
      Map.new(@fields, fn {table, _pk, column, _scope} = field ->
        {"#{table}.#{column}", recloak_field(ctx, field)}
      end)

    if Enum.all?(counts, fn {_field, c} -> c.failed == 0 end),
      do: {:ok, counts},
      else: {:error, counts}
  end

  defp recloak_field(ctx, {table, pk, column, scope}) do
    zero = %{recloaked: 0, current: 0, changed: 0, failed: 0}
    recloak_batches(ctx, {table, pk, column, scope}, :start, zero)
  end

  # Keyset pagination: each query reads the next `batch_size` rows after the
  # last primary key seen, so no more than one batch is held at a time.
  defp recloak_batches(ctx, {table, pk, column, scope} = field, after_pk, acc) do
    rows =
      from(r in table,
        where: not is_nil(field(r, ^column)),
        order_by: [asc: field(r, ^pk)],
        limit: ^ctx.batch_size,
        select: {field(r, ^pk), field(r, ^column)}
      )
      |> scoped(scope)
      |> after_key(pk, after_pk)
      |> ctx.repo.all()

    acc =
      Enum.reduce(rows, acc, fn {id, ciphertext}, acc ->
        outcome = recloak_row(ctx, {table, pk, column}, id, ciphertext, @attempts)
        Map.update!(acc, outcome, &(&1 + 1))
      end)

    if length(rows) < ctx.batch_size,
      do: acc,
      else: recloak_batches(ctx, field, rows |> List.last() |> elem(0), acc)
  end

  defp after_key(query, _pk, :start), do: query
  defp after_key(query, pk, last), do: where(query, [r], field(r, ^pk) > ^last)

  defp scoped(query, :all), do: query
  defp scoped(query, :global_only), do: where(query, [r], is_nil(r.workspace_id))

  defp recloak_row(ctx, field, id, ciphertext, attempts) do
    case decrypt(ctx.vault, ciphertext) do
      :error ->
        :failed

      {:ok, plaintext} ->
        if String.starts_with?(ciphertext, ctx.header),
          do: :current,
          else: write(ctx, field, id, ciphertext, plaintext, attempts)
    end
  end

  defp write(ctx, {table, pk, column} = field, id, ciphertext, plaintext, attempts) do
    fresh = ctx.vault.encrypt!(plaintext)

    {n, _} =
      from(r in table, where: field(r, ^pk) == ^id and field(r, ^column) == ^ciphertext)
      |> ctx.repo.update_all(set: [{column, fresh}])

    if n == 1, do: :recloaked, else: after_miss(ctx, field, id, attempts - 1)
  end

  # Someone wrote the row between the read and the write. Read what is there
  # now: gone or emptied is nothing left to do, a value under the default cipher
  # is their fresh write, and one still under an older cipher is sealed again
  # while attempts remain.
  defp after_miss(ctx, {table, pk, column} = field, id, attempts) do
    now =
      from(r in table, where: field(r, ^pk) == ^id, select: field(r, ^column))
      |> ctx.repo.one()

    cond do
      is_nil(now) ->
        :changed

      String.starts_with?(now, ctx.header) and decrypt(ctx.vault, now) != :error ->
        :changed

      attempts <= 0 ->
        :failed

      true ->
        case recloak_row(ctx, field, id, now, attempts) do
          :current -> :changed
          outcome -> outcome
        end
    end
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
