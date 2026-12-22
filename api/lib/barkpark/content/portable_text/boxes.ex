defmodule Barkpark.Content.PortableText.Boxes do
  @moduledoc """
  Which stored custom block each box in the editor's HTML is, where several have
  one `_key`, for `Barkpark.Content.PortableText`.

  The editor shows a custom block as a box that names its `_key`. Of two boxes
  with one key, a save gave the second a key of its own, as it does a copy. The
  page was not told, so in the next save both named the first one: it was stored
  twice, and the second one was gone.

  Boxes with one key are now read together, with the blocks a save has renamed so,
  by what they show (their type and their words) and in order. A block that is
  stored is never replaced by a copy of another. Of several that show the same, a
  box taken out is told by the blocks beside it; when they do not tell, all of
  them stay.
  """

  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableText.Html

  @typedoc "A box as posted: its `_key`, and its type and words."
  @type posted :: {:box, String.t(), {String.t(), String.t()}}

  # What a save, or a merge with another editor's, adds to a key it renames.
  @renamed ~r/\A(.+)[mn]\d+\z/s

  @doc """
  `{items, own}`: `items` with each posted box as the stored block it is,
  `{block, {:own, index}, nil}`, or as `{block, nil, nil}` for the only one with
  its key and for a copy, and those that stay put in. `own` are the indexes of the
  stored blocks that were read together; they keep the keys they have.
  """
  @spec read([tuple()], [map()]) :: {[tuple()], MapSet.t(non_neg_integer())}
  def read(items, stored) do
    boxes =
      for {{{:box, key, shown}, _src, _open}, p} <- Enum.with_index(items), do: {key, {p, shown}}

    boxes = Enum.group_by(boxes, &elem(&1, 0), &elem(&1, 1))

    if boxes == %{} do
      {items, MapSet.new()}
    else
      custom =
        for {%{"_type" => type, "_key" => _} = block, j} <- Enum.with_index(stored),
            type != "block",
            do: {j, block}

      by_key = Enum.group_by(custom, fn {_j, block} -> block["_key"] end)
      groups = groups(boxes, by_key, custom)
      around = {List.to_tuple(items), List.to_tuple(stored)}

      {found, own} =
        Enum.reduce(groups, {%{}, []}, fn {key, held}, {found, own} ->
          {Map.merge(found, match(boxes[key], held, around)), Enum.map(held, &elem(&1, 0)) ++ own}
        end)

      items =
        items
        |> Enum.with_index()
        |> Enum.flat_map(fn
          {{{:box, key, _shown}, _src, _open}, p} ->
            case {found, by_key} do
              {%{^p => blocks}, _} ->
                blocks

              {_, %{^key => [{_j, block} | _]}} when not is_map_key(groups, key) ->
                [{block, nil, nil}]

              _ ->
                []
            end

          {item, _p} ->
            [item]
        end)

      {items, MapSet.new(own)}
    end
  end

  # The keys that name more than one block, with those blocks in stored order.
  defp groups(boxes, by_key, custom) do
    # Blocks no box names, by the key they had before a save renamed them.
    renamed =
      for {j, %{"_key" => key} = block} when is_binary(key) and not is_map_key(boxes, key) <-
            custom,
          name = original(key, boxes),
          do: {name, {j, block}}

    renamed = Enum.group_by(renamed, &elem(&1, 0), &elem(&1, 1))

    for {key, posted} <- boxes,
        held = Map.get(by_key, key, []),
        others = Map.get(renamed, key, []),
        length(held) > 1 or others != [] or length(posted) > 1,
        length(held) > 1 or other?(posted, held, others),
        into: %{},
        do: {key, Enum.sort_by(held ++ others, &elem(&1, 0))}
  end

  # `ab` of `abn1`; of `an1n2` the longest that a box names.
  defp original(key, boxes) do
    case Regex.run(@renamed, key) do
      [_, was] when is_map_key(boxes, was) -> was
      [_, was] -> original(was, boxes)
      nil -> nil
    end
  end

  # Whether the boxes with a key are more than the one block that has it. Two that
  # show the same are it and a copy, also when another editor changed it. The only
  # one left is a renamed one when it shows what that does, and not what the first
  # one does.
  defp other?([{_p, first}, _ | _] = posted, _held, others),
    do: others != [] or Enum.any?(posted, fn {_p, shown} -> shown != first end)

  defp other?([{_p, shown}], held, others),
    do: not Enum.any?(held, &(shown(&1) == shown)) and Enum.any?(others, &(shown(&1) == shown))

  defp shown({_j, %{"_type" => type} = block}) do
    html = PortableText.to_html([block])
    [_box, words] = :binary.split(html, ~s(contenteditable="false">))
    {type, Html.plain(binary_part(words, 0, byte_size(words) - byte_size("</div>")))}
  end

  # `%{position => [item]}`: what comes in the place of each posted box.
  defp match(posted, held, around) do
    seen = MapSet.new(posted, &elem(&1, 1))
    held = for one <- held, do: {one, shown(one)}

    if in_place?(posted, held, seen),
      do: Map.new(own(places(posted), blocks(held))),
      else: by_look(posted, held, seen, around)
  end

  # As many boxes as blocks, and each shows what the block in its place does, or
  # that block shows what no box does: another editor changed it, and this page has
  # not drawn that yet.
  defp in_place?(posted, held, seen) do
    length(posted) == length(held) and
      posted
      |> Enum.zip(held)
      |> Enum.all?(fn {{_p, shown}, {_block, look}} -> shown == look or look not in seen end)
  end

  defp by_look(posted, held, seen, around) do
    look = Enum.group_by(held, &elem(&1, 1), &elem(&1, 0))

    {found, left} =
      posted
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Enum.reduce({%{}, []}, fn {shown, places}, {found, left} ->
        blocks = Map.get(look, shown, [])
        {mine, more} = Enum.split(places, length(blocks))
        copy = for {_j, block} <- Enum.take(blocks, 1), do: {block, nil, nil}
        {Map.merge(found, assign(mine, blocks, around)), Enum.map(more, &{copy, &1}) ++ left}
      end)

    # The boxes left are the blocks no box shows, in order, first those that show
    # what no block does. One too many is a copy of the block it shows. When there is
    # none, somebody else took that block out, and the box adds nothing.
    unseen = for {one, look} <- held, look not in seen, do: one
    {places, more} = left |> Enum.sort() |> Enum.split(length(unseen))

    found
    |> Map.merge(places |> Enum.map(&elem(&1, 1)) |> Enum.sort() |> assign(unseen, around))
    |> Map.merge(Map.new(more, fn {copy, p} -> {p, copy} end))
  end

  defp places(posted), do: Enum.map(posted, &elem(&1, 0))
  defp blocks(held), do: Enum.map(held, &elem(&1, 0))

  defp assign([], _blocks, _around), do: %{}

  defp assign(places, blocks, around) do
    n = length(places)

    same? =
      blocks |> Enum.uniq_by(fn {_j, block} -> Map.delete(block, "_key") end) |> length() == 1

    if n == length(blocks) or same? do
      Map.new(own(places, blocks))
    else
      case beside(places, blocks, around) do
        nil ->
          # Not known which was taken out: all of them stay.
          {first, rest} = Enum.split(blocks, n)
          {p, [last]} = places |> own(first) |> List.last()
          stay = for {j, block} <- rest, do: {block, {:own, j}, nil}
          places |> own(first) |> Map.new() |> Map.put(p, [last | stay])

        chosen ->
          Map.new(own(places, chosen))
      end
    end
  end

  defp own(places, blocks),
    do: Enum.zip_with(places, blocks, fn p, {j, block} -> {p, [{block, {:own, j}, nil}]} end)

  # For each box the stored block between the same words, when there is exactly one
  # for each, and they are in stored order. A neighbour is the nearest one that is
  # none of these boxes: which of two that stand together is left cannot be seen.
  defp beside(places, blocks, {items, stored}) do
    there = blocks |> Enum.map(&elem(&1, 0)) |> sides(stored)

    beside =
      for({j, _block} = one <- blocks, side <- there[j], do: {side, one})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    here = sides(places, items)

    chosen =
      for p <- places do
        case here[p] |> Enum.flat_map(&Enum.take(beside[&1] || [], 2)) |> Enum.uniq() do
          [one] -> one
          _ -> nil
        end
      end

    if Enum.all?(chosen) and chosen == chosen |> Enum.uniq() |> Enum.sort_by(&elem(&1, 0)),
      do: chosen
  end

  # `%{index => [{:before, words}, {:later, words}]}`; a side with no words is left out.
  defp sides(indexes, all) do
    before = nearest(indexes, -1)
    later = indexes |> Enum.reverse() |> nearest(1)

    Map.new(indexes, fn i ->
      sides = [before: at(all, before[i]), later: at(all, later[i])]
      {i, Enum.reject(sides, &(elem(&1, 1) == ""))}
    end)
  end

  defp nearest(indexes, step),
    do: Enum.reduce(indexes, %{}, &Map.put(&2, &1, Map.get(&2, &1 + step, &1 + step)))

  defp at(all, i) when i < 0 or i >= tuple_size(all), do: :edge
  defp at(all, i), do: all |> elem(i) |> words()

  defp words({block, _src, _open}), do: words(block)

  defp words(%{"_type" => "block", "children" => children}) when is_list(children) do
    children
    |> Enum.map_join(&((is_map(&1) && is_binary(&1["text"]) && &1["text"]) || ""))
    |> String.replace("\u00A0", " ")
    |> String.trim()
  end

  defp words(_block), do: ""
end
