defmodule Barkpark.Content.ShapeMigrations.HtmlRichText do
  @moduledoc """
  Census and convert for plain `richText` values stored as an HTML string
  (owner ruling #44, task-db56e998e0a5ab3b). Dry run by default; never runs
  on its own.

  Portable Text blocks are canonical. Studio Classic stored the
  contenteditable's HTML until #44. Studio still reads stored HTML and turns
  it into blocks the next time the document is saved
  (`Barkpark.Content.PortableText.from_html/1`). `run(apply: true)` converts
  the rest in one pass; the ruling chose next-save conversion, so applying it
  is an operator decision.

  A string blocks cannot hold all of (a table, an image; `HtmlString`) is
  never converted, by a save or by this: it stays as stored. `run/1` lists each
  one under `kept`, and `census/0` counts them with the rest, so a census is not
  empty after an apply while one is left (task-17e71e1567aa0ab3).

  Release form (on a box, no Mix):

      bin/barkpark eval 'IO.inspect(Barkpark.Content.ShapeMigrations.HtmlRichText.census())'
      bin/barkpark eval 'IO.inspect(Barkpark.Content.ShapeMigrations.HtmlRichText.run(), limit: :infinity)'
      bin/barkpark eval 'IO.inspect(Barkpark.Content.ShapeMigrations.HtmlRichText.run(apply: true))'

  Checkout form: `mix barkpark.shape.html_rich_text [--apply]`. `richText`
  fields whose format is Portable Text only, at the top or nested in a
  `composite`, an `image` or `file`'s `fields`, or an `arrayOf`
  (`Barkpark.Content.PortableTextPaths`)
  (`Barkpark.Content.RichTextFormat`); the legacy PortableDoc body region
  (`body`, `blocks` with no declared format) and PortableDoc fields are not
  part of #44.
  Plugin-owned types are skipped (`Barkpark.Content.CanonicalShapes`). An
  applied row gets new content and a new `_rev`, with no history revision or
  mutation event (`FieldScan`).
  """

  alias Barkpark.Content.HtmlString
  alias Barkpark.Content.PortableTextPaths
  alias Barkpark.Content.ShapeMigrations.FieldScan

  @doc false
  # `:html` for a Portable Text field, `{:nested, field}` for a composite or
  # array with one inside (`PortableTextPaths`, task-9dabc249e8881015).
  def kind(f) do
    cond do
      PortableTextPaths.portable_text?(f) -> :html
      PortableTextPaths.holds_portable_text?(f) -> {:nested, f}
      true -> nil
    end
  end

  # `convert` gives a string's blocks, or the string back to leave it.
  defp rewrite(:html, value, convert) when is_binary(value) do
    if String.trim(value) == "", do: :keep, else: changed(value, convert.(value))
  end

  defp rewrite({:nested, f}, value, convert),
    do: changed(value, PortableTextPaths.map_strings(f, value, convert))

  defp rewrite(_kind, _value, _convert), do: :keep

  defp changed(value, value), do: :keep
  defp changed(_value, to), do: {:rewrite, to}

  defp blocks(html) do
    case HtmlString.blocks(html) do
      {:ok, blocks} -> blocks
      :lossy -> html
    end
  end

  @doc """
  Options: `apply:` (default `false`). Returns `%{scanned, changed, applied?,
  rows, kept}`; each row is `%{doc_id, type, field, path, from, to}`, one per
  string: a nested one names its field by schema path (`meta.inner`,
  `items[].inner`) and its place by patch path (`items[_key=="k1"].inner`).
  `kept` names the strings left as stored the same way, without `to`.
  """
  @spec run(keyword()) :: map()
  def run(opts \\ []) do
    kept = kept()
    result = FieldScan.convert(&kind/1, &rewrite(&1, &2, fn html -> blocks(html) end), opts)
    result |> Map.put(:rows, per_string(result)) |> Map.put(:kept, kept)
  end

  # The strings blocks cannot hold, found by giving each a list in its place.
  defp kept do
    mark = fn html -> if HtmlString.lossy?(html), do: [], else: html end
    result = FieldScan.convert(&kind/1, &rewrite(&1, &2, mark), [])
    for row <- per_string(result), do: Map.delete(row, :to)
  end

  defp per_string(%{rows: rows}), do: Enum.flat_map(rows, &per_string_row/1)

  defp per_string_row(%{from: from} = row) when is_binary(from),
    do: [Map.put(row, :path, row.field)]

  defp per_string_row(%{field: field, from: from, to: to} = row) do
    for {schema_path, path, s, blocks} <- PortableTextPaths.converted(field, from, to),
        do: %{row | field: schema_path, from: s, to: blocks} |> Map.put(:path, path)
  end

  @doc "What `run(apply: true)` would write, row by row. Nothing is written."
  def dry_run, do: run().rows

  @doc "Documents holding an HTML-string value, per `{type, field}`, one that stays a string included."
  @spec census() :: [%{type: String.t(), field: String.t(), documents: pos_integer()}]
  def census do
    result = run()
    FieldScan.census_of(result.rows ++ result.kept)
  end
end
