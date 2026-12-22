defmodule Barkpark.Content.Forms.HtmlStrings do
  @moduledoc """
  The rich texts a document holds as an HTML string, at any depth, through a
  save (task-17e71e1567aa0ab3).

  A save reads a whole field: a list of rows is posted, coerced and written as
  one value, and each rich text in it became blocks (owner ruling #44), also
  the ones nobody touched. What `PortableText.from_html/3` has no block for was
  gone. The rule here, for every such text:

    * blocks can hold all of it (`HtmlString`): a save makes it blocks, touched
      or not, as the ruling says;
    * they cannot: untouched it stays, byte for byte, and an edit of it is
      stored as posted. It becomes blocks at a later save that does not touch
      it, once blocks can hold it.

  Studio shows a text of the second kind as its HTML in a long-text field, so
  the person sees all of what they save. At the top level and in an object the
  editor's copy of the schema calls it one (`BarkparkWeb.Studio.EditorSchema`),
  and nothing here sees it; a row's text is read here, as some rows may hold
  blocks. Only a field whose value is Portable Text is touched
  (`RichTextFormat`), and none of a type that keeps its stored shapes
  (`CanonicalShapes`).
  """

  alias Barkpark.Content.Forms
  alias Barkpark.Content.HtmlString
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableTextMerge
  alias Barkpark.Content.RichTextFormat

  @keep_shape "__keep_stored_shape"

  @doc "Whether `value` of `field` is a rich text stored as an HTML string that a save may turn into blocks."
  @spec string?(map(), term()) :: boolean()
  def string?(%{"type" => "richText"} = field, value) when is_binary(value),
    do:
      not is_map_key(field, @keep_shape) and RichTextFormat.portable_text?(field) and
        String.trim(value) != ""

  def string?(_field, _value), do: false

  @doc "Every such string in `value` of `field`, at any depth."
  @spec strings(map(), term()) :: [String.t()]
  def strings(%{"type" => "richText"} = field, value),
    do: if(string?(field, value), do: [value], else: [])

  def strings(%{"type" => "composite", "fields" => subs}, %{} = value) when is_list(subs) do
    for %{"name" => name} = sub <- subs, s <- strings(sub, Map.get(value, name)), do: s
  end

  def strings(%{"type" => "arrayOf"} = field, value) do
    for row <- List.wrap(rows(value)), s <- strings(row_field(field, row), row), do: s
  end

  def strings(_field, _value), do: []

  @doc "What a post `posted` over the stored string `stored` writes."
  @spec written(map(), String.t(), String.t()) :: [map()] | String.t()
  def written(field, posted, stored) do
    case {HtmlString.blocks(stored, field), untouched?(field, posted, stored)} do
      {:lossy, true} ->
        stored

      {:lossy, false} ->
        posted

      {{:ok, blocks}, true} ->
        blocks

      {{:ok, blocks}, false} ->
        case HtmlString.blocks(posted, field) do
          {:ok, read} -> read
          :lossy -> PortableText.from_html(posted, blocks, field: field)
        end
    end
  end

  # A rich text that is itself a list's row is drawn in a one-line box, which
  # holds no line ends.
  defp untouched?(field, posted, stored) do
    HtmlString.same?(posted, stored) or
      (not is_map_key(field, "name") and
         posted == String.replace(stored, ["\r", "\n"], ""))
  end

  @doc """
  `value` of `field` with each rich text that was made into blocks from a
  string in `raw`, the same value as posted, changed to what `fun` gives for
  the text's field and string, also where it is that string still; nil leaves
  it.
  """
  @spec put_back(map(), term(), term(), (map(), String.t() -> term())) :: term()
  def put_back(%{"type" => "richText"} = field, value, raw, fun)
      when is_binary(raw) and (is_list(value) or value === raw) do
    if string?(field, raw), do: fun.(field, raw) || value, else: value
  end

  def put_back(%{"type" => "composite", "fields" => subs}, %{} = value, %{} = raw, fun)
      when is_list(subs) and not is_struct(value) do
    Enum.reduce(subs, value, fn
      %{"name" => name} = sub, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        Map.put(acc, name, put_back(sub, acc[name], raw[name], fun))

      _sub, acc ->
        acc
    end)
  end

  def put_back(%{"type" => "arrayOf"} = field, value, raw, fun) when is_list(value) do
    raw = rows(raw)

    if is_list(raw) and length(raw) == length(value) do
      value
      |> Enum.zip(raw)
      |> Enum.map(fn {row, r} -> put_back(row_field(field, row), row, r, fun) end)
    else
      value
    end
  end

  def put_back(_field, value, _raw, _fun), do: value

  @doc "`put_back/4` of every string."
  def put_back_all(field, value, raw), do: put_back(field, value, raw, fn _text, html -> html end)

  @doc """
  `put_back/4` of every string a write keeps: one that cannot be blocks, and one
  that was just typed over such a one (it is none of `stored`, the strings the
  store held; nil for a field written whole, where it does not count).
  """
  def put_back_kept(field, value, raw, stored) do
    put_back(field, value, raw, fn text, html ->
      if (is_list(stored) and html not in stored) or HtmlString.lossy?(html, text), do: html
    end)
  end

  @doc "`put_back/4` of every string that cannot be blocks."
  def put_back_lossy(field, value, raw),
    do: put_back(field, value, raw, &if(HtmlString.lossy?(&2, &1), do: &2))

  @doc """
  `put_back/4` of every string that is one `stored` holds, as `written/3`
  writes that one: a row copied, moved into another list or given a new key is
  no longer found by its place, and its text is still that text.
  """
  def put_back_stored(field, value, raw, stored) do
    case strings(field, stored) do
      [] ->
        value

      strings ->
        put_back(field, value, raw, fn text, html ->
          with was when is_binary(was) <- Enum.find(strings, &untouched?(text, html, &1)),
               do: written(text, was, was)
        end)
    end
  end

  @doc """
  Whether `value` and `other`, two values of `field` that read the same as
  blocks, hold the same strings: `raw` and `other_raw` are the two with their
  strings. An image put into a string is no change of its blocks.
  """
  def same_strings?(field, {value, raw}, {other, other_raw}),
    do: put_back_all(field, value, raw) === put_back_all(field, other, other_raw)

  @doc """
  `coerced`, a post's fields in storage shape (`Forms.coerce_params/2` of
  `raw`), as the form buffer holds them: a rich text the store holds as a
  string stays the string that was posted, so the page goes on showing its HTML
  and the next post is read against the string. `was` is the content the post
  was made over, `now` the store's. One a save made into blocks is blocks, the
  stored ones when they are what was posted.
  """
  @spec into_form(map(), map(), map(), map(), map() | nil) :: map()
  def into_form(coerced, raw, was, now, schema),
    do: walk_fields(coerced, raw, {was, now}, schema, &posted/5)

  @doc """
  `form`, a form buffer, after a save that turned the content `was` into `now`:
  a rich text it still holds as `was`'s string holds what is stored. The same
  save made it into blocks, or kept another editor's words in it: left as it
  was, the next post wrote the old ones back.
  """
  @spec follow(map(), map(), map(), map() | nil) :: map()
  def follow(form, was, now, schema),
    do: walk_fields(form, form, {was, now}, schema, &untouched/5)

  defp walk_fields(values, raw, {was, now}, %{fields: fields}, leaf)
       when is_map(values) and is_map(raw) and is_map(was) and is_map(now) and is_list(fields) do
    Enum.reduce(fields, values, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        if strings(field, was[name]) == [] and strings(field, now[name]) == [],
          do: acc,
          else:
            Map.put(acc, name, walk(field, acc[name], raw[name], {was[name], now[name]}, leaf))

      _field, acc ->
        acc
    end)
  end

  defp walk_fields(values, _raw, _contents, _schema, _leaf), do: values

  defp posted(field, value, raw, was, now) do
    cond do
      not string?(field, raw) -> value
      string?(field, now) -> if(HtmlString.same?(raw, now), do: now, else: raw)
      string?(field, was) and HtmlString.same?(raw, was) -> now
      string?(field, was) and is_list(now) -> stored_blocks(field, raw, now)
      true -> value
    end
  end

  defp untouched(field, value, raw, was, now) do
    if string?(field, was) and string?(field, raw) and HtmlString.same?(raw, was),
      do: now,
      else: value
  end

  defp walk(%{"type" => "richText"} = field, value, raw, {was, now}, leaf) when is_binary(raw),
    do: leaf.(field, value, raw, was, now)

  defp walk(%{"type" => "composite", "fields" => subs}, %{} = value, %{} = raw, {was, now}, leaf)
       when is_list(subs) and not is_struct(value) do
    Enum.reduce(subs, value, fn
      %{"name" => name} = sub, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        Map.put(acc, name, walk(sub, acc[name], raw[name], {at(was, name), at(now, name)}, leaf))

      _sub, acc ->
        acc
    end)
  end

  defp walk(%{"type" => "arrayOf"} = field, value, raw, {was, now}, leaf) when is_list(value) do
    raw = rows(raw)

    if is_list(raw) and length(raw) == length(value) do
      {was, now} = {by_key(was), by_key(now)}

      [value, raw]
      |> Enum.zip()
      |> Enum.with_index()
      |> Enum.map(fn {{row, r}, i} ->
        walk(row_field(field, row), row, r, {row_in(was, row, i), row_in(now, row, i)}, leaf)
      end)
    else
      value
    end
  end

  defp walk(_field, value, _raw, _contents, _leaf), do: value

  defp stored_blocks(field, raw, now) do
    blocks = PortableText.from_html(raw, now, field: field)
    if PortableTextMerge.same_drawn?(blocks, now), do: now, else: blocks
  end

  # A row's counterpart by its `_key`, one with none by its place.
  defp by_key(rows) when is_list(rows),
    do: {rows, for(%{"_key" => k} = row <- Enum.reverse(rows), into: %{}, do: {k, row})}

  defp by_key(_rows), do: {[], %{}}

  defp row_in({_rows, keys}, %{"_key" => k}, _i) when is_binary(k) and k != "", do: keys[k]
  defp row_in({rows, _keys}, _row, i), do: Enum.at(rows, i)

  defp at(%{} = map, name), do: Map.get(map, name)
  defp at(_value, _name), do: nil

  # The shape of one row, as `Forms` reads it.
  defp row_field(%{"of" => members}, row) when is_list(members),
    do: Forms.member_for(members, if(is_map(row), do: row["_type"])) || %{}

  defp row_field(%{"of" => %{} = of}, _row), do: of
  defp row_field(_field, _row), do: %{}

  # A form posts a list as a map of its places.
  defp rows(rows) when is_list(rows), do: rows

  defp rows(%{} = rows) when not is_struct(rows) do
    keys = for k <- Map.keys(rows), is_binary(k), not String.starts_with?(k, "_unused_"), do: k

    if keys != [] and Enum.all?(keys, &(&1 =~ ~r/\A\d+\z/)),
      do: keys |> Enum.sort_by(&String.to_integer/1) |> Enum.map(&Map.get(rows, &1))
  end

  defp rows(_value), do: nil
end
