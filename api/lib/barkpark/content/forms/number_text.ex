defmodule Barkpark.Content.Forms.NumberText do
  @moduledoc """
  Text in a Studio post's `number` fields that is not a number
  (task-10e123c846032ec6).

  The number input is a text input, and `Forms.coerce_params/2` keeps a value
  it cannot parse as the typed string, so "abc" was stored in a number field.
  `new/3` names each such text, so the page can keep it unsaved
  (`RefusedSave.write/4`).

  Text the document already holds at the same place is not new: an import or
  an older save wrote it, and it must not stop a save of another field.
  Only a post from the Studio's form is read here. The API's writes are not.
  """

  @typedoc """
  One text. `unit` is the part of the document that waits for it: the path
  through objects to the number, or to the list that holds it. `where` is the
  text's own place in words (`meta.n`, `links[0].n`).
  """
  @type hit :: %{unit: [String.t()], where: String.t(), text: String.t()}

  @doc "The texts in `params` under `schema` that none of the `stored` contents holds."
  @spec new(map(), term(), [map()]) :: [hit()]
  def new(params, %{fields: fields}, stored) when is_map(params) and is_list(fields) do
    top = %{"type" => "composite", "fields" => fields}
    known = for content <- stored, hit <- walk(top, content, [], ""), do: place(hit)

    top |> walk(params, [], "") |> Enum.reject(&(place(&1) in known))
  end

  def new(_params, _schema, _stored), do: []

  @doc "Whether `text` is a number not typed to its end (`-`, `1.`, `1e`)."
  @spec unfinished?(String.t()) :: boolean()
  def unfinished?(text),
    do: Regex.match?(~r/\A(?:[+-]?\d*\.?|[+-]?\d+(?:\.\d+)?[eE][+-]?)\z/, String.trim(text))

  # A text and its place without the row's index: a moved row is the same.
  defp place(%{where: where, text: text}), do: {String.replace(where, ~r/\[\d+\]/, ""), text}

  defp walk(%{"type" => "number"}, value, unit, where) when is_binary(value) and value != "",
    do: if(number?(value), do: [], else: [%{unit: unit, where: where, text: value}])

  defp walk(%{"type" => "composite", "fields" => fields}, %{} = value, unit, where)
       when is_list(fields) do
    for %{"name" => name} = field when is_binary(name) <- fields,
        {:ok, inner} <- [Map.fetch(value, name)],
        at = if(where == "", do: name, else: "#{where}.#{name}"),
        hit <- walk(field, inner, unit ++ [name], at),
        do: hit
  end

  # A list is saved whole, so the whole list waits for a text in a row.
  defp walk(%{"type" => "arrayOf", "of" => of}, value, unit, where) do
    for {row, index} <- rows(value),
        hit <- walk(member(of, row), row, [], "#{where}[#{index}]"),
        do: %{hit | unit: unit}
  end

  defp walk(_field, _value, _unit, _where), do: []

  # A post names its rows by index in a map; a stored list is a list.
  defp rows(list) when is_list(list), do: Enum.with_index(list)

  defp rows(%{} = map) when not is_struct(map),
    do: for({key, row} <- map, is_binary(key), key =~ ~r/\A\d+\z/, do: {row, key})

  defp rows(_value), do: []

  # `of` is one shape, or a list of members a row picks by its `_type`.
  defp member(members, %{"_type" => type}) when is_list(members),
    do: Barkpark.Content.Forms.member_for(members, type)

  defp member(of, _row), do: of

  # A number as `Forms.coerce_params/2` reads one.
  defp number?(text) do
    text = String.trim(text)
    match?({_, ""}, Integer.parse(text)) or match?({_, ""}, Float.parse(text))
  end
end
