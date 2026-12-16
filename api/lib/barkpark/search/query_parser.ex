defmodule Barkpark.Search.QueryParser do
  @moduledoc """
  Parses search query strings: quoted phrases, `-exclude` tokens, trailing `*` prefix.
  """

  @type parsed :: %{
          raw: String.t(),
          terms: [String.t()],
          phrases: [String.t()],
          excludes: [String.t()],
          prefixes: [String.t()]
        }

  @spec parse(String.t() | nil) :: parsed()
  def parse(nil), do: empty("")
  def parse(""), do: empty("")

  def parse(query) when is_binary(query) do
    raw = String.trim(query)
    {phrases, phrase_excludes, rest} = extract_phrases(raw)
    tokens = tokenize(rest)

    {excludes, includes} =
      Enum.split_with(tokens, fn
        "-" <> _ -> true
        _ -> false
      end)

    # A trailing `*` on an exclude is dropped: excludes match by substring, so
    # `-draft*` already leaves out every `draft…` and a literal star never matches.
    excludes =
      Enum.map(excludes, fn "-" <> t -> t |> String.trim() |> String.trim_trailing("*") end)
      |> Enum.reject(&(&1 == ""))
      |> then(&(phrase_excludes ++ &1))

    {prefixes, terms} =
      Enum.map(includes, &String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.split_with(&String.ends_with?(&1, "*"))

    prefixes =
      prefixes
      |> Enum.map(&String.trim_trailing(&1, "*"))
      |> Enum.reject(&(&1 == ""))

    %{
      raw: raw,
      terms: terms,
      phrases: phrases,
      excludes: excludes,
      prefixes: prefixes
    }
  end

  # Non-binary input (e.g. Phoenix parsing `?q[]=x` into a list, or `?q[k]=v`
  # into a map) — treat as an empty query rather than raising a FunctionClauseError.
  def parse(_), do: empty("")

  def to_map(parsed) when is_map(parsed) do
    %{
      terms: Map.get(parsed, :terms, []),
      phrases: Map.get(parsed, :phrases, []),
      excludes: Map.get(parsed, :excludes, []),
      prefixes: Map.get(parsed, :prefixes, [])
    }
  end

  defp empty(raw) do
    %{raw: raw, terms: [], phrases: [], excludes: [], prefixes: []}
  end

  # A `-` that starts a token, right before the quote, makes the phrase an
  # exclude: `-"press release"` leaves out that phrase rather than requiring it.
  defp extract_phrases(query) do
    regex = ~r/((?<!\S)-)?"([^"]*)"/

    {excluded, required} =
      Regex.scan(regex, query)
      |> Enum.map(fn [_, dash, phrase] -> {dash == "-", String.trim(phrase)} end)
      |> Enum.reject(fn {_, phrase} -> phrase == "" end)
      |> Enum.split_with(fn {excluded?, _} -> excluded? end)

    rest =
      Regex.replace(regex, query, " ")
      |> String.trim()

    {Enum.map(required, &elem(&1, 1)), Enum.map(excluded, &elem(&1, 1)), rest}
  end

  # Only an unclosed quote is left after extract_phrases/1. It is dropped so the
  # word it touches matches and highlights as if typed without it; a `-` right
  # before it still makes the word an exclude.
  defp tokenize(rest) do
    rest
    |> String.replace(~r/(?<!\S)-"/, "-")
    |> String.replace(~s("), " ")
    |> String.split(~r/\s+/, trim: true)
  end
end
