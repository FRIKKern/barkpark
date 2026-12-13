defmodule Barkpark.Tenancy.ScopeTeardownLock do
  @moduledoc """
  Keeps a writer whose rows have effects outside the database out of a
  workspace or dataset teardown (#36389 item 3).

  Teardown walks the scope's documents, runs the `:before_delete_scope` hooks
  (where Barkifact queues purges for the blobs its revisions name), and only
  then lets the scope row's delete cascade. A Barkifact publish that committed
  inside that window was removed by the cascade with no hook, so its blobs
  stayed behind with no row and no purge job naming them.

  Teardown takes this lock EXCLUSIVE, inside its transaction, before its
  document walk. Barkifact writers take it SHARED as the first statement of
  their write transaction, for the workspace and then the dataset. So a
  writer already in flight commits before the walk starts and the walk sees
  its rows, and a later writer waits until the teardown has committed, then
  fails on the missing scope and discards its own blobs.

  Why an advisory lock and not `FOR UPDATE` on the scope row: an insert puts
  its tuple in place before its foreign-key check waits on that row, and the
  cascade then waits on the tuple. That deadlocks. A writer waiting here
  holds nothing, and writers that never take the lock are not slowed.
  """

  alias Barkpark.Repo

  @doc "Teardown side: exclusive, until the caller's transaction ends."
  @spec exclusive!({:workspace | :dataset, Ecto.UUID.t()}) :: :ok
  def exclusive!(scope) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key(scope)])
    :ok
  end

  @doc """
  Writer side: shared on the workspace, then on the dataset, until the
  caller's transaction ends. Call it before the transaction writes anything.
  """
  @spec shared!(Ecto.UUID.t(), Ecto.UUID.t()) :: :ok
  def shared!(workspace_id, dataset_id) do
    for scope <- [{:workspace, workspace_id}, {:dataset, dataset_id}] do
      Repo.query!("SELECT pg_advisory_xact_lock_shared(hashtextextended($1, 0))", [key(scope)])
    end

    :ok
  end

  defp key({kind, id}) when kind in [:workspace, :dataset] and is_binary(id),
    do: "scope-teardown:#{kind}:#{id}"
end
