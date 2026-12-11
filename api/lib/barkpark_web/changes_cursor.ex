defmodule BarkparkWeb.ChangesCursor do
  @moduledoc """
  The opaque cursor of `GET /v1/data/changes/:dataset` (barkpark#36447).

  A cursor names a position in the feed's order, `{xact_id, id}`: the writing
  transaction's id and the event id (see `Content.EventLog.changes_page/4`).
  On the wire it is `c1.` and URL-safe base64 of 28 bytes: the two numbers
  (8 bytes each) and 12 bytes of HMAC-SHA256 over the dataset and the
  position, keyed from the endpoint's `secret_key_base`. A cursor edited by
  hand, cut short, or minted for another dataset does not verify, and the
  request is a 400 rather than a silent skip. The secret is stable across
  restarts, so a cursor is too; rotating it invalidates every cursor, and a
  client then starts again from `0`.

  Two plain forms are still read:

    * `0` (or no `since`) is the start, and the cursor of an empty feed;
    * a bare event id, the cursor this route minted before the `xact_id`
      column existed. It reads as `{0, id}`: every event written before the
      column, after `id`, then every newer event. That re-reads what came
      after the migration (harmless: a change is the document's current
      state) and misses nothing.
  """

  @prefix "c1."
  @mac_bytes 12
  @mac_salt "barkpark changes cursor v1"
  # `mutation_events.id` is a signed bigint, `xid8` an unsigned 64-bit value.
  @max_id 9_223_372_036_854_775_807
  @max_xact 18_446_744_073_709_551_615

  @type position :: {non_neg_integer(), non_neg_integer()}

  @doc "The start of the feed."
  @spec start() :: position()
  def start, do: {0, 0}

  @doc "The wire form of `position` for `dataset`."
  @spec encode(String.t(), position()) :: String.t()
  def encode(_dataset, {0, 0}), do: "0"

  def encode(dataset, {xact, id} = position) do
    body = <<xact::unsigned-64, id::unsigned-64>>
    @prefix <> Base.url_encode64(body <> mac(dataset, position), padding: false)
  end

  @doc """
  The position a `since` names: `{:ok, position}`, or `:error` for anything
  this server did not mint for `dataset`.
  """
  @spec decode(String.t(), term()) :: {:ok, position()} | :error
  def decode(_dataset, nil), do: {:ok, start()}

  def decode(dataset, @prefix <> encoded) when is_binary(dataset) do
    with {:ok, <<xact::unsigned-64, id::unsigned-64, tag::binary-size(@mac_bytes)>>} <-
           Base.url_decode64(encoded, padding: false),
         true <- id <= @max_id and xact <= @max_xact,
         true <- Plug.Crypto.secure_compare(tag, mac(dataset, {xact, id})) do
      {:ok, {xact, id}}
    else
      _ -> :error
    end
  end

  def decode(_dataset, legacy) when is_binary(legacy) do
    if Regex.match?(~r/\A[0-9]{1,19}\z/, legacy) do
      case String.to_integer(legacy) do
        id when id <= @max_id -> {:ok, {0, id}}
        _ -> :error
      end
    else
      :error
    end
  end

  def decode(_dataset, _other), do: :error

  defp mac(dataset, {xact, id}) do
    data = <<dataset::binary, 0, xact::unsigned-64, id::unsigned-64>>

    :hmac
    |> :crypto.mac(:sha256, key(), data)
    |> binary_part(0, @mac_bytes)
  end

  # Derived, never stored, cached per (secret, salt) by `Plug.Crypto.Keys`,
  # as `BarkparkWeb.Plugs.PaperRevisionHeaders` keys its ETag.
  defp key do
    case BarkparkWeb.Endpoint.config(:secret_key_base) do
      secret when is_binary(secret) and secret != "" ->
        Plug.Crypto.KeyGenerator.generate(secret, @mac_salt, cache: Plug.Crypto.Keys)

      _ ->
        raise "changes cursor: endpoint secret_key_base is not set"
    end
  end
end
