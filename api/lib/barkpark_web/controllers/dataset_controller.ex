defmodule BarkparkWeb.DatasetController do
  @moduledoc """
  `DELETE /w/:ws/p/:proj/v1/datasets/:dataset` — permanently delete one dataset of
  the resolved project (task-a944250b938671bd). `bp dataset delete <name>`.

  Mounted on `:scoped_api` + `:scoped_admin`: an unknown workspace is 404, a
  caller whose seat is not `owner`/`admin` is 403, and a dataset-bound token
  naming another dataset is 403 `forbidden_dataset`, all before this action
  runs. The segment is `:dataset` so that last guard sees it.

  | Case | Status | `error.code` |
  |---|---|---|
  | deleted | 200 | — |
  | still deleting after 5 s: send the DELETE again | 202 | — |
  | the delete failed or was cut off and rolled back | 503 | `storage_unavailable` |
  | too many deletes running on this node (`Retry-After`) | 503 | `storage_unavailable` |
  | an earlier delete of the name finished and the name holds a new dataset | 409 | `dataset_recreated` |
  | no such dataset in the project, or not a dataset slug | 404 | `not_found` |
  | `name` is `production` | 409 | `production_dataset_protected` |
  | global (no-workspace) search rows hang off it | 409 | `dataset_in_shared_search` |
  | another dataset's document embeds its media | 409 | `dataset_media_referenced` |

  The 200 body names the dataset and what left with it:
  `{deleted, dataset: {id, slug, name}, documents, media_files, swept: {table: N}, detached: {table: N}, tokens_revoked}`.
  `detached` counts other workspaces' rows that pointed at the dataset and keep
  living with `dataset_id` NULL. The delete is on the workspace's audit chain.
  After the commit the workspace's cached search surface config for the slug is
  dropped (`SurfaceConfigs.forget/2`), so a recreated name starts untuned.

  The delete runs off the request (`Tenancy.DatasetDelete.Runs`). A 202 is
  `{deleting: true, dataset, dataset_id}`; a poll is the same DELETE with
  `?dataset_id=<dataset_id>`, which waits again and answers that run's 200 or
  error once and never deletes another dataset. A 503 carries `details.reason`
  `dataset_delete_timeout`, `_contended`, `_database`, `_interrupted` or
  `_busy`, and the dataset is untouched. A 404 after a 202 means another
  caller read the receipt. A 409 `dataset_recreated` carries the earlier run's
  receipt in `details.receipt`.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.DatasetDelete
  alias Barkpark.Tenancy.DatasetDelete.Runs
  alias Barkpark.Media.WhereUsed
  alias BarkparkWeb.ErrorResponse

  action_fallback BarkparkWeb.FallbackController

  # ANCHORED DELETE/REVOKE ROW — EDITING THIS BODY REDS A GATE IN scripts/.
  # Re-derive its @exclusion_anchors values from
  #   elixir scripts/pds-elixir-receipt-census.exs --exclusion-keys
  # in the same commit: docs/ops/exclusion-anchor-rederive.md
  def delete(conn, %{"dataset" => name}) do
    with true <- Tenancy.Dataset.valid_slug?(name),
         %Tenancy.Project{} = project <- conn.assigns[:current_project],
         dataset = Tenancy.get_dataset(project, name),
         polled = conn.params["dataset_id"],
         {:ok, receipt} <-
           Runs.delete(
             project.id,
             name,
             dataset,
             run_opts(conn, project, name, polled),
             wait_ms()
           ) do
      json(conn, receipt_json(receipt))
    else
      {:running, id} ->
        conn
        |> put_status(:accepted)
        |> json(%{deleting: true, dataset: name, dataset_id: id})

      {:error, {:recreated, {:ok, receipt}}} ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "dataset_recreated",
          "an earlier delete of #{inspect(name)} finished, and the name now holds a new dataset",
          %{receipt: receipt_json(receipt)},
          "Nothing was deleted now. A poll sends ?dataset_id=<the 202's dataset_id>; send the DELETE again to delete the new dataset."
        )

      {:error, :busy} ->
        conn
        |> put_resp_header("retry-after", "30")
        |> ErrorResponse.emit_custom(
          503,
          "storage_unavailable",
          "#{Runs.max_runs()} dataset deletes are already running on this node",
          %{reason: "dataset_delete_busy"},
          "Transient: nothing was deleted. Send the DELETE again after Retry-After."
        )

      falsy when falsy in [nil, false] ->
        ErrorResponse.emit_custom(
          conn,
          404,
          "not_found",
          "no dataset #{inspect(name)} in this project",
          %{},
          "`bp workspace dataset-ls` lists the datasets you can delete."
        )

      {:error, :production_dataset} ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "production_dataset_protected",
          "the production dataset cannot be deleted; delete the workspace to remove it"
        )

      {:error, {:shared_search, held}} ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "dataset_in_shared_search",
          "global search rows every workspace inherits are keyed to this dataset",
          %{held: held},
          "Keep the dataset; deleting it would cascade the shared synonyms and search intel."
        )

      {:error, {:media_referenced, files}} ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "dataset_media_referenced",
          "documents outside this dataset embed #{length(files)} of its media files",
          %{media: visible_media(conn, files)},
          "Remove those references, then delete the dataset again."
        )

      {:error, :not_found} ->
        ErrorResponse.emit_custom(
          conn,
          404,
          "not_found",
          "no dataset #{inspect(name)} in this project",
          %{},
          "`bp workspace dataset-ls` lists the datasets you can delete."
        )

      {:error, {:delete_failed, reason}} ->
        ErrorResponse.emit_custom(
          conn,
          503,
          "storage_unavailable",
          "the dataset delete stopped (#{reason}) and rolled back; the dataset is whole",
          %{reason: "dataset_delete_#{reason}"},
          failed_hint(reason)
        )

      {:error, _} = err ->
        err
    end
  end

  @doc """
  `POST /w/:ws/p/:proj/v1/datasets/:dataset/empty` — delete every document
  and media file of the dataset and keep the dataset, its schemas, webhooks,
  tokens and history (task-ccb2ade789293904). `bp dataset empty <name>`.

  `production` needs `?confirm-production=production`, else 409
  `production_confirmation_required`. The empty runs off the request in
  chunks (`DatasetDelete.empty/2`). After 5 s it answers 202
  `{emptying: true, dataset, dataset_id, progress, remaining}`, where `progress`
  counts what is deleted so far and `remaining` what the dataset still holds.
  The same POST with `?dataset_id=` polls. The 200 is
  `{emptied: true, dataset, documents, media_files}`. A 503 means the run
  stopped; what it deleted stays deleted and the next POST continues. When an
  earlier empty's unread result belongs to a dataset the name no longer holds,
  the POST answers 409 `dataset_recreated`, drops that result and deletes
  nothing; the next POST empties the new dataset.
  """
  def empty(conn, %{"dataset" => name}) do
    with true <- Tenancy.Dataset.valid_slug?(name),
         %Tenancy.Project{} = project <- conn.assigns[:current_project],
         dataset = Tenancy.get_dataset(project, name),
         :ok <- confirmed(conn, name),
         polled = conn.params["dataset_id"],
         {:ok, receipt} <-
           Runs.delete(
             project.id,
             name,
             dataset,
             [
               op: :empty,
               dataset_id: polled,
               actor: conn.assigns[:api_token],
               on_deleted: fn _receipt -> :ok end
             ],
             wait_ms()
           ) do
      json(conn, %{
        emptied: true,
        dataset: %{id: receipt.dataset.id, slug: receipt.dataset.slug, name: receipt.dataset.name},
        documents: receipt.documents,
        media_files: receipt.media_files
      })
    else
      {:running, id} ->
        conn
        |> put_status(:accepted)
        |> json(%{
          emptying: true,
          dataset: name,
          dataset_id: id,
          progress: progress_json(Runs.progress(conn.assigns.current_project.id, name)),
          remaining: remaining_json(conn.assigns.current_project, name)
        })

      # The earlier run's result belongs to a dataset the name no longer holds:
      # its refusal sample was read for that dataset, so nothing of it is shown
      # or logged. The next POST empties the new dataset.
      {:error, {:recreated, _earlier}} ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "dataset_recreated",
          "an earlier empty of #{inspect(name)} finished, and the name now holds a new dataset",
          %{dataset: name},
          "Nothing was deleted now. A poll sends ?dataset_id=<the 202's dataset_id>; send the POST again to empty the new dataset."
        )

      :unconfirmed ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "production_confirmation_required",
          "emptying production deletes every document and media file in it",
          %{dataset: name},
          "Send ?confirm-production=#{name} (bp dataset empty #{name} --confirm-production #{name})."
        )

      {:error, {:running, other}} ->
        conn
        |> put_resp_header("retry-after", "30")
        |> ErrorResponse.emit_custom(
          503,
          "storage_unavailable",
          "a dataset #{other} of #{inspect(name)} is running",
          %{reason: "dataset_#{other}_running"},
          "Nothing was deleted. Send the POST again after Retry-After."
        )

      {:error, :busy} ->
        conn
        |> put_resp_header("retry-after", "30")
        |> ErrorResponse.emit_custom(
          503,
          "storage_unavailable",
          "#{Runs.max_runs()} dataset deletes or empties are already running on this node",
          %{reason: "dataset_empty_busy"},
          "Transient: nothing was deleted. Send the POST again after Retry-After."
        )

      falsy when falsy in [nil, false] ->
        not_found(conn, name)

      {:error, :not_found} ->
        not_found(conn, name)

      {:error, {:media_referenced, files}} ->
        ErrorResponse.emit_custom(
          conn,
          409,
          "dataset_media_referenced",
          "documents outside this dataset embed #{length(files)} of its media files",
          %{media: visible_media(conn, files)},
          "Remove those references, then empty the dataset again."
        )

      {:error, {:empty_stuck, kind}} ->
        ErrorResponse.emit_custom(
          conn,
          503,
          "storage_unavailable",
          "the empty stopped: #{kind} rows remain that their delete door does not find",
          %{
            reason: "dataset_empty_stuck",
            remaining: remaining_json(conn.assigns.current_project, name)
          },
          "What was deleted stays deleted. Report the request_id."
        )

      {:error, {:delete_failed, reason}} ->
        ErrorResponse.emit_custom(
          conn,
          503,
          "storage_unavailable",
          "the dataset empty stopped (#{reason}); what it deleted stays deleted",
          %{
            reason: "dataset_empty_#{reason}",
            remaining: remaining_json(conn.assigns.current_project, name)
          },
          "Send the POST again to continue."
        )

      {:error, _} = err ->
        err
    end
  end

  defp confirmed(_conn, name) when name != "production", do: :ok

  defp confirmed(conn, name),
    do: if(conn.params["confirm-production"] == name, do: :ok, else: :unconfirmed)

  defp progress_json(nil), do: nil

  defp progress_json(counts),
    do: %{phase: counts.phase, media_files: counts.media_files, documents: counts.documents}

  defp remaining_json(project, name) do
    case Tenancy.get_dataset(project, name) do
      nil -> %{documents: 0, media_files: 0}
      dataset -> DatasetDelete.remaining(dataset)
    end
  end

  defp not_found(conn, name) do
    ErrorResponse.emit_custom(
      conn,
      404,
      "not_found",
      "no dataset #{inspect(name)} in this project",
      %{},
      "`bp workspace dataset-ls` lists the datasets in this project."
    )
  end

  defp receipt_json(receipt) do
    %{
      deleted: true,
      dataset: %{id: receipt.dataset.id, slug: receipt.dataset.slug, name: receipt.dataset.name},
      documents: receipt.documents,
      media_files: receipt.media_files,
      swept: receipt.swept,
      detached: receipt.detached,
      tokens_revoked: receipt.tokens_revoked
    }
  end

  defp run_opts(conn, project, name, polled) do
    [
      dataset_id: polled,
      actor: conn.assigns[:api_token],
      on_deleted: fn receipt ->
        if Map.has_key?(receipt.swept, "shares"), do: Barkpark.Sharing.refresh()
        Barkpark.Search.SurfaceConfigs.forget(project.workspace_id, name)
      end
    ]
  end

  defp failed_hint(:database),
    do: "Nothing was deleted. If the DELETE keeps failing, report the request_id."

  defp failed_hint(_reason), do: "Transient: nothing was deleted. Send the DELETE again."

  defp wait_ms, do: Application.get_env(:barkpark, :dataset_delete_wait_ms, 5_000)

  # The refusal's sample names only documents this caller can read: the run's
  # result is computed off the request and answers whoever polls, so the read
  # scope is applied here, at render, never in the domain. The count stays the
  # gate's.
  defp visible_media(conn, files) do
    opts = BarkparkWeb.ScopeHelpers.scope_opts_with_binding(conn)

    Enum.map(files, fn file ->
      %{sample: sample} = WhereUsed.visible_census(file, opts)
      %{file | sample: WhereUsed.public_sample(sample)}
    end)
  end
end
