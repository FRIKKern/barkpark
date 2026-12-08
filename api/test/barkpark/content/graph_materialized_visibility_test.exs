defmodule Barkpark.Content.GraphMaterializedVisibilityTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.{CallerContext, Document, Graph}
  alias Barkpark.EdgeProjector.{Backfill, Projector}
  alias Barkpark.Plugins.{Bulldocs, Registry}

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
    draft = insert!("drafts.archived-observatory", c.scope)

    source =
      insert!("unrefreshed-source", c.scope, %{
        "private_link" => %{"ref" => "archived-observatory"}
      })

    assert {:ok, %{added: 1}} = Projector.upsert_record(source, [dataset: @dataset] ++ c.scope)
    assert endpoints(source, c.viewer_opts) == MapSet.new()

    # Insert a published twin alongside the draft to model the stale edge.
    # The normal publish action consumes the draft and cascades its edges.
    twin = insert!("archived-observatory", c.scope)
    assert twin.id != draft.id

    assert endpoints(source, c.opts) == MapSet.new([draft.id])
    assert endpoints(source, c.viewer_opts) == MapSet.new()
  end

  test "batches private target resolution across frontier leaves at the depth limit", c do
    frontier =
      for i <- 1..5 do
        target = insert!("boundary-target-#{i}", c.scope)
        insert!("boundary-leaf-#{i}", c.scope, %{"private_link" => %{"ref" => target.doc_id}})
      end

    root =
      insert!("boundary-root", c.scope, %{
        "public_links" => Enum.map(frontier, &%{"ref" => &1.doc_id})
      })

    assert {:ok, %{rebuilt: 1, added: 10}} =
             Backfill.run(types: [@type_name], dataset: @dataset, dry_run: false)

    assert Graph.traverse(root.id, c.opts).truncation_reason == :depth

    {result, resolvers} =
      count_boundary_resolvers(fn -> Graph.traverse(root.id, c.viewer_opts) end)

    assert MapSet.new(result.edges, & &1.to_id) == MapSet.new(frontier, & &1.id)
    assert %{truncated: false, truncation_reason: nil} = result
    # One batched lookup per projector scope, regardless of frontier width.
    assert resolvers == 2
  end

  defp endpoints(source, opts), do: MapSet.new(Graph.traverse(source.id, opts).edges, & &1.to_id)

  defp insert!(id, scope, content \\ %{}) do
    Repo.insert!(%Document{
      doc_id: id,
      type: @type_name,
      dataset: @dataset,
      status: if(String.starts_with?(id, "drafts."), do: "draft", else: "published"),
      title: id,
      rev: "r1",
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id],
      content: content
    })
  end

  defp count_boundary_resolvers(fun) do
    test_pid = self()
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:barkpark, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == test_pid and
               String.starts_with?(meta.query, ~s(SELECT d0."id", d0."doc_id" FROM "documents")) and
               Enum.any?(
                 List.flatten(meta.params),
                 &(is_binary(&1) and String.starts_with?(&1, "boundary-target-"))
               ) do
            send(test_pid, ref)
          end
        end,
        nil
      )

    try do
      {fun.(), count_resolvers(ref, 0)}
    after
      :telemetry.detach(ref)
    end
  end

  defp count_resolvers(ref, count) do
    receive do
      ^ref -> count_resolvers(ref, count + 1)
    after
      0 -> count
    end
  end
end
