defmodule Barkpark.Sync.PushConflict do
  @moduledoc """
  Durable per-event PUSH conflict quarantine. One row per
  `{source, dataset, event_id}`. When the remote REJECTS a push (stale-base CAS
  `rev_mismatch`, a publication it wants reviewed (`publish_approval_required`),
  a fenced/stale task claim, or a resource conflict) we must
  NEVER silently overwrite the remote (invariant #5). Instead the local loser is
  PRESERVED here — its full envelope copied into `local_document` on INSERT only
  — and the push cursor is advanced only AFTER this durable write
  (write-then-advance, mirroring `Barkpark.Sync.DeadLetter`). The conflict is
  thus an inspectable quarantine, never a silent skip.

  ## The exit (task-b2b871424bd184eb)

  `status` is `"open"` on insert and leaves quarantine ONLY through
  `resolve/3`, an operator act: `"open"` → `"resolved"`, once the operator has
  reconciled the preserved loser against the remote (re-pushed it, or let the
  remote win). The row and its `local_document` are kept for audit — resolving
  never deletes. Today the call is the operator's from a remote console
  (`bin/barkpark rpc 'Barkpark.Sync.PushConflict.resolve("api", "production", 42)'`);
  the Studio Conflicts pane over `list_open/2` + `resolve/3` remains unbuilt.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Barkpark.Repo

  @primary_key false
  schema "sync_push_conflicts" do
    # Stamped per-workspace attribution column (charter D55) — E1 export + FK
    # cascade delete. NOT a key component; the `{source, dataset, event_id}` PK
    # and conflict target are unchanged (D57). Nullable (workspace-agnostic NULL).
    field :workspace_id, :binary_id
    field :source, :string, primary_key: true
    field :dataset, :string, primary_key: true
    field :event_id, :integer, primary_key: true
    field :doc_id, :string
    field :type, :string
    field :kind, :string
    field :local_document, :map
    field :expected_remote_rev, :string
    field :actual_remote_rev, :string
    field :status, :string, default: "open"
    field :last_error, :string

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Record a push conflict for `{source, dataset, event_id}`. `attrs` carries
  `:doc_id`, `:type`, `:kind`, `:local_document` (THE preserved loser),
  `:expected_remote_rev`, `:actual_remote_rev`, `:last_error`. The preserved
  envelope/loser is written on INSERT only; a conflict (re-record of the same
  event_id) updates `last_error`/`updated_at` ONLY — it never overwrites the
  loser.
  """
  @spec record(binary() | nil, String.t(), String.t(), non_neg_integer(), map()) :: :ok
  def record(workspace_id, source, dataset, event_id, attrs)
      when is_binary(source) and is_binary(dataset) and is_integer(event_id) do
    now = DateTime.utc_now()

    Repo.insert_all(
      __MODULE__,
      [
        %{
          workspace_id: workspace_id,
          source: source,
          dataset: dataset,
          event_id: event_id,
          doc_id: attrs[:doc_id],
          type: attrs[:type],
          kind: attrs[:kind],
          local_document: attrs[:local_document],
          expected_remote_rev: attrs[:expected_remote_rev],
          actual_remote_rev: attrs[:actual_remote_rev],
          status: "open",
          last_error: attrs[:last_error],
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: [set: [last_error: attrs[:last_error], updated_at: now]],
      conflict_target: [:source, :dataset, :event_id]
    )

    :ok
  end

  @doc """
  Take one open conflict OUT of quarantine: `"open"` → `"resolved"`. Returns
  `:ok`, or `{:error, :not_found}` when no open row matches. The preserved
  loser is kept.
  """
  @spec resolve(String.t(), String.t(), non_neg_integer()) :: :ok | {:error, :not_found}
  def resolve(source, dataset, event_id) do
    from(c in __MODULE__,
      where:
        c.source == ^source and c.dataset == ^dataset and c.event_id == ^event_id and
          c.status == "open"
    )
    |> Repo.update_all(set: [status: "resolved", updated_at: DateTime.utc_now()])
    |> case do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  @doc "Queryable surface (the unbuilt Studio pane reads this): all open conflicts for `{source, dataset}`."
  @spec list_open(String.t(), String.t()) :: [%__MODULE__{}]
  def list_open(source, dataset) do
    from(c in __MODULE__,
      where: c.source == ^source and c.dataset == ^dataset and c.status == "open",
      order_by: [asc: c.event_id]
    )
    |> Repo.all()
  end
end
