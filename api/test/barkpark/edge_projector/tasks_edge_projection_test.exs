defmodule Barkpark.EdgeProjector.TasksEdgeProjectionTest do
  @moduledoc """
  Phase 3 — the Tasks plugin's `extract_edges/2` projects the AUTHORITATIVE
  `task_edges` rows (gap #1) carrying their real `kind` (gap #2).

  These are the two CONFIRMED blocking fixes:

    1. The dependency graph comes from the `task_edges` table — the only
       authoritative store — NOT the DEAD `content.dependencies` key. The pure
       callback reads the rows the worker HYDRATES onto the payload
       (`Tasks.hydrate_edges/1`); writing `content.dependencies` projects NO
       blocks edge.
    2. BOTH whitelisted kinds (`blocks` AND `discovered-from`) surface — the
       row's real `kind` is mapped straight through, never hardcoded `"blocks"`.

  Runs against the test DB (Postgres on :5432).
  """

  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Tasks, TenancyFixtures}
  alias Barkpark.Plugins.Registry
  alias Barkpark.Plugins.Tasks, as: TasksPlugin

  @dataset "production"

  setup do
    # E3 tag registry: the fixture weighted tags (fixture-tag-N) these tests
    # publish must resolve to PUBLISHED type:tag docs in the dataset scope.
    Barkpark.LabelFixtures.register_tags!(@dataset)

    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end

    prev_plugins = Barkpark.PluginEnv.capture()
    Application.delete_env(:barkpark, :plugins)

    # Register the REAL Tasks plugin so the collector drives its
    # resolve_extract_edges/2 (not a fake) — the headline blast-radius path.
    :ok = Registry.register(TasksPlugin, %{"plugin_name" => "tasks"})

    on_exit(fn ->
      Registry.reset()

      Barkpark.PluginEnv.restore(prev_plugins)
    end)

    %{scope: scope}
  end

  # Create + publish a task doc, return the published %Document{}. `content_extra`
  # is merged into the task content (where `parent_id` / `dependencies` live).
  defp publish_task!(doc_id, scope, content_extra \\ %{}) do
    content =
      %{"kind" => "task", "lifecycle_status" => "open"}
      |> Barkpark.LabelFixtures.with_labels()
      |> Map.merge(content_extra)
      # The Tasks plugin's :before_publish brief wall (inert until #19303).
      |> Barkpark.TaskBriefFixtures.with_brief()

    {:ok, _} =
      Content.create_document(
        "task",
        %{"doc_id" => doc_id, "title" => doc_id, "content" => content},
        @dataset,
        scope
      )

    {:ok, doc} = Content.publish_document(doc_id, "task", @dataset, scope)
    doc
  end

  defp project_edges(doc) do
    Registry.collect_edge_extractors(baseline: [], ctx: %{doc: doc, dataset: @dataset})
  end

  # The FULL union the projector actually writes: core reference-field edges
  # PLUS every plugin's projected edges, deduped on {from_id, to_id, kind}.
  # `project_edges/1` above seeds `baseline: []`, so it sees ONLY the plugin
  # half — which is exactly the wrong lens for `parent_id`, whose edge is
  # projected by the CORE extractor off the schema's `reference` declaration.
  defp project_union(doc) do
    {:ok, %{edges: edges}} =
      Barkpark.EdgeProjector.Projector.project(@dataset, [doc], dataset: @dataset)

    edges
  end

  describe "task_edges is the authoritative source (gap #1)" do
    test "a real blocks task_edges row surfaces as a blocks content edge", %{scope: scope} do
      src = publish_task!("t-a", scope)
      blk = publish_task!("t-b", scope)

      # Real dependency lives in task_edges (from = dependent, to = blocker).
      {:ok, _} = Tasks.add_dep(src.id, blk.id, :blocks)

      hydrated = TasksPlugin.hydrate_edges(src)
      edges = project_edges(hydrated)

      blocks = Enum.filter(edges, &(&1[:kind] == "blocks"))
      assert [%{from_id: "t-a", to_id: "t-b", plugin_source: "tasks"}] = blocks
    end

    test "content.dependencies is a DEAD KEY — writing it projects NO blocks edge",
         %{scope: scope} do
      # No task_edges rows; the dependency lives ONLY in the dead key.
      src = publish_task!("t-c", scope, %{"dependencies" => ["t-d"]})
      _blk = publish_task!("t-d", scope)

      hydrated = TasksPlugin.hydrate_edges(src)
      edges = project_edges(hydrated)

      assert Enum.filter(edges, &(&1[:kind] == "blocks")) == []
    end

    test "an un-hydrated task emits no blocks edge (the dead key is never read)",
         %{scope: scope} do
      src = publish_task!("t-e", scope)
      blk = publish_task!("t-f", scope)
      {:ok, _} = Tasks.add_dep(src.id, blk.id, :blocks)

      # Project the RAW (un-hydrated) doc — no task_edges on the payload.
      edges = project_edges(src)
      assert Enum.filter(edges, &(&1[:kind] == "blocks")) == []
    end
  end

  describe "both kinds surface (gap #2)" do
    test "a discovered-from task_edges row surfaces as a discovered-from content edge",
         %{scope: scope} do
      src = publish_task!("t-g", scope)
      disc = publish_task!("t-h", scope)

      {:ok, _} = Tasks.add_dep(src.id, disc.id, :"discovered-from")

      hydrated = TasksPlugin.hydrate_edges(src)
      edges = project_edges(hydrated)

      found = Enum.filter(edges, &(&1[:kind] == "discovered-from"))
      assert [%{from_id: "t-g", to_id: "t-h", plugin_source: "tasks"}] = found
    end

    test "blocks AND discovered-from from the same source both surface with their real kind",
         %{scope: scope} do
      src = publish_task!("t-i", scope)
      b = publish_task!("t-j", scope)
      d = publish_task!("t-k", scope)

      {:ok, _} = Tasks.add_dep(src.id, b.id, :blocks)
      {:ok, _} = Tasks.add_dep(src.id, d.id, :"discovered-from")

      hydrated = TasksPlugin.hydrate_edges(src)
      edges = project_edges(hydrated)

      kinds = edges |> Enum.map(& &1[:kind]) |> Enum.sort()
      assert "blocks" in kinds
      assert "discovered-from" in kinds
    end
  end

  # ── ONE parent relationship → ONE edge ────────────────────────────────────
  #
  # THE DEFECT THIS PINS. `content.parent_id` was projected TWICE on every save:
  # the task schema declares it `"type" => "reference"`, so the CORE extractor
  # emits kind `parent_id` (kind IS the source field name), AND the Tasks
  # plugin's `parent_edge/2` read the same key and emitted kind `parent`. The
  # dedup in `Projector.dedup/1` keys on {from_id, to_id, KIND}, so the two
  # spellings never collided and both rows survived. MEASURED on the live corpus
  # 2026-09-18: 7062 published tasks carry `parent_id`, so the graph held ~14124
  # parent rows for 7062 relationships — every backlink reader that does not
  # de-duplicate by (from,to) rendered each parent twice, and `node_budget/0`
  # (1000) burned at half the useful fan-in.
  #
  # WHICH KIND SURVIVED, AND WHY: `parent_id`, the CORE one. Repo-wide there is
  # no consumer that hard-codes either spelling as an edge kind (every reader —
  # `Content.Graph.filter_edges/2`, `Tasks.Expectations.driven_tasks/2`,
  # `bp-graph.js`, the Go client — is kind-agnostic), so the tiebreaker is
  # REACH, not breakage: the schema `reference` declaration also drives
  # `?expand=parent_id`, the Studio typeahead pill and the dangling resolution,
  # while the plugin clause was pure duplication. Retiring the plugin clause
  # costs nothing; retiring the schema declaration would have cost all three.
  describe "parent_id projects EXACTLY ONE edge" do
    test "one parent relationship yields one edge, kind parent_id",
         %{scope: scope} do
      src = publish_task!("t-l", scope, %{"parent_id" => "t-parent"})
      b = publish_task!("t-m", scope)
      {:ok, _} = Tasks.add_dep(src.id, b.id, :blocks)

      hydrated = TasksPlugin.hydrate_edges(src)
      edges = project_union(hydrated)

      to_parent = Enum.filter(edges, &(&1[:to_id] == "t-parent"))

      assert length(to_parent) == 1,
             "one parent_id must project ONE edge, got: #{inspect(Enum.map(to_parent, & &1[:kind]))}"

      [parent] = to_parent
      assert parent[:kind] == "parent_id"
      assert parent[:from_id] == "t-l"

      # The retired spelling must not come back under any target.
      refute Enum.any?(edges, &(&1[:kind] == "parent"))

      assert Enum.any?(edges, &(&1[:kind] == "blocks"))
    end

    test "the Tasks plugin contributes NO parent edge of its own", %{scope: scope} do
      src = publish_task!("t-pp", scope, %{"parent_id" => "t-pp-parent"})

      plugin_edges = TasksPlugin.extract_edges(TasksPlugin.hydrate_edges(src), %{})

      assert Enum.filter(plugin_edges, &(&1[:to_id] == "t-pp-parent")) == [],
             "parent_edge/2 is retired — the core reference extractor owns this edge"
    end
  end

  # ── Paper citations: wave_paper + papers (graph-papers) ───────────────────
  #
  # THE DEFECT THESE PIN. `wave_paper` is undeclared on the task schema and
  # `papers` is declared `"type" => "array"` (not `arrayOf reference`), so the
  # CORE extractor — which folds only over `"reference"` and
  # `"arrayOf"`-of-`"reference"` fields — projected neither. Measured on the
  # live corpus 2026-08-24: 4320 published tasks carry `wave_paper` and 412
  # carry `papers`, against 213 carrying the one declared reference
  # `design_doc`; distinct papers reachable through `bp graph tasks` was 24 of
  # 1015 while the three keys together cite 564.
  #
  # The last test in this block is the one the row asked for: it goes through
  # `Tasks.Expectations.driven_tasks/2` — the reader a Paper actually uses — so
  # a regression to a string field cannot pass by projecting an edge that no
  # reader can see.

  describe "paper citations project (wave_paper + papers)" do
    test "content.wave_paper surfaces as a wave_paper edge", %{scope: scope} do
      src = publish_task!("t-wp", scope, %{"wave_paper" => "some-wave-paper"})

      edges = project_edges(TasksPlugin.hydrate_edges(src))

      wave = Enum.filter(edges, &(&1[:kind] == "wave_paper"))
      assert [%{from_id: "t-wp", to_id: "some-wave-paper", plugin_source: "tasks"}] = wave
    end

    test "content.papers surfaces one edge per entry", %{scope: scope} do
      src = publish_task!("t-pl", scope, %{"papers" => ["paper-one", "paper-two"]})

      edges = project_edges(TasksPlugin.hydrate_edges(src))

      targets =
        edges |> Enum.filter(&(&1[:kind] == "papers")) |> Enum.map(& &1[:to_id]) |> Enum.sort()

      assert targets == ["paper-one", "paper-two"]
    end

    test "a repeated target in papers emits ONE edge — (from,to,kind) is unique",
         %{scope: scope} do
      # `published_id/1` collapses the drafts. twin onto the same target, so a
      # naive one-edge-per-entry projection would emit a colliding pair here.
      src = publish_task!("t-dup", scope, %{"papers" => ["p-dup", "drafts.p-dup", "p-dup"]})

      edges = project_edges(TasksPlugin.hydrate_edges(src))

      assert [%{to_id: "p-dup"}] = Enum.filter(edges, &(&1[:kind] == "papers"))
    end

    test "blank and non-string entries are skipped, not projected as empty targets",
         %{scope: scope} do
      src =
        publish_task!("t-blank", scope, %{
          "wave_paper" => "   ",
          "papers" => ["", "  ", "real-paper"]
        })

      edges = project_edges(TasksPlugin.hydrate_edges(src))

      assert Enum.filter(edges, &(&1[:kind] == "wave_paper")) == []
      assert [%{to_id: "real-paper"}] = Enum.filter(edges, &(&1[:kind] == "papers"))
    end

    test "a task citing one paper through BOTH keys emits both, with distinct kinds",
         %{scope: scope} do
      src =
        publish_task!("t-both", scope, %{
          "wave_paper" => "shared-paper",
          "papers" => ["shared-paper"]
        })

      edges = project_edges(TasksPlugin.hydrate_edges(src))

      kinds =
        edges
        |> Enum.filter(&(&1[:to_id] == "shared-paper"))
        |> Enum.map(& &1[:kind])
        |> Enum.sort()

      assert kinds == ["papers", "wave_paper"]
    end

    test "published traversal hides private Tasks citations by slug, draft slug and UUID",
         %{scope: scope} do
      {:ok, schema} = Content.resolve_schema("task", @dataset, scope)

      fields =
        Enum.map(schema.fields, fn
          %{"name" => "papers"} = field -> Map.put(field, "private", true)
          field -> field
        end)

      assert {:ok, _} =
               Content.upsert_schema(
                 %{"name" => "task", "visibility" => "public", "fields" => fields},
                 @dataset,
                 scope
               )

      {:ok, _} =
        Content.upsert_schema(%{"name" => "paper", "visibility" => "public"}, @dataset, scope)

      papers =
        for id <- ~w(private-slug private-draft private-uuid shared-citation), into: %{} do
          attrs =
            Barkpark.LabelFixtures.paper_attrs(%{
              slug: id,
              body_html: "<p>#{id}</p>",
              event_type: "plan-written"
            })

          {:ok, paper} = Content.upsert_paper(attrs, scope)
          {id, paper}
        end

      private_refs = [
        papers["private-slug"].doc_id,
        "drafts." <> papers["private-draft"].doc_id,
        papers["private-uuid"].id
      ]

      visible = papers["shared-citation"]

      source =
        publish_task!("citation-source", scope, %{
          "papers" => private_refs ++ [visible.id],
          "wave_paper" => visible.doc_id
        })

      dependency = publish_task!("dependency-target", scope)
      {:ok, _} = Tasks.add_dep(source.id, dependency.id, :blocks)
      opts = [dataset: @dataset] ++ scope

      assert {:ok, %{added: 6}} =
               Barkpark.EdgeProjector.Projector.upsert_record(
                 TasksPlugin.hydrate_edges(source),
                 opts
               )

      graph = Barkpark.Content.Graph
      unrestricted = graph.traverse(source.id, [direction: :out] ++ opts)

      assert MapSet.new(
               Enum.filter(
                 unrestricted.edges,
                 &(&1.kind == "papers" and &1.plugin_source == "tasks")
               ),
               & &1.to_id
             ) == MapSet.new(Map.values(papers), & &1.id)

      viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
      restricted_opts = [caller_context: viewer] ++ opts
      outward = graph.traverse(source.id, [direction: :out] ++ restricted_opts)

      assert MapSet.new(outward.edges, &{&1.kind, &1.to_id}) ==
               MapSet.new([{"wave_paper", visible.id}, {"blocks", dependency.id}])

      assert MapSet.new(outward.nodes, & &1.id) ==
               MapSet.new([source.id, visible.id, dependency.id])

      for paper <- Map.values(Map.delete(papers, "shared-citation")) do
        assert %{nodes: [%{id: id}], edges: []} =
                 graph.traverse(paper.id, [direction: :in] ++ restricted_opts)

        assert id == paper.id
      end
    end

    test "published traversal keeps a plugin edge with a readable slug and a private UUID",
         %{scope: scope} do
      :ok = Registry.register(Barkpark.Plugins.Bulldocs, %{"plugin_name" => "bulldocs"})
      {:ok, schema} = Content.resolve_schema("task", @dataset, scope)

      private_field = %{"name" => "private_links", "type" => "object", "private" => true}

      assert {:ok, _} =
               Content.upsert_schema(
                 %{"name" => "task", "fields" => [private_field | schema.fields]},
                 @dataset,
                 scope
               )

      shared = publish_task!("reference-atlas", scope)
      hidden = publish_task!("winter-glacier", scope)

      source =
        publish_task!("alias-observatory", scope, %{
          "private_links" => %{
            "same" => %{"ref" => shared.id},
            "other" => %{"href" => "/papers/drafts.#{hidden.doc_id}"}
          },
          "visible_link" => %{"ref" => shared.doc_id}
        })

      opts = [dataset: @dataset, direction: :out] ++ scope

      assert {:ok, _} = Barkpark.EdgeProjector.Projector.upsert_record(source, opts)

      assert MapSet.new(Barkpark.Content.Graph.traverse(source.id, opts).edges, & &1.to_id) ==
               MapSet.new([shared.id, hidden.id])

      viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
      graph = Barkpark.Content.Graph.traverse(source.id, [caller_context: viewer] ++ opts)
      shared_id = shared.id
      assert [%{to_id: ^shared_id, kind: "references", plugin_source: "bulldocs"}] = graph.edges
    end

    test "raw traversal hides a private draft-twin edge without the published target",
         %{scope: scope} do
      :ok = Registry.register(Barkpark.Plugins.Bulldocs, %{"plugin_name" => "bulldocs"})
      {:ok, schema} = Content.resolve_schema("task", @dataset, scope)
      private_field = %{"name" => "private_link", "type" => "object", "private" => true}

      assert {:ok, _} =
               Content.upsert_schema(
                 %{"name" => "task", "fields" => [private_field | schema.fields]},
                 @dataset,
                 scope
               )

      published = publish_task!("frontier-atlas", scope)

      assert {:ok, draft} =
               Content.create_document(
                 "task",
                 %{
                   "doc_id" => "drafts." <> published.doc_id,
                   "title" => "Unpublished cartography",
                   "content" => published.content
                 },
                 @dataset,
                 scope
               )

      source =
        publish_task!("ceramic-observatory", scope, %{
          "visible_link" => %{"ref" => published.doc_id},
          "private_link" => %{"ref" => draft.id}
        })

      opts = [dataset: @dataset, depth: 1] ++ scope

      assert {:ok, %{added: 2}} = Barkpark.EdgeProjector.Projector.upsert_record(source, opts)

      graph = Barkpark.Content.Graph
      draft_id = draft.id
      source_id = source.id

      assert %{root: nil, edges: [], nodes: []} =
               graph.traverse(draft_id, [direction: :in] ++ opts)

      raw_opts = Keyword.put(opts, :perspective, :raw)

      # The inbound frontier contains only the private edge, so it cannot
      # supply the published twin used to resolve the readable slug.
      assert [%{from_id: ^source_id, to_id: ^draft_id, plugin_source: "bulldocs"}] =
               graph.traverse(draft_id, [direction: :in] ++ raw_opts).edges

      viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
      viewer_opts = [caller_context: viewer] ++ raw_opts
      published_id = published.id

      assert [%{to_id: ^published_id, kind: "references", plugin_source: "bulldocs"}] =
               graph.traverse(source_id, [direction: :out] ++ viewer_opts).edges

      assert %{edges: [], nodes: [%{id: ^draft_id}]} =
               graph.traverse(draft_id, [direction: :in] ++ viewer_opts)
    end

    test "a task with neither key projects no paper edge", %{scope: scope} do
      src = publish_task!("t-none", scope)

      edges = project_edges(TasksPlugin.hydrate_edges(src))

      assert Enum.filter(edges, &(&1[:kind] in ["wave_paper", "papers"])) == []
    end

    test "parent_id and task_edges still project alongside the paper edges",
         %{scope: scope} do
      src =
        publish_task!("t-mix", scope, %{
          "parent_id" => "t-mix-parent",
          "wave_paper" => "t-mix-wave"
        })

      # A deliberately UNRELATED doc_id: `publish_task!/3` uses the doc_id as the
      # title, and the dedup wall refuses a near-duplicate title (`t-mix-blocker`
      # scored 0.75 against `t-mix` and was refused).
      blk = publish_task!("t-qq", scope)
      {:ok, _} = Tasks.add_dep(src.id, blk.id, :blocks)

      kinds =
        src
        |> TasksPlugin.hydrate_edges()
        |> project_union()
        |> Enum.map(& &1[:kind])
        |> Enum.sort()

      assert "parent_id" in kinds
      refute "parent" in kinds
      assert "blocks" in kinds
      assert "wave_paper" in kinds
    end

    # THE READER TEST (the row's criterion 4). An edge nothing can read is not a
    # fix — this drives the real projector into content_edges and then asks the
    # Paper-side reader, `Tasks.Expectations.driven_tasks/2`, what drives it.
    test "a wave_paper citation is readable by Tasks.Expectations.driven_tasks/2",
         %{scope: scope} do
      paper_slug = "gp-driven-paper-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            slug: paper_slug,
            body_html: ~s(<section id="gp"><h1>Driven</h1></section>),
            event_type: "plan-written"
          })
        )

      task = publish_task!("t-driven", scope, %{"wave_paper" => paper_slug})

      # Project for real — this is the path the EdgeProjector worker takes.
      {:ok, _} =
        Barkpark.EdgeProjector.Projector.upsert_record(
          TasksPlugin.hydrate_edges(task),
          Keyword.put(scope, :dataset, @dataset)
        )

      %{tasks: driven} =
        Barkpark.Tasks.Expectations.driven_tasks(
          paper_slug,
          Keyword.put(scope, :dataset, @dataset)
        )

      entry = Enum.find(driven, &(&1.doc_id == "t-driven"))

      assert entry,
             "the paper's driven-task reader did not see the citing task; got " <>
               inspect(Enum.map(driven, & &1.doc_id))

      assert "wave_paper" in entry.via,
             "expected the citing channel in via, got #{inspect(entry.via)}"
    end

    # THE OPERATOR PATH (the row's criterion 2). The tests above prove the pure
    # callback; this proves the command an operator actually runs against the
    # live corpus — `mix barkpark.edges.backfill --apply --types task` — puts the
    # edge in `content_edges` for a task that ALREADY EXISTED before this change,
    # and that a second sweep converges rather than duplicating.
    #
    # No new backfill was written for this row: `EdgeProjector.Backfill.run/1`
    # and its mix task both predate it, and the task's own @moduledoc already
    # documents `--types paper,task`. Only the projection was missing.
    test "the existing backfill materializes the edge for a pre-existing task, idempotently",
         %{scope: scope} do
      paper_slug = "gp-backfill-paper-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            slug: paper_slug,
            body_html: ~s(<section id="gpb"><h1>Backfilled</h1></section>),
            event_type: "plan-written"
          })
        )

      # A task that cites the paper but was NEVER projected — the shape of all
      # 4320 rows already on the ledger.
      _task = publish_task!("t-backfill", scope, %{"wave_paper" => paper_slug})

      read = fn ->
        paper_slug
        |> Barkpark.Tasks.Expectations.driven_tasks(Keyword.put(scope, :dataset, @dataset))
        |> Map.fetch!(:tasks)
        |> Enum.filter(&(&1.doc_id == "t-backfill"))
      end

      {:ok, _} =
        Barkpark.EdgeProjector.Backfill.run(
          types: ["task"],
          dataset: @dataset,
          dry_run: false
        )

      after_first = read.()

      # `assert pattern = expr, message` can never print its message — the match
      # raises MatchError before assert/2 runs. Assert matchability first so the
      # diagnostic survives, THEN destructure.
      assert match?([_], after_first),
             "backfill did not connect the pre-existing task to its paper; got " <>
               inspect(after_first)

      [%{via: via}] = after_first
      assert "wave_paper" in via

      # Re-runnable: a second sweep converges to the same single entry.
      {:ok, _} =
        Barkpark.EdgeProjector.Backfill.run(
          types: ["task"],
          dataset: @dataset,
          dry_run: false
        )

      assert read.() == after_first,
             "a second backfill changed the result — the sweep is not idempotent"
    end
  end
end
