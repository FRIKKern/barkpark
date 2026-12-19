defmodule BarkparkWeb.Studio.StudioLive.KeptRows do
  @moduledoc """
  A kept row's `_json` counts only for a row the form buffer holds
  (task-7655868c8b346c43, #26168 review).

  A stored object or list in a list of plain values has no input.
  `ArrayField` draws it as it is, with a hidden input `…[0][_json]` holding
  its JSON, and `Forms.coerce_params/2` saves that JSON back as the row.

  `only_stored/2` checks each posted `_json` against the form buffer's list
  it sits in:

  1. The buffer holds that row at that index: the post stands. It holds
     it at another index (another editor's save moved it, or put a row in
     front of it, since the page drew it): the page's rows are its old
     ones, read by index against the new ones, so the buffer's list stands
     whole. Read row by row it wrote the kept row, or the row after it,
     twice, and lost the other editor's row (#26260).
  2. The buffer holds a row with the same `_key` and other content: the
     buffer's row is posted in its place.
  3. Neither, and the buffer holds a row at that index: the buffer's row is
     posted there (a string row stays the string).
  4. Neither, and the buffer has no row there (another editor removed it):
     the element is dropped. No empty row is written.

  So a `_json` can only ever write a value the buffer already holds, and
  never one it holds at another index.
  """

  @doc "`params` (the event's params, `doc` folded) checked against `form`, the form buffer."
  def only_stored(%{"doc" => %{} = doc} = params, form),
    do: Map.put(params, "doc", rows(doc, if(is_map(form), do: form, else: %{})))

  def only_stored(params, _form), do: params

  defp walk(%{"_json" => json}, stored, siblings) when is_binary(json) do
    row =
      case Jason.decode(json) do
        {:ok, row} when is_map(row) or is_list(row) -> row
        _ -> nil
      end

    cond do
      row != nil and row in siblings -> %{"_json" => json}
      same = row != nil && same_key(siblings, row) -> %{"_json" => Jason.encode!(same)}
      is_map(stored) or is_list(stored) -> %{"_json" => Jason.encode!(stored)}
      is_nil(stored) -> :drop
      true -> stored
    end
  end

  defp walk(posted, stored, _siblings)
       when (is_map(posted) and not is_struct(posted)) or is_list(posted),
       do: rows(posted, stored)

  defp walk(posted, _stored, _siblings), do: posted

  # The rows of a posted map (index-keyed for a list) or list, against the
  # buffer's value at the same place.
  defp rows(posted, stored) when is_list(stored) and (is_map(posted) or is_list(posted)) do
    if moved?(posted, stored), do: as_drawn(posted, stored), else: each_row(posted, stored)
  end

  defp rows(posted, stored), do: each_row(posted, stored)

  defp each_row(%{} = posted, stored) do
    siblings = if is_list(stored), do: stored, else: []

    # `kept <- [..]`, not `kept = ..`: a posted `false` or `nil` is a value
    # to keep, and a bare match in a `for` filters a falsy one out.
    for {key, value} <- posted,
        kept <- [walk(value, child(stored, key), siblings)],
        kept != :drop,
        into: %{},
        do: {key, kept}
  end

  defp each_row(posted, stored) when is_list(posted) do
    siblings = if is_list(stored), do: stored, else: []

    posted
    |> Enum.with_index()
    |> Enum.map(fn {value, index} -> walk(value, child(stored, index), siblings) end)
    |> Enum.reject(&(&1 == :drop))
  end

  defp each_row(posted, _stored), do: posted

  # A posted kept row the buffer holds at another index than the post's.
  defp moved?(posted, stored) do
    Enum.any?(entries(posted), fn {index, value} ->
      with %{"_json" => json} when is_binary(json) <- value,
           {:ok, row} when is_map(row) or is_list(row) <- Jason.decode(json) do
        row in stored and Enum.at(stored, index) != row
      else
        _ -> false
      end
    end)
  end

  defp entries(posted) when is_list(posted), do: Enum.with_index(posted, &{&2, &1})

  defp entries(%{} = posted) do
    for {key, value} <- posted,
        {index, ""} <- [Integer.parse(to_string(key))],
        index >= 0,
        do: {index, value}
  end

  # The buffer's list in the post's shape: a kept row as its `_json`, a
  # plain value as its input posts it.
  defp as_drawn(posted, stored) when is_list(posted), do: Enum.map(stored, &drawn/1)

  defp as_drawn(_posted, stored),
    do: stored |> Enum.with_index() |> Map.new(fn {row, i} -> {to_string(i), drawn(row)} end)

  defp drawn(row) when is_map(row) or is_list(row), do: %{"_json" => Jason.encode!(row)}
  defp drawn(nil), do: ""
  defp drawn(row) when is_binary(row), do: row
  defp drawn(row), do: to_string(row)

  defp same_key(siblings, %{"_key" => key}) when is_binary(key),
    do: Enum.find(siblings, &match?(%{"_key" => ^key}, &1))

  defp same_key(_siblings, _row), do: nil

  defp child(%{} = stored, key), do: Map.get(stored, key)
  defp child(stored, index) when is_list(stored) and is_integer(index), do: Enum.at(stored, index)

  defp child(stored, key) when is_list(stored) and is_binary(key) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 -> Enum.at(stored, index)
      _ -> nil
    end
  end

  defp child(_stored, _key), do: nil
end
