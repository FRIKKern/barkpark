defmodule Barkpark.Content.Forms.ObjectRebase do
  @moduledoc """
  An object field's edit written subfield by subfield (task-04e50efa8405b956).
  A row's rich text, in an array at the top level or in an object, is read
  the same way, matched to the store's row by `_key` (task-2dce62676ad14c3c).

  A post carries every subfield of an object, so one that left the page
  before another editor's save carries that editor's subfields at their old
  values. The top-level rule of a save (`Forms.classic_save_content/7`) one
  level down: a subfield the post did not change from `base` (the row the
  form was drawn from) takes what `theirs` (the store now, or the form
  buffer) holds, and only a changed one is written. TanStack writes one path
  per change, so a sibling another editor saved is never written over.

  `mine` is the post after `Forms.edits/3`: an untouched subfield there is
  exactly the base's value (`restore_untouched`), so the test is `===`.

  A `richText` subfield that both the post and the store changed since
  `base` is merged block by block (`PortableTextMerge`, #28349 r4 SV1): a
  post can reach the server before its tab is told of another editor's save
  of the same text, so the tab could not hold it.

  `seen` maps a rich text's path to the value the tab believed the store
  held when it read the post (`RichTextRemote`, task-00c56c6a88ed0b8f). Read
  here, under the document's lock: the store still holds it, and the post
  is written as the tab read it; the store moved on, and the post is merged
  onto the store from it, and a clash keeps the store (the tab holds its
  words with the banner). Two tabs typing in one word wrote the later post
  over the earlier with no word. A Studio post with no `_bp_rt_seen` (a page
  without bp-rt-remote.js) is given `seen` from the value that page shows
  (`UnderLock.values/3`, task-0437fdf2f2a6ccba). A rich text with no
  `seen` here (another caller) is merged from `base`, and a clash is
  written as posted, as before.

  A rich text stored as an HTML string (`HtmlString`, task-17e71e1567aa0ab3)
  is a value like any other, never an empty one: read as no blocks, the
  store's string was an editor's deletion of the text, and the next save of
  the row wrote `[]`. A save makes such a string into blocks when nobody typed
  in it; that is no change of the text, so another editor's save of it stands.
  """

  alias Barkpark.Content.Forms.HtmlBody
  alias Barkpark.Content.Forms.RowOrder
  alias Barkpark.Content.HtmlString
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableTextMerge
  alias Barkpark.Content.TextRebase

  @doc """
  `params` with each object field rebased onto `theirs`. Only a field the
  schema calls `composite` or `localizedText`, held as an object in all
  three, is touched, and
  the rich text of an `arrayOf` row, held as a list in all three.
  """
  @spec onto(map(), map(), map(), map() | nil, map()) :: map()
  def onto(params, base, theirs, schema, seen \\ %{})

  def onto(params, base, theirs, %{fields: fields}, seen) when is_list(fields) do
    fields
    |> rebase(params, base, theirs, {seen, []})
    |> top_theirs(fields, base, theirs)
    |> top_rich(fields, base, theirs, seen)
  end

  def onto(params, _base, _theirs, _schema, _seen), do: params

  defp rebase(fields, mine, base, theirs, {seen, at}) do
    Enum.reduce(fields, mine, fn
      %{"name" => key, "type" => "composite"} = field, acc when is_binary(key) ->
        case {Map.fetch(acc, key), Map.get(base, key), Map.get(theirs, key)} do
          {{:ok, %{} = m}, %{} = b, %{} = t}
          when not is_struct(m) and not is_struct(b) and not is_struct(t) ->
            Map.put(acc, key, object(field, m, b, t, {seen, at ++ [key]}))

          _ ->
            acc
        end

      # A localizedText field is an object of languages (#27691): a post
      # that left the page before another editor cleared a language carried
      # it as drawn, and wrote it back. A store with no value there (the
      # clear of its last language unset it) holds no language. A
      # top-level field left with no language is unset (""), as the
      # desk's clear of its last one is.
      %{"name" => key, "type" => "localizedText"} = field, acc when is_binary(key) ->
        case {Map.fetch(acc, key), Map.get(base, key), languages(Map.get(theirs, key))} do
          {{:ok, %{} = m}, %{} = b, %{} = t}
          when not is_struct(m) and not is_struct(b) and not is_struct(t) ->
            case object(field, m, b, t, {seen, at ++ [key]}) do
              empty when empty == %{} and at == [] -> Map.put(acc, key, "")
              kept -> Map.put(acc, key, kept)
            end

          _ ->
            acc
        end

      # A row's rich text (task-2dce62676ad14c3c): the array was written as
      # posted, over a row text another editor saved under the post.
      %{"name" => key, "type" => "arrayOf"} = field, acc when is_binary(key) ->
        case {Map.fetch(acc, key), Map.get(base, key), Map.get(theirs, key)} do
          {{:ok, m}, b, t} when is_list(m) and is_list(b) and is_list(t) ->
            Map.put(acc, key, rows(field, m, b, t, {seen, at ++ [key]}))

          _ ->
            acc
        end

      _, acc ->
        acc
    end)
  end

  defp languages(value) when value in [nil, ""], do: %{}
  defp languages(value), do: value

  # Each posted row with a `_key` the store still holds, and each keyless
  # row over a keyless one at its index: its rich text subfields read as an
  # object's are, onto the store's row,
  # and its object and array subfields rebased as anywhere else (a rich text
  # in an array in a row, or in an object in a row: task-19452fe7c3af65d4,
  # written as posted over another editor's saves before). A keyed row's
  # other subfields too (`untouched_theirs/4`). The rows and their order
  # are the store's when the post kept the rows its form was drawn with
  # (`their_order/4`).
  #
  # Only when every row's `_key` is unique in all three (as `Forms`'
  # `keyed_rows?`): two rows of one key matched the first for both, and the
  # second's text was written over (#28898 r1 review, D1).
  defp rows(field, mine, base, theirs, {seen, at}) do
    if unique_keys?(mine) and unique_keys?(base) and unique_keys?(theirs),
      do: keyed_rows(field, mine, base, theirs, {seen, at}),
      else: mine
  end

  defp unique_keys?(rows) do
    keys = for %{"_key" => k} <- rows, do: k
    length(keys) == length(Enum.uniq(keys))
  end

  defp keyed_rows(field, mine, base, theirs, {seen, at}) do
    mine
    |> rebase_rows(field, base, theirs, {seen, at})
    |> their_order(mine, base, theirs)
  end

  # A post that left the page before another editor moved, inserted or
  # removed rows carries them as its form was drawn, and the save wrote them
  # back over that editor's save with no word (task-e60262c0548ddcce,
  # task-1ced2d751f4038fb): when the post changed none (`RowOrder.theirs/3`),
  # the store's rows stand, in its order, each of A's by its `_key`.
  defp their_order(rows, mine, base, theirs) do
    case RowOrder.theirs(mine, base, theirs) do
      {:ok, keys} ->
        by_key = Map.new(rows, &{&1["_key"], &1})
        stored = Map.new(theirs, &{&1["_key"], &1})
        Enum.map(keys, &Map.get_lazy(by_key, &1, fn -> Map.fetch!(stored, &1) end))

      :posted ->
        rows
    end
  end

  defp rebase_rows(mine, field, base, theirs, {seen, at}) do
    mine
    |> Enum.with_index()
    |> Enum.map(fn {row, i} ->
      with %{} <- row,
           false <- is_struct(row),
           {b, %{} = t} <- pair(row, i, base, theirs),
           [_ | _] = subs <- member_fields(field["of"], row) do
        rich = for %{"name" => n, "type" => "richText"} when is_binary(n) <- subs, do: n

        rich
        |> Enum.reduce(row, &row_text(&1, &2, b, t, {seen, at ++ [i, &1]}))
        |> untouched_theirs(rich, b, t)
        |> then(&rebase(subs, &1, b, t, {seen, at ++ [i]}))
      else
        _ -> row
      end
    end)
  end

  # A keyed row's other subfields, read as an object's are (`object/5`): one
  # the post left as the row was drawn takes the store's value, or goes when
  # the store's row no longer holds it. A press (Remove, Add) posts the whole
  # list, and wrote a note another editor saved under it back to the old
  # one with no word (task-470dffb5a894e79d). A keyless row goes by its
  # index, so its plain subfields stay as posted.
  defp untouched_theirs(%{"_key" => k} = row, rich, base, theirs)
       when is_binary(k) and k != "" do
    kept =
      Enum.reduce(row, row, fn {name, value}, acc ->
        if name not in ["_key", "_type"] and name not in rich and Map.has_key?(base, name) and
             value === Map.fetch!(base, name),
           do: put_theirs(acc, name, theirs),
           else: acc
      end)

    # A subfield the row was drawn without, which the store's row holds now:
    # another editor added it, and the post does not carry it
    # (task-72cac7feaa8d1da5). It stays theirs, as `object/5` keeps it.
    Enum.reduce(theirs, kept, fn {name, value}, acc ->
      if Map.has_key?(row, name) or Map.has_key?(base, name),
        do: acc,
        else: Map.put(acc, name, value)
    end)
  end

  defp untouched_theirs(row, _rich, _base, _theirs), do: row

  defp row_text(name, row, base, theirs, {seen, path}) do
    case Map.fetch(row, name) do
      {:ok, value} ->
        if Map.has_key?(base, name) and theirs?(value, Map.fetch!(base, name), theirs, name),
          do: put_theirs(row, name, theirs),
          else:
            Map.put(row, name, row_rich(base[name], value, theirs[name], Map.fetch(seen, path)))

      :error ->
        row
    end
  end

  # Whether the post left a rich text as its page was drawn, so the store's
  # value stands: the same value, or a string the save only made into blocks,
  # when the store holds another one than that string now.
  defp theirs?(value, base, theirs, name) do
    value === base or
      (is_binary(base) and is_list(value) and Map.fetch(theirs, name) != {:ok, base} and
         reads_as?(base, value))
  end

  # Whether a stored value draws as `blocks`; a string only when blocks hold
  # all of it.
  defp reads_as?(stored, blocks) when is_binary(stored) do
    case HtmlString.blocks(stored) do
      {:ok, read} -> PortableTextMerge.same_drawn?(read, blocks)
      :lossy -> false
    end
  end

  defp reads_as?(_stored, _blocks), do: false

  # An empty editor posts "" (its draw of no blocks): read as no blocks, so
  # another editor's words in the row are merged, not written over (#29235
  # review, D5 with no seen). A post that leaves it empty keeps the "" it
  # writes today.
  defp row_rich(base, "", theirs, seen) when is_list(theirs) do
    case rich_text(base, [], theirs, seen) do
      [] -> ""
      merged -> merged
    end
  end

  defp row_rich(base, value, theirs, seen), do: rich_text(base, value, theirs, seen)

  # Untouched by the post: the store's row text, or none when it has none.
  defp put_theirs(row, name, theirs) do
    case Map.fetch(theirs, name) do
      {:ok, value} -> Map.put(row, name, value)
      :error -> Map.delete(row, name)
    end
  end

  defp by_key(rows, key), do: Enum.find(rows, &(is_map(&1) and Map.get(&1, "_key") == key))

  # A row's counterparts in the snapshot and the store: the rows of its
  # `_key`. A row with none goes by its index (the fold wrote it into the
  # row at its posted index): the keyless row there, never a keyed one. It
  # was written as posted, over another editor's edit of that row or over a
  # row inserted before it (task-f10341a15bcac784).
  defp pair(%{"_key" => k}, _i, base, theirs) when is_binary(k) and k != "",
    do: {by_key(base, k) || %{}, by_key(theirs, k)}

  defp pair(_row, i, base, theirs), do: {keyless_at(base, i) || %{}, keyless_at(theirs, i)}

  defp keyless_at(rows, i) do
    case Enum.at(rows, i) do
      %{} = row when not is_struct(row) ->
        if Map.get(row, "_key") in [nil, ""], do: row

      _ ->
        nil
    end
  end

  # The fields of the row's member type, by its `_type` (the one member
  # when the row names none).
  defp member_fields(of, row) do
    of = if is_list(of), do: of, else: [of]
    type = Map.get(row, "_type")

    case Enum.find(
           of,
           &(is_map(&1) and (&1["name"] == type or (is_nil(type) and length(of) == 1)))
         ) do
      %{"fields" => subs} when is_list(subs) -> subs
      _ -> []
    end
  end

  # As `theirs?/4` for a top-level rich text, which `Forms` leaves out of the
  # write when it is untouched: a string the save only made into blocks is left
  # out too, when the store holds another value now.
  defp top_theirs(params, fields, base, theirs) do
    Enum.reduce(fields, params, fn
      %{"name" => key, "type" => "richText"}, acc when is_map_key(acc, key) ->
        if is_list(acc[key]) and is_binary(base[key]) and
             theirs?(acc[key], base[key], theirs, key),
           do: Map.delete(acc, key),
           else: acc

      _field, acc ->
        acc
    end)
  end

  # A top-level rich text the post changed, with what the page showed
  # (`seen`, `UnderLock.top/3`), task-fa07c64d344638fb: read as an object's
  # is. Two tabs typing in it wrote the later post over the earlier with no
  # word. With no `seen` it is written as posted, as before. A body the
  # store holds as an HTML string is posted as one, and read as one
  # (`HtmlBody`, task-bb19ab06ab1e87b2). A Portable Text field the store
  # holds as a string is posted as blocks, and read as such a body is
  # (`HtmlBody.stored_string?/2`, task-49a96a7780dad558).
  # A post read against an unknown draw (a rejoin) over a field the store
  # holds no value for: another editor removed it while the page was away.
  # It stays removed, and A is held (task-7565817187a53934); a legacy HTML
  # body keeps reading it as `HtmlBody.rebase/3` does.
  defp top_rich(params, fields, base, theirs, seen) do
    Enum.reduce(fields, params, fn
      %{"name" => key, "type" => "richText"} = field, acc when is_binary(key) ->
        case {Map.fetch(seen, [key]), Map.fetch(acc, key), theirs[key]} do
          {{:ok, :unknown}, {:ok, mine}, nil} ->
            cond do
              not HtmlBody.field?(field, nil) -> Map.delete(acc, key)
              is_binary(mine) -> Map.put(acc, key, HtmlBody.rebase(mine, nil, :unknown))
              true -> Map.put(acc, key, rich_text(base[key], mine, nil, {:ok, :unknown}))
            end

          {{:ok, was}, {:ok, mine}, stored} when is_list(mine) ->
            cond do
              # The page showed a string: read by it, also when the store no
              # longer holds one (removed: task-7565817187a53934).
              not HtmlBody.stored_string?(field, stored) and not is_binary(was) ->
                Map.put(acc, key, rich_text(base[key], mine, theirs[key], {:ok, was}))

              # Read against the exact string: `from_html/1` drops markup
              # (an image, an iframe, a class), so a drawing compare reads
              # a string B changed only there as the one A saw (#29116 r1).
              was === stored ->
                acc

              # The store's string stays as stored: the field is left out
              # of the write (`Content.Forms` keeps a stored key the post
              # does not carry), and A is held (`UnderLock`).
              true ->
                Map.delete(acc, key)
            end

          {{:ok, was}, {:ok, mine}, stored} when is_binary(mine) ->
            cond do
              # A string that cannot be blocks (`HtmlString`), drawn as its
              # HTML and posted as one: read by the exact string too.
              html_string?(field, stored) or html_string?(field, was) ->
                if was === stored, do: acc, else: Map.delete(acc, key)

              HtmlBody.field?(field, stored) ->
                Map.put(acc, key, HtmlBody.rebase(mine, stored, was))

              # A field the snapshot held empty is posted as the editor's
              # HTML (`Content.Forms` reads a post as blocks only over
              # stored blocks): when the store holds blocks now, another
              # editor filled it, and A's first words are read against the
              # empty draw like any edit (task-fe3cbbb28707625d). A store
              # with no words, over a page that showed none, is read as
              # empty: A's words are written (task-a88c4edd5b469a22). A
              # page that showed words is read against them, as before: the
              # wordless store is another editor's clear (#29292 r1 review).
              PortableText.value?(stored) and not is_binary(was) and
                  not (wordless?(stored) and
                           (was in [nil, []] or (is_list(was) and wordless?(was)))) ->
                blocks = PortableText.from_html(mine, if(is_list(was), do: was, else: []))
                Map.put(acc, key, rich_text(base[key], blocks, stored, {:ok, was}))

              # The store holds nothing (nil, []), over a page that showed words:
              # another editor removed them (task-8bdc4000481ed6b2, P9;
              # task-d91ccf6bf316123a). Read against what the page showed,
              # as any edit: a clash keeps the removal, the field left out
              # of the write, and A is held (`UnderLock`).
              stored in [nil, []] and is_list(was) and not wordless?(was) ->
                case rich_text(base[key], PortableText.from_html(mine, was), [], {:ok, was}) do
                  [] -> Map.delete(acc, key)
                  merged -> Map.put(acc, key, merged)
                end

              true ->
                acc
            end

          _ ->
            acc
        end

      _, acc ->
        acc
    end)
  end

  defp html_string?(field, value),
    do: HtmlBody.stored_string?(field, value) and String.trim(value) != ""

  # Blocks whose spans hold no words, and nothing else: no image, no
  # custom block, no inline object.
  defp wordless?(blocks) do
    Enum.all?(blocks, fn
      %{"_type" => "block", "children" => spans} when is_list(spans) ->
        Enum.all?(spans, &match?(%{"_type" => "span", "text" => t} when t in ["", nil], &1))

      %{"_type" => "block"} = b ->
        not Map.has_key?(b, "children")

      _ ->
        false
    end)
  end

  defp object(field, mine, base, theirs, {seen, at}) do
    subs = if is_list(field["fields"]), do: field["fields"], else: []

    rich = for %{"name" => n, "type" => "richText"} <- subs, into: MapSet.new(), do: n

    kept =
      Enum.reduce(mine, theirs, fn {key, value}, acc ->
        cond do
          Map.has_key?(base, key) and value === Map.fetch!(base, key) ->
            acc

          MapSet.member?(rich, key) and Map.has_key?(base, key) and
              theirs?(value, Map.fetch!(base, key), theirs, key) ->
            acc

          MapSet.member?(rich, key) ->
            Map.put(
              acc,
              key,
              rich_text(base[key], value, theirs[key], Map.fetch(seen, at ++ [key]))
            )

          true ->
            Map.put(acc, key, value)
        end
      end)

    # A subfield the post took off that nobody else changed goes; one
    # another editor changed or added stays theirs.
    kept =
      Enum.reduce(theirs, kept, fn {key, value}, acc ->
        if not Map.has_key?(mine, key) and Map.has_key?(base, key) and
             value === Map.fetch!(base, key),
           do: Map.delete(acc, key),
           else: acc
      end)

    # A changed object subfield is itself written subfield by subfield; an
    # untouched one is theirs already, and rebasing it changes nothing.
    rebase(subs, kept, base, theirs, {seen, at})
  end

  # A text one of them holds as an HTML string (task-17e71e1567aa0ab3). It is
  # merged as text between two strings, and by blocks where all of it can be;
  # what cannot be merged is written as posted, or, when the page's own value
  # is known and the store moved on from it, the store is kept.
  defp rich_text(_base, mine, theirs, {:ok, was}) when is_binary(theirs) and theirs != "" do
    if mine === theirs or was === theirs or (is_list(was) and reads_as?(theirs, was)) or
         (is_list(mine) and reads_as?(theirs, mine)),
       do: mine,
       else: theirs
  end

  defp rich_text(base, mine, theirs, :error)
       when is_binary(base) and is_binary(mine) and is_binary(theirs),
       do: merge_strings(base, mine, theirs)

  defp rich_text(base, mine, theirs, :error)
       when is_binary(base) and is_list(mine) and is_list(theirs) do
    case HtmlString.blocks(base) do
      {:ok, blocks} -> rich_text(blocks, mine, theirs, :error)
      :lossy -> mine
    end
  end

  # What the tab believed stored: the store still holds it, or the post is
  # merged onto the store from it, and a clash keeps the store. "Still
  # holds" counts each block's own fields (task-6174d8fa01658a68): a
  # `level` or unknown field another editor set draws the same, and mine
  # was written over it.
  # A row post whose draw is not known (`UnderLock`, task-82519fd79663e072):
  # the store is kept unless the post draws the same; A is held.
  defp rich_text(_base, mine, theirs, {:ok, :unknown}) when is_list(mine) do
    if is_list(theirs) and not PortableTextMerge.same_drawn?(mine, theirs),
      do: theirs,
      else: mine
  end

  defp rich_text(_base, mine, theirs, {:ok, was}) when is_list(mine) do
    theirs = if is_list(theirs), do: theirs, else: []
    was = if is_list(was), do: was, else: []

    if PortableTextMerge.same_shape?(was, theirs) do
      mine
    else
      case PortableTextMerge.merge(was, mine, theirs) do
        {:ok, merged} -> merged
        {:clash, _texts, _view} -> theirs
      end
    end
  end

  defp rich_text(base, mine, theirs, _seen)
       when is_list(base) and is_list(mine) and is_list(theirs) and theirs !== base do
    case PortableTextMerge.merge(base, mine, theirs) do
      {:ok, merged} -> merged
      {:clash, _texts, _view} -> mine
    end
  end

  defp rich_text(_base, mine, _theirs, _seen), do: mine

  # Two changes of one string in two places both land; in one place the later
  # post does, as for any text (`TextRebase`).
  defp merge_strings(base, mine, theirs) do
    if Enum.any?([base, mine, theirs], &(byte_size(&1) > TextRebase.max_bytes())),
      do: mine,
      else: TextRebase.merge3(base, mine, theirs)
  end
end
