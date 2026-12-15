defmodule Barkpark.Content.ProofJCS do
  @moduledoc """
  RFC 8785 bytes for decoded proof bundles. Accept only JSON terms with UTF-8
  string keys and interoperable integers. Reject duplicate keys at JSON ingress,
  before converting the input to maps.
  """

  @spec encode(term()) :: {:ok, binary()} | {:error, :invalid_json}
  def encode(value) do
    {:ok, IO.iodata_to_binary(json(value))}
  catch
    :invalid_json -> {:error, :invalid_json}
  end

  defp json(map) when is_map(map) do
    pairs =
      map
      |> Enum.sort_by(fn {key, _} -> utf16(key) end)
      |> Enum.map(fn {key, value} -> [json(key), ?:, json(value)] end)

    [?{, Enum.intersperse(pairs, ?,), ?}]
  end

  defp json(list) when is_list(list), do: [?[, Enum.map_intersperse(list, ?,, &json/1), ?]]
  defp json(true), do: "true"
  defp json(false), do: "false"
  defp json(nil), do: "null"
  defp json(i) when is_integer(i) and abs(i) <= 9_007_199_254_740_991, do: Integer.to_string(i)
  defp json(f) when is_float(f) and f == 0, do: "0"
  defp json(f) when is_float(f) and f < 0, do: [?-, number(-f)]
  defp json(f) when is_float(f), do: number(f)

  defp json(string) when is_binary(string) do
    if not String.valid?(string), do: throw(:invalid_json)
    [?", for(<<byte <- string>>, do: escape(byte)), ?"]
  end

  defp json(_), do: throw(:invalid_json)

  defp utf16(key) when is_binary(key) do
    case :unicode.characters_to_binary(key, :utf8, {:utf16, :big}) do
      bytes when is_binary(bytes) -> bytes
      _ -> throw(:invalid_json)
    end
  end

  defp utf16(_), do: throw(:invalid_json)

  defp escape(?"), do: "\\\""
  defp escape(?\\), do: "\\\\"
  defp escape(8), do: "\\b"
  defp escape(9), do: "\\t"
  defp escape(10), do: "\\n"
  defp escape(12), do: "\\f"
  defp escape(13), do: "\\r"
  defp escape(c) when c < 32, do: ["\\u00", Base.encode16(<<c>>, case: :lower)]
  defp escape(c), do: c

  # OTP supplies the shortest round-tripping digits. ECMAScript chooses
  # decimal notation for exponents -6 through 20 and prints a positive sign.
  defp number(f) do
    case String.split(:erlang.float_to_binary(f, [:short]), "e") do
      [decimal] ->
        String.replace_suffix(decimal, ".0", "")

      [mantissa, exp] ->
        scientific(String.replace_suffix(mantissa, ".0", ""), String.to_integer(exp))
    end
  end

  defp scientific(m, e) when e < -6, do: [m, "e", Integer.to_string(e)]
  defp scientific(m, e) when e >= 21, do: [m, "e+", Integer.to_string(e)]

  defp scientific(m, e) do
    digits = String.replace(m, ".", "")
    point = e + 1

    cond do
      point <= 0 ->
        ["0.", String.duplicate("0", -point), digits]

      point >= byte_size(digits) ->
        String.pad_trailing(digits, point, "0")

      true ->
        <<left::binary-size(point), right::binary>> = digits
        [left, ?., right]
    end
  end
end
