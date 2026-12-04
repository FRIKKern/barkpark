defmodule Barkpark.Content.DatasetValidation do
  @moduledoc """
  The schema rules the write door runs on one document
  (`Validation.check_findings/3` and `Validation.cross_findings/3`), run over
  the stored documents of a dataset. `GET /v1/data/validate/:dataset` streams
  what `stream/2` yields; `bp doc validate` prints it.

  Rows come from `Export.row_stream/2`, so the caller reads exactly the
  documents an export would give them. A field the caller may not read
  (`Envelope.render/3` drops it) reports no finding, so a check never says
  more about a hidden field than a read would. A type with no schema has no
  rules and reports nothing.
  """

  alias Barkpark.Content.{Envelope, Export, Validation}

  @max_findings 100
  @chunk_rows 200

  @doc "How many findings one document reports at most."
  def max_findings, do: @max_findings

  @doc """
  One item per document, in export order: nil when it breaks no rule, else
  `{report, errors, warnings}`, where the counts are before the cap. Reads
  #{@chunk_rows} rows at a time. Must run inside `Repo.transaction/2`.
  """
  def stream(dataset, opts) do
    caller = Keyword.get(opts, :caller_context)

    dataset
    |> Export.row_stream(Keyword.put(opts, :max_rows, @chunk_rows))
    |> Stream.map(fn {doc, schema} -> report(doc, schema, caller) end)
  end

  @doc "The findings of one stored document, as `stream/2` yields them."
  def report(_doc, nil, _caller), do: nil

  def report(doc, schema, caller) do
    content = doc.content || %{}
    hidden = hidden_fields(doc, schema, caller)
    %{errors: e1, warnings: w1} = Validation.check_findings(content, doc.title, schema)
    %{errors: e2, warnings: w2} = Validation.cross_findings(content, doc.title, schema)
    errors = visible(e1 ++ e2, hidden)
    warnings = visible(w1 ++ w2, hidden)

    case {length(errors), length(warnings)} do
      {0, 0} ->
        nil

      {ne, nw} ->
        kept_errors = Enum.take(errors, @max_findings)
        kept_warnings = Enum.take(warnings, @max_findings - length(kept_errors))

        line = %{
          "_id" => doc.doc_id,
          "_type" => doc.type,
          "errors" => Enum.map(kept_errors, &finding/1),
          "warnings" => Enum.map(kept_warnings, &finding/1),
          "cut" => ne + nw - length(kept_errors) - length(kept_warnings)
        }

        {line, ne, nw}
    end
  end

  defp finding(f) do
    %{"path" => f.path, "code" => to_string(f.code), "message" => f.message}
  end

  # Stored fields the rendered envelope leaves out for this caller.
  defp hidden_fields(doc, schema, caller) do
    rendered = Envelope.render(doc, schema, caller)

    for {key, _} <- doc.content || %{},
        not Map.has_key?(rendered, key),
        into: MapSet.new(),
        do: key
  end

  defp visible(findings, hidden) do
    Enum.reject(findings, fn f ->
      top = f.path |> to_string() |> String.trim_leading("/") |> String.split("/") |> hd()
      MapSet.member?(hidden, top)
    end)
  end
end
