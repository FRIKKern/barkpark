defmodule BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.TakenOutBlocks do
  @moduledoc """
  The blocks this page's own saves took out of its rich texts, kept for its
  undo (task-b053fb1c828b5f2c).

  Mod+Z in a rich text is the browser's: it puts the block back in the
  editor, a custom block as a box that only names its `_key`. Once the
  removal was saved, the store no longer held that block, and the post after
  the undo lost it. So each block a post took out is kept here as it was
  stored, by the field it was in, and a later post of that field is read with
  them (`PortableText.TakenOut`).

  Only a block the page's own post no longer draws is kept: a block another
  editor removed stays removed, though this page still draws it. One that is
  stored again is dropped. They belong to the open document, and go with the
  socket.
  """

  import Phoenix.Component, only: [assign: 2]

  alias Barkpark.Content.Forms
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableText.TakenOut
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  # The newest are kept, up to both.
  @max_blocks 200
  @max_bytes 4_000_000

  @doc """
  After a save landed: `posted` (rich texts as the page's HTML) was read
  against `before` and left `now` (the contents).
  """
  def record(socket, posted, before, now) do
    changes = changes(posted, before, now || %{}, socket.assigns[:editor_schema])

    if changes == [] do
      socket
    else
      held = held(socket)

      kept =
        Enum.reduce(changes, held, fn {field, gone, stored}, acc ->
          back = MapSet.union(MapSet.new(gone, & &1["_key"]), stored)
          rest = Enum.reject(acc, fn {f, b} -> f == field and MapSet.member?(back, b["_key"]) end)
          Enum.map(gone, &{field, &1}) ++ rest
        end)

      if kept == held,
        do: socket,
        else: assign(socket, editor_rt_taken_out: {PostIdentity.of(socket), trim(kept)})
    end
  end

  # Each rich text the page posted whose stored value moved: its field, the
  # blocks that went, and the keys now stored.
  defp changes(posted, before, now, schema) do
    was = Forms.rich_texts(posted, before, schema)
    left = Forms.rich_texts(posted, now, schema)

    for {{path, html, was}, {path, html, stored}} <- Enum.zip(was, left),
        PortableText.value?(was),
        was !== stored,
        do: change(path, html, was, stored)
  end

  defp change(path, html, was, stored) do
    stored = if is_list(stored), do: stored, else: []
    keys = for %{"_key" => k} <- stored, into: MapSet.new(), do: k
    gone = for %{"_key" => k} = b when is_binary(k) <- was, not MapSet.member?(keys, k), do: b
    {shape(path), if(gone == [], do: [], else: not_drawn(gone, html)), keys}
  end

  defp not_drawn(gone, html) do
    boxes = for {:box, key} <- PortableText.outline(html), into: MapSet.new(), do: key
    Enum.reject(gone, &(&1["_type"] != "block" and MapSet.member?(boxes, &1["_key"])))
  end

  defp trim(kept) do
    kept
    |> Enum.take(@max_blocks)
    |> Enum.reduce_while({[], 0}, fn entry, {acc, bytes} ->
      bytes = bytes + :erlang.external_size(entry)
      if bytes > @max_bytes, do: {:halt, {acc, bytes}}, else: {:cont, {[entry | acc], bytes}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  @doc """
  `fun` with the blocks taken out of the field the post `params` is a change
  of (its `_target`), or of every field for a Save, which names none.
  """
  def reading(socket, params, fun) do
    held = held(socket)

    if held == [] do
      fun.()
    else
      field = params |> target() |> shape()
      TakenOut.around(for({f, block} <- held, field in [nil, f], do: block), fun)
    end
  end

  defp held(socket) do
    case socket.assigns[:editor_rt_taken_out] do
      {doc, held} when not is_nil(doc) -> if doc == PostIdentity.of(socket), do: held, else: []
      _ -> []
    end
  end

  defp target(%{"_target" => ["doc", key | _]}) when is_binary(key), do: [key]

  defp target(%{"_target" => [name | _]}) when is_binary(name),
    do: BarkparkWeb.Studio.StudioLive.Path.parse_path(name)

  defp target(_params), do: nil

  # A field's path without its rows: a row can move between the removal and
  # the undo.
  defp shape(nil), do: nil
  defp shape(path), do: Enum.reject(path, &is_integer/1)
end
