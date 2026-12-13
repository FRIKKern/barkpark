defmodule Barkpark.PortableDoc.Patch.Seam1 do
  @moduledoc """
  The findings Agility's seam 1 check (`src/model/place.js` `validateSection`)
  reports for one section's `place` layout, ported so the arrangement verbs in
  `Barkpark.PortableDoc.Patch.Arrange` refuse exactly what Agility refuses: an
  op that adds a finding the section did not already have.

  This is the verbs' gate, not the format's validator. What a stored document
  may hold is `Barkpark.PortableDoc.Validate.PlaceLayout`'s call, checked on the
  write (`Validate.NewErrors`), as for every other op. The two differ: this one
  wants grid token names and lets a place leave out `z`; `PlaceLayout` wants `z`.

  A finding is `%{code: String.t(), path: String.t(), message: String.t()}`,
  with the JS code, dotted path and message. Pure; never raises.
  """

  alias Barkpark.PortableDoc.Patch.Js

  @frames ~w(wide compact)
  @reserved ~w(page mail cell)
  @edges ~w(top bottom left right)
  @token ~r/\Atoken:[a-z][a-z0-9-]*(\.[a-z0-9-]+)+\z/

  @type finding :: %{code: String.t(), path: String.t(), message: String.t()}

  @doc "Whether a frame is pinned: it has a `places` object (seam 1 rule 3)."
  @spec pinned?(term()) :: boolean()
  def pinned?(%{"places" => places}) when is_map(places), do: true
  def pinned?(_frame), do: false

  @doc "Every way `section`'s place layout breaks seam 1. `[]` means it holds."
  @spec findings(term()) :: [finding()]
  def findings(section) when is_map(section) do
    head =
      if(section["type"] == "section",
        do: [],
        else: [f("section-type", "type", ~s(type is "section"))]
      ) ++
        if is_list(section["blocks"]), do: [], else: [f("blocks", "blocks", "blocks is a list")]

    head ++ layout(section["layout"], ids(section["blocks"]))
  end

  def findings(_section), do: [f("section", "", "a section is an object")]

  @doc """
  The findings `next` has that `before` did not (by code and path): what an
  arrangement verb refuses, and a BPML push of an edited layout
  (`Bpml.SectionLayout.check/2`). Every finding of `next` when `before` is nil.
  """
  @spec new_findings(term(), term()) :: [finding()]
  def new_findings(before, next) do
    seen = if is_nil(before), do: MapSet.new(), else: MapSet.new(findings(before), &key/1)
    Enum.reject(findings(next), &MapSet.member?(seen, key(&1)))
  end

  defp key(%{code: code, path: path}), do: {code, path}

  defp ids(blocks) when is_list(blocks),
    do: for(%{"id" => id} <- blocks, into: MapSet.new(), do: id)

  defp ids(_blocks), do: MapSet.new()

  defp layout(layout, ids) when is_map(layout) do
    if(layout["mode"] == "place", do: [], else: [f("mode", "layout.mode", ~s(mode is "place"))]) ++
      grid(layout["grid"]) ++ frames(layout["frames"], ids) ++ relations(layout["relations"], ids)
  end

  defp layout(_layout, _ids), do: [f("layout", "layout", "layout is an object")]

  defp grid(grid) when is_map(grid) do
    for key <- ~w(row gap), not token?(grid[key]) do
      f(
        "grid-token",
        "layout.grid.#{key}",
        ~s(#{key} is a token name such as "token:#{key}.m", never a value)
      )
    end
  end

  defp grid(_grid), do: [f("grid", "layout.grid", "grid has row and gap")]

  defp token?(value), do: is_binary(value) and Regex.match?(@token, value)

  defp frames(all, ids) when is_map(all) do
    refs = Enum.count(all, fn {_name, frame} -> is_map(frame) and frame["ref"] == true end)

    ref =
      if refs == 1,
        do: [],
        else: [f("ref", "layout.frames", "exactly one frame has ref: true, found #{refs}")]

    ref ++ Enum.flat_map(all, fn {name, frame} -> frame(name, frame, ids) end)
  end

  defp frames(_all, _ids),
    do: [f("frames", "layout.frames", "frames is an object keyed by frame name")]

  defp frame(name, frame, ids) do
    at = "layout.frames.#{name}"

    name_finding =
      cond do
        name in @reserved ->
          [f("frame-reserved", at, "#{name} is a reserved frame name, not in use in v1")]

        name in @frames ->
          []

        true ->
          [f("frame-name", at, "#{name} is not a frame name (wide, compact)")]
      end

    name_finding ++ frame_body(frame, at, ids)
  end

  defp frame_body(frame, at, ids) when is_map(frame) do
    cols = frame["cols"]

    shape =
      if(Js.whole?(cols), do: [], else: [f("cols", "#{at}.cols", "cols is an integer >= 1")]) ++
        if(Map.has_key?(frame, "ref") and not is_boolean(frame["ref"]),
          do: [f("ref", "#{at}.ref", "ref is true or false")],
          else: []
        ) ++
        if(Map.has_key?(frame, "pin") and not pin?(frame["pin"]),
          do: [f("pin", "#{at}.pin", "pin is { by, reason }")],
          else: []
        )

    case Map.fetch(frame, "places") do
      {:ok, places} when is_map(places) ->
        shape ++
          Enum.flat_map(places, fn {id, place} ->
            place(place, id, cols, ids, "#{at}.places.#{id}")
          end)

      {:ok, _not_object} ->
        shape ++ [f("places", "#{at}.places", "places is keyed by block id")]

      :error ->
        shape
    end
  end

  defp frame_body(_frame, at, _ids), do: [f("frame", at, "a frame is an object")]

  defp pin?(%{"by" => by, "reason" => reason}), do: is_binary(by) and is_binary(reason)
  defp pin?(_pin), do: false

  defp place(place, id, cols, ids, at) do
    orphan =
      if MapSet.member?(ids, id),
        do: [],
        else: [f("place-orphan", at, "#{id} is not a child of this section")]

    orphan ++ place_body(place, cols, at)
  end

  defp place_body(place, cols, at) when is_map(place) do
    area(place["area"], cols, "#{at}.area") ++
      if(Map.has_key?(place, "z") and not Js.integer?(place["z"]),
        do: [f("z", "#{at}.z", "z is an integer")],
        else: []
      ) ++
      if(Map.has_key?(place, "focal") and not focal?(place["focal"]),
        do: [f("focal", "#{at}.focal", "focal is [x, y], each in 0..1")],
        else: []
      )
  end

  defp place_body(_place, _cols, at), do: [f("place", at, "a place is { area, z?, focal? }")]

  defp area([r0, c0, r1, c1] = area, cols, at) do
    if Enum.all?(area, &Js.whole?/1) do
      if(r0 >= r1,
        do: [f("area-rows", at, "rowStart #{Js.str(r0)} is not before rowEnd #{Js.str(r1)}")],
        else: []
      ) ++
        if(c0 >= c1,
          do: [f("area-cols", at, "colStart #{Js.str(c0)} is not before colEnd #{Js.str(c1)}")],
          else: []
        ) ++
        if(Js.whole?(cols) and c1 > cols + 1,
          do: [
            f("area-width", at, "colEnd #{Js.str(c1)} is past the last line #{Js.str(cols + 1)}")
          ],
          else: []
        )
    else
      area(:not_whole, cols, at)
    end
  end

  defp area(_area, _cols, at),
    do: [f("area", at, "area is 4 integers >= 1: [rowStart, colStart, rowEnd, colEnd]")]

  defp focal?([x, y]), do: Enum.all?([x, y], &(is_number(&1) and &1 >= 0 and &1 <= 1))
  defp focal?(_focal), do: false

  defp relations(list, ids) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn {relation, k} -> relation(relation, ids, "layout.relations.#{k}") end)
  end

  defp relations(_list, _ids), do: [f("relations", "layout.relations", "relations is a list")]

  defp relation(%{"rel" => "lead"} = r, ids, at) do
    case r["block"] do
      block when is_binary(block) -> child(block, ids, "#{at}.block")
      _other -> [f("lead", at, "lead names one block")]
    end
  end

  defp relation(%{"rel" => "align"} = r, ids, at) do
    blocks =
      case r["blocks"] do
        [_, _ | _] = list ->
          list
          |> Enum.with_index()
          |> Enum.flat_map(fn {id, j} -> child(id, ids, "#{at}.blocks.#{j}") end)

        _other ->
          [f("align-blocks", "#{at}.blocks", "align names 2+ blocks")]
      end

    blocks ++
      if r["edge"] in @edges,
        do: [],
        else: [f("align-edge", "#{at}.edge", "align has an edge: top, bottom, left or right")]
  end

  defp relation(r, _ids, at) when is_map(r),
    do: [
      f(
        "rel",
        "#{at}.rel",
        "#{Js.str(Map.get(r, "rel", :undefined))} is not in the v1 vocabulary (lead, align)"
      )
    ]

  defp relation(_r, _ids, at), do: [f("relation", at, "a relation is an object")]

  defp child(id, ids, at) do
    if is_binary(id) and MapSet.member?(ids, id),
      do: [],
      else: [f("relation-block", at, "#{Js.str(id)} is not a child of this section")]
  end

  defp f(code, path, message), do: %{code: code, path: path, message: message}
end
