defmodule BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows do
  @moduledoc """
  A formatted text in several languages (`localizedText`, `"format": "rich"`)
  belongs to the row it was drawn for (task-3ac37cde7539502e).

  Its editor sits in a `phx-update="ignore"` wrapper, one for each language.
  The wrapper's id named only the field and the language, so every row of a
  list had the same ones. When a row went, the page kept the editors in their
  places, and the next post of the form, an edit of any field, wrote each text
  into the row that had come under it.

  **Which row is which** follows the save's own rule (`Forms.stored_rows/3`): by
  `_key` when every row of the list has one of its own, else by place, and only
  while the list holds the same keys in the same places. Otherwise a row is no
  row of before, and in doubt nothing is written: a text never goes to another's
  row.

  Three things keep a text with its row:

    * **The id** (`row/5`) names the document and each row on the way by its
      `_key`, as a row's rich text does. The page then moves the editor with its
      row, and `bp-rt-rename.js` gives its inputs the row's new place. A row
      with no key, or one whose key other rows share, is named by its place or
      by which copy it is.
    * **The count** (`changed/3`, `RowMounts`): when the server puts another text
      where an editor is, or the row there is no row of before, the id changes
      and the page draws the editor anew.
    * **The stop** (`split/1`, `place/4`): each editor posts which rows it was
      drawn in. A text whose rows are other ones in the form now is not written.
      If someone typed in it, the banner shows the words (`DroppedRows`).
  """

  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowMounts
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Path

  @mark "language"

  @doc """
  What the editors of one field inside an object or a row are named by, or nil
  outside the document's own form. `path` is the input path of the object or row
  (`doc[rows][0]`), `field` the localized field in it, nil when the row itself
  is one (a list of them).
  """
  @spec row(String.t(), String.t() | nil, map() | nil, map() | nil, String.t() | nil) ::
          %{id: String.t(), mounts: String.t(), rows: [String.t() | list()]} | nil
  def row(path, field, root, mounts, doc)

  def row("doc[" <> _ = path, field, root, mounts, doc) do
    mounts = mounts || %{}
    keyed = CompositeField.outer_keyed_path(path, root, mounts)
    count = RowMounts.count(mounts, path) + Map.get(mounts, name(path, field), 0)
    words = String.replace("#{keyed}-#{field}", ~r/[^A-Za-z0-9_-]+/, "-")

    %{
      id: "#{words}-#{:erlang.phash2({doc, keyed, field})}",
      mounts: if(count == 0, do: "", else: "-m#{count}"),
      rows: drawn(root, path)
    }
  end

  def row(_path, _field, _root, _mounts, _doc), do: nil

  @doc "The entry one language's editor posts beside its text: which rows it was drawn in."
  def entry(name, %{rows: rows}, html),
    do: Jason.encode!([name, own_key(rows), digest(html), rows, @mark])

  # The `_key` of the row itself, when it says which row it is.
  defp own_key(rows) do
    case List.last(rows) do
      key when is_binary(key) -> key
      _ -> nil
    end
  end

  defp digest(html) when is_binary(html), do: TextConfirmed.digest(html)
  defp digest(_value), do: TextConfirmed.digest("")

  # Each row on the way to `path`, outermost first: its `_key`, or in a list
  # whose keys do not tell the rows apart its place and a digest of the keys.
  defp drawn(root, path) when is_map(root) do
    at = Path.parse_path(path)
    for {i, n} <- Enum.with_index(at), is_integer(i), do: named(root, Enum.take(at, n), i)
  end

  defp drawn(_root, _path), do: []

  defp named(form, list, i) do
    keys = form |> FormPath.get(list) |> keys()

    if own_keys?(keys),
      do: Enum.at(keys, i),
      else: [i, TextConfirmed.digest(Jason.encode!(keys))]
  end

  defp keys(rows) when is_list(rows), do: Enum.map(rows, &row_key/1)
  defp keys(_rows), do: []

  defp row_key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp row_key(_row), do: nil

  defp own_keys?([]), do: false
  defp own_keys?(keys), do: nil not in keys and Enum.uniq(keys) == keys

  # ── The post ──────────────────────────────────────────────────────────────

  @doc """
  `{languages, params}`: the entries of this module's editors by input name, and
  the post without them, so what reads a row's Portable Text does not meet them.
  """
  @spec split(map()) :: {map(), map()}
  def split(params) do
    {mine, others} =
      params |> Map.get("_bp_rt_owner") |> List.wrap() |> Enum.split_with(&(parse(&1) != nil))

    if mine == [] do
      {%{}, params}
    else
      languages =
        Map.new(mine, fn entry ->
          {name, rows} = parse(entry)
          {name, %{rows: rows, entry: entry}}
        end)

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

  @doc "The entries as posted, for `DroppedRows`."
  def entries(languages), do: for({_name, %{entry: entry}} <- languages, do: entry)

  @doc """
  `:ok` when the text posted as `name` was drawn in the rows that `path`, its
  place in the form now (`Fields.row_path/4`), goes through; `:drop` when one of
  them is another row, or cannot be told to be the same.
  """
  @spec place(map(), String.t(), [term()], map()) :: :ok | :drop
  def place(languages, name, path, form) do
    case languages do
      # Drawn where the document was not at hand: nothing is known of its rows.
      %{^name => %{rows: []}} ->
        :ok

      %{^name => %{rows: rows}} ->
        now =
          for {i, n} <- Enum.with_index(path),
              is_integer(i),
              do: named(form, Enum.take(path, n), i)

        if now == rows, do: :ok, else: :drop

      _ ->
        :ok
    end
  end

  # ── What the server put in another's place ────────────────────────────────

  @doc """
  The input path of each formatted localized field inside an object or a row
  whose editors are to be drawn anew: its texts differ between the two forms, or
  its row is no row of before.
  """
  @spec changed(map() | nil, map(), map()) :: [String.t()]
  def changed(%{fields: fields}, old, new) when is_list(fields) and is_map(old) and is_map(new),
    do:
      fields
      |> Enum.reject(&(&1["type"] == "localizedText"))
      |> Enum.flat_map(&field(&1, "doc", old, new))

  def changed(_schema, _old, _new), do: []

  defp field(%{"name" => key} = field, at, old, new) when is_binary(key) do
    at = if at == "doc", do: "doc[#{key}]", else: "#{at}.#{key}"
    value(field, at, if(is_map(old), do: Map.get(old, key), else: old), Map.get(new, key))
  end

  defp field(_field, _at, _old, _new), do: []

  defp value(%{"type" => "localizedText", "format" => "rich"}, at, old, new),
    do: if(old != :none and texts(old) == texts(new), do: [], else: [at])

  defp value(%{"type" => "arrayOf", "of" => of}, at, old, new) when is_list(new) do
    new
    |> Enum.zip(before(old, new))
    |> Enum.with_index()
    |> Enum.flat_map(fn {{row, was}, i} ->
      case member(List.wrap(of), row) do
        %{} = member -> value(member, "#{at}[#{i}]", was, row)
        _ -> []
      end
    end)
  end

  defp value(%{"fields" => [_ | _] = fields}, at, old, %{} = new),
    do: Enum.flat_map(fields, &field(&1, at, old, new))

  defp value(_field, _at, _old, _new), do: []

  # The row of `old` each row of `new` is, or `:none` (`Forms.stored_rows/3`).
  defp before(old, new) when is_list(old) do
    {was, now} = {keys(old), keys(new)}

    cond do
      own_keys?(was) and own_keys?(now) ->
        by_key = Map.new(Enum.zip(was, old))
        Enum.map(now, &Map.get(by_key, &1, :none))

      was == now ->
        old

      true ->
        Enum.map(new, fn _row -> :none end)
    end
  end

  defp before(_old, new), do: Enum.map(new, fn _row -> :none end)

  # A cleared language is "" in a post and gone from the store.
  defp texts(%{} = value) when not is_struct(value),
    do:
      Map.filter(value, fn {key, text} ->
        key not in ~w(_key _type) and is_binary(text) and text != ""
      end)

  defp texts(_value), do: %{}

  defp member([of], row) when is_map(of) and not is_map_key(row, "_type"), do: of

  defp member(of, %{"_type" => type}) do
    case of do
      [%{"type" => "composite"} = one] when not is_map_key(one, "name") -> one
      _ -> Barkpark.Content.Forms.member_for(of, type) || single(of)
    end
  end

  defp member(_of, _row), do: nil

  defp single([%{} = one]), do: one
  defp single(_of), do: nil

  defp name(path, nil), do: path
  defp name(path, field), do: "#{path}.#{field}"
end
