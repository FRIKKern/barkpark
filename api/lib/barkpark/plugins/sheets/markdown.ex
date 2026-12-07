defmodule Barkpark.Plugins.Sheets.Markdown do
  @moduledoc """
  Sheet-document content → GitHub-flavored Markdown tables (M5) — one table
  per tab, LOSSY BY DESIGN: values only. Formulas flatten to their cached
  value, and merges / styles / number formats / column widths do not travel
  (a GitHub table has nowhere to put them).

  The grid is the same dense projection every other read surface uses
  (`Barkpark.Plugins.Sheets.Core.snapshot_for/2`): a frozen first row becomes the table
  header; without one the header is synthesized column letters (A, B, …) —
  a GitHub table requires a header row. Backslashes escape as `\\\\` and
  pipes as `\\|`; embedded line breaks flatten to spaces. Cell text and tab
  names are entity-encoded (`&` `<` `>` `"` `'`) so a renderer that allows
  inline HTML shows a tag as text instead of running it, and `[` `]` and
  backticks are backslash-escaped so no link, image or code span can form.
  Other Markdown punctuation (`$ * _ ~ = % #`) stays verbatim: it can only
  restyle text, never run anything, and a value such as `25.00%`,
  `$1,234.50` or `#DIV/0!` must appear in the export exactly as displayed.
  Tab headings (`## name`) appear when a tab is named or when the document
  has several tabs.
  """

  alias Barkpark.Plugins.Sheets.Core, as: Core

  @doc "Render every tab as a Markdown section."
  @spec export(map()) :: String.t()
  def export(content) do
    tabs =
      case content do
        %{"tabs" => tabs} when is_list(tabs) -> tabs
        _ -> []
      end

    tabs
    |> Enum.with_index()
    |> Enum.map(fn {tab, index} -> section(content, tab, index, length(tabs)) end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp section(content, tab, index, tab_count) do
    snapshot = Core.snapshot_for(content, index)

    {head, rows} =
      case snapshot do
        %{"head" => head} -> {head, Map.get(snapshot, "rows", [])}
        %{"rows" => [first | _] = rows} -> {column_letters(length(first)), rows}
        _ -> {[], []}
      end

    table = if head == [], do: "", else: table(head, rows)

    case heading(tab, index, tab_count) do
      "" -> table
      heading when table == "" -> heading
      heading -> heading <> "\n" <> table
    end
  end

  defp heading(tab, index, tab_count) do
    case is_map(tab) and Map.get(tab, "name") do
      name when is_binary(name) and name != "" -> "## #{escape(name)}\n"
      _ when tab_count > 1 -> "## Sheet#{index + 1}\n"
      _ -> ""
    end
  end

  defp table(head, rows) do
    header = "| " <> Enum.map_join(head, " | ", &escape/1) <> " |"
    divider = "| " <> Enum.map_join(head, " | ", fn _ -> "---" end) <> " |"
    body = Enum.map(rows, fn row -> "| " <> Enum.map_join(row, " | ", &escape/1) <> " |" end)

    Enum.join([header, divider | body], "\n") <> "\n"
  end

  defp column_letters(count) when count >= 1 do
    Enum.map(1..count, fn col ->
      {col, 1} |> Core.format_ref() |> String.trim_trailing("1")
    end)
  end

  defp column_letters(_), do: []

  # One pass over the special characters, after backslashes double, so no
  # replacement is itself re-escaped. Entities decode back to the literal
  # character in every CommonMark renderer; the backslash escapes keep `|`
  # inside its cell and stop `[`/`]`/backticks from forming a link, an image
  # or a code span (inside which an entity would show undecoded). `$ * _ ~ =
  # % #` are left alone on purpose: they only restyle text (a math span keeps
  # its backslashes doubled, so no `\\href` can form), and displayed values
  # like `25.00%` must survive verbatim.
  @md_specials ["&", "<", ">", "\"", "'", "|", "[", "]", "`"]

  defp escape(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace(["\r\n", "\n", "\r"], " ")
    |> String.replace(@md_specials, &escape_special/1)
  end

  defp escape_special("&"), do: "&amp;"
  defp escape_special("<"), do: "&lt;"
  defp escape_special(">"), do: "&gt;"
  defp escape_special("\""), do: "&quot;"
  defp escape_special("'"), do: "&#39;"
  defp escape_special(char), do: "\\" <> char
end
