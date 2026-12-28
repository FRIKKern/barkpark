defmodule Barkpark.PortableDoc.Bpml.ListItems do
  @moduledoc """
  A list item in BPML (task-0b448ea0847a6b4f): how the printer spells it, how
  the parser shapes it, and what a push carries back by its id.

  An item prints as `<li id checked>` with the reader's words (its `content`
  when that is a non-empty list, else its `text`), then each child list as a
  nested `<ul>`:

      <ul id="steps">
        <li id="plan"><b>Plan</b>
          <ul ordered="true">
            <li>Build</li>
          </ul>
        </li>
      </ul>

  A child list may be any list type the reader draws (`list` and its
  aliases); it prints as `<ul>`, an ordered alias with `ordered="true"`. Lists
  nest at most `Validate.max_depth/0` levels, the depth a stored Paper may
  have; the parser refuses one level more.

  What the printer cannot round-trip, it does not print: the whole top-level
  block prints as one `<kept>` line (`Bpml.Unwritable`). The shapes that do so
  are `@fallbacks`, here and nowhere else.

  An item with an id prints what the printer can spell, even when it holds
  more: the pull shows its words, and `carry/2` brings the rest back on push
  from the stored item with that id, in the stored top-level block with the
  pushed block's id: its other keys, a `text` the reader does not show, and a
  `checked` that is not `true`. The unshown keys belong to the id. The pull
  names every such item by block and item id (`carried/1`).
  `Bpml.WriteWall` reads such an item as kept when it comes back with them
  byte-equal (`Bpml.WriteWall.Items`); `children` entries that are not lists
  are not carried, so an edit to their block is refused. Editing nested lists
  from a text copy needs a bp that sends the pull's fingerprint
  (`Bpml.PrintMark`); without it, a list holding nested lists or item ids
  comes home byte-equal or the push is refused.

  A push that adds a second item with an id already in the block is refused
  by that id (`check_ids/2`).

  Read back, a plain item is an inline array, as before; an item with an id,
  `checked` or nested lists is a map of `content` and those keys.

  An item of a checklist (a list with `task: true`) always reads back with its
  tick: no `checked` in the text is `checked: false`, the shape Studio and
  Markdown store (`ticked/1`). A stored item that holds no `checked` prints the
  same, and `carry/2` gives it back as stored when its words were not edited.

  A tick is told by its words, as HTML tells it: `checked`, `checked=""`,
  `checked="checked"` and `checked="true"` in any case are ticked, and
  `checked="false"` is not. Any other value is refused (`tick_attr/2`), as
  nobody can say what it meant. In an ordinary list, where no tick is shown,
  only `"true"` is ticked and nothing is refused.

  A list is a checklist by `task="true"` alone. Another text is kept as it is
  stored, so its paper can be pulled; a push may not bring in a new one
  (`check_tasks/2`), as the checklist would become an ordinary list.
  """

  alias Barkpark.PortableDoc.Validate

  @unordered_aliases ~w(bulletList bullet_list bulleted-list bulleted_list)
  @ordered_aliases ~w(ordered-list numbered_list)
  @list_types ["list" | @unordered_aliases ++ @ordered_aliases]

  # Keys the printer spells, one way or another. Any other key on an item
  # without an id is a field BPML cannot write.
  @spelled ~w(id content text checked children)

  # The shapes the printer cannot round-trip, one row each (lead condition a).
  # Each prints the whole top-level block as one <kept> line.
  @fallbacks %{
    # F1: an item without an id holding a field the printer cannot spell, or
    # any item whose `content` is not a list (the reader shows its `text`).
    f1: "holds a field BPML cannot write",
    # F2: an item without an id whose `children` is not a list, or holds an
    # entry that is not a list the reader draws.
    f2: "holds children that are not lists",
    # F3: a string item holding JSON inline nodes: the reader draws the nodes,
    # BPML would show the JSON.
    f3: "is a JSON string of inline nodes",
    # F4: lists nested deeper than a stored Paper may nest them.
    f4: "nests lists deeper than #{Validate.max_depth()} levels"
  }

  @doc "The fallback rows: `%{row => why}`."
  @spec fallbacks() :: %{atom() => String.t()}
  def fallbacks, do: @fallbacks

  @doc """
  How the printer spells item `n` of a list at nesting `level` (the top list
  is level 1): `{:ok, attrs, inline, child_lists}`, or `{:fallback, why}`.
  `attrs` holds `id` and `checked` when they print; child lists come back as
  `list` blocks.
  """
  @spec spell(term(), pos_integer(), pos_integer()) ::
          {:ok, map(), term(), [map()]} | {:fallback, String.t()}
  def spell(item, n, level) do
    case fallback(item, level) do
      nil -> spelled(item)
      {row, detail} -> {:fallback, "its item #{n} #{@fallbacks[row]}#{detail}"}
    end
  end

  defp fallback(item, _level) when is_binary(item),
    do: if(json_nodes?(item), do: {:f3, ""})

  defp fallback(%{} = item, level) do
    id? = id(item) != nil
    fields = unwritable(item, id?)

    cond do
      fields != [] -> {:f1, " (" <> Enum.join(fields, ", ") <> ")"}
      not id? and not children_lists?(item) -> {:f2, ""}
      level >= Validate.max_depth() and child_lists(item) != [] -> {:f4, ""}
      true -> nil
    end
  end

  defp fallback(_item, _level), do: nil

  defp unwritable(item, id?) do
    content = if is_list(item["content"]) or item["content"] == nil, do: [], else: ["content"]

    if id? do
      content
    else
      others = item |> Map.keys() |> Enum.reject(&(&1 in @spelled)) |> Enum.sort()
      text = if unshown_text?(item), do: ["text"], else: []
      checked = if item["checked"] in [nil, true, false], do: [], else: ["checked"]
      bad_id = if Map.has_key?(item, "id"), do: ["id"], else: []
      Enum.uniq(bad_id ++ others ++ content ++ text ++ checked)
    end
  end

  defp spelled(%{} = item) do
    attrs =
      %{}
      |> put_present("id", id(item))
      |> put_present("checked", if(item["checked"] == true, do: true))

    {:ok, attrs, words(item), child_lists(item)}
  end

  defp spelled(item), do: {:ok, %{}, item, []}

  # The reader's words for an item map (Render.Compose `paragraph_inline/1`).
  defp words(item) do
    case item do
      %{"content" => [_ | _] = content} -> content
      %{"text" => text} when is_binary(text) and text != "" -> [text_node(text)]
      _ -> []
    end
  end

  defp unshown_text?(item) do
    case Map.get(item, "text") do
      nil -> false
      "" -> false
      text -> not (is_binary(text) and not match?([_ | _], item["content"]))
    end
  end

  defp children_lists?(item) do
    case Map.get(item, "children") do
      nil -> true
      children when is_list(children) -> Enum.all?(children, &list?/1)
      _ -> false
    end
  end

  defp child_lists(item) do
    case Map.get(item, "children") do
      children when is_list(children) -> for c <- children, list?(c), do: normalize(c)
      _ -> []
    end
  end

  @doc "True for a child the reader draws as a list: a list type with an `items` list."
  @spec list?(term()) :: boolean()
  def list?(%{"type" => type, "items" => items}) when type in @list_types, do: is_list(items)
  def list?(_other), do: false

  @doc """
  `:unordered` or `:ordered` for a list type the reader draws as a `list`
  under another name; nil for `list` itself and every other type.
  """
  @spec alias_kind(term()) :: :unordered | :ordered | nil
  def alias_kind(t) when t in @unordered_aliases, do: :unordered
  def alias_kind(t) when t in @ordered_aliases, do: :ordered
  def alias_kind(_t), do: nil

  # The reader's own alias rule (Render.Compose): an unordered alias is a
  # `list`, an ordered one a `list` with `ordered: true`.
  defp normalize(%{"type" => t} = list) when t in @unordered_aliases,
    do: Map.put(list, "type", "list")

  defp normalize(%{"type" => t} = list) when t in @ordered_aliases,
    do: list |> Map.put("type", "list") |> Map.put("ordered", true)

  defp normalize(list), do: list

  defp json_nodes?(s) do
    match?({:ok, [%{} | _]}, Jason.decode(s))
  end

  defp id(%{"id" => id}) when is_binary(id) and id != "", do: id
  defp id(_item), do: nil

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp text_node(text), do: %{"type" => "text", "value" => text}

  # ── the print mark's row (`Bpml.PrintMark`) ─────────────────────────────────

  @doc """
  True when `value` holds, at any depth, a list item the printer before this
  form spelled without something: a child list, or an id.
  """
  @spec marked?(term()) :: boolean()
  def marked?(%{"type" => t, "items" => items} = list) when t in @list_types and is_list(items),
    do: Enum.any?(items, &item_marked?/1) or marked?(Map.delete(list, "items"))

  def marked?(%{} = map), do: Enum.any?(Map.values(map), &marked?/1)
  def marked?(list) when is_list(list), do: Enum.any?(list, &marked?/1)
  def marked?(_other), do: false

  defp item_marked?(%{} = item),
    do: id(item) != nil or child_lists(item) != [] or marked?(Map.get(item, "children"))

  defp item_marked?(_item), do: false

  @doc """
  `value` as the printer before this form spelled its lists: an item without
  its id and children, its words its `content` when that is a list, else its
  `text`.
  """
  @spec before_print(term()) :: term()
  def before_print(%{"type" => t, "items" => items} = list)
      when t in @list_types and is_list(items) do
    list
    |> Map.new(fn {k, v} -> {k, if(k == "items", do: v, else: before_print(v))} end)
    |> Map.put("items", Enum.map(items, &item_before_print/1))
  end

  def before_print(%{} = map), do: Map.new(map, fn {k, v} -> {k, before_print(v)} end)
  def before_print(list) when is_list(list), do: Enum.map(list, &before_print/1)
  def before_print(other), do: other

  defp item_before_print(%{} = item) do
    item = Map.drop(item, ["id", "children"])
    if is_list(item["content"]), do: Map.delete(item, "text"), else: item
  end

  defp item_before_print(item), do: item

  @doc "The blocks in `block` an old copy must bring home: the block, when it holds this form."
  @spec homes(map()) :: [map()]
  def homes(block), do: if(marked?(block), do: [block], else: [])

  @doc "What an old copy's refusal says block `v` holds."
  @spec stale_words(map()) :: String.t()
  def stale_words(v), do: "#{v["type"]} #{v["id"]} has nested lists or item ids"

  @doc """
  The stored paths of every item id and every item's child lists in `block`
  (canonical spelling); lists inside an item's children are under its
  `.children` path already.
  """
  @spec stale_paths(term(), String.t()) :: [String.t()]
  def stale_paths(%{"type" => t, "items" => items} = list, path)
      when t in @list_types and is_list(items) do
    own =
      items
      |> Enum.with_index()
      |> Enum.flat_map(fn {item, i} -> item_paths(item, "#{path}.items[#{i}]") end)

    own ++ stale_paths(Map.delete(list, "items"), path)
  end

  def stale_paths(%{} = map, path),
    do: map |> Enum.sort() |> Enum.flat_map(fn {k, v} -> stale_paths(v, "#{path}.#{k}") end)

  def stale_paths(list, path) when is_list(list),
    do:
      list |> Enum.with_index() |> Enum.flat_map(fn {v, i} -> stale_paths(v, "#{path}[#{i}]") end)

  def stale_paths(_other, _path), do: []

  defp item_paths(%{} = item, path) do
    ids = if id(item), do: ["#{path}.id"], else: []

    if marked?(Map.get(item, "children")) or child_lists(item) != [],
      do: ids ++ ["#{path}.children"],
      else: ids
  end

  defp item_paths(_item, _path), do: []

  # ── the parser's side ───────────────────────────────────────────────────────

  @doc "Whether the `<ul>` with these attributes is a checklist."
  @spec checklist?([{String.t(), String.t()}]) :: boolean()
  def checklist?(attrs), do: attr(attrs, "task") == "true"

  @doc """
  The attributes of an `<li>` with `checked` spelled `"true"` or `"false"`, or
  the error of a checklist's item whose `checked` says neither.
  """
  @spec tick_attr([{String.t(), String.t()}], boolean()) :: {:ok, list()} | {:error, map()}
  def tick_attr(attrs, checklist?) do
    value = if checklist?, do: attr(attrs, "checked")

    case value && String.downcase(value) do
      nil -> {:ok, attrs}
      ticked when ticked in ["", "checked", "true"] -> {:ok, tick_as(attrs, "true")}
      "false" -> {:ok, tick_as(attrs, "false")}
      _other -> {:error, bad_tick(value)}
    end
  end

  defp tick_as(attrs, value), do: List.keystore(attrs, "checked", 0, {"checked", value})

  defp bad_tick(value) do
    %{
      code: "bad-tick",
      message: "checked=\"#{value}\" on an <li> of a checklist says neither ticked nor not",
      hint: "write checked=\"true\" for a ticked item, and leave checked out for one that is not"
    }
  end

  @doc """
  An `<li>` read back: its inline nodes, then its nested lists. A plain item
  stays an inline array; `id`, `checked` or nested lists make it a map.
  """
  @spec parsed([{String.t(), String.t()}], list(), [map()]) :: list() | map()
  def parsed(attrs, nodes, lists) do
    item =
      %{"content" => nodes}
      |> put_present("id", attr(attrs, "id"))
      |> put_present("checked", checked(attr(attrs, "checked")))
      |> put_present("children", if(lists != [], do: lists))

    if map_size(item) == 1, do: nodes, else: item
  end

  @doc """
  A checklist with a tick on every item: one without `checked` is not ticked,
  so it is a map of its words and `checked: false`. Any other block is
  returned as it is.
  """
  @spec ticked(map()) :: map()
  def ticked(%{"task" => true, "items" => items} = list) when is_list(items),
    do: if(list?(list), do: %{list | "items" => Enum.map(items, &tick/1)}, else: list)

  def ticked(block), do: block

  defp tick(%{"checked" => checked} = item) when not is_nil(checked), do: item
  defp tick(%{} = item), do: Map.put(item, "checked", false)
  defp tick(words) when is_list(words), do: %{"content" => words, "checked" => false}
  defp tick(other), do: other

  @doc """
  The inline nodes before a nested `<ul>`, without the one line break and
  indent the printer puts there. Nothing else is trimmed.
  """
  @spec before_list(list()) :: list()
  def before_list(nodes) do
    case List.last(nodes) do
      %{"type" => "text", "value" => value} = last when is_binary(value) ->
        case String.replace(value, ~r/\n[ \t]*\z/, "") do
          "" -> Enum.drop(nodes, -1)
          trimmed -> Enum.drop(nodes, -1) ++ [%{last | "value" => trimmed}]
        end

      _ ->
        nodes
    end
  end

  defp checked(nil), do: nil
  defp checked(value), do: value == "true"

  defp attr(attrs, key) do
    case List.keyfind(attrs, key, 0) do
      {^key, value} -> value
      nil -> nil
    end
  end

  # ── the push's side ─────────────────────────────────────────────────────────

  @doc """
  `:ok`, or `{:refused, body}` when a pushed top-level block holds a list item
  id more often than the stored top-level block with its id does.
  """
  @spec check_ids([map()], [map()]) :: :ok | {:refused, map()}
  def check_ids(pushed, stored) do
    stored_by_id = for %{"id" => id} = b <- stored, is_binary(id), into: %{}, do: {id, b}

    Enum.find_value(pushed, :ok, fn
      %{} = block ->
        s = Map.get(stored_by_id, block["id"])

        case added_twice(block, s) do
          nil -> nil
          id -> twice(id, block)
        end

      _other ->
        nil
    end)
  end

  defp added_twice(block, stored) do
    pushed = block |> item_ids() |> Enum.frequencies_by(&elem(&1, 0))
    before = stored |> item_ids() |> Enum.frequencies_by(&elem(&1, 0))

    pushed
    |> Enum.filter(fn {id, n} -> n > 1 and n > Map.get(before, id, 0) end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
    |> List.first()
  end

  defp twice(id, block) do
    where = if is_binary(block["id"]), do: "#{block["type"]} #{block["id"]}", else: block["type"]

    {:refused,
     %{
       code: "bpml",
       message: "list item id \"#{id}\" appears more than once in #{where}; nothing was written",
       hint: "an item id names one stored item: take the id off the <li> you added"
     }}
  end

  @doc """
  `:ok`, or `{:refused, body}` when a pushed top-level block holds a list whose
  `task` is a text, more often than the stored top-level block with its id
  does. For blocks that came as BPML: `<ul task>` would else make a checklist
  an ordinary list, and none of its ticks would show.
  """
  @spec check_tasks([map()], [map()]) :: :ok | {:refused, map()}
  def check_tasks(pushed, stored) do
    stored_by_id = for %{"id" => id} = b <- stored, is_binary(id), into: %{}, do: {id, b}

    Enum.find_value(pushed, :ok, fn block ->
      with [value | _] <- text_tasks(block) -- text_tasks(stored_by_id[block["id"]]),
           do: {:refused, bad_task(value, block)},
           else: (_ -> nil)
    end)
  end

  defp bad_task(value, block) do
    where = if is_binary(block["id"]), do: " in #{block["type"]} #{block["id"]}", else: ""

    %{
      code: "bpml",
      message:
        "task=\"#{value}\" on a <ul>#{where} does not make it a checklist; nothing was written",
      hint: "write task=\"true\" for a checklist, and leave task out for an ordinary list"
    }
  end

  # The `task` of every list in `value` that holds a text there, at any depth.
  defp text_tasks(%{"type" => t} = map) when t in @list_types do
    own = if is_binary(map["task"]), do: [map["task"]], else: []
    own ++ Enum.flat_map(Map.values(map), &text_tasks/1)
  end

  defp text_tasks(%{} = map), do: Enum.flat_map(Map.values(map), &text_tasks/1)
  defp text_tasks(list) when is_list(list), do: Enum.flat_map(list, &text_tasks/1)
  defp text_tasks(_other), do: []

  # Every `{id, item}` of the lists in `value`, at any depth, in order.
  defp item_ids(value), do: value |> collect([]) |> Enum.reverse()

  defp collect(%{"type" => t, "items" => items} = list, acc) when t in @list_types do
    acc =
      if is_list(items),
        do: Enum.reduce(items, acc, &collect_item/2),
        else: acc

    list |> Map.delete("items") |> Map.values() |> Enum.reduce(acc, &collect/2)
  end

  defp collect(%{} = map, acc), do: map |> Map.values() |> Enum.reduce(acc, &collect/2)
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_other, acc), do: acc

  defp collect_item(%{} = item, acc) do
    acc = if id = id(item), do: [{id, item} | acc], else: acc
    collect(Map.get(item, "children"), acc)
  end

  defp collect_item(_item, acc), do: acc

  @doc """
  `pushed` with each item that has an id given back what the printer does not
  spell, from the stored item with that id in the stored top-level block with
  the same id. An id the stored block holds twice, or not at all, carries
  nothing. A checklist item stored without `checked` keeps that shape while it
  is not ticked and its words are not edited. Runs after `check_ids/2`.
  """
  @spec carry([map()], [map()]) :: [map()]
  def carry(pushed, stored) do
    stored_by_id = for %{"id" => id} = b <- stored, is_binary(id), into: %{}, do: {id, b}

    Enum.map(pushed, fn
      %{} = block ->
        s = Map.get(stored_by_id, block["id"])

        # A `<kept>` line is the stored block already, and nothing in it is touched.
        if block == s do
          block
        else
          {block, _left} = block |> walk(index(s)) |> without_tick(unticked(s))
          block
        end

      other ->
        other
    end)
  end

  # The checklist items in `stored` that are not ticked and have no id, by their
  # words as printed, in order. Two with the same words are told apart by order.
  defp unticked(stored) do
    stored
    |> checklist_items([])
    |> Enum.reverse()
    |> Enum.reject(&(is_map(&1) and (&1["checked"] == true or id(&1) != nil)))
    |> Enum.group_by(&printed_words/1)
  end

  defp checklist_items(%{"type" => t, "items" => items} = list, acc)
       when t in @list_types and is_list(items) do
    task? = list["task"] == true

    items
    |> Enum.reduce(acc, fn item, acc ->
      acc = if task?, do: [item | acc], else: acc
      if is_map(item), do: checklist_items(item["children"], acc), else: acc
    end)
    |> then(&checklist_items(Map.delete(list, "items"), &1))
  end

  defp checklist_items(%{} = map, acc),
    do: map |> Map.values() |> Enum.reduce(acc, &checklist_items/2)

  defp checklist_items(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &checklist_items/2)

  defp checklist_items(_other, acc), do: acc

  # `value` with each unticked checklist item that is stored without `checked`
  # in its stored shape. `left` is what `unticked/1` found and no item has taken.
  defp without_tick(%{"type" => t, "items" => items} = list, left)
       when t in @list_types and is_list(items) do
    task? = list["task"] == true

    {items, left} =
      Enum.map_reduce(items, left, fn item, left ->
        {item, left} = if task?, do: stored_tick(item, left), else: {item, left}

        case item do
          %{"children" => children} ->
            {children, left} = without_tick(children, left)
            {%{item | "children" => children}, left}

          item ->
            {item, left}
        end
      end)

    {rest, left} = without_tick(Map.delete(list, "items"), left)
    {Map.put(rest, "items", items), left}
  end

  defp without_tick(%{} = map, left) do
    {pairs, left} =
      Enum.map_reduce(map, left, fn {k, v}, left ->
        {v, left} = without_tick(v, left)
        {{k, v}, left}
      end)

    {Map.new(pairs), left}
  end

  defp without_tick(list, left) when is_list(list),
    do: Enum.map_reduce(list, left, &without_tick/2)

  defp without_tick(other, left), do: {other, left}

  defp stored_tick(%{"checked" => false} = item, left) do
    words = printed_words(item)

    case {id(item), left} do
      {nil, %{^words => [stored | more]}} -> {as_stored(item, stored), %{left | words => more}}
      _ -> {item, left}
    end
  end

  defp stored_tick(item, left), do: {item, left}

  defp as_stored(item, %{"checked" => false}), do: item

  # Nothing but words on either side: the stored item itself.
  defp as_stored(item, stored) when map_size(item) == 2 do
    if is_map(stored) and Map.has_key?(stored, "children"),
      do: Map.delete(item, "checked"),
      else: stored
  end

  defp as_stored(item, _stored), do: Map.delete(item, "checked")

  # The words an item prints, alone: not its tick, its id or its child lists.
  defp printed_words(item) do
    item = if is_map(item), do: Map.take(item, ~w(content text)), else: item
    Barkpark.PortableDoc.Bpml.print_blocks([%{"type" => "list", "items" => [item]}])
  rescue
    _ -> nil
  end

  @doc "Every `{id, item}` of the lists in `value` whose id `value` holds once."
  @spec index(term()) :: %{String.t() => map()}
  def index(value) do
    pairs = item_ids(value)
    once = pairs |> Enum.frequencies_by(&elem(&1, 0)) |> Map.filter(&(elem(&1, 1) == 1))
    for {id, item} <- pairs, Map.has_key?(once, id), into: %{}, do: {id, item}
  end

  defp walk(%{"type" => t, "items" => items} = list, index)
       when t in @list_types and is_list(items) do
    list
    |> Map.new(fn {k, v} -> {k, if(k == "items", do: v, else: walk(v, index))} end)
    |> Map.put("items", Enum.map(items, &carry_item(&1, index)))
  end

  defp walk(%{} = map, index), do: Map.new(map, fn {k, v} -> {k, walk(v, index)} end)
  defp walk(list, index) when is_list(list), do: Enum.map(list, &walk(&1, index))
  defp walk(other, _index), do: other

  defp carry_item(%{} = item, index) do
    item =
      if Map.has_key?(item, "children"),
        do: Map.update!(item, "children", &walk(&1, index)),
        else: item

    case Map.fetch(index, id(item)) do
      {:ok, stored} -> merge(item, stored)
      :error -> item
    end
  end

  defp carry_item(item, _index), do: item

  @doc """
  Every `{block id, item id}` in `blocks` whose item a push carries something
  back for (`carry/2`), in order: an item with an id its top-level block holds
  once, holding a key the printer does not spell, a `text` the reader does not
  show, or a `checked` that is not `true`. The pull names them; the print does
  not show them.
  """
  @spec carried([map()]) :: [{String.t(), String.t()}]
  def carried(blocks) when is_list(blocks) do
    for %{"id" => block_id} = block <- blocks,
        is_binary(block_id),
        once <- [index(block)],
        {id, item} <- item_ids(block),
        Map.has_key?(once, id) and carried_part(item) != %{},
        do: {block_id, id}
  end

  # What a push gives back from `stored` (`merge/2`): its keys the printer does
  # not spell, an unshown `text`, and a `checked` that is not `true`.
  defp carried_part(stored) do
    part = Map.drop(stored, @spelled)
    part = if unshown_text?(stored), do: Map.put(part, "text", stored["text"]), else: part

    if Map.has_key?(stored, "checked") and stored["checked"] != true,
      do: Map.put(part, "checked", stored["checked"]),
      else: part
  end

  defp merge(item, stored) do
    {checked, part} = Map.pop(carried_part(stored), "checked", :none)
    {text, others} = Map.pop(part, "text", :none)
    item = Map.merge(others, item)
    item = if text == :none, do: item, else: Map.put(item, "text", text)

    cond do
      # An item that is ticked in the text, or was ticked before, is as pushed.
      item["checked"] == true or stored["checked"] == true -> item
      checked != :none -> Map.put(item, "checked", checked)
      # Stored without `checked`: the text cannot say so, the store does.
      true -> Map.delete(item, "checked")
    end
  end
end
