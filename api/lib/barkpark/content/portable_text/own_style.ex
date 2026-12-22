defmodule Barkpark.Content.PortableText.OwnStyle do
  @moduledoc """
  The style an edited paragraph keeps, for `Barkpark.Content.PortableText`
  (task-1d3ebe3d1a3d910a).

  The editor draws a style it has no tag for (a site's own `lead`) as a plain
  paragraph, and every style in a list as a list item. Read back, both are
  `normal`, so one word typed there took the style away. A block drawn like the
  stored one keeps the stored one's style. A tag of another kind is the
  editor's choice and stands.

    * Enter inside such a paragraph: both halves keep the style, as both halves
      of a heading do. A new paragraph after it, or before it, is `normal`.
    * Two paragraphs made one: the first one's style, whose paragraph the
      browser keeps.

  "Paragraph" chosen on such a paragraph changes nothing in the HTML, so it
  cannot be read as a choice.
  """

  @ours ~w(normal h1 h2 h3 h4 h5 h6 blockquote)

  @doc """
  `%{position => style}` of the rebuilt blocks in `kept` whose style is a
  stored block's. `pairs` is `PortableTextPairing.pairs/2`'s answer.
  """
  @spec styles([tuple()], %{integer() => integer()}, [map()]) :: %{integer() => String.t()}
  def styles(kept, pairs, stored) do
    if Enum.any?(stored, &keepable?/1) do
      ctx = %{
        kept: List.to_tuple(kept),
        pairs: pairs,
        stored: List.to_tuple(stored),
        used: used(kept, pairs)
      }

      for {{:rebuilt, %{"_type" => "block", "style" => "normal"} = block}, p} <-
            Enum.with_index(kept),
          old = from(block, p, ctx),
          is_binary(old["style"]) and same_drawing?(block, old),
          into: %{},
          do: {p, old["style"]}
    else
      %{}
    end
  end

  # A style the drawing does not show: one of the site's own, or any in a list.
  defp keepable?(%{"_type" => "block", "style" => style} = block) when is_binary(style),
    do: style not in @ours or (is_map_key(block, "listItem") and style != "normal")

  defp keepable?(_block), do: false

  defp same_drawing?(%{"listItem" => _}, %{"listItem" => _}), do: true
  defp same_drawing?(_block, %{"style" => style}), do: style == "normal" or style not in @ours

  defp used(kept, pairs) do
    for {kind, _block, j} when kind in [:kept, :moved] <- kept,
        into: MapSet.new(Map.values(pairs)),
        do: j
  end

  # The stored block whose style this one has: the one it replaces, or the one
  # before that when the two were made one; for a new block, the one it is a
  # piece of.
  defp from(block, p, ctx) do
    case ctx.pairs[p] do
      nil -> piece_of(block, p, ctx)
      j -> if joined?(block, j, ctx), do: elem(ctx.stored, j - 1), else: elem(ctx.stored, j)
    end
  end

  defp joined?(_block, 0, _ctx), do: false

  defp joined?(block, j, ctx) do
    first = elem(ctx.stored, j - 1)

    not MapSet.member?(ctx.used, j - 1) and match?(%{"_type" => "block"}, first) and
      ends?(text(first), text(elem(ctx.stored, j)), text(block))
  end

  # Whether `whole` begins mostly as `first` and ends mostly as `last`.
  defp ends?(first, last, whole) do
    first != "" and last != "" and
      2 * :binary.longest_common_prefix([first, whole]) >= byte_size(first) and
      2 * :binary.longest_common_suffix([last, whole]) >= byte_size(last)
  end

  # The nearest edited block in a row with this one, before or after, whose
  # stored block had these words and which has them no more.
  defp piece_of(block, p, ctx) do
    piece = text(block)

    if piece != "" do
      Enum.find_value([-1, 1], fn step ->
        with {half, j} <- edited_beside(p + step, step, ctx),
             old = elem(ctx.stored, j),
             true <- left_over?(piece, text(half), text(old)) do
          old
        else
          _ -> nil
        end
      end)
    end
  end

  defp edited_beside(q, step, ctx) when q >= 0 and q < tuple_size(ctx.kept) do
    case elem(ctx.kept, q) do
      {:rebuilt, %{"_type" => "block"} = block} ->
        if j = ctx.pairs[q], do: {block, j}, else: edited_beside(q + step, step, ctx)

      _ ->
        nil
    end
  end

  defp edited_beside(_q, _step, _ctx), do: nil

  # Most of `piece` is from `whole`, and there is room for it beside `half`.
  defp left_over?(piece, half, whole) do
    from_whole =
      if String.contains?(whole, piece), do: byte_size(piece), else: longest(piece, whole)

    2 * from_whole >= byte_size(piece) and
      longest(half, whole) + from_whole <= byte_size(whole)
  end

  defp longest(a, b),
    do: max(:binary.longest_common_prefix([a, b]), :binary.longest_common_suffix([a, b]))

  defp text(%{"children" => children}) when is_list(children) do
    children
    |> Enum.map_join(fn
      %{"text" => text} when is_binary(text) -> text
      _child -> "\uFFFC"
    end)
    |> String.replace("\u00A0", " ")
    |> String.trim()
  end

  defp text(_block), do: ""
end
