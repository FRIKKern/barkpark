defmodule BarkparkWeb.Studio.StudioLive.PostedRows do
  @moduledoc """
  The row a post's leaf names in the form now, by the row's posted `_key`
  (task-406358090c6137e7): the save's fold (`Handlers.Fields`) writes each
  leaf there, and `KeptPicks` reads a nested pick against the same row.
  """

  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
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

  @doc """
  The path in `form` of `path`, as the post names it: each row the post
  gives a `_key` at the index that row has now (`index/5`), as the save's
  fold writes it. nil when the form holds no one row of that key.
  """
  def form_path(form, keys, path), do: form_walk(path, [], [], {form, keys})

  defp form_walk([], _posted, now, _ctx), do: Enum.reverse(now)

  defp form_walk([i | rest], posted, now, {form, keys} = ctx) when is_integer(i) do
    posted = [i | posted]

    with {:ok, key} <- Map.fetch(keys, Enum.reverse(posted)),
         rows when is_list(rows) <- FormPath.get(form, Enum.reverse(now)) do
      case index(rows, key, i, keys, Enum.reverse(tl(posted))) do
        nil -> nil
        j -> form_walk(rest, posted, [j | now], ctx)
      end
    else
      _ -> form_walk(rest, posted, [i | now], ctx)
    end
  end

  defp form_walk([seg | rest], posted, now, ctx),
    do: form_walk(rest, [seg | posted], [seg | now], ctx)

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
