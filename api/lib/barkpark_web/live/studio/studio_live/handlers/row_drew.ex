defmodule BarkparkWeb.Studio.StudioLive.Handlers.RowDrew do
  @moduledoc """
  What the page last drew for each keyless row (task-0a49ab89a2f9b949,
  #29386 reviews, T5 class).

  A keyless row goes by its index. After A's own move, B removed the row
  A's page drew at that index, so another row came to sit there. The rich
  text owner entries tell the rows apart by their draw
  (`KeylessRowDraw`), but not when both rows draw the same rich text
  (equal, or both empty, the usual state of a row nobody wrote in): A's
  stale note was written over the row now there, with no word.

  So each keyless row's whole value, as the server drew it, is digested
  into a hidden input outside the editor wrappers (`_bp_row_drew[]`,
  `"doc[rows][0]|<16 hex>"`), which the page's patch keeps current. A
  post's row i was drawn as another row than the form's row i now when its
  digest is not the form's there and either the form's row i is what the
  page drew at another index, or the page's draw at i is the form's row at
  another keyless index (`over/3`). A row only edited by another editor is
  neither, and is written (#29386 review, F5).

  A list that holds more keyless rows than the page drew there grew under
  A's page: another editor put a row in (task-31d1e52f7d9ad65c). A post's
  row i whose draw is not the form's row i then names an older row. Two
  rows alike prove no move above, so A's old rows were written by index
  over the rows from i on, and the row the post did not reach kept its
  copy: B's row was written over, and the list's last row was stored
  twice. Such a row is over too.

  A post without the input reads as before.
  """

  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Path

  @max_entries 500
  @max_bytes 600

  @doc "The digest of a row's value as the server holds it."
  def digest(%{} = row) when not is_struct(row) do
    row
    |> unkeyed()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> binary_part(0, 8)
    |> Base.encode16(case: :lower)
  end

  def digest(_row), do: nil

  # Every `_key` aside, the row's and its blocks' and spans': a post of a
  # rich text gives its blocks new keys, and the row's value is the same
  # (#29425 review, R2, Z1same).
  defp unkeyed(%{} = map) when not is_struct(map),
    do: for({k, v} <- map, k != "_key", into: %{}, do: {k, unkeyed(v)})

  defp unkeyed(list) when is_list(list), do: Enum.map(list, &unkeyed/1)
  defp unkeyed(value), do: value

  @doc "The hidden input's value for the keyless row `row` at input path `prefix`."
  def value(prefix, row) do
    case digest(row) do
      nil -> nil
      d -> "#{prefix}|#{d}"
    end
  end

  @doc """
  The draws a post carries, by row path (`["rows", 0]`). Bounded: it comes
  from the page. A list over #{@max_entries} entries, any entry that is not
  valid UTF-8 `doc[…]|<16 hex>`, or a row named twice, gives none.
  """
  def posted(entries) when is_list(entries) and length(entries) <= @max_entries do
    Enum.reduce_while(entries, %{}, fn entry, acc ->
      with {prefix, d} <- entry(entry),
           [_ | _] = path <- Path.parse_path(prefix),
           true <- is_integer(List.last(path)),
           false <- Map.has_key?(acc, path) do
        {:cont, Map.put(acc, path, d)}
      else
        _ -> {:halt, %{}}
      end
    end)
  end

  def posted(_entries), do: %{}

  defp entry(entry) when is_binary(entry) and byte_size(entry) <= @max_bytes do
    with true <- String.valid?(entry),
         [prefix, d] <-
           Regex.run(~r/\A(doc\[[^|]*)\|([0-9a-f]{16})\z/, entry, capture: :all_but_first) do
      {prefix, d}
    else
      _ -> nil
    end
  end

  defp entry(_entry), do: nil

  @doc """
  The posted keyless rows (row paths) the page drew as another row than
  `form`'s row there, by the post's draws (`posted/1`).
  """
  def over(form, draws) when is_map(form) and is_map(draws) do
    for {path, d} <- draws,
        now = digest(FormPath.get(form, path)),
        is_binary(now),
        keyless?(FormPath.get(form, path)),
        now != d,
        moved_here?(form, draws, path, {now, d}) or grew?(form, draws, path),
        into: MapSet.new(),
        do: path
  end

  def over(_form, _draws), do: MapSet.new()

  # A digest proves a move only when it names one row on each side: the
  # page drew it at one index of the list, and the form holds it at one.
  # Two rows alike (blank rows nobody wrote in), or A's edit that made row
  # i equal row j, prove nothing (#29425 review, R1: Z1, Z2).
  defp moved_here?(form, draws, path, {now, d}) do
    {list, i} = {Enum.drop(path, -1), List.last(path)}
    drew = for {at, other} <- draws, Enum.drop(at, -1) == list, do: {List.last(at), other}
    holds = for j <- keyless_at(form, list), do: {j, digest(FormPath.get(form, list ++ [j]))}

    (once?(drew, now) and once?(holds, now) and
       Enum.any?(drew, fn {j, other} -> j != i and other == now end)) or
      (once?(drew, d) and once?(holds, d) and
         Enum.any?(holds, fn {j, other} -> j != i and other == d end))
  end

  # The form holds more keyless rows in the row's list than the page drew.
  defp grew?(form, draws, path) do
    list = Enum.drop(path, -1)
    drew = Enum.count(draws, fn {at, _d} -> Enum.drop(at, -1) == list end)
    length(keyless_at(form, list)) > drew
  end

  defp once?(pairs, digest), do: Enum.count(pairs, fn {_j, d} -> d == digest end) == 1

  defp keyless?(%{} = row), do: Map.get(row, "_key") in [nil, ""]
  defp keyless?(_row), do: false

  defp keyless_at(form, list) do
    case FormPath.get(form, list) do
      rows when is_list(rows) ->
        for {%{} = row, j} <- Enum.with_index(rows), keyless?(row), do: j

      _ ->
        []
    end
  end
end
