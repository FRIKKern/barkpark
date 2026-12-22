defmodule Barkpark.Content.PortableText.Named do
  @moduledoc """
  What a name in the rich text editor's HTML stands for, for
  `Barkpark.Content.PortableText` (task-1d3ebe3d1a3d910a).

  The HTML names a mark definition (`data-pt-def`) and an inline object
  (`data-pt-object`) by `_key`, and the value is always the stored one. A key is
  unique in its own block only: two paragraphs can use one key for different
  things, and keys made from a block's place (`b0m0`) often do. So a name with
  more than one meaning is read against the stored block that the posted one
  replaces, `near`: `{:own, index}`, or for a new block the ones beside it,
  `{:beside, [index]}`. At the first reading that is not known (`:unknown`), and
  any of them will do: the block is read again if it was edited.
  """

  alias Barkpark.Content.LinkHref
  alias Barkpark.Content.PortableText.ParseMemo

  # A link with none of the link row's fields (`link_extra/1`).
  @no_extra %{kind: nil, file_name: nil, params: nil, new_tab: nil}

  # How many stored blocks with one key and one address are read for the words
  # they mark, at most, for each new block that uses the key.
  @max_same 20

  @doc "The name of an inline object: its `_key`, or with none all it holds."
  def object_name(%{"_key" => k}) when is_binary(k), do: k
  def object_name(object), do: {:keyless, object}

  @doc """
  `%{name => {stored indexes, value}}` of `[{name, {stored index, value}}]`. A
  name that stands for different values holds them all, `{:many, …}`: in stored
  order, by stored block, and by how the editor shows them (`shown`).
  `pick_def/5` and `pick_object/3` say which one a posted block means.
  """
  def by_key(entries, shown) do
    {map, many} =
      Enum.reduce(entries, {%{}, []}, fn {name, {j, value}}, {acc, many} ->
        case acc do
          %{^name => {:many, all}} ->
            {%{acc | name => {:many, [{j, value} | all]}}, many}

          %{^name => {js, ^value}} ->
            {%{acc | name => {[j | js], value}}, many}

          %{^name => {js, first}} ->
            {%{acc | name => several(js, first, j, value)}, [name | many]}

          _ ->
            {Map.put(acc, name, {[j], value}), many}
        end
      end)

    Enum.reduce(many, map, fn name, acc ->
      Map.update!(acc, name, fn {:many, all} ->
        all = Enum.reverse(all)
        shown = Enum.group_by(all, fn {_j, value} -> shown.(value) end)
        {:many, %{all: all, block: Map.new(all, &{elem(&1, 0), &1}), shown: shown}}
      end)
    end)
  end

  # The blocks that had the first value, in reverse, and the one that differs.
  defp several(js, first, j, value), do: {:many, [{j, value} | Enum.map(js, &{&1, first})]}

  @doc "Values the Studio has just made, as `by_key/2` holds a stored one."
  def made(new), do: Map.new(new, fn {k, value} -> {k, {[], value}} end)

  @doc """
  Every value the stored blocks have in an attribute the editor's HTML shows:
  mark names, addresses, file names and parameters (`Html.canonical/2`).
  """
  def shown(stored) when is_list(stored) do
    for block <- stored,
        is_map(block),
        value <- shown_values(block),
        is_binary(value),
        into: MapSet.new(),
        do: value
  end

  defp shown_values(block) do
    marks = for %{"marks" => marks} <- list(block["children"]), mark <- list(marks), do: mark

    defs =
      for %{} = def <- list(block["markDefs"]),
          value <- [def["_key"], link_def_href(def), def["damFileName"], def["linkParams"]],
          do: value

    marks ++ defs
  end

  defp list(value), do: if(is_list(value), do: value, else: [])

  @doc "The posted key of a mark that names a definition, or nil."
  def def_name({:link_def, k, _href, _extra}), do: k
  def def_name({:def, k}), do: k
  def def_name(_mark), do: nil

  @doc """
  Which of the stored definitions with this key the block means: the one in the
  stored block it replaces, whatever address the editor gave it. But when that
  one is also in the block with its own address, this one was moved here. A new
  block means one with the address shown, first the one whose marked words these
  are, then one beside it.
  """
  def pick_def(many, _use, address, _text, %{near: :unknown}),
    do: first(many.shown[address] || many.all)

  def pick_def(many, use, address, _text, %{near: {:own, j}} = ctx)
      when is_map_key(many.block, j) do
    {_j, own} = many.block[j]
    shown = address(own)

    if address == shown or not shown_too?(ctx.spans, def_name(use), shown),
      do: own,
      else: elem(hd(many.shown[address] || [{j, own}]), 1)
  end

  def pick_def(many, use, address, text, ctx) do
    same = Map.get(many.shown, address, [])
    near = near(many, ctx.near)
    near_same = Enum.filter(near, fn {_j, def} -> address(def) == address end)
    k = def_name(use)
    words = fn {j, _def} -> String.contains?(marked_text(ctx, j, k), text) end

    found = Enum.find(near_same, words) || same |> Enum.take(@max_same) |> Enum.find(words)
    first(List.wrap(found) ++ near_same ++ Enum.take(same, 1) ++ near ++ Enum.take(many.all, 1))
  end

  defp first([{_j, value} | _]), do: value

  @doc """
  An inline object's attribute holds all of the object as it was drawn, so the
  one that is the same is meant; else (it was edited since) the one of the
  stored block this one replaces, or beside it.
  """
  def pick_object(many, posted, near) do
    first(Map.get(many.shown, posted, []) ++ near(many, near) ++ many.all)
  end

  defp near(_many, :unknown), do: []
  defp near(many, {:own, j}), do: near(many, {:beside, [j]})
  defp near(many, {:beside, js}), do: for(j <- js, entry = many.block[j], do: entry)

  @doc """
  The stored definition behind a key's second address: one with that key, or,
  after a save that gave it a key of its own, one of the block's own.
  """
  def moved_def({:many, %{shown: %{} = shown}}, address, _ctx) when is_map_key(shown, address),
    do: shown[address] |> hd() |> elem(1)

  def moved_def(_entry, address, %{near: {:own, j}} = ctx) do
    case elem(ctx.stored, j) do
      %{"markDefs" => defs} when is_list(defs) -> Enum.find(defs, &(address(&1) == address))
      _ -> nil
    end
  end

  def moved_def(_entry, _address, _ctx), do: nil

  defp shown_too?(spans, k, address) do
    Enum.any?(spans, fn span ->
      Enum.any?(Map.get(span, :marks, []), &(def_name(&1) == k and address(&1) == address))
    end)
  end

  # The words `k` marks in stored block `j`. Each block is read once in a save
  # (`ctx.ref` names this reading of the stored blocks).
  defp marked_text(ctx, j, k) do
    texts = ParseMemo.parsed({ctx.ref, j}, fn -> marked_texts(elem(ctx.stored, j)) end)
    Map.get(texts, k, "")
  end

  defp marked_texts(block) do
    for %{"text" => text, "marks" => marks} when is_binary(text) <- list(block["children"]),
        mark <- list(marks),
        reduce: %{} do
      acc -> Map.update(acc, mark, [text], &[&1 | text])
    end
    |> Map.new(fn {mark, text} -> {mark, IO.iodata_to_binary(text)} end)
  end

  @doc """
  The address and the link fields a mark is shown with in the editor, posted or
  stored; nil for one that is not shown as a link.
  """
  def address({:link_def, _k, href, extra}), do: {href, extra}
  def address({:def, _k}), do: nil

  def address(%{} = def) do
    href = link_def_href(def)

    if is_binary(href) and drawable_href?(href),
      do: {href, Map.merge(@no_extra, shown_extra(def))},
      else: nil
  end

  defp shown_extra(%{"_type" => "linkAnnotation"} = def) do
    dam? = def["linkType"] == "dam"
    params = def["linkParams"]

    %{
      kind: if(dam?, do: "dam"),
      file_name: if(dam? and is_binary(def["damFileName"]), do: def["damFileName"]),
      params: if(link_kind(def) == "internal" and is_binary(params) and params != "", do: params),
      new_tab: if(is_boolean(def["openInNewTab"]), do: def["openInNewTab"])
    }
  end

  defp shown_extra(_def), do: %{}

  @doc "Whether an address may be drawn (`LinkHref`). An empty one is drawn and read as before."
  def drawable_href?(href), do: href == "" or LinkHref.allowed?(href)

  @doc """
  The address a link mark definition shows in the editor. A Sanity
  `linkAnnotation` keeps its target in one of four fields by `linkType`; an
  internal link names a document, shown as `#internal:<id>`.
  """
  def link_def_href(%{"_type" => "link", "href" => href}) when is_binary(href), do: href

  def link_def_href(%{"_type" => "linkAnnotation"} = def) do
    cond do
      def["linkType"] == "email" or def["isMailto"] == true ->
        if is_binary(def["email"]), do: "mailto:" <> def["email"], else: nil

      def["linkType"] == "dam" ->
        def["damFileUrl"]

      match?(%{"_ref" => ref} when is_binary(ref), def["internalLink"]) and
          def["linkType"] in [nil, "internal"] ->
        "#internal:" <> def["internalLink"]["_ref"]

      is_binary(def["url"]) ->
        def["url"]

      is_binary(def["href"]) ->
        def["href"]

      true ->
        nil
    end
  end

  def link_def_href(_def), do: nil

  @doc "What a link mark definition points to: `linkType`, or `internal` by its address."
  def link_kind(def) do
    case link_def_href(def) do
      "#internal:" <> _ -> "internal"
      _ -> def["linkType"]
    end
  end
end
