defmodule Barkpark.Content.PortableText.Named do
  @moduledoc """
  What a name in the rich text editor's HTML stands for, for
  `Barkpark.Content.PortableText` (task-1d3ebe3d1a3d910a).

  The HTML names a mark definition (`data-pt-def`) and an inline object
  (`data-pt-object`) by `_key`, and the value is always the stored one. A key is
  unique in its own block only: two paragraphs can use one key for different
  things, and keys made from a block's place (`b0m0`) often do.

  Such a name is what the stored block that the posted one replaces has under it
  (`own`, that block's index), or what is shown the same way, when that is one
  thing only. Where neither says, it is the last one stored, as it was before.
  """

  alias Barkpark.Content.LinkHref

  # A link with none of the link row's fields (`link_extra/1`).
  @no_extra %{kind: nil, file_name: nil, params: nil, new_tab: nil}

  # A key made from a place (`b0m1`), as a save gives the second of two.
  @made_key ~r/\Ab\d+m\d+\z/

  @doc "The name of an inline object: its `_key`, or with none all it holds."
  def object_name(%{"_key" => k}) when is_binary(k), do: k
  def object_name(object), do: {:keyless, object}

  @doc """
  `%{name => {stored indexes, value}}` of `[{name, {stored index, value}}]`. A
  name that stands for different values holds `{:many, …}`: the value of each
  stored block, the one shown each way (`shown`; `:several` when they differ),
  and the last one.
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
      Map.update!(acc, name, fn {:many, [{_j, last} | _] = all} ->
        all = Enum.reverse(all)
        {:many, %{block: Map.new(all), shown: shown_once(all, shown), last: last}}
      end)
    end)
  end

  defp shown_once(all, shown) do
    Enum.reduce(all, %{}, fn {_j, value}, acc ->
      Map.update(acc, shown.(value), {:one, value}, fn
        {:one, ^value} -> {:one, value}
        _ -> :several
      end)
    end)
  end

  # The blocks that had the first value, in reverse, and the one that differs.
  defp several(js, first, j, value), do: {:many, [{j, value} | Enum.map(js, &{&1, first})]}

  @doc "Values the Studio has just made, as `by_key/2` holds a stored one."
  def made(new), do: Map.new(new, fn {k, value} -> {k, {[], value}} end)

  defp list(value), do: if(is_list(value), do: value, else: [])

  @doc """
  Every value the stored blocks have in an attribute the editor's HTML shows, but
  for an object's JSON (`Html.canonical/2`).
  """
  def shown(stored) when is_list(stored) do
    for block <- stored,
        value <- shown_values(block),
        is_binary(value),
        into: MapSet.new(),
        do: value
  end

  @doc "The stored inline objects, by the name the editor's HTML gives them."
  def shown_objects(stored) do
    for(
      %{"_type" => "block", "children" => children} <- stored,
      %{"_type" => type} = object when is_binary(type) and type != "span" <- list(children),
      do: object
    )
    |> Enum.group_by(&object_name/1)
  end

  defp shown_values(%{"_type" => "block"} = block) do
    marks = for %{"marks" => marks} <- list(block["children"]), mark <- list(marks), do: mark

    defs =
      for %{} = def <- list(block["markDefs"]),
          value <- [def["_key"], link_def_href(def), def["damFileName"], def["linkParams"]],
          do: value

    marks ++ defs
  end

  defp shown_values(object), do: [object["_key"], object["_type"]]

  @doc "The posted key of a mark that names a definition, or nil."
  def def_name({:link_def, k, _href, _extra}), do: k
  def def_name({:def, k}), do: k
  def def_name(_mark), do: nil

  @doc """
  The stored definitions a block's posted spans name: each posted key, and each
  key with the address it is shown with.
  """
  def named_in(spans) do
    for %{marks: marks} <- spans, use <- marks, k = def_name(use), reduce: %{} do
      acc -> acc |> Map.put(k, true) |> Map.put({k, address(use)}, true)
    end
  end

  @doc """
  Which of the stored definitions with this key the block means: `{:stored,
  def}`, or `{:unsure, def}`. It is the one in the stored block it replaces
  (`ctx.own`), whatever address the editor gave it. But when that one is also in
  the block with its own address, this is another: the one with this address. A
  new block has only the address to go by.
  """
  def pick_def(many, use, ctx) do
    address = address(use)
    one = one(many, address)

    case Map.fetch(many.block, ctx.own) do
      {:ok, own} ->
        shown = address(own)

        cond do
          address == shown or not is_map_key(ctx.held, {def_name(use), shown}) -> {:stored, own}
          one != nil -> {:stored, one}
          true -> {:unsure, own}
        end

      :error ->
        {:stored, one || many.last}
    end
  end

  @doc """
  The stored definition behind a key's second address in a block, or nil: one of
  the stored block it replaces, with that key or with one a save made for it that
  no name in the post is for, or the only link there is with the posted key.
  """
  def second_def(use, address, ctx) do
    k = def_name(use)
    own = if ctx.own, do: list(elem(ctx.stored, ctx.own)["markDefs"]), else: []

    own =
      for %{"_key" => key} = def when is_binary(key) <- own,
          key == k or (Regex.match?(@made_key, key) and not is_map_key(ctx.held, key)),
          address(def) == address,
          uniq: true,
          do: def

    case {own, ctx.defs[k]} do
      {[def], _} -> def
      {[], {:many, many}} -> one(many, address)
      {[], {_js, def}} when ctx.annotations == :open -> if address && address(def), do: def
      _ -> nil
    end
  end

  defp one(many, address) do
    case many.shown do
      %{^address => {:one, value}} -> value
      _ -> nil
    end
  end

  @doc """
  An inline object's attribute holds all of the object as it was drawn, so the
  one that is the same is meant; else (it was edited since) the one of the stored
  block this one replaces.
  """
  def pick_object(many, posted, own),
    do: one(many, posted) || Map.get(many.block, own) || many.last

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
