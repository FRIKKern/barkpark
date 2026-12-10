defmodule Barkpark.Content.CreateDestinationLockTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, TenancyFixtures}

  @dataset "production"

  for type <- ["tag", "paper_master"] do
    test "creating a #{type} draft holds the published destination lock at insert" do
      type = unquote(type)
      workspace = TenancyFixtures.create_workspace!()
      project = TenancyFixtures.create_project!(workspace)
      id = "destination-lock-#{type}"
      draft_id = Content.draft_id(id)
      key = Jason.encode!(["document-destination", workspace.id, @dataset, id])
      handler_id = {__MODULE__, make_ref()}

      :ok =
        :telemetry.attach(
          handler_id,
          [:barkpark, :repo, :query],
          &__MODULE__.check_destination_lock/4,
          {self(), key}
        )

      try do
        assert {:ok, %{doc_id: ^draft_id}} =
                 Content.create_document(type, %{"doc_id" => id, "title" => "Draft"}, @dataset,
                   workspace_id: workspace.id,
                   project_id: project.id
                 )

        assert_received {:destination_lock_held, true}
      after
        :telemetry.detach(handler_id)
      end
    end
  end

  @doc false
  def check_destination_lock(
        _event,
        _measurements,
        %{source: "documents", result: {:ok, %Postgrex.Result{command: :insert}}},
        {pid, key}
      )
      when pid == self() do
    # The writer's fault seam runs before the insert transaction. This event
    # runs on the writer before that transaction releases the advisory lock.
    %{rows: [[held?]]} =
      Repo.query!(
        """
        WITH destination AS (SELECT hashtextextended($1, 0) AS key)
        SELECT EXISTS (
          SELECT 1 FROM pg_locks, destination
          WHERE pid = pg_backend_pid() AND locktype = 'advisory' AND granted
            AND mode = 'ExclusiveLock' AND objsubid = 1
            AND classid::bigint = ((key >> 32) & 4294967295)
            AND objid::bigint = (key & 4294967295)
        )
        """,
        [key]
      )

    send(pid, {:destination_lock_held, held?})
  end

  def check_destination_lock(_event, _measurements, _metadata, _config), do: :ok
end
