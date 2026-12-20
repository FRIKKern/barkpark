defmodule Barkpark.Content.Papers.IngestTarget do
  @moduledoc """
  Prepare the blocks compared by validation and stored by whole-paper ingest.
  Writes have a stamped scope. Dry runs may only look up an existing dataset.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{Document, Sheets}
  alias Barkpark.Content.Papers.BlockOps

  def prepare(blocks, slug, dataset, existing, scope_attrs) do
    prepare_ingest_blocks(blocks, slug, embed_scope(dataset, existing, scope_attrs))
  end

  # Compare the exact blocks that will be stored. Only a resolved scope
  # may read sheets. Validation never stamps or creates a dataset.
  defp prepare_ingest_blocks(blocks, slug, scope) do
    normalized =
      blocks |> BlockOps.ensure_persisted_block_ids() |> BlockOps.normalize_render_shapes()

    if scope, do: Sheets.hydrate_sheet_blocks(normalized, scope, slug), else: normalized
  end

  defp embed_scope(dataset, existing, attrs) when attrs == %{} and not is_nil(existing) do
    %{
      "dataset" => dataset,
      "dataset_id" => existing.dataset_id,
      "workspace_id" => existing.workspace_id
    }
  end

  defp embed_scope(dataset, _existing, attrs), do: Map.put(attrs, "dataset", dataset)

  @doc "Prepare a dry run with the same normalization and scoped sheet snapshots as ingest."
  def validation_target(blocks, dataset, slug, paper, scope) when is_list(blocks) do
    embed_scope =
      if Enum.any?(blocks, &match?(%{"type" => "sheet"}, &1)),
        do: validation_embed_scope(scope, dataset, paper)

    prepare_ingest_blocks(blocks, slug, embed_scope)
  end

  def validation_target(blocks, _, _, _, _), do: blocks

  defp validation_embed_scope({:error, _}, _, _), do: nil

  defp validation_embed_scope({:ok, {nil, nil}}, dataset, %Document{} = paper),
    do: embed_scope(dataset, paper, %{})

  defp validation_embed_scope({:ok, {ws, project}}, dataset, _paper) do
    opts = scope_opts(%{"workspace_id" => ws, "project_id" => project})

    with {:ok, {_, project_id}} when is_binary(project_id) <-
           Content.WriteScope.resolve_write_scope(opts),
         %{id: id} <- Barkpark.Tenancy.get_dataset(project_id, dataset) do
      embed_scope(dataset, nil, %{"dataset_id" => id})
    else
      _ -> nil
    end
  end

  # W1.5-C: build [workspace_id: …, project_id: …] from an EXPLICIT scope the
  # caller threaded through paper attrs (string keys, post-normalize). Returns
  # [] when no workspace_id is present — the Default-fallback path then applies.
  # project_id is only meaningful alongside a workspace_id (matches the
  # scope_to_workspace contract).
  def scope_opts(attrs) do
    case attrs["workspace_id"] do
      ws when is_binary(ws) and ws != "" ->
        case attrs["project_id"] do
          proj when is_binary(proj) and proj != "" -> [workspace_id: ws, project_id: proj]
          _ -> [workspace_id: ws]
        end

      _ ->
        []
    end
  end
end
