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

  alias Barkpark.Content.PortableText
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

  defp rewrite(:html, value) when is_binary(value) do
    if String.trim(value) == "", do: :keep, else: {:rewrite, PortableText.from_html(value)}
  end

  defp rewrite({:nested, f}, value) do
    case PortableTextPaths.map_strings(f, value, &PortableText.from_html/1) do
      ^value -> :keep
      to -> {:rewrite, to}
    end
  end

  defp rewrite(_kind, _value), do: :keep

  @doc """
  Options: `apply:` (default `false`). Returns `%{scanned, changed, applied?,
  rows}`; each row is `%{doc_id, type, field, path, from, to}`, one per string:
  a nested one names its field by schema path (`meta.inner`, `items[].inner`)
  and its place by patch path (`items[_key=="k1"].inner`).
  """
  @spec run(keyword()) :: map()
  def run(opts \\ []) do
    result = FieldScan.convert(&kind/1, &rewrite/2, opts)
    %{result | rows: Enum.flat_map(result.rows, &per_string/1)}
  end

  defp per_string(%{from: from} = row) when is_binary(from), do: [Map.put(row, :path, row.field)]

  defp per_string(%{field: field, from: from, to: to} = row) do
    for {schema_path, path, s, blocks} <- PortableTextPaths.converted(field, from, to),
        do: %{row | field: schema_path, from: s, to: blocks} |> Map.put(:path, path)
  end

  @doc "What `run(apply: true)` would write, row by row. Nothing is written."
  def dry_run, do: run().rows

  @doc "Documents holding an HTML-string value, per `{type, field}`."
  @spec census() :: [%{type: String.t(), field: String.t(), documents: pos_integer()}]
  def census, do: FieldScan.census_of(dry_run())
end
