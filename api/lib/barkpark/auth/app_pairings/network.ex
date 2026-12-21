defmodule Barkpark.Auth.AppPairings.Network do
  @moduledoc """
  The networks a pairing start is metered and shown by
  (`Barkpark.Auth.AppPairings`), from the client IP string
  `Barkpark.RateLimiter.client_ip/1` resolves.

    * `start_key/1`: the start bucket. An IPv4 address as it is (/32), an IPv6
      address's /64, since one IPv6 subscriber holds a whole /64 and would
      otherwise mint a fresh bucket per request.
    * `coarse/1`: what the Studio confirm screen shows, an IPv4 /24 or an IPv6
      /48. Enough to tell a home network from a stranger's, never the address.
  """

  @doc """
  The start bucket for `ip`: `"198.51.100.7/32"`, `"2001:db8:1:2::/64"`.
  Anything that does not parse (`"unknown"`) is returned as it is, one shared
  bucket.
  """
  @spec start_key(String.t()) :: String.t()
  def start_key(ip) when is_binary(ip), do: prefix(ip, 32, 64) || ip

  @doc """
  The coarse network of `ip`: `"203.0.113.0/24"`, `"2001:db8:1::/48"`. `nil`
  for anything that does not parse.
  """
  @spec coarse(term()) :: String.t() | nil
  def coarse(ip) when is_binary(ip), do: prefix(ip, 24, 48)
  def coarse(_ip), do: nil

  defp prefix(ip, v4_bits, v6_bits) do
    case :inet.parse_strict_address(String.to_charlist(ip)) do
      {:ok, {_, _, _, _} = address} -> masked(address, 8, v4_bits)
      {:ok, {_, _, _, _, _, _, _, _} = address} -> masked(address, 16, v6_bits)
      {:error, _} -> nil
    end
  end

  # Keep the first `bits` of `address` (a tuple of `width`-bit parts), zero
  # the rest, and render it with its prefix length.
  defp masked(address, width, bits) do
    whole = for part <- Tuple.to_list(address), into: <<>>, do: <<part::size(width)>>
    <<kept::bitstring-size(bits), _::bitstring>> = whole
    padded = <<kept::bitstring, 0::size(bit_size(whole) - bits)>>
    network = List.to_tuple(for <<part::size(width) <- padded>>, do: part)
    "#{:inet.ntoa(network)}/#{bits}"
  end
end
