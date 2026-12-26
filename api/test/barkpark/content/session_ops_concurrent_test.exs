defmodule Barkpark.Content.SessionOpsConcurrentTest do
  @moduledoc """
  Session ops sent at the same time, on real connections. The base row is chosen
  inside the per-document ops lock, so each op builds on the one before it, also
  when no draft exists yet and all of them start from the published session.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.Sessions

  @writers 4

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
    {:ok, scope: scope}
  end

  defp para(id),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => id}]}

  defp seed!(dataset, scope) do
    slug = "session-concurrent-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_blocks_doc("session", %{
        "slug" => slug,
        "title" => "S",
        "status" => "open",
        "dataset" => dataset,
        "workspace_id" => scope[:workspace_id],
        "project_id" => scope[:project_id],
        "blocks" => [para("a")]
      })

    slug
  end

  defp append(slug, id, dataset, scope) do
    Content.apply_document_block_op(
      slug,
      "session",
      %{"op" => "append-block", "block" => para(id)},
      dataset,
      [continue_draft: true] ++ scope
    )
  end

  defp notes(id, dataset, scope) do
    {:ok, doc} = Content.get_document(id, "session", dataset, scope)
    Enum.map(doc.content["events"] || [], & &1["note"])
  end

  test "every op sent at once is in the draft", %{dataset: dataset, scope: scope} do
    slug = seed!(dataset, scope)

    assert {:error, :not_found} =
             Content.get_document("drafts." <> slug, "session", dataset, scope)

    runs = run_concurrently(@writers, &append(slug, "w#{&1}", dataset, scope))

    assert_genuinely_concurrent!(runs)
    assert Enum.all?(runs, &match?({:ok, _}, &1.result))

    {:ok, draft} = Content.get_document("drafts." <> slug, "session", dataset, scope)
    ["a" | added] = Enum.map(draft.content["blocks"], & &1["id"])
    assert Enum.sort(added) == Enum.map(0..(@writers - 1), &"w#{&1}")
  end

  # The logger holds its lock with an uncommitted event. The op must wait for
  # it, and then find the event.
  for target <- [:published, :draft] do
    @tag target: target
    test "an op and logging (#{target})", ctx do
      %{dataset: dataset, scope: scope, target: target} = ctx
      slug = seed!(dataset, scope)
      assert {:ok, _} = append(slug, "b", dataset, scope)
      logged = if target == :draft, do: "drafts." <> slug, else: slug
      parent = self()

      logger =
        Task.async(fn ->
          Repo.transaction(fn ->
            {:ok, _} = Sessions.append_event(logged, "note", %{"note" => "mid"}, dataset, scope)
            send(parent, :logged)

            receive do
              :commit -> :ok
            after
              30_000 -> Repo.rollback(:timeout)
            end
          end)
        end)

      assert_receive :logged, 5_000
      op = Task.async(fn -> append(slug, "c", dataset, scope) end)
      assert Task.yield(op, 1_000) == nil
      send(logger.pid, :commit)

      assert {:ok, :ok} = Task.await(logger, 15_000)
      assert {:ok, _} = Task.await(op, 15_000)
      assert notes("drafts." <> slug, dataset, scope) == ["mid"]
    end
  end

  test "ops and events sent at once are all there after the next op", ctx do
    %{dataset: dataset, scope: scope} = ctx
    slug = seed!(dataset, scope)
    assert {:ok, _} = append(slug, "b", dataset, scope)

    log = fn id, note ->
      Sessions.append_event(id, "note", %{"note" => note}, dataset, scope)
    end

    runs =
      run_concurrently(6, fn
        0 -> append(slug, "c", dataset, scope)
        1 -> log.(slug, "p1")
        2 -> log.("drafts." <> slug, "d1")
        3 -> append(slug, "d", dataset, scope)
        4 -> log.(slug, "p2")
        5 -> log.("drafts." <> slug, "d2")
      end)

    assert_genuinely_concurrent!(runs)
    assert Enum.all?(runs, &match?({:ok, _}, &1.result))
    assert {:ok, _} = append(slug, "e", dataset, scope)

    assert Enum.sort(notes("drafts." <> slug, dataset, scope)) == ~w(d1 d2 p1 p2)
    assert Enum.sort(notes(slug, dataset, scope)) == ~w(p1 p2)
    {:ok, draft} = Content.get_document("drafts." <> slug, "session", dataset, scope)
    assert draft.content["blocks"] |> Enum.map(& &1["id"]) |> Enum.sort() == ~w(a b c d e)
  end
end
