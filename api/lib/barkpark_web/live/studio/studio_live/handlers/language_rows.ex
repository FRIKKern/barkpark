defmodule BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows do
  @moduledoc """
  A formatted text in several languages (`localizedText`, `"format": "rich"`)
  belongs to the row it was drawn for (task-3ac37cde7539502e).

  Its editor sits in a `phx-update="ignore"` wrapper, one for each language.
  The wrapper's id named only the field and the language, so every row of a
  list had the same ones. When a row went, the page kept the editors in their
  places, and the next post of the form, an edit of any field, wrote each text
  into the row that had come under it.

  Three things keep a text with its row:

    * **The id** (`row/5`) names the document and each row on the way by its
      `_key`, as a row's rich text does (`CompositeField.outer_keyed_path/3`).
      The page then moves the editor with its row, and `bp-rt-rename.js` gives
      its inputs the row's new place. A row with no key, or one whose key other
      rows share, is named by its place or by which copy it is.
    * **The count** (`changed/4`, `suffix/2`), one for each language under that
      same name: it goes up when another hand than the page's put another text
      there (another editor's save, an undo, a row without a key moved), and the
      page draws that one editor anew. A row that moved, a save that was refused
      and an edit beside it leave the editor, and the caret in it, alone.
    * **The stop** (`split/1`, `place/5`): each editor posts which rows it was
      drawn in, those with a key of their own by it. A text whose rows
      are other ones in the form now is not written, and words someone typed in
      it are shown in the banner; what keys the other rows have got since is
      nothing to a row. But beside a row without a key of its own only a text the
      post changed is written: a post carries each other text as the page drew it,
      which may be before somebody else saved it. Rows without keys of their own
      have the guards they had (`KeylessRowDraw`, `RowAt`, `PostedRows.index/5`).

  Two rows without keys that hold the same text, or none, look the same here:
  when another editor swaps them, words not saved yet stay at their place.
  """

  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Path

  @mark "language"

  @doc """
  What the editors of one field inside an object or a row are named by, or nil
  outside the document's own form. `path` is the input path of the object or row
  (`doc[rows][0]`), `field` the localized field in it, nil when the row itself
  is one (a list of them).
  """
  @spec row(String.t(), String.t() | nil, map() | nil, map() | nil, String.t() | nil) ::
          %{
            id: String.t(),
            name: String.t(),
            path: String.t(),
            field: String.t() | nil,
            mounts: map(),
            rows: [String.t() | nil]
          }
          | nil
  def row(path, field, root, mounts, doc)

  def row("doc[" <> _ = path, field, root, mounts, doc) do
    mounts = mounts || %{}
    name = path |> CompositeField.outer_keyed_path(root, mounts) |> name(field)

    %{
      id: "#{String.replace(name, ~r/[^A-Za-z0-9_-]+/, "-")}-#{:erlang.phash2({doc, name})}",
      name: name,
      path: path,
      field: field,
      mounts: mounts,
      rows: drawn(root, path)
    }
  end

  def row(_path, _field, _root, _mounts, _doc), do: nil

  @doc """
  `{row, stem}`: what one language's wrapper is named by, `row` or the stem of
  `bp-rt-wrap-…`. A stopped page drawn before the row named it (`OldPage`,
  `RejoinForm.loaded/1`) gets the stem it drew: the field alone, a row that is
  the text itself by its place. It keeps its editors, and the words in them can
  be copied.
  """
  def wrapper(%{mounts: %{field_language_ids: true}} = row, stem), do: {nil, former(row, stem)}
  def wrapper(row, stem), do: {row, stem}

  defp former(%{field: field}, _stem) when is_binary(field), do: field

  defp former(%{path: path}, stem) do
    [place] = Regex.run(~r/\[\d+\]$/, path)

    # The desk's stem is a path (`texts[_key=="t1"]`), the classic view's an id.
    if String.contains?(stem, "["),
      do: String.replace(stem, ~r/\[_key=="(?:(?!"\]).)*"\]$/, place),
      else: "f-" <> (path |> String.replace(~r/[^A-Za-z0-9_-]+/, "-") |> String.trim("-"))
  end

  @doc "The end of one language's wrapper id: how many times its text was replaced."
  def suffix(%{name: name, mounts: mounts}, lang) do
    case Map.get(mounts, "#{name}.#{lang}", 0) do
      0 -> ""
      n -> "-m#{n}"
    end
  end

  @doc "The entry one language's editor posts beside its text: which rows it was drawn in."
  def entry(name, %{rows: rows}), do: Jason.encode!([name, List.last(rows), "", rows, @mark])

  # Each row on the way to `path`, outermost first: its `_key`, or nil when it has
  # none or another row of the list has it too.
  defp drawn(root, path) when is_map(root) do
    at = Path.parse_path(path)
    for {i, n} <- Enum.with_index(at), is_integer(i), do: own_key(root, Enum.take(at, n), i)
  end

  defp drawn(_root, _path), do: []

  defp own_key(form, list, i) do
    keys = form |> FormPath.get(list) |> keys()
    key = Enum.at(keys, i)
    if Enum.count(keys, &(&1 == key)) == 1, do: key
  end

  # Each row of the list has a key of its own.
  defp all_own?(form, list) do
    keys = form |> FormPath.get(list) |> keys()
    nil not in keys and Enum.uniq(keys) == keys
  end

  defp keys(rows) when is_list(rows), do: Enum.map(rows, &row_key/1)
  defp keys(_rows), do: []

  defp row_key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp row_key(_row), do: nil

  # ── The post ──────────────────────────────────────────────────────────────

  @doc """
  `{languages, params}`: the rows each of this module's editors was drawn in, by
  input name, and the post without its entries, so what reads a row's Portable
  Text does not meet them.
  """
  @spec split(map()) :: {map(), map()}
  def split(params) do
    {mine, others} =
      params |> Map.get("_bp_rt_owner") |> List.wrap() |> Enum.split_with(&(parse(&1) != nil))

    if mine == [] do
      {%{}, params}
    else
      languages = Map.new(mine, &parse/1)

      params =
        params
        |> reports("_bp_rt_owner", others)
        |> without("_bp_rt_seen", languages)
        |> without("_bp_rt_drew", languages)

      {languages, params}
    end
  end

  defp parse(entry) when is_binary(entry) do
    case Jason.decode(entry) do
      {:ok, [name, _key, _digest, rows, @mark]} when is_binary(name) and is_list(rows) ->
        {name, rows}

      _ ->
        nil
    end
  end

  defp parse(_entry), do: nil

  # The scripts of the row's rich texts report these editors too: `name|value`.
  defp without(params, key, languages) do
    case Map.fetch(params, key) do
      {:ok, all} ->
        reports(params, key, Enum.reject(List.wrap(all), &reported?(&1, languages)))

      :error ->
        params
    end
  end

  # A page without such an editor posts no list at all, not an empty one.
  defp reports(params, key, []), do: Map.delete(params, key)
  defp reports(params, key, left), do: Map.put(params, key, left)

  defp reported?(report, languages) when is_binary(report),
    do: is_map_key(languages, report |> String.split("|", parts: 2) |> hd())

  defp reported?(_report, _languages), do: false

  @doc """
  `:drop` when the text posted as `name` was drawn in a row with a key of its own
  and `path`, its place in the form now (`Fields.row_path/4`), goes through
  another row, or through that row beside one without a key of its own when the post
  did not change the text (`changed?`, called only then); else `:ok`.
  """
  @spec place(map(), String.t(), [term()], map(), (-> boolean())) :: :ok | :drop
  def place(languages, name, path, form, changed?) do
    now =
      for {i, n} <- Enum.with_index(path), is_integer(i), do: {Enum.take(path, n), i}

    other? = fn {key, {list, i}} ->
      is_binary(key) and
        not (own_key(form, list, i) == key and (all_own?(form, list) or changed?.()))
    end

    if languages |> Map.get(name, []) |> Enum.zip(now) |> Enum.any?(other?), do: :drop, else: :ok
  end

  @doc """
  The dropped leaves `DroppedRows` reads, with the `_key` of the row each text
  was drawn in: the fold drops a text alone when its row is another one now.
  """
  def with_keys(leaves, languages) do
    keys =
      for {name, _value} <- leaves,
          key when is_binary(key) <- [languages |> Map.get(name, []) |> List.last()],
          [row] <- [Regex.run(~r/^.*\[\d+\]/, name)],
          do: {row <> "._key", key}

    keys ++ leaves
  end

  @doc "The banner's `{name, texts}` with a formatted text's HTML as its words."
  def words(lost, languages) do
    for {name, texts} <- lost do
      if is_map_key(languages, name),
        do: {name, Enum.flat_map(texts, &plain/1)},
        else: {name, texts}
    end
  end

  defp plain(html) do
    for %{"children" => spans} <- PortableText.from_html(html, []),
        is_list(spans),
        text =
          spans |> Enum.map_join(&((is_binary(&1["text"]) && &1["text"]) || "")) |> String.trim(),
        text != "",
        do: text
  end

  # ── What another hand put in a text's place ───────────────────────────────

  @doc """
  Each language of a formatted text inside an object or a row whose text differs
  between the two forms, by the name its editor's id is made of (`row/5`). A text
  only one of them has is not named: its editor comes or goes with its row.
  """
  @spec changed(map() | nil, map(), map(), map()) :: [String.t()]
  def changed(schema, old, new, mounts \\ %{})

  def changed(%{fields: fields}, old, new, mounts)
      when is_list(fields) and is_map(old) and is_map(new) do
    fields = Enum.filter(fields, &inside?/1)
    was = texts(fields, old, mounts)

    for {name, now} <- texts(fields, new, mounts),
        before = was[name],
        lang <- Enum.uniq(Map.keys(before) ++ Map.keys(now)),
        before[lang] != now[lang],
        do: "#{name}.#{lang}"
  end

  def changed(_schema, _old, _new, _mounts), do: []

  # A field with such a text inside it. One at the top of the document is not
  # this module's.
  defp inside?(%{"type" => "arrayOf", "of" => of}),
    do: of |> List.wrap() |> Enum.any?(&(is_map(&1) and (formatted?(&1) or inside?(&1))))

  defp inside?(%{"fields" => fields}) when is_list(fields),
    do: Enum.any?(fields, &(is_map(&1) and (formatted?(&1) or inside?(&1))))

  defp inside?(_field), do: false

  defp formatted?(field), do: field["type"] == "localizedText" and field["format"] == "rich"

  defp texts([], _form, _mounts), do: %{}

  defp texts(fields, form, mounts) do
    keyed = &CompositeField.outer_keyed_path(&1, form, mounts)

    for %{"name" => key} = field when is_binary(key) <- fields,
        entry <- walk(field, "doc[#{key}]", Map.get(form, key), keyed),
        into: %{},
        do: entry
  end

  defp walk(%{"type" => "arrayOf", "of" => of}, at, rows, keyed) when is_list(rows) do
    for {row, i} <- Enum.with_index(rows),
        %{} = member <- [member(List.wrap(of), row)],
        entry <- member(member, "#{at}[#{i}]", row, keyed),
        do: entry
  end

  # The page draws the editors of an object that holds nothing too.
  defp walk(%{"fields" => [_ | _] = fields}, at, value, keyed) do
    value = if is_map(value) and not is_struct(value), do: value, else: %{}

    Enum.flat_map(fields, fn
      %{"name" => key} = field when is_binary(key) ->
        cond do
          formatted?(field) -> [{name(keyed.(at), key), languages(Map.get(value, key))}]
          inside?(field) -> walk(field, "#{at}.#{key}", Map.get(value, key), keyed)
          true -> []
        end

      _ ->
        []
    end)
  end

  defp walk(_field, _at, _value, _keyed), do: []

  # A row is one such text, or an object that may hold some.
  defp member(member, at, row, keyed) do
    if formatted?(member), do: [{keyed.(at), languages(row)}], else: walk(member, at, row, keyed)
  end

  # A cleared language is "" in a post and gone from the store.
  defp languages(%{} = value) when not is_struct(value) do
    Map.filter(value, fn {key, text} ->
      key not in ~w(_key _type) and is_binary(text) and text != ""
    end)
  end

  defp languages(_value), do: %{}

  # The member a row is of: the one its `_type` names, else the only one.
  defp member(of, %{} = row) do
    case {Barkpark.Content.Forms.member_for(of, row["_type"]), of} do
      {%{} = member, _} -> member
      {nil, [%{} = one]} -> one
      _ -> nil
    end
  end

  defp member(_of, _row), do: nil

  defp name(path, nil), do: path
  defp name(path, field), do: "#{path}.#{field}"
end
