defmodule Barkpark.Media.Transform.Bounds do
  @moduledoc """
  `min-w`, `max-w`, `min-h` and `max-h`, as `@sanity/image-url` sends them
  (`.minWidth/.maxWidth/.minHeight/.maxHeight`).

  They clamp `w` and `h` into `[min, max]` after `dpr` has scaled them, so
  `w=3000&max-w=1200` is `w=1200`. They only rewrite `w`/`h`, so the cache key
  stays canonical: that URL shares one cached file with `w=1200`. A bound with
  no `w` or `h` beside it changes nothing. When `min` is above `max`, `max`
  wins.
  """

  @doc """
  Clamp the raw `w`/`h` in `params` into their bounds. Returns the params with
  `w`/`h` rewritten, or `{:error, {:invalid_param, name, message}}` for a bound
  that is not a positive integer.
  """
  @spec clamp_size(map()) :: {:ok, map()} | {:error, {:invalid_param, String.t(), String.t()}}
  def clamp_size(params) when is_map(params) do
    with {:ok, min_w} <- bound(params, "min-w"),
         {:ok, max_w} <- bound(params, "max-w"),
         {:ok, min_h} <- bound(params, "min-h"),
         {:ok, max_h} <- bound(params, "max-h") do
      {:ok, params |> clamp("w", min_w, max_w) |> clamp("h", min_h, max_h)}
    end
  end

  defp bound(params, key) do
    case Map.get(params, key) do
      v when v in [nil, ""] ->
        {:ok, nil}

      raw ->
        case Integer.parse(to_string(raw)) do
          {n, ""} when n > 0 -> {:ok, n}
          _ -> {:error, {:invalid_param, key, "must be a positive integer"}}
        end
    end
  end

  defp clamp(params, _key, nil, nil), do: params

  defp clamp(params, key, lo, hi) do
    case Integer.parse(to_string(Map.get(params, key, ""))) do
      {n, ""} when n > 0 ->
        n = if lo, do: max(n, lo), else: n
        n = if hi, do: min(n, hi), else: n
        Map.put(params, key, Integer.to_string(n))

      _ ->
        params
    end
  end
end
