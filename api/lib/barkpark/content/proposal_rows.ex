defmodule Barkpark.Content.ProposalRows do
  @moduledoc false

  # A selection names local fields. Only replacement text crosses the instruction
  # boundary. Block positions are resolved again under lock on each write.
  def build(view, doc, selection, instruction) do
    with {:ok, values} <- replacements(instruction),
         true <- is_list(selection) and length(selection) in 1..100,
         true <- length(values) == length(selection),
         true <- Enum.all?(values, &plain?/1) do
      rows =
        Enum.zip_with(selection, values, fn target, value ->
          with %{} = ref <- reference(target),
               {_, before} when is_binary(before) and before != value <- resolve(view, ref) do
            Map.merge(ref, %{
              "op" => "set",
              "before" => before,
              "after" => value,
              "ifRevisionID" => doc.rev,
              "ifFieldRev" => stamp(doc, doc.rev, ref, before)
            })
          else
            _ -> nil
          end
        end)

      if Enum.all?(rows) and Enum.uniq_by(rows, & &1["path"]) == rows,
        do: {:ok, rows},
        else: {:error, %{status: 400, code: :invalid_selection}}
    else
      _ -> {:error, %{status: 400, code: :invalid_instruction}}
    end
  end

  defp replacements(value) when is_binary(value), do: {:ok, [value]}

  defp replacements(%{"replacements" => values} = m) when map_size(m) == 1 and is_list(values),
    do: {:ok, values}

  defp replacements(_), do: :error

  # Conservative plain text. Reject URL schemes, hosts and addresses, markup
  # delimiters, entities and Markdown blocks, including compatibility forms.
  @markup ~r"[<>\[\]`*_~{}|\x00-\x09\x0B-\x1F\x7F\p{Cf}]|&(?:\#|\w+;)"u
  @block ~r/^\h*(?:\#|[-+]\s|\d+[.)]\s|[-=]{2,})|^\h{4}|\n\h*[-=]\h*$/mu
  @address ~r"[\\/@]|[\p{L}\d][.。][\p{L}\d]|\b[a-z][a-z\d+.\-]*:\S"iu
  # A standalone clock time like "19.30" is not a host; "19.30.1.2",
  # "19.30:8080", "foo:19.30" and "19.30-example" still are.
  @clock ~r"(?<![\p{L}\d.。:\-])(?:[01]?\d|2[0-3])[.。][0-5]\d(?![\p{L}\d:\-]|[.。][\p{L}\d])"u

  defp plain?(value) when is_binary(value) and byte_size(value) <= 65_536 do
    if String.valid?(value) do
      text = String.normalize(value, :nfkc)

      not Regex.match?(@markup, text) and not Regex.match?(@block, text) and
        not Regex.match?(@address, Regex.replace(@clock, text, " "))
    else
      false
    end
  end

  defp plain?(_), do: false

  defp reference(path) when is_binary(path) do
    if Regex.match?(~r/\A[a-zA-Z][a-zA-Z0-9_]*\z/, path) and
         path not in ~w(id status blocks body_html href link url),
       do: %{"path" => path}
  end

  defp reference(%{"block_id" => id} = m) when map_size(m) == 1 and is_binary(id) do
    if Regex.match?(~r/\A[a-zA-Z0-9_-]+\z/, id),
      do: %{"path" => "blocks[#{id}].content[0].value", "block_id" => id}
  end

  defp reference(_), do: nil

  def resolve(%{"blocks" => blocks}, %{"block_id" => id}) when is_list(blocks) do
    case Enum.filter(Enum.with_index(blocks), fn {b, _} -> is_map(b) and b["id"] == id end) do
      [{%{"type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}, i}] ->
        {"blocks[#{i}].content[0].value", text}

      _ ->
        nil
    end
  end

  def resolve(_, %{"block_id" => _}), do: nil
  def resolve(%{} = view, %{"path" => path}), do: {path, view[path]}
  def resolve(_, _), do: nil

  def missing?(row) do
    Enum.any?(~w(ifRevisionID ifFieldRev), fn k ->
      not is_binary(row[k]) or String.trim(row[k]) == ""
    end)
  end

  def valid?(rows, view, doc) do
    selection =
      Enum.map(rows, fn r -> if r["block_id"], do: Map.take(r, ["block_id"]), else: r["path"] end)

    instruction = %{"replacements" => Enum.map(rows, & &1["after"])}
    build(view, doc, selection, instruction) == {:ok, rows}
  end

  def stamped(rows, doc) do
    Enum.map(rows, &Map.put(&1, "afterFieldRev", stamp(doc, doc.rev, &1, &1["after"])))
  end

  def intact?(row, view, doc, rev) do
    with {_, value} <- resolve(view, row) do
      value == row["after"] and row["afterFieldRev"] == stamp(doc, rev, row, value)
    else
      _ -> false
    end
  end

  # Prefer a stored path revision when available. For an unstamped path
  # anchor its value to this observation and prove continuity via mutation events.
  defp stamp(doc, rev, ref, value) do
    case Map.get(doc, :field_revs, %{})[ref["path"]] do
      stamp when is_binary(stamp) and stamp != "" ->
        stamp

      _ ->
        :crypto.hash(:sha256, Jason.encode!([rev, ref["path"], value]))
        |> Base.url_encode64(padding: false)
    end
  end
end
