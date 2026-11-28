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
  not those the form holds) and the row's rich text the page drew (its
  owner entry's digest) is not the form's rich text at that index. Its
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
  alias BarkparkWeb.Studio.StudioLive.Path

  @doc """
  The posted keyless rows (row paths by the post's indexes, `["rows", 0]`)
  drawn as another row than the form's row there, by the post's owner
  entries (`_bp_rt_owner[]`) and the socket's form: each with the paths in
  the row of its rich text (`[["rt"]]`).
  """
  def over_other(socket, owners) do
    form = socket.assigns[:editor_form] || %{}
    moved = MapSet.new(KeylessShift.by_index(form, owners))

    if MapSet.size(moved) == 0 do
      %{}
    else
      entries =
        for entry <- List.wrap(owners),
            {name, digest} <- [keyless_draw(entry)],
            path = Path.parse_path(name),
            length(path) >= 2,
            is_integer(Enum.at(path, -2)),
            MapSet.member?(moved, KeylessShift.list_of(path)),
            do: {Enum.drop(path, -1), [List.last(path)], drawn(form, path) != digest}

      over = for {row, _leaf, true} <- entries, into: MapSet.new(), do: row

      for {row, leaf, _} <- entries, MapSet.member?(over, row), reduce: %{} do
        acc -> Map.update(acc, row, [leaf], &[leaf | &1])
      end
    end
  end

  defp drawn(form, path), do: CompositeField.drawn_digest(FormPath.get(form, path))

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
