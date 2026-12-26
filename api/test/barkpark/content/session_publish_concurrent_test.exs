defmodule Barkpark.Content.SessionPublishConcurrentTest do
  @moduledoc """
  A session publish beside the other writers of the same session, on real
  connections: logging, a checkpoint, an op, an unpublish. All of them take the
  lock in one order (`Content.SessionPublish.lock!/2`).
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.Sessions

  setup %{dataset: dataset} do
    {ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    session = Enum.find(Barkpark.Plugins.Bulldocs.register_schemas([]), &(&1.name == "session"))

    attrs =
      session
      |> Map.from_struct()
      |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
      |> Map.new(fn {k, v} -> {to_string(k), v} end)

    {:ok, _} = Content.upsert_schema(attrs, dataset, scope)

    ctx = %{dataset: dataset, scope: scope}
    slug = "session-publish-race-#{System.unique_integer([:positive])}"
    ctx = Map.put(ctx, :slug, slug)
    {:ok, _} = checkpoint(ctx, "a", %{"status" => "open"})
    {:ok, _} = append(ctx, "b")
    {:ok, ctx}
  end

  defp para(id),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => id}]}

  defp checkpoint(ctx, block_id, attrs \\ %{}) do
    Content.upsert_blocks_doc(
      "session",
      Map.merge(attrs, %{
        "slug" => ctx.slug,
        "title" => "S",
        "dataset" => ctx.dataset,
        "workspace_id" => ctx.scope[:workspace_id],
        "project_id" => ctx.scope[:project_id],
        "blocks" => [para(block_id)]
      })
    )
  end

  defp append(ctx, id) do
    op = %{"op" => "append-block", "block" => para(id)}
    opts = [continue_draft: true] ++ ctx.scope
    Content.apply_document_block_op(ctx.slug, "session", op, ctx.dataset, opts)
  end

  defp log(ctx, note),
    do: Sessions.append_event(ctx.slug, "note", %{"note" => note}, ctx.dataset, ctx.scope)

  defp publish(ctx), do: Content.publish_document(ctx.slug, "session", ctx.dataset, ctx.scope)

  defp row(ctx, id) do
    case Content.get_document(id, "session", ctx.dataset, ctx.scope) do
      {:ok, doc} -> doc
      {:error, :not_found} -> nil
    end
  end

  defp published(ctx), do: row(ctx, ctx.slug)
  defp draft(ctx), do: row(ctx, "drafts." <> ctx.slug)
  defp ids(doc), do: Enum.map(doc.content["blocks"], & &1["id"])
  defp notes(nil), do: []
  defp notes(doc), do: Enum.map(doc.content["events"] || [], & &1["note"])

  # Runs `fun` in a transaction that stays open until `commit/1`.
  defp hold(fun) do
    parent = self()

    task =
      Task.async(fn ->
        Repo.transaction(fn ->
          {:ok, _} = fun.()
          send(parent, :held)
          wait(:commit)
        end)
      end)

    assert_receive :held, 5_000
    task
  end

  defp wait(message) do
    receive do
      ^message -> :ok
    after
      30_000 -> raise "nobody sent #{message}"
    end
  end

  defp commit(task) do
    send(task.pid, :commit)
    assert {:ok, :ok} = Task.await(task, 15_000)
  end

  test "a publish and logging", ctx do
    logger = hold(fn -> log(ctx, "mid") end)
    publisher = Task.async(fn -> publish(ctx) end)
    assert Task.yield(publisher, 1_000) == nil
    commit(logger)

    assert {:ok, _} = Task.await(publisher, 15_000)
    assert ids(published(ctx)) == ~w(a b)
    assert notes(published(ctx)) == ["mid"]
  end

  test "a publish and a checkpoint", ctx do
    draft = draft(ctx)
    content = Map.put(draft.content, "machine", "from the draft")
    attrs = %{"doc_id" => draft.doc_id, "title" => draft.title, "content" => content}
    {:ok, _} = Content.upsert_document("session", attrs, ctx.dataset, ctx.scope)

    publisher = hold(fn -> publish(ctx) end)
    checkpoint = Task.async(fn -> checkpoint(ctx, "checkpoint") end)
    assert Task.yield(checkpoint, 1_000) == nil
    commit(publisher)

    assert {:ok, _} = Task.await(checkpoint, 15_000)
    assert ids(published(ctx)) == ["checkpoint"]
    assert published(ctx).content["machine"] == "from the draft"
    refute draft(ctx)
  end

  # `:race` marks the tests whose order is left to chance.
  for round <- 1..3 do
    @tag :race
    test "logging, a checkpoint and a publish at once (#{round})", ctx do
      runs =
        run_concurrently(5, fn
          0 -> publish(ctx)
          1 -> checkpoint(ctx, "checkpoint")
          n -> log(ctx, "l#{n}")
        end)

      assert_genuinely_concurrent!(runs)
      [publish, checkpoint | logs] = Enum.map(runs, & &1.result)
      assert {:ok, _} = checkpoint
      assert Enum.all?(logs, &match?({:ok, _}, &1)), inspect(logs)

      assert ids(published(ctx)) == ["checkpoint"]
      assert Enum.sort(notes(published(ctx))) == ~w(l2 l3 l4)

      # The checkpoint came first or last. A refused publish keeps the draft.
      case publish do
        {:ok, _} -> refute draft(ctx)
        {:error, {:session_conflict, _}} -> assert ids(draft(ctx)) == ~w(a b)
      end
    end
  end

  @tag :race
  test "an unpublish and logging at once", ctx do
    {:ok, _} = log(ctx, "before")

    runs =
      run_concurrently(4, fn
        0 -> Content.unpublish_document(ctx.slug, "session", ctx.dataset, ctx.scope)
        n -> log(ctx, "l#{n}")
      end)

    assert_genuinely_concurrent!(runs)
    [unpublish | logs] = Enum.map(runs, & &1.result)

    # An event logged while the unpublish runs makes it a stale write.
    kept =
      case unpublish do
        {:ok, _} -> draft(ctx)
        {:error, {:rev_mismatch, _}} -> published(ctx)
      end

    accepted = for {{:ok, _}, n} <- Enum.with_index(logs, 1), do: "l#{n}"
    assert Enum.sort(notes(kept)) == Enum.sort(["before" | accepted])

    refused = Enum.reject(logs, &match?({:ok, _}, &1))
    assert Enum.all?(refused, &(&1 == {:error, :not_found})), inspect(refused)
  end

  # The batch has written the draft when the op starts. It took the session's lock
  # before that, so the op waits for the batch.
  test "a batch that changes the draft and publishes it, while an op runs", ctx do
    parent = self()
    handler = "session-publish-race-#{ctx.slug}"
    event = [:barkpark, :mutate, :deadlock_retry]
    tell = fn _event, _measures, _meta, _config -> send(parent, :deadlock) end
    :ok = :telemetry.attach(handler, event, tell, nil)
    on_exit(fn -> :telemetry.detach(handler) end)

    ops = [
      %{"patch" => %{"id" => ctx.slug, "type" => "session", "set" => %{"machine" => "m1"}}},
      %{"publish" => %{"id" => ctx.slug, "type" => "session"}}
    ]

    batch =
      Task.async(fn ->
        Process.put(:barkpark_mutations_between_barrier, fn ->
          send(parent, :patched)
          wait(:go_on)
        end)

        Content.apply_mutations(ops, ctx.dataset, ctx.scope)
      end)

    assert_receive :patched, 5_000
    op = Task.async(fn -> append(ctx, "c") end)
    assert Task.yield(op, 1_000) == nil
    send(batch.pid, :go_on)

    assert {:ok, _} = Task.await(batch, 15_000)
    assert {:ok, _} = Task.await(op, 15_000)
    refute_received :deadlock

    assert ids(published(ctx)) == ~w(a b)
    assert published(ctx).content["machine"] == "m1"
    assert ids(draft(ctx)) == ~w(a b c)
  end
end
