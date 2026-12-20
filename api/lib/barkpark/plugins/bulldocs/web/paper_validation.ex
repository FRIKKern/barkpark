defmodule Barkpark.Plugins.Bulldocs.Web.PaperValidation do
  @moduledoc """
  Build the dry-run document and combine publish and PortableDoc findings.
  The stored paper supplies omitted labels and the baseline for new errors.
  """

  alias Barkpark.Content
  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.PortableDoc.Validate.{Allowed, NewErrors}

  def reference(write_scope, merged, dataset) do
    paper = validation_paper(write_scope, merged["slug"], dataset)
    stored = if paper, do: paper.content || %{}, else: %{}
    blocks = merged["blocks"]

    # Ingest carries omitted labels. Use them only for publish validation,
    # never as evidence that the editor supplied a hidden field.
    supplied =
      merged |> Map.take(~w(tags description)) |> Map.reject(fn {_, v} -> is_nil(v) end)

    labels = stored |> Map.take(~w(tags description)) |> Map.merge(supplied)

    ref = %Barkpark.Content.Document{
      doc_id: merged["slug"] || "unvalidated-paper",
      type: "paper",
      dataset: dataset,
      title: merged["title"],
      content: Map.put(labels, "blocks", blocks)
    }

    {paper, ref}
  end

  # Reuse the ingest lookup. A refused scope must never fall back to another
  # tenant's row, and a copy with no slug names no stored paper.
  defp validation_paper({:ok, {ws_id, project_id}}, slug, dataset)
       when is_binary(slug) and slug != "" do
    BlockOps.paper_for_write(slug, dataset, %{"workspace_id" => ws_id, "project_id" => project_id})
  end

  defp validation_paper(_scope, _slug, _dataset), do: nil

  # Count only new PortableDoc findings. Report-only warnings stay advisory.
  def result(paper, format, params, violations, written, reader) do
    stored = if paper, do: Map.take(paper.content || %{}, ["blocks", "packs"]), else: %{}

    # BPML already passed the wall while resolving the copy. Native JSON
    # checks the normalized blocks against the same row as the ratchet.
    violations =
      if format == :json and is_list(written) do
        case Content.Papers.BpmlView.check_target(
               paper,
               written,
               params["bpmlView"],
               params,
               reader
             ) do
          :ok -> violations
          {:refused, body} -> [Map.take(body, [:code, :message, :hint]) | violations]
        end
      else
        violations
      end

    {added, existing} = NewErrors.split(stored, NewErrors.document(params, written))
    message = NewErrors.message(added, existing)

    cond do
      added == [] ->
        %{valid: violations == [], violations: violations}

      NewErrors.refuse?() ->
        added =
          Enum.map(
            added,
            &%{
              code: "portable_doc-#{&1.code}",
              path: &1.path,
              message: Allowed.describe(&1)
            }
          )

        %{valid: false, violations: violations ++ added}

      true ->
        %{
          valid: violations == [],
          violations: violations,
          warnings: [
            %{
              code: "portable_doc_invalid",
              severity: "warning",
              message: message,
              violations: added,
              existing: existing
            }
          ]
        }
    end
  end
end
