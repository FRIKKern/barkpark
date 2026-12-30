defmodule Barkpark.Content.FieldErrors do
  @moduledoc """
  Field-keyed errors from refused writes (`%{"meny" => ["…"]}`).
  The writer adds cross-field findings here, and publish surfaces format
  the map into a short message.
  """

  @max_error_fields 4

  @doc "Format up to four fields for a flash or scheduled publish result."
  def format_field_errors(errors, more \\ fn count -> "(+#{count} more)" end)
      when is_map(errors) do
    fields = Enum.sort_by(errors, fn {field, _messages} -> to_string(field) end)
    shown = Enum.take(fields, @max_error_fields)

    line =
      Enum.map_join(shown, " · ", fn {field, messages} ->
        "#{field}: #{messages |> List.wrap() |> Enum.join("; ")}"
      end)

    case length(fields) - length(shown) do
      0 -> line
      n -> line <> " " <> more.(n)
    end
  end

  @doc """
  Adds each finding's message under its top-level field, after what `errors`
  already holds there, in finding order. A finding below its field (an item
  rule's `/meny/1/side`) carries its path in the message, as array validation
  messages do (`"/meny/1/side: …"`); one at the field itself does not.

  Grouped first, then each field's list appended once: linear in the
  findings (one `++` per finding made it quadratic for many broken items).
  """
  @spec add_findings(map(), [%{path: String.t(), message: String.t()}]) :: map()
  def add_findings(errors, findings) do
    findings
    |> Enum.reduce(%{}, fn f, by ->
      msg = text(f)
      Map.update(by, top_level_field(f.path), [msg], &[msg | &1])
    end)
    |> Enum.reduce(errors, fn {key, rev}, acc ->
      msgs = Enum.reverse(rev)
      Map.update(acc, key, msgs, &(List.wrap(&1) ++ msgs))
    end)
  end

  @doc "A finding's text as `add_findings/2` writes it: below its field, the path comes first."
  @spec text(%{path: String.t(), message: String.t()}) :: String.t()
  def text(f) do
    if f.path == "/" <> (top_level_field(f.path) || ""),
      do: f.message,
      else: "#{f.path}: #{f.message}"
  end

  defp top_level_field("/" <> rest), do: rest |> String.split("/") |> List.first()
  defp top_level_field(_), do: nil
end
