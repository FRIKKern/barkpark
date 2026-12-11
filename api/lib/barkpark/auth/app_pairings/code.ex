defmodule Barkpark.Auth.AppPairings.Code do
  @moduledoc """
  The short code a pairing shows (`Barkpark.Auth.AppPairings`): eight letters
  from a 31-letter alphabet with no 0/O or 1/I/L, since a code is read off a
  phone and typed by hand. Stored as `ABCDEFGH`, shown as `ABCD-EFGH`.
  """

  @alphabet ~c"ABCDEFGHJKMNPQRSTUVWXYZ23456789"
  @length 8

  @doc "A fresh code in its stored form."
  @spec generate() :: String.t()
  def generate, do: generate([])

  # Rejection sampling over strong random bytes: 248 is the largest multiple of
  # 31 below 256, so every letter is equally likely.
  defp generate(acc) do
    if length(acc) == @length do
      List.to_string(acc)
    else
      <<byte>> = :crypto.strong_rand_bytes(1)

      if byte < 248,
        do: generate([Enum.at(@alphabet, rem(byte, 31)) | acc]),
        else: generate(acc)
    end
  end

  @doc "The typed code in its stored form: upper case, separators and spaces dropped."
  @spec normalize(term()) :: {:ok, String.t()} | :error
  def normalize(code) when is_binary(code) do
    normalized = if String.valid?(code), do: code, else: ""

    normalized =
      normalized |> String.upcase() |> String.replace(~r/[\s\-]/u, "")

    if byte_size(normalized) == @length and
         Enum.all?(String.to_charlist(normalized), &(&1 in @alphabet)),
       do: {:ok, normalized},
       else: :error
  end

  def normalize(_code), do: :error

  @doc "A stored-form code as it is shown: `ABCD-EFGH`."
  @spec display(String.t()) :: String.t()
  def display(<<a::binary-size(4), b::binary-size(4)>>), do: a <> "-" <> b
end
