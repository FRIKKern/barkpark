defmodule Barkpark.Content.GraphMaterializedVisibilityTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.{CallerContext, Document, Edge, Graph}
  alias Barkpark.EdgeProjector.{Backfill, Projector}
  alias Barkpark.Plugins.{Bulldocs, Registry, Tasks}
  alias Barkpark.Tasks.Edge, as: TaskEdge

  @dataset "materialized-visibility"
  @type_name "graph_note"

  setup do
    {workspace, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]
    opts = [dataset: @dataset, workspace_id: workspace.id, depth: 1, direction: :out]

    fields = [
      %{"name" => "public_links", "type" => "array"},
      %{"name" => "private_link", "type" => "object", "private" => true}
    ]

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => @type_name, "title" => "Graph note", "fields" => fields},
               @dataset,
               workspace_id: workspace.id
             )

    on_exit(&Registry.reset/0)
    :ok = Registry.register(Bulldocs, %{"plugin_name" => "bulldocs"})

    viewer = CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)

    %{
      workspace: workspace,
      scope: scope,
      opts: opts,
      viewer_opts: [caller_context: viewer] ++ opts
    }
  end

  test "hides a private link that workspace-wide backfill resolves across projects", c do
    other = TenancyFixtures.create_project!(c.workspace)
    target = insert!("across-project-target", Keyword.put(c.scope, :project_id, other.id))
    public = insert!("public-note", c.scope)

    source =
      insert!("backfilled-source", c.scope, %{
        "private_link" => %{"ref" => target.doc_id},
        "public_links" => [%{"ref" => public.doc_id}]
      })

    assert {:ok, %{rebuilt: 1, added: 2}} =
             Backfill.run(types: [@type_name], dataset: @dataset, dry_run: false)

    assert endpoints(source, c.opts) == MapSet.new([target.id, public.id])
    assert endpoints(source, c.viewer_opts) == MapSet.new([public.id])

    readable =
      insert!("backfilled-readable-source", c.scope, %{
        "private_link" => %{"ref" => target.id},
        "public_links" => [%{"ref" => target.doc_id}]
      })

    assert {:ok, %{rebuilt: 1}} =
             Backfill.run(types: [@type_name], dataset: @dataset, dry_run: false)

    assert endpoints(readable, c.viewer_opts) == MapSet.new([target.id])
  end

  test "hides an edge to a draft after a published twin starts winning slug resolution", c do
    raw_opts = Keyword.put(c.opts, :perspective, :raw)
    viewer_opts = Keyword.put(c.viewer_opts, :perspective, :raw)
    draft = insert!("drafts.archived-observatory", c.scope)

    source =
      insert!("unrefreshed-source", c.scope, %{
        "private_link" => %{"ref" => "archived-observatory"}
      })

    assert {:ok, %{added: 1}} = Projector.upsert_record(source, [dataset: @dataset] ++ c.scope)
    assert endpoints(source, viewer_opts) == MapSet.new()

    # Insert a published twin alongside the draft to model the stale edge.
    # The normal publish action consumes the draft and cascades its edges.
    twin = insert!("archived-observatory", c.scope)
    assert twin.id != draft.id

    assert endpoints(source, raw_opts) == MapSet.new([draft.id])
    assert endpoints(source, viewer_opts) == MapSet.new()
  end

  test "hides a stale plugin edge after its private reference is removed", c do
    target = insert!("removed-private-target", c.scope)

    source =
      insert!("stale-source", c.scope, %{"private_link" => %{"ref" => target.doc_id}})

    assert {:ok, %{added: 1}} = Projector.upsert_record(source, [dataset: @dataset] ++ c.scope)
    assert endpoints(source, c.viewer_opts) == MapSet.new()

    # Advance the stored document while leaving the debounced projection pending.
    Repo.update!(Ecto.Changeset.change(source, content: %{}))

    assert endpoints(source, c.opts) == MapSet.new([target.id])
    assert endpoints(source, c.viewer_opts) == MapSet.new()
  end

  test "keeps live task dependencies and drops their stale materialized rows", c do
    :ok = Registry.register(Tasks, %{"plugin_name" => "tasks"})

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "task", "title" => "Task", "fields" => []},
               @dataset,
               c.scope
             )

    source = insert!("dependent", c.scope, %{}, "task")

    for kind <- TaskEdge.kinds() do
      target = insert!("dependency-#{kind}", c.scope, %{}, "task")
      dependency = Repo.insert!(%TaskEdge{from_id: source.id, to_id: target.id, kind: kind})

      assert {:ok, %{added: 1}} =
               Projector.upsert_record(
                 Tasks.hydrate_edges(source),
                 [dataset: @dataset] ++ c.scope
               )

      assert endpoints(source, c.viewer_opts) == MapSet.new([target.id])
      Repo.delete!(dependency)

      assert endpoints(source, c.opts) == MapSet.new([target.id])
      assert endpoints(source, c.viewer_opts) == MapSet.new()
    end
  end

  test "depth-one drafts hydrate only adjacent stored endpoints and check exact task dependencies",
       c do
    :ok = Registry.register(Tasks, %{"plugin_name" => "tasks"})
    private_field = %{"name" => "papers", "type" => "array", "private" => true}

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "task", "title" => "Task", "fields" => [private_field]},
               @dataset,
               c.scope
             )

    private = insert!("private-citation", c.scope)
    public = insert!("public-citation", c.scope)
    task = insert!("dependency", c.scope, %{}, "task")
    stale = insert!("stale-dependency", c.scope, %{}, "task")

    source =
      insert!(
        "older-published-task",
        c.scope,
        %{"papers" => [private.doc_id], "wave_paper" => public.doc_id},
        "task"
      )

    dependency = Repo.insert!(%TaskEdge{from_id: source.id, to_id: task.id, kind: "blocks"})

    assert {:ok, %{added: 3}} =
             Projector.upsert_record(Tasks.hydrate_edges(source), [dataset: @dataset] ++ c.scope)

    for {target, kind} <- [{task, "discovered-from"}, {stale, "blocks"}] do
      Repo.insert!(%Edge{
        from_id: source.id,
        to_id: target.id,
        kind: kind,
        plugin_source: "tasks"
      })
    end

    for i <- 1..30 do
      unrelated_source = insert!("unrelated-source-#{i}", c.scope)
      unrelated_target = insert!("unrelated-target-#{i}", c.scope)

      Repo.insert!(%Edge{
        from_id: unrelated_source.id,
        to_id: unrelated_target.id,
        kind: "references"
      })
    end

    age_documents!()

    draft_opts = [perspective: :drafts, root_pub_id: source.doc_id]

    assert endpoints(source, draft_opts ++ c.opts) ==
             MapSet.new([private.doc_id, public.doc_id, task.doc_id, stale.doc_id])

    {result, reads} =
      count_reads(fn -> Graph.traverse(source.id, draft_opts ++ c.viewer_opts) end)

    assert MapSet.new(result.edges, &{&1.from_id, &1.to_id, &1.kind}) ==
             MapSet.new([
               {source.doc_id, public.doc_id, "wave_paper"},
               {source.doc_id, task.doc_id, "blocks"}
             ])

    assert MapSet.new(result.nodes, & &1.id) ==
             MapSet.new([source.doc_id, public.doc_id, task.doc_id])

    refute result.truncated

    assert MapSet.new(reads.hydrated) ==
             MapSet.new(Enum.map([source, public, private, task, stale], & &1.doc_id))

    assert Enum.frequencies(reads.hydrated)[source.doc_id] == 1

    Repo.delete!(dependency)
    assert endpoints(source, draft_opts ++ c.viewer_opts) == MapSet.new([public.doc_id])

    # The visible outbound citation still suppresses a recovered phantom
    # when the walk only follows inbound edges.
    inbound_opts = c.viewer_opts |> Keyword.merge(draft_opts) |> Keyword.put(:direction, :in)

    assert %{edges: [], nodes: [%{id: id, phantom: false}]} =
             Graph.traverse(source.id, inbound_opts)

    assert id == source.doc_id
  end

  test "draft traversal reuses live and stored payloads and excludes hidden edges from fan-out",
       c do
    root =
      insert!("drafts.mixed-root", c.scope, %{
        "public_links" => [%{"ref" => "mixed-source"}]
      })

    leaf = insert!("mixed-leaf", c.scope)
    hidden = for i <- 1..201, do: insert!("hidden-#{i}", c.scope)

    source =
      insert!("mixed-source", c.scope, %{
        "public_links" => [%{"ref" => "mixed-root"}, %{"ref" => leaf.doc_id}],
        "private_link" => %{"ref" => hd(hidden).doc_id}
      })

    assert {:ok, %{added: 3}} =
             Projector.upsert_record(source, [dataset: @dataset] ++ c.scope)

    now = DateTime.utc_now()

    stale_edges =
      for target <- tl(hidden) do
        %{
          from_id: source.id,
          to_id: target.id,
          kind: "references",
          plugin_source: "bulldocs",
          inserted_at: now,
          updated_at: now
        }
      end

    assert {200, nil} = Repo.insert_all(Edge, stale_edges)
    age_documents!()

    opts =
      Keyword.merge(c.viewer_opts,
        perspective: :drafts,
        root_pub_id: "mixed-root",
        depth: 2,
        direction: :both
      )

    {result, reads} = count_reads(fn -> Graph.traverse(root.id, opts) end)

    assert MapSet.new(result.nodes, & &1.id) ==
             MapSet.new(["mixed-root", source.doc_id, leaf.doc_id])

    refute result.truncated

    assert Enum.frequencies(reads.hydrated) ==
             Map.new([root, source, leaf | hidden], &{&1.doc_id, 1})
  end

  test "draft fan-out counts each readable slug edge once across frontiers", c do
    :ok = Registry.register(Tasks, %{"plugin_name" => "tasks"})

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "task", "title" => "Task", "fields" => []},
               @dataset,
               c.scope
             )

    root = insert!("fan-out-root", c.scope, %{}, "task")
    ordinary = for i <- 1..199, do: insert!("fan-out-target-#{i}", c.scope, %{}, "task")
    published = insert!("fan-out-twin", c.scope, %{}, "task")
    draft = insert!("drafts.fan-out-twin", c.scope, %{}, "task")
    overflow = insert!("fan-out-overflow", c.scope, %{}, "task")
    age_documents!()

    for target <- ordinary ++ [published, draft], do: insert_task_dependency!(root, target)

    opts = Keyword.merge(c.viewer_opts, perspective: :drafts, root_pub_id: root.doc_id)
    edge_keys = fn result -> MapSet.new(result.edges, &{&1.from_id, &1.to_id, &1.kind}) end
    expected = MapSet.new(ordinary ++ [published], &{root.doc_id, &1.doc_id, "blocks"})

    result = Graph.traverse(root.id, opts)
    assert {result.truncated, result.truncation_reason} == {false, nil}
    assert length(result.edges) == 200
    assert edge_keys.(result) == expected

    # In a bidirectional walk the second frontier sees the root's edges again.
    leaf = hd(ordinary)
    insert_task_dependency!(leaf, overflow)
    result = Graph.traverse(root.id, Keyword.merge(opts, direction: :both, depth: 2))
    assert %{truncated: false, truncation_reason: nil} = result
    assert length(result.edges) == 201

    assert edge_keys.(result) ==
             MapSet.put(expected, {leaf.doc_id, overflow.doc_id, "blocks"})

    insert_task_dependency!(root, overflow)
    capped = Graph.traverse(root.id, opts)
    assert %{truncated: true, truncation_reason: :fan_out} = capped
    assert length(capped.edges) == 200
    assert MapSet.size(edge_keys.(capped)) == 200
  end

  test "draft fan-out caps recovered dangling edges and their phantoms", c do
    links = for i <- 1..200, do: %{"ref" => "missing-#{i}"}
    root = insert!("aged-dangling-root", c.scope, %{"public_links" => links ++ [hd(links)]})
    age_documents!()

    opts = Keyword.merge(c.viewer_opts, perspective: :drafts, root_pub_id: root.doc_id)
    complete = Graph.traverse(root.id, opts)
    assert %{truncated: false, truncation_reason: nil} = complete
    assert length(complete.edges) == 200

    Repo.update!(
      Ecto.Changeset.change(root, %{
        content: %{"public_links" => links ++ [%{"ref" => "missing-201"}]}
      })
    )

    age_documents!()
    capped = Graph.traverse(root.id, opts)
    assert %{truncated: true, truncation_reason: :fan_out} = capped
    assert length(capped.edges) == 200

    assert Enum.sort(Enum.map(capped.edges, & &1.to_id)) ==
             Enum.sort(for %{phantom: true, broken_id: id} <- capped.nodes, do: id)
  end

  test "draft recovery stops reading payloads once a frontier proves fan-out", c do
    root = insert!("aged-root", c.scope)
    links = for i <- 1..201, do: %{"ref" => "missing-#{i}"}
    first = insert!("aged-leaf-000", c.scope, %{"public_links" => links})
    tail = for i <- 101..170, do: insert!("aged-leaf-#{i}", c.scope)

    for leaf <- [first | tail] do
      Repo.insert!(%Edge{from_id: root.id, to_id: leaf.id, kind: "public_links"})
    end

    age_documents!()
    opts = Keyword.merge(c.opts, perspective: :drafts, root_pub_id: root.doc_id)
    {graph, reads} = count_reads(fn -> Graph.traverse(root.id, opts) end)

    assert List.last(tail).doc_id not in reads.hydrated
    assert first.doc_id in reads.hydrated
    assert %{truncated: true, truncation_reason: :fan_out} = graph
    assert Enum.count(graph.edges, &(&1.from_id == first.doc_id)) == 200
    assert Enum.count(graph.edges, &(&1.from_id == root.doc_id)) == length(tail) + 1
  end

  test "draft recovery uses the same frontier slots as stored edges", c do
    links = for i <- 1..200, do: %{"ref" => "missing-#{i}"}
    root = insert!("aged-mixed-root", c.scope, %{"public_links" => links})
    leaf = insert!("aged-mixed-leaf", c.scope)
    Repo.insert!(%Edge{from_id: root.id, to_id: leaf.id, kind: "public_links"})
    age_documents!()

    opts = Keyword.merge(c.opts, perspective: :drafts, root_pub_id: root.doc_id)
    graph = Graph.traverse(root.id, opts)

    assert %{truncated: true, truncation_reason: :fan_out} = graph
    assert length(graph.edges) == 200
    assert Enum.any?(graph.edges, &(&1.to_id == leaf.doc_id))
  end

  test "draft fan-out counts typed and untyped rich-text references as one rendered edge", c do
    linked_note = %{
      "name" => "linkedNote",
      "fields" => [%{"name" => "target", "type" => "reference", "refType" => @type_name}]
    }

    body_field = %{
      "name" => "body",
      "type" => "richText",
      "editor" => "blocks",
      "blocks" => %{"of" => [linked_note]}
    }

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => @type_name, "title" => "Graph note", "fields" => [body_field]},
               @dataset,
               workspace_id: c.workspace.id
             )

    target = insert!("rich-text-shared", c.scope)
    ordinary = for i <- 1..199, do: insert!("rich-text-target-#{i}", c.scope)
    overflow = insert!("rich-text-overflow", c.scope)

    annotation = fn doc ->
      %{
        "id" => doc.doc_id,
        "type" => "paragraph",
        "content" => [
          %{
            "type" => "text",
            "value" => doc.title,
            "marks" => [%{"_type" => "internalLink", "_ref" => doc.doc_id}]
          }
        ]
      }
    end

    body = [
      %{"id" => "typed", "type" => "linkedNote", "target" => target.doc_id}
      | Enum.map([target | ordinary], annotation)
    ]

    root_slug = "rich-text-fan-out-root"
    root = insert!("drafts." <> root_slug, c.scope, %{"body" => body})
    opts = Keyword.merge(c.viewer_opts, perspective: :drafts, root_pub_id: root_slug)

    expected =
      MapSet.new([target | ordinary], fn doc ->
        %{from_id: root_slug, to_id: doc.doc_id, kind: "body", weight: nil, plugin_source: nil}
      end)

    result = Graph.traverse(root.id, opts)
    assert %{truncated: false, truncation_reason: nil} = result
    assert length(result.edges) == 200
    assert MapSet.new(result.edges) == expected

    # The typed reference becomes dangling if the published document changes
    # type. The untyped reference still reaches it and both share one slot.
    Repo.update!(Ecto.Changeset.change(target, type: "other_graph_note"))
    mixed = Graph.traverse(root.id, opts)
    assert %{truncated: false, truncation_reason: nil} = mixed
    assert mixed.edges == result.edges

    slug = target.doc_id
    assert Enum.any?(mixed.nodes, &match?(%{id: ^slug, phantom: false}, &1))

    assert Enum.any?(
             mixed.nodes,
             &match?(
               %{broken_id: ^slug, via_field: "body", refType: @type_name, phantom: true},
               &1
             )
           )

    Repo.update!(
      Ecto.Changeset.change(root, content: %{"body" => body ++ [annotation.(overflow)]})
    )

    capped = Graph.traverse(root.id, opts)
    assert %{truncated: true, truncation_reason: :fan_out} = capped
    assert length(capped.edges) == 200
    assert MapSet.size(MapSet.new(capped.edges)) == 200
  end

  test "backlinks only count plugin edges supported by a visible reference", c do
    target = insert!("incoming-target", c.scope)

    private =
      insert!("private-incoming", c.scope, %{"private_link" => %{"ref" => target.doc_id}})

    public =
      insert!("public-incoming", c.scope, %{"public_links" => [%{"ref" => target.doc_id}]})

    for source <- [public, private] do
      assert {:ok, %{added: 1}} = Projector.upsert_record(source, [dataset: @dataset] ++ c.scope)
    end

    admin_opts = Keyword.put(c.opts, :caller_context, %CallerContext{is_admin: true})

    assert MapSet.new(Graph.backlinks(target.doc_id, admin_opts), & &1.from_id) ==
             MapSet.new([public.id, private.id])

    assert [%{from_id: id, plugin_source: "bulldocs"}] =
             Graph.backlinks(target.doc_id, c.viewer_opts)

    assert id == public.id
  end

  test "batches adjacency and target resolution across frontier leaves at the depth limit", c do
    frontier =
      for i <- 1..5 do
        target = insert!("boundary-target-#{i}", c.scope)

        insert!("boundary-leaf-#{i}", c.scope, %{
          "private_link" => %{"ref" => target.doc_id},
          "public_links" => [%{"ref" => "boundary-target-root"}]
        })
      end

    root =
      insert!("boundary-target-root", c.scope, %{
        "public_links" => Enum.map(frontier, &%{"ref" => &1.doc_id})
      })

    assert {:ok, %{rebuilt: 1, added: 15}} =
             Backfill.run(types: [@type_name], dataset: @dataset, dry_run: false)

    assert Graph.traverse(root.id, c.opts).truncation_reason == :depth

    {result, reads} =
      count_reads(fn ->
        Graph.traverse(root.id, Keyword.put(c.viewer_opts, :direction, :both))
      end)

    assert MapSet.new(result.nodes, & &1.id) == MapSet.new([root | frontier], & &1.id)
    assert %{truncated: false, truncation_reason: nil} = result
    # One adjacency read per direction at the root and at the boundary.
    assert reads.adjacency == 4
    # The root also resolves visible references for the inbound edges from the leaves.
    assert reads.resolvers == 4
  end

  defp endpoints(source, opts), do: MapSet.new(Graph.traverse(source.id, opts).edges, & &1.to_id)

  defp insert_task_dependency!(source, target) do
    Repo.insert!(%TaskEdge{from_id: source.id, to_id: target.id, kind: "blocks"})

    Repo.insert!(%Edge{
      from_id: source.id,
      to_id: target.id,
      kind: "blocks",
      plugin_source: "tasks"
    })
  end

  defp age_documents! do
    older = DateTime.add(DateTime.utc_now(), -Graph.projection_lag_window_s() - 60, :second)
    Repo.update_all(from(d in Document, where: d.dataset == @dataset), set: [updated_at: older])
  end

  defp insert!(id, scope, content \\ %{}, type \\ @type_name) do
    Repo.insert!(%Document{
      doc_id: id,
      type: type,
      dataset: @dataset,
      status: if(String.starts_with?(id, "drafts."), do: "draft", else: "published"),
      title: id,
      rev: "r1",
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id],
      content: content
    })
  end

  defp count_reads(fun) do
    ref = make_ref()

    :ok =
      :telemetry.attach(ref, [:barkpark, :repo, :query], &record_read/4, {self(), ref})

    try do
      {fun.(), collect_reads(ref, %{adjacency: 0, resolvers: 0, hydrated: []})}
    after
      :telemetry.detach(ref)
    end
  end

  defp record_read(_event, _measurements, meta, {test_pid, ref}) when self() == test_pid do
    cond do
      String.contains?(meta.query, ~s(FROM "content_edges")) ->
        send(test_pid, {ref, :adjacency})

      String.contains?(meta.query, ~s(FROM "documents" AS d0)) and
        String.contains?(meta.query, ~s(d0."id", d0."doc_id",)) and
          String.contains?(meta.query, ~s(d0."content")) ->
        {:ok, %{rows: rows}} = meta.result
        send(test_pid, {ref, :hydrated, Enum.map(rows, fn [_id, slug | _] -> slug end)})

      String.starts_with?(meta.query, ~s(SELECT d0."id", d0."doc_id" FROM "documents")) and
          Enum.any?(
            List.flatten(meta.params),
            &(is_binary(&1) and String.starts_with?(&1, "boundary-target-"))
          ) ->
        send(test_pid, {ref, :resolvers})

      true ->
        :ok
    end
  end

  defp record_read(_event, _measurements, _meta, _config), do: :ok

  defp collect_reads(ref, counts) do
    receive do
      {^ref, kind} ->
        collect_reads(ref, Map.update!(counts, kind, &(&1 + 1)))

      {^ref, :hydrated, slugs} ->
        collect_reads(ref, %{counts | hydrated: slugs ++ counts.hydrated})
    after
      0 -> counts
    end
  end
end
