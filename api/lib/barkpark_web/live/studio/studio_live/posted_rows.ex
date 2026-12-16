defmodule BarkparkWeb.Studio.StudioLive.PostedRows do
  @moduledoc """
  The row a post's leaf names in the form now, by the row's posted `_key`
  (task-406358090c6137e7): the save's fold (`Handlers.Fields`) writes each
  leaf there, and `KeptPicks` reads a nested pick against the same row.
  """

  alias BarkparkWeb.Studio.StudioLive.Path

  @doc """
  The `_key` the post gives each row, by the row's path:
  `%{["items", 0] => "k1"}` for `doc[items][0]._key`.
  """
  def keys(params) do
    for {name, key} <- params,
        is_binary(name),
        String.starts_with?(name, "doc["),
        is_binary(key),
        key != "",
        path = Path.parse_path(name),
        match?([_, _ | _], path),
        List.last(path) == "_key",
        prefix = Enum.drop(path, -1),
        is_integer(List.last(prefix)),
        into: %{},
        do: {prefix, key}
  end

  @doc """
  The index in `rows` (the form's array at `prefix`) of the row the post
  names `key` at index `i`.

  The one row that has the key now; none: nil (dropped). A key two rows
  share, in the form or in the post (written past the API's own checks),
  names no one row: by index while the form holds that key at the indexes
  the post gives it, else nil. By index, B's row inserted before them took
  A's leaves (task-a35e29de94927377). Only the key's own places are
  compared: B's edit elsewhere in the array leaves the rows where A's page
  drew them (#29285 r1 review, F1-F3).
  """
  def index(rows, key, i, keys, prefix) do
    posted = posted_keys(keys, prefix)

    case for({%{"_key" => ^key}, j} <- Enum.with_index(rows), do: j) do
      [j] when not is_map_key(posted.twice, key) -> j
      [] -> nil
      at -> if at == posted_at(posted, key), do: i
    end
  end

  # The keys the post gives the rows of the array at `prefix`, by index,
  # and those it gives more than one row.
  defp posted_keys(keys, prefix) do
    at =
      for {path, key} <- keys,
          Enum.drop(path, -1) == prefix,
          into: %{},
          do: {List.last(path), key}

    twice =
      at |> Map.values() |> Enum.frequencies() |> Map.filter(fn {_k, n} -> n > 1 end)

    %{at: at, twice: twice}
  end

  defp posted_at(posted, key), do: Enum.sort(for({j, ^key} <- posted.at, do: j))
end
