defmodule BarkparkWeb.GroqParamShape do
  @moduledoc """
  The shapes a GROQ read accepts for its parameters, shared by the query route
  (`BarkparkWeb.GroqController`) and listen (`BarkparkWeb.ListenFilter`).

  A `$name=<json>` query parameter is JSON only when it is a string. Plug reads
  `?$a[b]=1` as a map and `?$a[]=1&$a[]=2` as a list; both are refused as a
  value that is not JSON, so the caller gets a 400 naming `$a` instead of a
  crash or a value glued together from the list.
  """

  @doc "Decodes one `$name` value: `{:ok, value}`, or `:error` when it is not a JSON string."
  @spec decode(term()) :: {:ok, term()} | :error
  def decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, value} -> {:ok, value}
      {:error, _} -> :error
    end
  end

  def decode(_raw), do: :error
end
