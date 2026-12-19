defmodule BarkparkWeb.Studio.StudioLive.Handlers.KeylessRowDraw do
  @moduledoc """
  A keyless row posted over a row it was not drawn as (task-0cd4d5e4c1985a3e).

  The save fold (`Fields.fold_dot_paths/2`) writes a keyless row's leaves by
  its index. After A's own move, or A's own removal and undo, another
  editor removed a keyless row, so another row came to sit at that index.
  A post A's page built before it took that save names the old rows by
  index, and A's note typed in one row was written into another, with no
  banner (#29349 r2 review, N2, T3 and T4).

  A posted keyless row is over another row when its list moved under A's
  page (`KeylessShift.by_index/2`: the keyless indexes A's page drew are
  not those the form holds), the row's rich text the page drew (its owner
  entry's digest) is not the form's rich text at that index, and a row
  did move there: the form's row at that index is a draw the page drew at
  another index, or the page's draw is the form's keyless row at another
  index. A digest that differs alone is not a move: another editor's edit
  of the row's rich text, with a row removed elsewhere in the list, is
  that too, and A's edit of it was dropped (#29386 review, F5). Its
  plain leaves are dropped, never written into that row, and A's words
  typed in one are shown in the banner (`RichTextRemote.DroppedRows`). Its
  rich text is read as before: a moved list's rich text is held, the store
  kept (`KeylessShift`).

  A row with no rich text posts no owner entry, and is folded by index as
  before.
  """

  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.KeylessShift
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowDrew
  alias BarkparkWeb.Studio.StudioLive.Path

  @doc """
  The posted keyless rows (row paths by the post's indexes, `["rows", 0]`)
  drawn as another row than the form's row there, by the post's owner
  entries (`_bp_rt_owner[]`) and the socket's form: each with the paths in
  the row of its rich text (`[["rt"]]`).
  """
  def over_other(socket, owners, drew \\ nil, lengths \\ %{}, keys \\ %{}) do
    # Held rich text as the store holds it (#29414, T4as).
    form = unheld(socket)

    socket
    |> by_rich_text(form, owners)
    |> by_row(form, owners, {drew, lengths, keys})
  end

  # A row the page drew as another row by its whole value (`RowDrew`):
  # the rows of one rich text, or rows with none, that the owner entries
  # cannot tell apart (task-0a49ab89a2f9b949). Its rich text keeps the
  # held path.
  defp by_row(over, form, owners, {drew, lengths, keys}) do
    rows = RowDrew.over(form, RowDrew.posted(drew), lengths, keys)

    rich =
      for entry <- List.wrap(owners),
          {name, _digest} <- [keyless_draw(entry)],
          path = Path.parse_path(name),
          length(path) >= 2,
          is_integer(Enum.at(path, -2)),
          do: {Enum.drop(path, -1), [List.last(path)]}

    Enum.reduce(rows, over, fn row, acc ->
      leaves = for {^row, leaf} <- rich, do: leaf
      Map.put_new(acc, row, leaves)
    end)
  end

  defp by_rich_text(_socket, form, owners) do
    moved = MapSet.new(KeylessShift.by_index(form, owners))

    if MapSet.size(moved) == 0 do
      %{}
    else
      draws =
        for entry <- List.wrap(owners),
            {name, digest} <- [keyless_draw(entry)],
            path = Path.parse_path(name),
            length(path) >= 2,
            is_integer(Enum.at(path, -2)),
            MapSet.member?(moved, KeylessShift.list_of(path)),
            do: {path, digest}

      entries =
        for {path, digest} <- draws,
            do: {Enum.drop(path, -1), [List.last(path)], moved_here?(form, draws, path, digest)}

      over = for {row, _leaf, true} <- entries, into: MapSet.new(), do: row

      for {row, leaf, _} <- entries, MapSet.member?(over, row), reduce: %{} do
        acc -> Map.update(acc, row, [leaf], &[leaf | &1])
      end
    end
  end

  defp drawn(form, path), do: CompositeField.drawn_digest(FormPath.get(form, path))

  # The form with each held rich text as the store holds it, not A's view.
  # A stale post's rich text is held, and the hold puts A's words in the
  # form; the next post of the same stale draw then matched the form there
  # and wrote its note by index over the row now at that index. In a
  # browser a Save always follows the flushed autosave, so the Save wrote
  # what the autosave had dropped (#29386 r2 review, T4as;
  # task-ae0d404a69599b8f).
  defp unheld(socket) do
    form = socket.assigns[:editor_form] || %{}

    for {name, %{theirs: theirs}} <- socket.assigns[:editor_rt_held] || %{},
        is_binary(name),
        [_ | _] = path <- [Path.parse_path(name)],
        reduce: form,
        do: (acc -> FormPath.put(acc, path, theirs))
  end

  # The form's rich text at `path` is not the page's draw there, and a row
  # moved: the page drew the form's one at another index, or the form holds
  # the page's at another keyless index.
  defp moved_here?(form, draws, path, digest) do
    now = drawn(form, path)
    {list, i, leaf} = {KeylessShift.list_of(path), Enum.at(path, -2), List.last(path)}

    now != digest and
      (Enum.any?(draws, fn {at, d} ->
         d == now and KeylessShift.list_of(at) == list and List.last(at) == leaf and
           Enum.at(at, -2) != i
       end) or
         Enum.any?(keyless_at(form, list), fn j ->
           j != i and drawn(form, list ++ [j, leaf]) == digest
         end))
  end

  defp keyless_at(form, list) do
    case FormPath.get(form, list) do
      rows when is_list(rows) ->
        for {%{} = row, j} <- Enum.with_index(rows), row["_key"] in [nil, ""], do: j

      _ ->
        []
    end
  end

  @doc "True when the leaf at `leaf` (its path in the row) of posted row `row` is not folded."
  def dropped?(over, row, leaf) do
    case Map.fetch(over, row) do
      {:ok, rich} -> leaf not in rich
      :error -> false
    end
  end

  defp keyless_draw(entry) when is_binary(entry) do
    case Jason.decode(entry) do
      {:ok, [name, key, digest | _]} when is_binary(name) and key in [nil, ""] -> {name, digest}
      _ -> nil
    end
  end

  defp keyless_draw(_entry), do: nil
end
