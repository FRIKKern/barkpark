defmodule Barkpark.PortableDoc.Validate.PlaceLayout do
  @moduledoc """
  The rules of a section's `layout.mode: "place"` that the block schema cannot
  state: the schema walk has no keyword for an object keyed by any name or for
  an array's length. Barkpark's own check (`@portable-doc/validate` does not run
  it); `Barkpark.PortableDoc.Validate` adds its errors after the section's
  schema errors.

  - Frames are `wide` and/or `compact`. Exactly one has `ref: true`.
    Readers stack a frame until it has at least one placement.
  - Each entry of a frame's `places` is keyed by the id of one of the section's
    own blocks (else `value_not_allowed` at that place), and is an object with
    `area` (four integers >= 1: rowStart, colStart, rowEnd, colEnd, with
    rowStart < rowEnd, colStart < colEnd and colEnd <= the frame's cols + 1,
    else `value_not_allowed` at `area`), optional integer `z` (default 0) and optional `focal`
    (`[x, y]`, numbers 0..1).
  - A `lead` relation names its `block`; an `align` relation names its `edge`
    and two or more `blocks`.

  The schema types the rest (a frame's `cols`, `ref` and `pin`, the relation
  fields); what it already refuses is not reported again here.
  """

  @doc "The place-layout errors of one block at `path`, in order; `[]` for any other block."
  @spec errors(term(), String.t()) :: [%{code: atom(), path: String.t()}]
  def errors(%{"type" => "section", "layout" => %{"mode" => "place"} = layout} = section, path) do
    path = pointer(path, "layout")
    ids = for %{"id" => id} <- List.wrap(Map.get(section, "blocks")), into: MapSet.new(), do: id

    frames(Map.get(layout, "frames"), pointer(path, "frames"), ids) ++
      relations(Map.get(layout, "relations"), pointer(path, "relations"))
  end

  def errors(_block, _path), do: []

  @doc "Check stored placement data before using its numbers in CSS, even on unvalidated reads."
  def renderable?(%{"layout" => %{"frames" => frames}} = section) when is_map(frames) do
    Enum.all?(frames, fn
      {name, %{"cols" => cols} = frame} when name in ["wide", "compact"] ->
        integer?(cols) and cols >= 1 and cols <= 48 and is_boolean(Map.get(frame, "ref", false)) and
          is_map(Map.get(frame, "places", %{}))

      _ ->
        false
    end) and errors(section, "") == []
  end

  def renderable?(_section), do: false

  defp frames(frames, path, ids) when is_map(frames) do
    refs = Enum.count(frames, fn {_name, frame} -> match?(%{"ref" => true}, frame) end)

    places =
      for {name, %{"places" => places} = frame} <- Enum.sort(frames),
          is_map(places),
          {id, place} <- Enum.sort(places),
          place_path = path |> pointer(name) |> pointer("places") |> pointer(id),
          error <- child(id, ids, place_path) ++ place(place, Map.get(frame, "cols"), place_path),
          do: error

    unknown =
      for name <- Enum.sort(Map.keys(frames) -- ["wide", "compact"]),
          do: error(:value_not_allowed, pointer(path, name))

    if(refs == 1, do: [], else: [error(:value_not_allowed, path)]) ++ unknown ++ places
  end

  defp frames(_frames, _path, _ids), do: []

  # A place names one of the section's own blocks, or it places nothing.
  defp child(id, ids, path),
    do: if(MapSet.member?(ids, id), do: [], else: [error(:value_not_allowed, path)])

  defp place(place, cols, path) when is_map(place) do
    area_path = pointer(path, "area")
    area = tuple(Map.fetch(place, "area"), 4, &integer?/1, &(&1 >= 1), area_path)

    area ++
      bounds(area, Map.get(place, "area"), cols, area_path) ++
      z(Map.fetch(place, "z"), pointer(path, "z")) ++
      focal(Map.fetch(place, "focal"), pointer(path, "focal"))
  end

  defp place(_place, _cols, path), do: [error(:wrong_field_type, path)]

  # Only a well-formed area is checked for its order and its frame's width, so one fault is reported once.
  defp bounds([], [r0, c0, r1, c1], cols, path) do
    wide_enough = not integer?(cols) or c1 <= cols + 1
    if r0 < r1 and c0 < c1 and wide_enough, do: [], else: [error(:value_not_allowed, path)]
  end

  defp bounds(_errors, _area, _cols, _path), do: []

  defp z(:error, _path), do: []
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
