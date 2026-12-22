defmodule BarkparkWeb.Studio.StudioLive.Handlers.RowPath do
  @moduledoc """
  The strings a rejoin reads in keyed rows, at any depth
  (task-7248f171e93b95db), and how each one is found again by its rows'
  `_key`s.

  A row string's path names each row by its index, as its input does:
  `["rows", 0, "items", 1, "label"]` is `doc[rows][0].items[1].label`. B can
  put a row in front of A's, at any level, so the rejoin rule finds A's
  string in another form by its keyed path, each index swapped for the
  row's `_key`: `["rows", {:key, "r1"}, "items", {:key, "i2"}, "label"]`
  (the shape `HeldFields` records a hold's path in).

  Only keyed rows are read, and only a row whose `_key` no other row of its
  list has: B can swap keyless rows and keep their count, and A's words
  must never land in B's row. A row inside a row is read so too, and so is
  a string in an object inside a row. Before, only `[field, index, sub]`
  was read, and a nested row's string was written over B's with no banner.
  """

  alias Barkpark.Content.Forms.HtmlStrings
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues

  @doc """
  Each free-text string in a keyed row of an `arrayOf` field whose members
  are `composite`, by its index path. A row of an array inside a row, and
  an object inside a row, are walked the same way.
  """
  def units(%{fields: fields}, form) when is_list(fields) and is_map(form) do
    for %{"name" => key, "type" => "arrayOf", "of" => of} when is_binary(key) <- fields,
        rows when is_list(rows) <- [Map.get(form, key)],
        path <- rows(of, rows, [key]),
        do: path
  end

  def units(_schema, _form), do: []

  defp rows(of, rows, at) do
    keys = Enum.frequencies(for %{"_key" => k} <- rows, do: k)

    for {%{"_key" => k} = row, i} <- Enum.with_index(rows),
        is_binary(k) and k != "" and keys[k] == 1,
        %{"fields" => subs} when is_list(subs) <- [member(of, row)],
        path <- object(subs, row, at ++ [i]),
        do: path
  end

  defp object(subs, obj, at) do
    for %{"name" => name} = field when is_binary(name) <- subs,
        path <- field(field, subs, Map.get(obj, name), at ++ [name]),
        do: path
  end

  # A rich text stored as an HTML string is drawn as a long text
  # (`CompositeField`), so it is one here (task-17e71e1567aa0ab3).
  defp field(%{"name" => name} = field, subs, value, at) when is_binary(value) do
    if RemoteValues.free_text?(%{fields: subs}, name) or HtmlStrings.string?(field, value),
      do: [at],
      else: []
  end

  defp field(%{"type" => "arrayOf", "of" => of}, _subs, rows, at) when is_list(rows),
    do: rows(of, rows, at)

  defp field(%{"type" => "composite", "fields" => fields}, _subs, %{} = obj, at)
       when is_list(fields) and not is_struct(obj),
       do: object(fields, obj, at)

  defp field(_field, _subs, _value, _at), do: []

  # The row's member type, by its `_type` (the one member when it names none).
  defp member(of, row) do
    of = if is_list(of), do: of, else: [of]
    type = Map.get(row, "_type")

    Enum.find(of, fn m ->
      is_map(m) and m["type"] == "composite" and
        (m["name"] == type or (is_nil(type) and length(of) == 1))
    end)
  end

  @doc """
  The keyed path of `path` in `form`: each index swapped for its row's
  `_key`. nil when a row there is missing or keyless, or when the path
  names no row at all.
  """
  def keyed(form, path) when is_list(path) do
    case walk(form, path) do
      {:ok, kp} -> if Enum.any?(kp, &match?({:key, _}, &1)), do: kp
      :error -> nil
    end
  end

  def keyed(_form, _path), do: nil

  defp walk(_value, []), do: {:ok, []}

  defp walk(list, [i | rest]) when is_list(list) and is_integer(i) and i >= 0 do
    case Enum.at(list, i) do
      %{"_key" => k} = row when is_binary(k) and k != "" ->
        with {:ok, kp} <- walk(row, rest), do: {:ok, [{:key, k} | kp]}

      _ ->
        :error
    end
  end

  defp walk(%{} = map, [seg | rest]) when is_binary(seg) and not is_struct(map),
    do: with({:ok, kp} <- walk(Map.get(map, seg), rest), do: {:ok, [seg | kp]})

  defp walk(_value, [_seg | _rest]), do: :error

  @doc """
  The index path of the keyed path `kp` in `form`: nil when a row of it is
  gone, or when its list holds that `_key` twice.
  """
  def find(form, kp) when is_list(kp) do
    case locate(form, kp) do
      {:ok, path} -> path
      :error -> nil
    end
  end

  def find(_form, _kp), do: nil

  defp locate(_value, []), do: {:ok, []}

  defp locate(list, [{:key, k} | rest]) when is_list(list) do
    case for({%{"_key" => ^k}, i} <- Enum.with_index(list), do: i) do
      [i] -> with {:ok, path} <- locate(Enum.at(list, i), rest), do: {:ok, [i | path]}
      _ -> :error
    end
  end

  defp locate(%{} = map, [seg | rest]) when is_binary(seg) and not is_struct(map),
    do: with({:ok, path} <- locate(Map.get(map, seg), rest), do: {:ok, [seg | path]})

  defp locate(_value, _kp), do: :error

  @doc "The value at the keyed path `kp` in `form`; nil when `find/2` finds none."
  def get(form, kp) do
    case find(form, kp) do
      nil -> nil
      path -> RemoteValues.value_at(form, path)
    end
  end

  @doc """
  `{row, leaf}` of a keyed path: the part up to its last row, and the
  string's path inside that row.
  """
  def split(kp) when is_list(kp) do
    at = length(kp) - (kp |> Enum.reverse() |> Enum.find_index(&match?({:key, _}, &1)))
    Enum.split(kp, at)
  end

  @doc """
  What a row string's digest is bound to (`RowConfirmed.digest/3`): its
  rows (their `_key`s, and the fields between them) and its path in the
  last row. A string of a top-level row reads as before: the row's `_key`
  and its subfield.
  """
  def bound(kp) do
    {[_top | rows], leaf} = split(kp)
    {Enum.map_join(rows, <<1>>, &seg/1), Enum.join(leaf, ".")}
  end

  defp seg({:key, k}), do: k
  defp seg(name), do: name
end
