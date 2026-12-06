defmodule Barkpark.PortableDoc.Validate.PlaceLayout do
  @moduledoc """
  The rules of a section's `layout.mode: "place"` that the block schema cannot
  state: the schema walk has no keyword for an object keyed by any name or for
  an array's length. Barkpark's own check (`@portable-doc/validate` does not run
  it); `Barkpark.PortableDoc.Validate` adds its errors after the section's
  schema errors.

  - Exactly one frame has `ref: true`, else `value_not_allowed` at
    `layout/frames`. A frame with `places` is pinned; one without is derived.
  - Each entry of a frame's `places`, keyed by child block id, is an object with
    `area` (four integers >= 1: rowStart, colStart, rowEnd, colEnd), an integer
    `z`, and optionally `focal` (`[x, y]`, numbers 0..1).
  - A `lead` relation names its `block`; an `align` relation names its `edge`
    and two or more `blocks`.

  The schema types the rest (a frame's `cols`, `ref` and `pin`, the relation
  fields); what it already refuses is not reported again here.
  """

  @doc "The place-layout errors of one block at `path`, in order; `[]` for any other block."
  @spec errors(term(), String.t()) :: [%{code: atom(), path: String.t()}]
  def errors(%{"type" => "section", "layout" => %{"mode" => "place"} = layout}, path) do
    path = pointer(path, "layout")

    frames(Map.get(layout, "frames"), pointer(path, "frames")) ++
      relations(Map.get(layout, "relations"), pointer(path, "relations"))
  end

  def errors(_block, _path), do: []

  defp frames(frames, path) when is_map(frames) do
    refs = Enum.count(frames, fn {_name, frame} -> match?(%{"ref" => true}, frame) end)

    places =
      for {name, %{"places" => places}} <- Enum.sort(frames),
          is_map(places),
          {id, place} <- Enum.sort(places),
          error <- place(place, path |> pointer(name) |> pointer("places") |> pointer(id)),
          do: error

    if(refs == 1, do: [], else: [error(:value_not_allowed, path)]) ++ places
  end

  defp frames(_frames, _path), do: []

  defp place(place, path) when is_map(place) do
    tuple(Map.fetch(place, "area"), 4, &integer?/1, &(&1 >= 1), pointer(path, "area")) ++
      z(Map.fetch(place, "z"), pointer(path, "z")) ++
      focal(Map.fetch(place, "focal"), pointer(path, "focal"))
  end

  defp place(_place, path), do: [error(:wrong_field_type, path)]

  defp z(:error, path), do: [error(:missing_required_field, path)]
  defp z({:ok, z}, path), do: if(integer?(z), do: [], else: [error(:wrong_field_type, path)])

  defp focal(:error, _path), do: []
  defp focal(found, path), do: tuple(found, 2, &is_number/1, &(&1 >= 0 and &1 <= 1), path)

  defp tuple(:error, _n, _type?, _in_range?, path), do: [error(:missing_required_field, path)]

  defp tuple({:ok, list}, n, type?, in_range?, path) when is_list(list) do
    if length(list) == n do
      list
      |> Enum.with_index()
      |> Enum.flat_map(fn {value, i} ->
        case item_code(value, type?, in_range?) do
          nil -> []
          code -> [error(code, pointer(path, Integer.to_string(i)))]
        end
      end)
    else
      [error(:value_not_allowed, path)]
    end
  end

  defp tuple({:ok, _value}, _n, _type?, _in_range?, path), do: [error(:wrong_field_type, path)]

  defp item_code(value, type?, in_range?) do
    cond do
      not type?.(value) -> :wrong_field_type
      not in_range?.(value) -> :value_not_allowed
      true -> nil
    end
  end

  defp relations(relations, path) when is_list(relations) do
    relations
    |> Enum.with_index()
    |> Enum.flat_map(fn {relation, i} ->
      relation(relation, pointer(path, Integer.to_string(i)))
    end)
  end

  defp relations(_relations, _path), do: []

  defp relation(%{"rel" => "lead"} = relation, path), do: needs(relation, "block", path)

  defp relation(%{"rel" => "align"} = relation, path) do
    blocks =
      case Map.fetch(relation, "blocks") do
        :error ->
          [error(:missing_required_field, pointer(path, "blocks"))]

        {:ok, ids} when is_list(ids) and length(ids) < 2 ->
          [error(:value_not_allowed, pointer(path, "blocks"))]

        {:ok, _ids} ->
          []
      end

    blocks ++ needs(relation, "edge", path)
  end

  defp relation(_relation, _path), do: []

  defp needs(relation, key, path),
    do:
      if(Map.has_key?(relation, key),
        do: [],
        else: [error(:missing_required_field, pointer(path, key))]
      )

  # Validate's "integer": a float with no fraction counts, as in the JS.
  defp integer?(value), do: is_integer(value) or (is_float(value) and value == trunc(value))

  defp error(code, path), do: %{code: code, path: path}

  defp pointer(path, key),
    do: path <> "/" <> (key |> String.replace("~", "~0") |> String.replace("/", "~1"))
end
