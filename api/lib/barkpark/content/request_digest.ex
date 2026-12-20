defmodule Barkpark.Content.RequestDigest do
  @moduledoc "Canonical request identity shared by save receipts and HTTP idempotency."

  @doc "Bind a claim to canonical parameters, distinguishing objects from lists of pairs."
  @spec bound_scope(String.t(), term()) :: String.t()
  def bound_scope(scope, params) when is_binary(scope) do
    digest =
      params
      |> canonical()
      |> Jason.encode!()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    scope <> ":" <> digest
  end

  defp canonical(%{__struct__: _} = struct), do: struct |> Map.from_struct() |> canonical()

  defp canonical(%{} = map) do
    pairs = Enum.map(map, fn {key, value} -> [to_string(key), canonical(value)] end)
    %{"m" => Enum.sort(pairs)}
  end

  defp canonical(list) when is_list(list), do: Enum.map(list, &canonical/1)
  defp canonical(other), do: other
end
