defmodule Barkpark.PortableDoc.FromMarkdown.ListSplit do
  @moduledoc """
  Text after a list item's nested list, for `Barkpark.PortableDoc.FromMarkdown`.

  An item's text always comes before its children. Text after the item's
  nested list (while that list is kept as a list) becomes the next item at the
  same level, in source order; in an ordered list it takes the next number.
  Each item made so adds one notice `%{"code" => "list_item_split", "path",
  "line", "lines"}`: the new item's path, its text's first source line (from 1)
  and how many lines it spans. `@portable-doc/text` `readMarkdown` gives the
  same blocks and notices; the shared cases are portable-doc's
  `fixtures/list-split/` (copied to `test/support/fixtures/portable-doc-list-split`).

  The AST has no line numbers, so `number/1` numbers its list items in document
  order, a new item carries `{item number, split number}` under the key
  `:split` until `take/1` strips it and records its path, and `notices/3` finds
  the lines from EarmarkParser's own blocks, whose list items come in the same
  order. Only an import with a split parses for lines.
  """

  alias Barkpark.PortableDoc.FromMarkdown.Prepare
  alias EarmarkParser.Block

  @doc "The AST with each `li` numbered in document order under `:li` in its meta."
  @spec number(list()) :: list()
  def number(ast) when is_list(ast), do: ast |> number_all(0) |> elem(0)

  defp number_all(nodes, n) do
    Enum.map_reduce(nodes, n, fn
      {"li", attrs, children, meta}, n when is_list(children) and is_map(meta) ->
        {children, next} = number_all(children, n + 1)
        {{"li", attrs, children, Map.put(meta, :li, n)}, next}

      {tag, attrs, children, meta}, n when is_list(children) ->
        {children, next} = number_all(children, n)
        {{tag, attrs, children, meta}, next}

      other, n ->
        {other, n}
    end)
  end

  @doc """
  The blocks with every split marker taken out, and `{path, marker}` for each,
  in document order. An item left as only its content is its bare content.
  """
  @spec take([map()]) :: {[map()], [{String.t(), {non_neg_integer(), pos_integer()}}]}
  def take(blocks) do
    {blocks, found} =
      blocks
      |> Enum.with_index()
      |> Enum.map_reduce([], fn {block, i}, found -> take_block(block, "/blocks/#{i}", found) end)

    {blocks, Enum.reverse(found)}
  end

  defp take_block(%{"type" => "list", "items" => items} = list, path, found)
       when is_list(items) do
    {items, found} =
      items
      |> Enum.with_index()
      |> Enum.map_reduce(found, fn {item, i}, found ->
        take_item(item, "#{path}/items/#{i}", found)
      end)

    {%{list | "items" => items}, found}
  end

  defp take_block(block, _path, found), do: {block, found}

  defp take_item(%{} = item, path, found) do
    found = if Map.has_key?(item, :split), do: [{path, item.split} | found], else: found
    item = Map.delete(item, :split)

    {item, found} =
      case item do
        %{"children" => children} when is_list(children) ->
          {children, found} =
            children
            |> Enum.with_index()
            |> Enum.map_reduce(found, fn {child, i}, found ->
              take_block(child, "#{path}/children/#{i}", found)
            end)

          {%{item | "children" => children}, found}

        _ ->
          {item, found}
      end

    case item do
      %{"content" => content} when map_size(item) == 1 -> {content, found}
      _ -> {item, found}
    end
  end

  defp take_item(item, _path, found), do: {item, found}

  @doc """
  The `list_item_split` notices for the splits `take/1` found, given the parsed
  source and the lines `Prepare` added to it.
  """
  @spec notices(list(), String.t(), [pos_integer()]) :: [map()]
  def notices([], _source, _added), do: []

  def notices(splits, source, added) do
    spans = source |> list_items() |> Enum.map(&split_spans/1) |> List.to_tuple()

    for {path, {li, k}} <- splits do
      {first, last} =
        if li < tuple_size(spans),
          do: Enum.at(elem(spans, li), k - 1, {nil, nil}),
          else: {nil, nil}

      line = first && Prepare.line(first, added)
      lines = last && line && Prepare.line(last, added) - line + 1
      %{"code" => "list_item_split", "path" => path, "line" => line, "lines" => lines}
    end
  end

  # Each list item's child blocks, in document order, from EarmarkParser's own
  # parse (the AST renderer drops line numbers).
  defp list_items(source) do
    options = EarmarkParser.Options.normalize(gfm: true, smartypants: false)
    {blocks, _context} = EarmarkParser.Parser.parse_markdown(source, options)
    blocks |> items_in() |> Enum.reverse()
  end

  defp items_in(blocks), do: Enum.reduce(blocks, [], &items_in/2)

  defp items_in(%Block.ListItem{blocks: blocks}, acc),
    do: Enum.reduce(blocks, [blocks | acc], &items_in/2)

  defp items_in(%{blocks: blocks}, acc) when is_list(blocks),
    do: Enum.reduce(blocks, acc, &items_in/2)

  defp items_in(_block, acc), do: acc

  # {first line, last line} of each run of blocks after one of the item's nested
  # lists, in order: the text each split moves.
  defp split_spans(blocks) do
    blocks
    |> Enum.chunk_by(&match?(%Block.List{}, &1))
    |> Enum.drop_while(&(not match?([%Block.List{} | _], &1)))
    |> Enum.reject(&match?([%Block.List{} | _], &1))
    |> Enum.map(fn run -> {run |> hd() |> Map.get(:lnb), run |> List.last() |> last_line()} end)
  end

  defp last_line(%{lnb: lnb} = block) do
    own = lnb + max(length(own_lines(block)) - 1, 0)

    case block do
      %{blocks: [_ | _] = inner} -> max(own, inner |> List.last() |> last_line())
      _ -> own
    end
  end

  defp own_lines(%{lines: lines}) when is_list(lines), do: lines
  defp own_lines(%{line: lines}) when is_list(lines), do: lines
  defp own_lines(_block), do: []
end
