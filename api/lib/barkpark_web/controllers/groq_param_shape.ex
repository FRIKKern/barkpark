defmodule BarkparkWeb.GroqParamShape do
  @moduledoc """
  The one shape a GROQ `$name=<json>` query-string parameter may have: a
  string holding JSON. Plug reads `?$a[b]=1` as a map and `?$a[]=1&$a[]=2`
  as a list; neither is JSON text, so both are refused, never decoded.
  Shared by the query route (`GroqController`) and listen (`ListenFilter`).
  """

  @doc "Decode a `$name` value: `{:ok, value}`, or `{:error, reason}` when it is not JSON text."
  @spec decode(term()) :: {:ok, term()} | {:error, term()}
  def decode(raw) when is_binary(raw), do: Jason.decode(raw)
  def decode(_raw), do: {:error, :not_a_string}
end
