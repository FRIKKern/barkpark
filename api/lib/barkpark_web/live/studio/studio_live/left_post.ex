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

  A form with more fields than LiveView decodes comes the same way
  (bp-large-form.js). Plug decodes at most 10,000 params unless told otherwise,
  LiveView does not tell it, and the page then lost what was typed: an
  untouched text field posts two params, so that was about 5,000 fields.

  The limits here are for a post no page of ours sends. Every field of the
  editor is named `doc[…]`, so the largest message the socket takes, 10 MB,
  holds fewer than a million params. The page does not send a larger one, and
  says so. Who may save what is asked as for any post of the form: `Caps`
  reads the fields of a packed post too, where a read seat may change some of
  them, and `PostIdentity` the document it names.
  """

  @key "_bp_left"

  # Bytes: the socket's `max_frame_size`, which long polling does not have.
  # Params: more than a form of that size holds.
  @max_bytes 10_000_000
  @max_params 1_000_000

  @doc "`params` with a reading under `_bp_left` decoded in their place, once; any other params as they are."
  def params(%{@key => query} = params) when is_binary(query) do
    if byte_size(query) > @max_bytes do
      raise Plug.Conn.InvalidQueryError,
        message: "a packed form holds at most #{@max_bytes} bytes"
    end

    left = query |> Plug.Conn.Query.decode(%{}, max_params: @max_params) |> target()
    params |> Map.merge(left) |> Map.delete(@key)
  end

  def params(params), do: params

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
