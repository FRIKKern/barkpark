defmodule Barkpark.Search.PrefixSuggest do
  @moduledoc """
  Search-as-you-type suggestions over chosen fields (task-80c016030f4a4657,
  GitHub #23007): `GET /w/:ws/p/:project/v1/data/suggest/:dataset?q=<prefix>`.

  The query-history suggestions (`/v1/data/search/:dataset/suggestions`) only
  repeat what people searched before. These come from the documents: every
  word of `q` must start a word of a title, a contributor name or a series
  name, and each answer names the field, the text, and the `type` and `id` of
  the document that carries it.

  ## Where the documents come from

    * Titles and contributors: the search's type-ahead fast path
      (`Content.search_documents/3` with `suggest: true`, the path of
      `search?suggest=true`), which matches the start of a word in the folded,
      indexed search title and author slots (migration 20261014150000).
    * Series: `PrefixSuggest.Series`, over the indexed series text of
      migration 20261218120000.

  Both read only published documents and clamp tenancy, dataset, owner, grant
  and schema visibility through the search's own functions. This module then
  reads the fields of each document as the caller may see it (the hit
  envelope drops every field the caller cannot read) and keeps the values
  whose words start with the query's words.

  ## The fields

    * `title`: the field a schema marks `"search": "title"`, then `title`,
      `displayName`, `name`, `label`, `heading`, `headline`.
    * `contributor`: the fields marked `"search": "author"`, else
      `contributors`, `Contributors`, `Authors`, `authors`, `author`.
    * `series`: `series`, `Series`, `seriesTitle`, `SeriesTitle`,
      `seriesName`, `SeriesName` (the keys the series index reads).

  A value is a string, a list of strings, or a map (or a list of maps) whose
  `name`, `title`, `displayName`, `PersonName` or `TitleText` holds the text.

  ## The order

  The same contributor or series on many documents is one suggestion. Each
  field that matched keeps its best three (by score) before the rest fill the
  list by score, so a run of titles does not hide the series the reader is
  typing. The score is the field's weight, plus one when the value starts
  with the whole query, plus the document's place among the documents found
  that have a matching value the caller may read.
  """

  alias Barkpark.Search.PrefixSuggest.Series

  @fields ~w(title contributor series)

  @default_keys %{
    "title" => ~w(title displayName name label heading headline),
    "contributor" => ~w(contributors Contributors Authors authors author),
    # The keys the series index reads (`Series.series_keys/0`): one list.
    "series" => Series.series_keys()
  }

  # The schema marker (`"search": <marker>`) that names a field for each kind.
  @markers %{"title" => "title", "contributor" => "author"}

  # The names inside an object value, in the series index's order.
  @name_keys Series.name_keys()

  @field_weight %{"title" => 3.0, "contributor" => 2.0, "series" => 1.5}

  # Suggestions each matching field keeps before the rest fill by score.
  @reserved_per_field 3

  @max_query_chars 100
  # The longest word must be this long: a one-letter `LIKE '% a%'` names no
  # trigram the index can narrow by, so `a b` reads nothing.
  @min_chars 2
  @max_words 6

  @doc "The fields a caller may name in `?fields=`."
  @spec fields() :: [String.t()]
  def fields, do: @fields

  @doc """
  Parse `?fields=`: a comma list of `title`, `contributor`, `series`.
  Absent or blank is all three. `{:error, unknown}` names the first unknown.
  """
  @spec parse_fields(term()) :: {:ok, [String.t()]} | {:error, term()}
  def parse_fields(nil), do: {:ok, @fields}

  def parse_fields(value) when is_binary(value) do
    requested =
      value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    case Enum.find(requested, &(&1 not in @fields)) do
      nil when requested == [] -> {:ok, @fields}
      nil -> {:ok, Enum.filter(@fields, &(&1 in requested))}
      unknown -> {:error, unknown}
    end
  end

  def parse_fields(value), do: {:error, value}

  @doc """
  The words of `q`, lower case: split on every character that is not a letter
  or a digit, so search syntax (`"`, `-`, `*`, `:`), SQL wildcards (`%`, `_`)
  and punctuation are never sent anywhere. At most #{@max_words} words from
  the first #{@max_query_chars} characters. No word of #{@min_chars} letters
  or digits is no words: one-letter words (`h`, `a b`) say too little to
  suggest from, and the series index cannot narrow by them.
  """
  @spec words(term()) :: [String.t()]
  def words(q) when is_binary(q) do
    words =
      q
      |> String.slice(0, @max_query_chars)
      |> String.downcase()
      |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
      |> Enum.take(@max_words)

    # Measured as the index stores it: `aa` folds to `a`.
    if Enum.any?(words, &(String.length(sql_fold(&1)) >= @min_chars)), do: words, else: []
  end

  def words(_), do: []

  @doc """
  `bp_fold/1` of lower-cased text, as the search slots and the series index
  store it: `æ` → `ae`, `ø` → `o`, `å` → `a`, then `aa` → `a`, `oe` → `o`.
  """
  @spec sql_fold(String.t()) :: String.t()
  def sql_fold(text) do
    text
    |> String.downcase()
    |> String.replace(["æ", "ø", "å"], fn
      "æ" -> "ae"
      "ø" -> "o"
      "å" -> "a"
    end)
    |> String.replace("aa", "a")
    |> String.replace("oe", "o")
  end

  @doc """
  The fold this module compares with: accents removed (`é` → `e`), then
  `sql_fold/1`. So `nesbo`, `NESBØ` and `nesbø` all start `Jo Nesbø`.
  """
  @spec fold(String.t()) :: String.t()
  def fold(text) do
    text
    |> String.downcase()
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{Mn}/u, "")
    |> sql_fold()
  end

  @doc """
  The series documents for `words` (see `PrefixSuggest.Series`): up to
  `limit`, one per distinct series.
  """
  @spec series_documents([String.t()], String.t(), keyword(), pos_integer()) :: [struct()]
  def series_documents(words, dataset, opts, limit),
    do: Series.documents(Enum.map(words, &sql_fold/1), dataset, opts, limit)

  @doc """
  The suggestions from ranked, visibility-filtered documents (the hit
  envelope's `documents`). `schema_for` maps a type to its schema (or nil).
  Returns at most `limit` maps: `text`, `field`, `type`, `id`, `score`.

  A document's place in the score counts only the documents that have a
  matching value here, so a document that matched through a field the
  caller cannot read (and so carries no value) moves no score.
  """
  @spec from_hits([map()], [String.t()], [String.t()], (String.t() -> term()), pos_integer()) ::
          [map()]
  def from_hits(_docs, [], _fields, _schema_for, _limit), do: []

  def from_hits(docs, words, fields, schema_for, limit) do
    tokens = Enum.map(words, &fold/1)
    whole = Enum.join(tokens, " ")

    keys_by_type =
      docs
      |> Enum.map(&Map.get(&1, "_type"))
      |> Enum.uniq()
      |> Map.new(fn type -> {type, keys_for(fields, schema_fields(schema_for.(type)))} end)

    matched =
      docs
      |> Enum.map(fn doc ->
        keys = Map.fetch!(keys_by_type, Map.get(doc, "_type"))

        values =
          for field <- fields,
              text <- field_texts(doc, Map.get(keys, field, [])),
              folded = fold(text),
              matches?(folded, tokens),
              do: {field, text, folded}

        {doc, values}
      end)
      |> Enum.reject(fn {_doc, values} -> values == [] end)

    n = max(length(matched), 1)

    matched
    |> Enum.with_index()
    |> Enum.flat_map(fn {{doc, values}, rank} ->
      for {field, text, folded} <- values do
        %{
          text: text,
          field: field,
          type: Map.get(doc, "_type"),
          id: Map.get(doc, "_id"),
          score: score(field, folded, whole, rank, n),
          key: {field, folded}
        }
      end
    end)
    |> Enum.sort_by(&order/1)
    |> Enum.uniq_by(& &1.key)
    |> pick(limit)
    |> Enum.map(&Map.delete(&1, :key))
  end

  # Each field's best few first, then the rest by score; shown by score.
  defp pick(ranked, limit) do
    reserved =
      ranked
      |> Enum.group_by(& &1.field)
      |> Enum.flat_map(fn {_field, list} -> Enum.take(list, @reserved_per_field) end)
      |> Enum.sort_by(&order/1)
      |> Enum.take(limit)

    taken = MapSet.new(reserved, & &1.key)
    rest = Enum.reject(ranked, &MapSet.member?(taken, &1.key))

    (reserved ++ Enum.take(rest, limit - length(reserved)))
    |> Enum.sort_by(&order/1)
  end

  # Score, then title before contributor before series, then the text.
  defp order(%{score: score, field: field, key: {_, folded}}),
    do: {-score, Enum.find_index(@fields, &(&1 == field)), folded}

  defp score(field, folded, whole, rank, n) do
    starts = if String.starts_with?(folded, whole), do: 1.0, else: 0.0
    # The document's place among those found: 1.0 for the first, toward 0.
    position = (n - rank) / n

    Float.round(Map.fetch!(@field_weight, field) + starts + position, 4)
  end

  # Every query word starts a word of the value.
  defp matches?(folded, tokens) do
    words = String.split(folded, ~r/[^\p{L}\p{N}]+/u, trim: true)
    Enum.all?(tokens, fn t -> Enum.any?(words, &String.starts_with?(&1, t)) end)
  end

  defp keys_for(fields, schema_fields) do
    Map.new(fields, fn field ->
      marked =
        case Map.fetch(@markers, field) do
          {:ok, marker} ->
            for f <- schema_fields, f["search"] == marker, is_binary(f["name"]), do: f["name"]

          :error ->
            []
        end

      keys =
        case {field, marked} do
          # A schema's search title comes first; the title column is still a title.
          {"title", _} -> marked ++ Map.fetch!(@default_keys, field)
          {_, []} -> Map.fetch!(@default_keys, field)
          {_, marked} -> marked
        end

      {field, Enum.uniq(keys)}
    end)
  end

  defp schema_fields(%{fields: fields}) when is_list(fields),
    do: fields |> Enum.filter(&is_map/1) |> Enum.map(&stringify/1)

  defp schema_fields(_), do: []

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp field_texts(doc, keys) do
    keys
    |> Enum.flat_map(fn key -> texts(Map.get(doc, key)) end)
    |> Enum.uniq()
  end

  defp texts(v) when is_binary(v) do
    case String.trim(v) do
      "" -> []
      t -> [String.slice(t, 0, 200)]
    end
  end

  defp texts(list) when is_list(list), do: Enum.flat_map(Enum.take(list, 50), &texts/1)

  defp texts(map) when is_map(map) do
    case Enum.find_value(@name_keys, &text_at(map, &1)) do
      nil -> []
      t -> texts(t)
    end
  end

  defp texts(_), do: []

  defp text_at(map, key) do
    case Map.get(map, key) do
      v when is_binary(v) and v != "" -> v
      _ -> nil
    end
  end
end
