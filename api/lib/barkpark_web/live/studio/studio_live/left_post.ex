defmodule BarkparkWeb.Studio.StudioLive.LeftPost do
  @moduledoc """
  A post of the editor form as the page held it before a patch took a row's
  rich text editor off the page (task-e20451ac7538b5ce).

  LiveView drops a debounced change whose input has left the page, so the
  words typed in the last 500 ms of an editor another editor's save removed
  were lost with no banner. Rows that share a `_key` are told apart by which
  copy of the key each is (`CompositeField.row_token/3`); when another editor
  drops a copy in front of A's row, A's row's editor is removed, and which
  remaining copy is A's cannot be told when the copies hold the same text.

  So the page reads the form before such a patch and, when the editor left,
  pushes that reading as the form's own `autosave`, url-encoded under
  `_bp_left` (bp-rt-leaving.js). It is decoded here as LiveView decodes a
  form's change, and then read as any post of a page drawn before another
  editor's save: the words are written, or shown in the banner. The reading
  names the document it was drawn for (`_bp_doc`, `PostIdentity`): it wins
  over what the push carries, so a reading of another document is refused
  as before.
  """

  alias BarkparkWeb.Studio.StudioLive.Path

  @key "_bp_left"

  @doc """
  `params` with a reading under `_bp_left` decoded in their place, and the
  input they are a change of named whole (`Path.whole_target/1`).
  """
  def params(%{@key => query} = params) when is_binary(query) do
    left = query |> Plug.Conn.Query.decode() |> target()
    params |> Map.delete(@key) |> Map.merge(left) |> Path.whole_target()
  end

  def params(params), do: Path.whole_target(params)

  # `_target` as LiveView's channel gives it: the path of keys of the input.
  defp target(%{"_target" => target} = params) when is_binary(target) do
    keys = target |> Plug.Conn.Query.decode() |> keys([]) |> Enum.reverse()
    Map.put(params, "_target", keys)
  end

  defp target(params), do: params

  defp keys(%{} = map, acc) do
    case Enum.at(map, 0) do
      {key, val} -> keys(val, [key | acc])
      nil -> acc
    end
  end

  defp keys([], acc), do: acc
  defp keys([%{} = map], acc), do: keys(map, acc)
  defp keys(_, acc), do: acc
end
