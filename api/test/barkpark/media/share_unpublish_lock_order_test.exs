defmodule Barkpark.Media.Storage.ShareUnpublishLockOrderTest do
  @moduledoc """
  Unpublish and a share change on one published folder (#36425, item 1).

  A share change takes the folder's identity lock before any row. Unpublish
  took none: it locked the draft row, then the published row. Its order
  matched the share change only because the share change's writer reads the
  draft `FOR UPDATE` before it locks the published row (#36423). A share
  change that locks the published row first deadlocked with it (40P01).
  Unpublish now takes the same identity lock first, so the two wait on it
  and never on each other's rows.

  The test pauses unpublish once it holds the draft row
  (`:unpublish_after_draft_lock`), starts the share change on a second
  connection, and waits until Postgres reports the share change blocked by
  the unpublish. Only then does the unpublish go on.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Media.Storage.Share

  @type_name "mediaCollection"
  @id "share-unpublish-race"

  setup do
    previous = Application.get_env(:barkpark, :writer_fault)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:barkpark, :writer_fault, previous),
        else: Application.delete_env(:barkpark, :writer_fault)
    end)

    :ok
  end

  test "a share change waits for the unpublish on the folder lock and neither deadlocks", %{
    dataset: dataset
  } do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]
    folder = %{"doc_id" => @id, "title" => "Folder", "content" => %{"kind" => "folder"}}

    assert {:ok, _} = Content.create_document(@type_name, folder, dataset, scope)
    assert {:ok, %{doc_id: @id}} = Content.publish_document(@id, @type_name, dataset, scope)
    assert {:ok, %{token: old_token}} = Share.create(@id, dataset, scope)

    # A draft twin exists, so unpublish locks a stored draft row.
    edit = %{folder | "content" => %{"kind" => "folder", "description" => "Author edit"}}
    assert {:ok, %{doc_id: draft_id}} = Content.upsert_document(@type_name, edit, dataset, scope)

    parent = self()

    Application.put_env(
      :barkpark,
      :writer_fault,
      {:unpublish_after_draft_lock,
       fn ->
         %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
         send(parent, {:unpublish_holds_draft, self(), backend})

         receive do
           :resume -> :ok
         after
           10_000 -> :ok
         end
       end}
    )

    race =
      Task.async(fn ->
        run_concurrently(2, fn
          0 ->
            outcome(fn -> Content.unpublish_document(@id, @type_name, dataset, scope) end)

          1 ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:sharer, self(), backend})
            assert_receive :share, 10_000
            outcome(fn -> Share.create(@id, dataset, scope) end)
        end)
      end)

    assert_receive {:unpublish_holds_draft, unpublisher, unpublish_backend}, 10_000
    assert_receive {:sharer, sharer, share_backend}, 10_000
    send(sharer, :share)

    waits_on = blocked_on(share_backend, unpublish_backend)

    assert waits_on != nil,
           "expected PostgreSQL to report the share change blocked by the unpublish"

    send(unpublisher, :resume)

    runs = Task.await(race, 30_000)
    assert_genuinely_concurrent!(runs)
    [%{result: unpublished}, %{result: shared}] = runs

    refute deadlock?(unpublished), "unpublish deadlocked: #{inspect(unpublished)}"
    refute deadlock?(shared), "share change deadlocked: #{inspect(shared)}"

    # The share change queued on the folder lock, before it held any row.
    assert waits_on == "advisory"

    assert {:ok, %{doc_id: ^draft_id}} = unpublished
    # The folder it read is gone once it gets the lock: a clean refusal.
    assert {:error, :not_found} = shared

    assert {:error, :not_found} = Content.get_document(@id, @type_name, dataset, scope)

    assert {:ok, %{content: %{"description" => "Author edit"} = content}} =
             Content.get_document(draft_id, @type_name, dataset, scope)

    assert %{"token" => ^old_token} = content["shareLink"]
  end

  defp outcome(fun) do
    fun.()
  rescue
    e -> {:raised, e}
  end

  defp deadlock?({:raised, %Postgrex.Error{postgres: %{code: :deadlock_detected}}}), do: true
  defp deadlock?({:error, %Postgrex.Error{postgres: %{code: :deadlock_detected}}}), do: true
  defp deadlock?(_), do: false

  # The lock type the share change waits for, once Postgres reports the
  # unpublish blocking it.
  defp blocked_on(backend, blocker) do
    Enum.find_value(1..250, fn _ ->
      case Repo.query!(
             """
             SELECT l.locktype FROM pg_locks l
             WHERE l.pid = $1 AND NOT l.granted
               AND $2 = ANY(pg_blocking_pids($1))
             LIMIT 1
             """,
             [backend, blocker]
           ).rows do
        [[locktype]] ->
          locktype

        [] ->
          Process.sleep(20)
          nil
      end
    end)
  end
end
