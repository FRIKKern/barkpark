defmodule Barkpark.PortableDoc.Render.SectionLayout do
  @moduledoc false

  require Logger

  alias Barkpark.PortableDoc.Validate.PlaceLayout

  def grid(block, place_layout \\ :grid)

  def grid(%{"layout" => %{"mode" => "grid"} = layout}, _place_layout) do
    tracks = grid_tracks(Map.get(layout, "tracks"))
    gap = gap_token_var(Map.get(layout, "gap"))
    %{class: "bp-section__grid", style: "--bp-tracks:#{tracks};--bp-grid-gap:#{gap}"}
  end

  def grid(%{"type" => "section", "layout" => %{"mode" => "place"} = layout} = block, :grid) do
    if PlaceLayout.renderable?(block) do
      locked =
        for name <- ["wide", "compact"],
            %{"places" => places} = frame <- [layout["frames"][name]],
            map_size(places) > 0,
            do: {name, frame}

      if locked != [], do: place_grid(locked, block["blocks"], layout["grid"])
    else
      Logger.warning("Invalid stored place layout; stacking section in source order")
      nil
    end
  end

  def grid(_block, _place_layout), do: nil

  defp place_grid(locked, blocks, grid) do
    grid = if is_map(grid), do: grid, else: %{}
    row = place_spacing(grid["row"])
    gap = place_spacing(grid["gap"])
    classes = Enum.map_join(locked, " ", fn {name, _frame} -> "bp-place--#{name}" end)

    cols =
      Enum.map_join(locked, ";", fn {name, frame} ->
        "--bp-#{name}-cols:#{trunc(frame["cols"])}"
      end)

    cells =
      Enum.reduce(locked, %{}, fn {name, frame}, cells ->
        Map.merge(cells, frame_cells(name, frame["places"], blocks), fn _index, wide, compact ->
          wide <> ";" <> compact
        end)
      end)

    %{
      class: "bp-place " <> classes,
      style: "#{cols};--bp-place-row:#{row};--bp-place-gap:#{gap}",
      cells: cells
    }
  end

  defp frame_cells(name, places, blocks) do
    prefix = "--bp-#{name}"
    last_line = Enum.max(for {_id, %{"area" => [_, _, bottom, _]}} <- places, do: trunc(bottom))

    blocks
    |> Enum.with_index(fn child, index -> {places[child["id"]], index} end)
    |> Enum.sort_by(fn
      {nil, index} -> {last_line, 1, 0, index}
      {%{"area" => [row, col, _, _]} = place, index} -> {row, col, Map.get(place, "z", 0), index}
    end)
    |> Enum.with_index()
    |> Map.new(fn {{place, index}, rank} ->
      area =
        if place,
          do: Enum.map_join(place["area"], " / ", &trunc/1),
          else: "#{last_line + rank - map_size(places)} / 1 / auto / -1"

      layer = trunc(place["z"] || 0)
      style = "#{prefix}-order:#{rank};#{prefix}-area:#{area};#{prefix}-z:#{layer}"
      {index, style <> focal(prefix, place["focal"])}
    end)
  end

  defp focal(_prefix, nil), do: ""

  defp focal(prefix, [horizontal, vertical]),
    do: ";#{prefix}-focal:#{percent(horizontal)}% #{percent(vertical)}%"

  defp percent(value),
    do: Float.round(value * 100.0, 6) |> Float.to_string() |> String.trim_trailing(".0")

  def cell(%{cells: cells}, _child, index), do: {"bp-place__cell", Map.fetch!(cells, index)}
  def cell(_layout, child, _index), do: {"bp-section__cell", cell_style(child)}

  def frame_class(%{"variant" => "framed"}), do: "bp-section--framed"
  def frame_class(%{"variant" => "wide"}), do: "bp-section--wide"
  def frame_class(%{"variant" => "declaration"}), do: "bp-section--declaration"
  def frame_class(_block), do: nil

  def cell_style(child) when is_map(child) do
    parts =
      []
      |> put_order(Map.get(child, "order"))
      |> put_span(Map.get(child, "span"))

    case parts do
      [] -> nil
      values -> Enum.join(values, ";")
    end
  end

  def cell_style(_child), do: nil

  def cell_order(child) when is_map(child), do: order_int(Map.get(child, "order")) || 0
  def cell_order(_child), do: 0

  def stack_rules?(block, style) do
    not (style == :article and is_nil(Map.get(block, "title")) and opens_with_heading?(block))
  end

  defp opens_with_heading?(%{"blocks" => [%{"type" => "heading"} | _]}), do: true
  defp opens_with_heading?(_block), do: false

  defp grid_tracks(n) when is_integer(n) and n > 0, do: n

  defp grid_tracks(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, ""} when i > 0 -> i
      _ -> 2
    end
  end

  defp grid_tracks(_), do: 2

  defp put_span(parts, span) do
    case span_int(span) do
      nil -> parts
      n -> ["grid-column:span #{n}" | parts]
    end
  end

  defp put_order(parts, order) do
    case order_int(order) do
      nil -> parts
      k -> ["order:#{k}" | parts]
    end
  end

  defp span_int(n) when is_integer(n) and n > 0, do: n

  defp span_int(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, ""} when i > 0 -> i
      _ -> nil
    end
  end

  defp span_int(_), do: nil

  defp order_int(n) when is_integer(n), do: n

  defp order_int(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, ""} -> i
      _ -> nil
    end
  end

  defp order_int(_), do: nil

  defp place_spacing("token:gap.none"), do: gap_token_var("none")
  defp place_spacing(value) when value in ["token:gap.s", "token:row.s"], do: gap_token_var("sm")
  defp place_spacing(value) when value in ["token:gap.l", "token:row.l"], do: gap_token_var("lg")
  defp place_spacing(value), do: gap_token_var(value)

  defp gap_token_var("none"), do: "var(--bp-space-none,0)"
  defp gap_token_var("sm"), do: "var(--bp-space-sm,0.8rem)"
  defp gap_token_var("md"), do: "var(--bp-space-md,1.6rem)"
  defp gap_token_var("lg"), do: "var(--bp-space-lg,2.4rem)"
  defp gap_token_var(_), do: "var(--bp-space-md,1.6rem)"
end
