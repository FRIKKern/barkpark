defmodule Barkpark.Content.ReferenceIntegrityRaceTest do
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.{Content, TenancyFixtures}

  @kind "race_post"

  setup %{dataset: dataset} do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(%{"name" => @kind, "title" => "Post", "fields" => []}, dataset, scope)

    {:ok, _} =
      Content.create_document(@kind, %{"_id" => "target", "title" => "Target"}, dataset, scope)

    {:ok, _} = Content.publish_document("target", @kind, dataset, scope)

    {:ok, _} =
      Content.create_document(@kind, %{"_id" => "other", "title" => "Other"}, dataset, scope)

    {:ok, _} = Content.publish_document("other", @kind, dataset, scope)

    # The committed draft must not already block removal.
    waiting = %{"_ref" => "target", "_weak" => true, "_strengthenOnPublish" => %{"type" => @kind}}

    {:ok, _} =
      Content.create_document(
        @kind,
        %{"_id" => "source", "title" => "Source", "link" => waiting},
        dataset,
        scope
      )

    {:ok, scope: scope}
  end

  for operation <- [:delete, :unpublish, :batch_delete] do
    test "#{operation} sees a strong reference committed while removal waits", %{
      dataset: dataset,
      scope: scope
    } do
      result =
        race(
          fn ->
            {:ok, source} = Content.publish_document("source", @kind, dataset, scope)
            assert source.content["link"] == %{"_ref" => "target"}
          end,
          fn -> remove(unquote(operation), dataset, scope) end
        )

      assert {:ok, source} = Content.get_document("source", @kind, dataset, scope)
      assert source.content["link"] == %{"_ref" => "target"}
      assert {:error, {:document_referenced, "target", [%{id: "source"}]}} = result
      assert {:ok, _} = Content.get_document("target", @kind, dataset, scope)
    end
  end

  test "publish cannot strengthen a reference after unpublish wins", %{
    dataset: dataset,
    scope: scope
  } do
    result =
      race(
        fn -> assert {:ok, _} = remove(:unpublish, dataset, scope) end,
        fn -> Content.publish_document("source", @kind, dataset, scope) end
      )

    assert {:error, :not_found} = result
    assert {:error, :not_found} = Content.get_document("source", @kind, dataset, scope)
    assert {:ok, draft} = Content.get_document("drafts.source", @kind, dataset, scope)
    assert draft.content["link"]["_weak"]
  end

  defp race(first, second) do
    parent = self()

    {:ok, task} =
      Content.Broadcast.with_deferred_queue(fn ->
        Repo.transaction(fn ->
          first.()

          task =
            Task.async(fn ->
              Repo.checkout(fn ->
                send(parent, {:backend, backend()})
                result = second.()
                send(parent, :finished)
                result
              end)
            end)

          assert_receive {:backend, pid}, 5000
          refute pid == backend()
          # Commit only when the second connection is blocked by this one
          # or (on the old code) has already succeeded.
          await_peer(pid, System.monotonic_time(:millisecond) + 5000)
          task
        end)
      end)

    Task.await(task)
  end

  defp remove(:batch_delete, dataset, scope) do
    mutations = for id <- ["target", "other"], do: %{"delete" => %{"id" => id, "type" => @kind}}
    Content.apply_mutations(mutations, dataset, scope)
  end

  defp remove(:delete, dataset, scope) do
    Content.apply_mutations([%{"delete" => %{"id" => "target", "type" => @kind}}], dataset, scope)
  end

  defp remove(:unpublish, dataset, scope),
    do: Content.unpublish_document("target", @kind, dataset, scope)

  defp backend, do: Repo.query!("SELECT pg_backend_pid()").rows |> hd() |> hd()

  defp await_peer(pid, deadline) do
    receive do
      :finished -> :ok
    after
      10 ->
        assert System.monotonic_time(:millisecond) < deadline

        unless Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows == [
                 [true]
               ] do
          await_peer(pid, deadline)
        end
    end
  end
end
