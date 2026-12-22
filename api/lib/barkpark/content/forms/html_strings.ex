defmodule Barkpark.Content.Forms.HtmlStrings do
  @moduledoc """
  The rich texts a document holds as an HTML string, at any depth, through a
  save (task-17e71e1567aa0ab3).

  A save reads a whole field: a list of rows is posted, coerced and written as
  one value, and each rich text in it became blocks (owner ruling #44), also
  the ones nobody touched. What `PortableText.from_html/3` has no block for was
  gone. The rule here, for every such text (`HtmlString`):

    * blocks can hold all of it: a save makes it blocks, as the ruling says;
    * they cannot: it is locked. Studio draws it with no input, and no post
      changes the stored string, whoever sent it: `keep_locked/3` puts it back
      under the document's lock. `refused/4` gives the words a post had for it,
      which the page shows. The API can replace it.

  Only a field whose value is Portable Text is touched (`RichTextFormat`), and
  none of a type that keeps its stored shapes (`CanonicalShapes`).
  """

  alias Barkpark.Content.Forms
  alias Barkpark.Content.HtmlString
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.RichTextFormat

  @keep_shape "__keep_stored_shape"

  @doc "Whether `value` of `field` is a rich text stored as an HTML string that a save may turn into blocks."
  @spec string?(map(), term()) :: boolean()
  def string?(%{"type" => "richText"} = field, value) when is_binary(value),
    do:
      not is_map_key(field, @keep_shape) and RichTextFormat.portable_text?(field) and
        String.trim(value) != ""

  def string?(_field, _value), do: false

  @doc "Whether `value` of `field` is such a string that blocks cannot hold: locked in Studio."
  @spec locked?(map(), term()) :: boolean()
  def locked?(field, value), do: string?(field, value) and HtmlString.lossy?(value, field)

  # Every such string in `value` of `field`, at any depth.
  defp strings(%{"type" => "richText"} = field, value),
    do: if(string?(field, value), do: [value], else: [])

  defp strings(%{"type" => "composite", "fields" => subs}, %{} = value) when is_list(subs) do
    for %{"name" => name} = sub <- subs, s <- strings(sub, Map.get(value, name)), do: s
  end

  defp strings(%{"type" => "arrayOf"} = field, value) do
    for row <- List.wrap(rows(value)), s <- strings(row_field(field, row), row), do: s
  end

  defp strings(_field, _value), do: []

  @doc "Whether `value` of `field` holds such a string."
  @spec any?(map(), term()) :: boolean()
  def any?(field, value), do: strings(field, value) != []

  @doc """
  `value` of `field`, coerced from the post `raw`, with each string of `raw`
  that blocks cannot hold put back: coercing it lost what they cannot hold.
  """
  def put_back_lossy(field, value, raw),
    do: put_back(field, value, raw, &if(locked?(&1, &2), do: &2))

  @doc """
  The same for each string `stored`, a value of `field`, holds, wherever it
  stands now: also in a row copied, or moved to another list. The blocks that
  hold all of it, else the string as it is stored.
  """
  def put_back_stored(field, value, raw, stored) do
    case strings(field, stored) do
      [] ->
        value

      strings ->
        put_back(field, value, raw, fn text, html ->
          with was when is_binary(was) <- Enum.find(strings, &same?(&1, html)) do
            case HtmlString.blocks(was, text) do
              # A list's own rich texts are left to the save.
              {:ok, blocks} when is_map_key(text, "name") -> blocks
              _ -> was
            end
          end
        end)
    end
  end

  # A rich text that is itself a list's row is drawn in a one-line box, which
  # holds no line ends.
  defp same?(stored, posted) do
    HtmlString.same?(posted, stored) or posted == String.replace(stored, ["\r", "\n"], "")
  end

  defp put_back(%{"type" => "richText"} = field, value, raw, fun)
       when is_binary(raw) and (is_list(value) or value === raw),
       do: (string?(field, raw) && fun.(field, raw)) || value

  defp put_back(%{"type" => "composite", "fields" => subs}, %{} = value, %{} = raw, fun)
       when is_list(subs) and not is_struct(value) do
    Enum.reduce(subs, value, fn
      %{"name" => name} = sub, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        Map.put(acc, name, put_back(sub, acc[name], raw[name], fun))

      _sub, acc ->
        acc
    end)
  end

  defp put_back(%{"type" => "arrayOf"} = field, value, raw, fun) when is_list(value) do
    raw = rows(raw)

    if is_list(raw) and length(raw) == length(value) do
      value
      |> Enum.zip(raw)
      |> Enum.map(fn {row, r} -> put_back(row_field(field, row), row, r, fun) end)
    else
      value
    end
  end

  defp put_back(_field, value, _raw, _fun), do: value

  @doc """
  `params`, the fields a save is about to write, with every text `content` (the
  store under the lock) holds locked as it is stored: a top-level one is left
  out of the write, one in an object or a row is put back. A row or an object
  taken away as a whole goes.
  """
  @spec keep_locked(map(), map(), map() | nil) :: map()
  def keep_locked(params, content, %{fields: fields}) when is_list(fields) do
    Enum.reduce(fields, params, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) ->
        stored = Map.get(content, name)

        cond do
          locked?(field, stored) -> Map.delete(acc, name)
          any?(field, stored) -> Map.put(acc, name, locked(field, acc[name], stored))
          true -> acc
        end

      _field, acc ->
        acc
    end)
  end

  def keep_locked(params, _content, _schema), do: params

  defp locked(%{"type" => "richText"} = field, value, stored),
    do: if(locked?(field, stored), do: stored, else: value)

  defp locked(%{"type" => "composite", "fields" => subs}, %{} = value, %{} = stored)
       when is_list(subs) and not is_struct(value) do
    Enum.reduce(subs, value, fn %{} = sub, acc ->
      {name, was} = {sub["name"], Map.get(stored, sub["name"])}

      cond do
        locked?(sub, was) -> Map.put(acc, name, was)
        is_map_key(acc, name) -> Map.put(acc, name, locked(sub, acc[name], was))
        true -> acc
      end
    end)
  end

  defp locked(%{"type" => "arrayOf"} = field, value, stored) when is_list(stored) do
    case rows(value) do
      nil ->
        value

      list ->
        list
        |> Enum.zip(counterparts(list, stored))
        |> Enum.map(fn {row, was} -> locked(row_field(field, row), row, was) end)
    end
  end

  defp locked(_field, value, _stored), do: value

  @doc """
  The words a post had for a locked text, by top-level field: `posted` is the
  post with its rich texts as sent, `was` the content it was made over, `now`
  what the store holds. A text the post left as its page was drawn is none, nor
  one drawn as blocks (`RichTextRemote` holds those).
  """
  @spec refused(map(), map() | nil, map() | nil, map() | nil) :: %{String.t() => String.t()}
  def refused(posted, %{} = was, %{} = now, %{fields: fields}) when is_list(fields) do
    for %{"name" => name} = field <- fields,
        is_map_key(posted, name),
        any?(field, now[name]),
        [_ | _] = words <- [left_out(field, posted[name], was[name], now[name])],
        into: %{},
        do: {name, words |> Enum.reject(&(&1 == "")) |> Enum.join(" · ")}
  end

  def refused(_posted, _was, _now, _schema), do: %{}

  defp left_out(%{"type" => "richText"} = field, posted, was, now) do
    if locked?(field, now) and is_binary(was) and posted != nil and
         not (is_binary(posted) and (same?(was, posted) or same?(now, posted))),
       do: [words(posted)],
       else: []
  end

  defp left_out(%{"type" => "composite", "fields" => subs}, %{} = posted, %{} = was, %{} = now)
       when is_list(subs) do
    for %{"name" => name} = sub <- subs,
        is_map_key(posted, name),
        words <- left_out(sub, posted[name], was[name], now[name]),
        do: words
  end

  defp left_out(%{"type" => "arrayOf"} = field, posted, was, now)
       when is_list(was) and is_list(now) do
    posted = rows(posted) || []

    [posted, counterparts(posted, was), counterparts(posted, now)]
    |> Enum.zip()
    |> Enum.flat_map(fn {row, w, n} -> left_out(row_field(field, row), row, w, n) end)
  end

  defp left_out(_field, _posted, _was, _now), do: []

  @doc "The words of a rich text, as HTML or as blocks."
  @spec words(term()) :: String.t()
  def words(html) when is_binary(html), do: html |> PortableText.from_html() |> words()

  def words(blocks) when is_list(blocks) do
    Enum.map_join(blocks, " ", fn
      %{"children" => spans} when is_list(spans) -> Enum.map_join(spans, &(&1["text"] || ""))
      _block -> ""
    end)
    |> String.trim()
  end

  def words(_value), do: ""

  # For each row the one of `others` with its `_key`, or, for a row with none,
  # the one at its place while the lists are as long; nil when there is none.
  defp counterparts(rows, others) do
    others = if is_list(others), do: others, else: []
    keys = for %{"_key" => k} = row <- Enum.reverse(others), into: %{}, do: {k, row}

    rows
    |> Enum.with_index()
    |> Enum.map(fn
      {%{"_key" => k}, _i} when is_binary(k) and k != "" -> keys[k]
      {_row, i} -> if length(rows) == length(others), do: Enum.at(others, i)
    end)
  end

  # The shape of one row, as `Forms` reads it. A list of one rich text that is
  # named by nothing is that rich text.
  defp row_field(%{"of" => [%{"type" => "richText"} = of]}, row) when is_binary(row), do: of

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
