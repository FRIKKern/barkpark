defmodule Barkpark.Content.HtmlString do
  @moduledoc """
  A rich text stored as an HTML string, and whether it can become Portable
  Text without losing anything (task-17e71e1567aa0ab3).

  Owner ruling #44 turns such a string into blocks at a save. The reader
  (`PortableText.from_html/3`) drops what it has no block for: the cells of a
  table ran together, an image was gone. So a string is converted only when
  `blocks/2` says the blocks hold all of it; else it stays as stored, byte for
  byte.

  How that is known: the string is read a second time, by a reader that
  drops nothing. It writes down the text's outline: each paragraph, heading,
  quote and list item in order, with its level, its words, and for each word
  its marks and the address it links to. Whatever it does not know (an
  element, an attribute, a comment, a character reference, a tag left open)
  makes the string lossy; there is no list of what may be dropped. The
  outline is then compared with the outline of the blocks the first reader
  made. Two readers that agree on everything, one of which gives up rather
  than skip, is the proof.

  What counts as the same text: `b` and `strong`, `i` and `em`, `strike`,
  `del` and `s`; a `div` and a `p`; a `div` around paragraphs; a `span` with
  no attributes; runs of spaces and line ends, which a browser draws as one
  space; a `br` at the very end of a paragraph, which it does not draw.
  """

  alias Barkpark.Content.HtmlEntities
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableText.ParseMemo

  @marks %{
    "strong" => "strong",
    "b" => "strong",
    "em" => "em",
    "i" => "em",
    "u" => "underline",
    "s" => "strike-through",
    "strike" => "strike-through",
    "del" => "strike-through",
    "code" => "code"
  }

  @headings ~w(h1 h2 h3 h4 h5 h6)
  @lists %{"ul" => "bullet", "ol" => "number"}
  @blocks ["p", "div", "blockquote", "ul", "ol", "li" | @headings]
  @known ["a", "br", "span" | @blocks] ++ Map.keys(@marks)

  @doc """
  `{:ok, blocks}` when the blocks hold all of `html`, else `:lossy`. `field`
  is the field map: the annotations it declares decide what a link becomes.
  """
  @spec blocks(String.t(), map() | nil) :: {:ok, [map()]} | :lossy
  def blocks(html, field \\ nil) when is_binary(html) do
    # What of the field the answer rests on: the annotations it declares.
    declared = field && Map.take(field, ["blocks", "format"])
    ParseMemo.parsed({:html_string, html, declared}, fn -> read(html, field) end)
  end

  @doc "Whether `html` must stay a string (`blocks/2`)."
  @spec lossy?(String.t(), map() | nil) :: boolean()
  def lossy?(html, field \\ nil), do: blocks(html, field) == :lossy

  @doc "Whether `blocks` hold all of `html` and nothing else, whatever their keys and kinds of link."
  @spec holds?(String.t(), term()) :: boolean()
  def holds?(html, blocks) when is_binary(html) and is_list(blocks) do
    outline(html) == Enum.map(blocks, &block_outline/1)
  catch
    :lossy -> false
  end

  def holds?(_html, _blocks), do: false

  @doc """
  Whether a posted string is the stored one, as a page holds it that nobody
  typed in: a browser reads Windows line ends as plain ones, and a text area
  drops a line end right after its tag.
  """
  @spec same?(String.t(), String.t()) :: boolean()
  def same?(posted, stored) when is_binary(posted) and is_binary(stored),
    do: posted == stored or line_ends(posted) == line_ends(stored)

  defp line_ends(html) do
    case html |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") do
      "\n" <> rest -> rest
      text -> text
    end
  end

  defp read(html, field) do
    outline = outline(html)

    # Nothing but empty paragraphs: an empty text.
    if Enum.all?(outline, &match?({kind, []} when is_binary(kind), &1)) do
      case PortableText.from_html(html, [], field: field) do
        [] -> {:ok, []}
        _ -> :lossy
      end
    else
      blocks = PortableText.from_html(html, [], field: field, stored_string: true)
      if Enum.map(blocks, &block_outline/1) == outline, do: {:ok, blocks}, else: :lossy
    end
  catch
    :lossy -> :lossy
  end

  defp outline(html), do: html |> tokens([]) |> tree() |> flow(1) |> touching()

  # ── The string as tags and text ──────────────────────────────────────────

  defp tokens("", acc), do: Enum.reverse(acc)

  defp tokens("</" <> rest, acc) do
    case Regex.run(~r/\A([a-zA-Z][a-zA-Z0-9]*)[ \t\r\n\f]*>/, rest) do
      [all, name] -> tokens(after_(rest, all), [{:close, known(name)} | acc])
      nil -> throw(:lossy)
    end
  end

  defp tokens(<<"<", c, _::binary>> = html, acc) when c in ?a..?z or c in ?A..?Z do
    case Regex.run(~r/\A<([a-zA-Z][a-zA-Z0-9]*)([^<>]*)>/, html) do
      [all, name, attrs] ->
        name = known(name)
        tokens(after_(html, all), [{:open, name, attrs(name, attrs)} | acc])

      nil ->
        throw(:lossy)
    end
  end

  # A comment, a doctype, a processing instruction.
  defp tokens(<<"<", c, _::binary>>, _acc) when c in [?!, ??], do: throw(:lossy)

  defp tokens(<<"<", rest::binary>>, acc), do: tokens(rest, [{:text, "<"} | acc])

  defp tokens(html, acc) do
    [text | _] = :binary.split(html, "<")
    tokens(after_(html, text), [{:text, decode(text)} | acc])
  end

  defp after_(html, read),
    do: binary_part(html, byte_size(read), byte_size(html) - byte_size(read))

  defp known(name) do
    name = String.downcase(name)
    if name in @known, do: name, else: throw(:lossy)
  end

  # No element but a link has an attribute, and a link has its address only.
  defp attrs("a", attrs) do
    case Regex.run(
           ~r/\A[ \t\r\n\f]+href[ \t\r\n\f]*=[ \t\r\n\f]*(?:"([^"]*)"|'([^']*)')[ \t\r\n\f]*\z/i,
           attrs,
           capture: :all_but_first
         ) do
      [href] -> decode(href)
      ["", href] -> decode(href)
      nil -> throw(:lossy)
    end
  end

  defp attrs("br", attrs),
    do: if(attrs =~ ~r/\A[ \t\r\n\f]*\/?\z/, do: nil, else: throw(:lossy))

  defp attrs(_name, attrs),
    do: if(attrs =~ ~r/\A[ \t\r\n\f]*\z/, do: nil, else: throw(:lossy))

  defp decode(text) do
    if String.contains?(text, "\0") or not String.valid?(text), do: throw(:lossy)
    [head | rest] = :binary.split(text, "&", [:global])
    IO.iodata_to_binary([head | Enum.map(rest, &reference/1)])
  end

  defp reference(rest) do
    with [_, name] <- Regex.run(~r/\A(#?[a-zA-Z0-9]+);/, rest) do
      case HtmlEntities.char(name) do
        nil -> throw(:lossy)
        char -> [char, after_(rest, name <> ";")]
      end
    else
      nil -> if HtmlEntities.open?(rest), do: throw(:lossy), else: ["&", rest]
    end
  end

  # ── The tags as a tree: every one closed, in order ───────────────────────

  defp tree(tokens), do: tree(tokens, [{nil, nil, []}])

  defp tree([], [{nil, nil, nodes}]), do: Enum.reverse(nodes)
  defp tree([], _open), do: throw(:lossy)
  defp tree([{:text, text} | rest], open), do: tree(rest, put(open, text))
  defp tree([{:open, "br", _} | rest], open), do: tree(rest, put(open, :br))
  defp tree([{:open, tag, attr} | rest], open), do: tree(rest, [{tag, attr, []} | open])

  defp tree([{:close, tag} | rest], [{tag, attr, nodes} | open]),
    do: tree(rest, put(open, {tag, attr, Enum.reverse(nodes)}))

  defp tree([{:close, _tag} | _rest], _open), do: throw(:lossy)

  defp put([{tag, attr, nodes} | open], node), do: [{tag, attr, [node | nodes]} | open]

  # ── The outline ──────────────────────────────────────────────────────────

  # Blocks one after another. Words outside any block are a paragraph.
  defp flow(nodes, level) do
    nodes
    |> Enum.chunk_by(&block?/1)
    |> Enum.flat_map(fn [first | _] = run ->
      cond do
        block?(first) -> Enum.flat_map(run, &block(&1, level))
        blank?(run) -> []
        true -> [{"normal", inline(run)}]
      end
    end)
  end

  defp block?({tag, _, _}), do: tag in @blocks
  defp block?(_node), do: false

  defp blank?(nodes), do: Enum.all?(nodes, &(is_binary(&1) and &1 =~ ~r/\A[ \t\r\n\f]*\z/))

  defp block({"p", _, nodes}, _level), do: [{"normal", inline(nodes)}]
  defp block({tag, _, nodes}, _level) when tag in @headings, do: [{tag, inline(nodes)}]

  defp block({"div", _, nodes}, level) do
    if Enum.any?(nodes, &block?/1), do: flow(nodes, level), else: [{"normal", inline(nodes)}]
  end

  defp block({"blockquote", _, nodes}, _level) do
    case own_text(nodes) do
      {inline, []} -> [{"blockquote", inline}]
      _ -> throw(:lossy)
    end
  end

  defp block({list, _, nodes}, level) when is_map_key(@lists, list) do
    items = Enum.reject(nodes, &blank?([&1]))
    # Nothing is drawn, but it keeps the lists on its two sides apart.
    if items == [], do: throw(:lossy)

    items =
      Enum.flat_map(items, fn
        {"li", _, nodes} ->
          {inline, lists} = own_text(nodes)

          [
            {{@lists[list], level}, inline}
            | touching(Enum.flat_map(lists, &block(&1, level + 1)))
          ]

        _ ->
          throw(:lossy)
      end)

    [{:starts, @lists[list], level}] ++ items ++ [{:ends, @lists[list], level}]
  end

  # A `li` outside a list.
  defp block(_node, _level), do: throw(:lossy)

  # The words of a quote or a list item, on their own or in one paragraph,
  # and the lists after them.
  defp own_text(nodes) do
    {words, rest} = Enum.split_while(nodes, &(not block?(&1)))
    rest = Enum.reject(rest, &blank?([&1]))

    {inline, lists} =
      case rest do
        [{tag, _, nodes} | lists] when tag in ["p", "div"] ->
          if blank?(words), do: {inline(nodes), lists}, else: throw(:lossy)

        lists ->
          {inline(words), lists}
      end

    if Enum.all?(lists, &match?({tag, _, _} when is_map_key(@lists, tag), &1)),
      do: {inline, lists},
      else: throw(:lossy)
  end

  # Blocks do not say where a list ends: two of one kind in a row would become
  # one. Where they touch, the text is lossy; else the lists' ends are left out.
  defp touching(entries) do
    {entries, _last} =
      Enum.flat_map_reduce(entries, nil, fn
        {:starts, kind, level}, {kind, level} -> throw(:lossy)
        {:starts, _kind, _level}, _last -> {[], nil}
        {:ends, kind, level}, _last -> {[], {kind, level}}
        entry, _last -> {[entry], nil}
      end)

    entries
  end

  # Words as `[{text, marks} | :br]`, the marks as a set.
  defp inline(nodes) do
    nodes |> Enum.flat_map(&runs(&1, [])) |> settle() |> drop_last_br()
  end

  defp runs(text, marks) when is_binary(text), do: [{text, marks}]
  defp runs(:br, _marks), do: [:br]
  defp runs({"span", _, nodes}, marks), do: Enum.flat_map(nodes, &runs(&1, marks))

  defp runs({"a", href, nodes}, marks) do
    if Enum.any?(marks, &match?({:link, _}, &1)), do: throw(:lossy)
    inside = Enum.flat_map(nodes, &runs(&1, [{:link, href} | marks]))
    # A link around nothing: no word carries its address.
    if Enum.all?(inside, &(&1 == :br or blank?([elem(&1, 0)]))), do: throw(:lossy)
    inside
  end

  defp runs({tag, _, nodes}, marks) when is_map_key(@marks, tag),
    do: Enum.flat_map(nodes, &runs(&1, [@marks[tag] | marks]))

  defp runs(_block, _marks), do: throw(:lossy)

  # Spaces as a browser draws them, none at the ends, words with the same
  # marks together.
  defp settle(runs) do
    runs
    |> Enum.reduce({[], true}, fn
      :br, {acc, _space?} ->
        {[:br | acc], true}

      {text, marks}, {acc, space?} ->
        text = Regex.replace(~r/[ \t\r\n\f]+/, text, " ")
        text = if space?, do: String.trim_leading(text, " "), else: text

        if text == "",
          do: {acc, space?},
          else:
            {join(acc, text, marks |> Enum.uniq() |> Enum.sort()), String.ends_with?(text, " ")}
    end)
    |> elem(0)
    |> trim_end()
  end

  defp join([{before, marks} | acc], text, marks), do: [{before <> text, marks} | acc]
  defp join(acc, text, marks), do: [{text, marks} | acc]

  # Reversed here: the last word first.
  defp trim_end([{text, marks} | acc]) do
    case String.trim_trailing(text, " ") do
      "" -> trim_end(acc)
      text -> [{text, marks} | acc]
    end
  end

  defp trim_end(acc), do: acc

  # One line break at the end is not drawn. One more is an empty line, which
  # the reader of blocks trims off.
  defp drop_last_br([:br | rest]) do
    case trim_end(rest) do
      [:br | _] -> throw(:lossy)
      rest -> Enum.reverse(rest)
    end
  end

  defp drop_last_br(runs), do: Enum.reverse(runs)

  # ── The same outline, of blocks ──────────────────────────────────────────

  defp block_outline(%{"_type" => "block", "children" => [_ | _] = children} = block) do
    links = Map.new(block["markDefs"] || [], &{&1["_key"], {:link, address(&1)}})

    runs =
      Enum.flat_map(children, fn
        %{"_type" => "span", "text" => text} = span when is_binary(text) ->
          marks = Enum.map(span["marks"] || [], &Map.get(links, &1, &1))
          text |> String.split("\n") |> Enum.map(&{&1, marks}) |> Enum.intersperse(:br)

        # An inline object.
        child ->
          [{" ", [child]}]
      end)

    kind =
      case block do
        %{"listItem" => item, "level" => level, "style" => "normal"} -> {item, level}
        %{"style" => style} when not is_map_key(block, "listItem") -> style
        _ -> :unknown
      end

    {kind, runs |> settle() |> Enum.reverse()}
  end

  defp block_outline(_block), do: :unknown

  # A link's address, when the link still is one: an address read as another
  # document's id or as a file of the library is another kind of link.
  defp address(%{"linkType" => type}) when type in ["internal", "dam"], do: nil
  defp address(def), do: PortableText.def_href(def)
end
