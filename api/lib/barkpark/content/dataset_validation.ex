defmodule Barkpark.Content.DatasetValidation do
  @moduledoc """
  Checks every document of a dataset against its schema, for
  `GET /v1/data/validate/:dataset` and `bp doc validate`. The rules are the
  ones a write runs (`Validation.check_findings/3`, `cross_findings/3`), on
  the document as the caller reads it from `Content.export_stream/2`, so a
  field the caller may not read counts as empty and never shows in a finding.
  """

  alias Barkpark.Content
  alias Barkpark.Content.Validation

  @max_types 50
  @batch 200
  @max_findings 100
  @max_documents 50_000

  @doc "`?type`: nil (every type) or a comma list of at most #{@max_types} names."
  def parse_types(nil), do: {:ok, nil}

  def parse_types(value) when is_binary(value) do
    names = value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    cond do
      names == [] -> {:ok, nil}
      length(names) > @max_types -> {:error, "`type` names at most #{@max_types} types"}
      true -> {:ok, Enum.uniq(names)}
    end
  end

  def parse_types(_other), do: {:error, "`type` must be one string, such as ?type=post,author"}

  @doc """
  The checked documents as a stream of `{checked, lines}` batches of at most
  #{@batch}, one line per document with a finding. Past `:max_documents`
  (default #{@max_documents}) it ends with `:stopped`; the rest is not checked.
  `opts` narrow it as they narrow an export (`:type` may be a list). Runs
  inside a `Repo.transaction`, as `Content.export_stream/2` must.
  """
  def stream(dataset, opts) do
    {max, opts} = Keyword.pop(opts, :max_documents, @max_documents)

    dataset
    |> Content.export_stream(Keyword.put(opts, :max_rows, @batch))
    # One document past the limit gets through, unchecked, to say there is more.
    |> Stream.take(max + 1)
    |> Stream.chunk_every(@batch)
    |> Stream.transform({%{}, 0}, fn all, {schemas, seen} ->
      batch = Enum.take(all, max - seen)
      stopped = if length(all) > length(batch), do: [:stopped], else: []

      {lines, schemas} =
        Enum.flat_map_reduce(batch, schemas, fn doc, schemas ->
          {schema, schemas} = schema_for(schemas, doc["_type"], dataset, opts)
          {List.wrap(document_line(doc, schema)), schemas}
        end)

      {[{length(batch), lines} | stopped], {schemas, seen + length(batch)}}
    end)
  end

  @doc """
  A document's line, or nil when it breaks no rule: `_id`, `_type`, `errors`
  and `warnings` (each `path`, `code`, `message`; errors kept first), and
  `cut`, how many findings fell past the cap.
  """
  def document_line(doc, schema, cap \\ @max_findings) do
    %{errors: e1, warnings: w1} = Validation.check_findings(doc, doc["title"], schema)
    %{errors: e2, warnings: w2} = Validation.cross_findings(doc, doc["title"], schema)
    errors = Enum.take(e1 ++ e2, cap)
    warnings = Enum.take(w1 ++ w2, cap - length(errors))
    cut = length(e1 ++ e2 ++ w1 ++ w2) - length(errors) - length(warnings)

    if errors == [] and warnings == [] and cut == 0 do
      nil
    else
      %{
        "_id" => doc["_id"],
        "_type" => doc["_type"],
        "errors" => Enum.map(errors, &finding/1),
        "warnings" => Enum.map(warnings, &finding/1),
        "cut" => cut
      }
    end
  end

  defp finding(f), do: %{"path" => f.path, "code" => to_string(f.code), "message" => f.message}

  defp schema_for(cache, type, dataset, opts) do
    case Map.fetch(cache, type) do
      {:ok, schema} ->
        {schema, cache}

      :error ->
        schema =
          case Content.Schema.get_schema_for_redaction(type, dataset, opts) do
            {:ok, s} -> s
            _ -> nil
          end

        {schema, Map.put(cache, type, schema)}
    end
  end
end
