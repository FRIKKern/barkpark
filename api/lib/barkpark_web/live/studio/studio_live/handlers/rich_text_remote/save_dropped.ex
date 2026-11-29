defmodule BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.SaveDropped do
  @moduledoc """
  A posted row the save did not write (task-1ced2d751f4038fb).

  A post that left the page before another editor removed a row still
  carries it. Read under the document's lock, the store's rows stand when
  the post changed none (`Forms.RowOrder`), so that row is not written back
  over the removal. The fold (`Fields.row_path/4`) read the post against
  this socket's form, which may not hold that save yet, and placed the row:
  A's words typed in it reached no banner. Its leaves go to `DroppedRows`
  as the fold's drops do, so the banner shows them.
  """

  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Path

  @doc """
  The posted leaves (`{input name, value}`) of each posted row with a
  `_key` the written content no longer holds in its list, less the ones in
  `dropped` (the fold's).
  """
  def leaves(socket, params, dropped) when is_map(params) do
    case socket.assigns[:editor_doc] do
      %{content: %{} = content} ->
        known = MapSet.new(dropped, &elem(&1, 0))
        gone = for {name, key} <- params, row = gone_row(content, name, key), do: row

        for row <- gone,
            {name, value} <- params,
            is_binary(name),
            String.starts_with?(name, row <> "."),
            not MapSet.member?(known, name),
            do: {name, value}

      _ ->
        []
    end
  end

  def leaves(_socket, _params, _dropped), do: []

  # The row input prefix (`doc[rows][0]`) of a posted `_key` the written
  # list does not hold; nil for any other input.
  defp gone_row(content, name, key)
       when is_binary(name) and is_binary(key) and key != "" do
    with true <- String.ends_with?(name, "._key"),
         [_ | _] = path <- Path.parse_path(name),
         i when is_integer(i) <- Enum.at(path, -2),
         rows when is_list(rows) <- FormPath.get(content, Enum.drop(path, -2)),
         false <- Enum.any?(rows, &match?(%{"_key" => ^key}, &1)) do
      String.replace_suffix(name, "._key", "")
    else
      _ -> nil
    end
  end

  defp gone_row(_content, _name, _key), do: nil
end
