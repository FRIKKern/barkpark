defmodule BarkparkWeb.GroqParamShape do
  @moduledoc """
  The shape of a GROQ parameter on the Sanity-compatible read path, shared by
  the query route (`GroqController`) and listen (`ListenFilter`).

  A `$name` arrives as a JSON string. Plug reads `?$a[b]=1` as a map and
  `?$a[]=1&$a[]=2` as a list; those are refused here, never decoded by
  accident or read as their joined text. A POST `params` that is present must
  be an object, or a JSON string of one (`bp doc groq --params '{…}'`).
  """

  @doc "One `$name` value: `{:ok, decoded}`, or `:error` when it is not a JSON string."
  @spec decode(term()) :: {:ok, term()} | :error
  def decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, value} -> {:ok, value}
      {:error, _} -> :error
    end
  end

  def decode(_raw), do: :error

  @doc """
  The body `params`: absent is no params, an object is used as sent. Any other
  value, `null` and a list included, is `{:error, {:bad_param, "params"}}`.
  """
  @spec body_params(map()) :: {:ok, map()} | {:error, {:bad_param, String.t()}}
  def body_params(params) do
    case Map.fetch(params, "params") do
      :error -> {:ok, %{}}
      {:ok, %{} = map} -> {:ok, map}
      {:ok, json} when is_binary(json) -> object(Jason.decode(json))
      {:ok, _other} -> object(:error)
    end
  end

  defp object({:ok, %{} = map}), do: {:ok, map}
  defp object(_), do: {:error, {:bad_param, "params"}}
end
