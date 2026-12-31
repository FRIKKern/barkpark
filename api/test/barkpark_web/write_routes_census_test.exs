defmodule BarkparkWeb.WriteRoutesCensusTest do
  # Reads the whole tree. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  alias Barkpark.Content.Workers.ScheduledPublishWorker
  alias BarkparkWeb.{Router, WriteRoutesCensus}

  @project "/w/:workspace_slug/p/:project_slug"
  @shared "writer_or_docs_share_edit"

  alias BarkparkWeb.WriteRoutesInventory, as: Inventory
  alias Barkpark.Plugins.Registry.Discovery

  defmodule HiddenResolver do
    def resolve_action_handlers(prev, %{doc_type: "rare"}), do: Map.put(prev, "hidden", &handle/3)
    def resolve_action_handlers(prev, _), do: prev
    defp handle(_, _, _), do: :ok
  end

  defmodule NewPublishWorker do
    use Oban.Worker
    @impl Oban.Worker
    def perform(_), do: :ok
  end

  test "rejects a write handler without an explicit rule" do
    assert_raise RuntimeError, ~r/unclassified POST .*surprise/, fn ->
      WriteRoutesCensus.lookup!({BarkparkWeb.MutateController, :surprise}, "POST", "/surprise")
    end
  end

  test "unregistered resolvers and new Oban workers cannot hide outside the manifest" do
    plugins = Discovery.manifest_index()
    modules = Application.spec(:barkpark, :modules)
    assert HiddenResolver.resolve_action_handlers(%{}, %{}) == %{}

    assert Map.has_key?(
             HiddenResolver.resolve_action_handlers(%{}, %{doc_type: "rare"}),
             "hidden"
           )

    for {extra, error} <- [
          {HiddenResolver, ~r/action resolvers drift.*HiddenResolver/},
          {NewPublishWorker, ~r/Oban workers drift.*NewPublishWorker/}
        ] do
      {resolvers, workers} = Inventory.registrations([extra | modules])

      assert_raise RuntimeError, error, fn ->
        Inventory.verify_registrations!(plugins, resolvers, workers)
      end
    end
  end

  test "a catalogued resolver cannot add an action only for an unprobed document type" do
    mod = Barkpark.Plugins.Github
    definitions = Inventory.definitions(mod)
    Inventory.verify_callbacks!(mod, definitions)
    key = {:resolve_action_handlers, 2}
    {^key, :def, meta, clauses} = List.keyfind(definitions, key, 0)

    hidden =
      {[], [quote(do: prev), quote(do: %{doc_type: "rare"})], [],
       quote(do: Map.put(prev, "hidden", handler))}

    drifted = List.keyreplace(definitions, key, 0, {key, :def, meta, [hidden | clauses]})

    assert_raise RuntimeError, ~r/unreviewed action resolver/, fn ->
      Inventory.verify_callbacks!(mod, drifted)
    end
  end

  test "an inherited resolver cannot branch on the accumulator while ignoring context" do
    mod = Barkpark.Plugins.Tasks
    definitions = Inventory.definitions(mod)
    Inventory.verify_callbacks!(mod, definitions)
    key = {:resolve_action_handlers, 2}
    {^key, :def, meta, [{info, [prev, _] = args, [], body}]} = List.keyfind(definitions, key, 0)
    assert meta[:context] == Barkpark.Plugin

    conditional =
      quote do
        case :maps.is_key("rare", unquote(prev)) do
          true -> :maps.put("hidden", :handler, unquote(prev))
          false -> unquote(body)
        end
      end

    resolver = {key, :def, meta, [{info, args, [], conditional}]}
    drifted = List.keyreplace(definitions, key, 0, resolver)

    assert_raise RuntimeError, ~r/unreviewed action resolver/, fn ->
      Inventory.verify_callbacks!(mod, drifted)
    end
  end

  # Keep the actual compiled helper in memory, outside the application module list.
  {:module, _, helper_beam, _} =
    defmodule ExternalEnqueue do
      # Mix may disable debug info for .exs modules. This fixture needs the
      # same expanded definitions as the application modules under inspection.
      @compile {:debug_info, true}
      def enqueue(id), do: Oban.insert(ScheduledPublishWorker.new(%{id: id}))
    end

  @helper_beam helper_beam
  test "an external helper cannot enqueue the already catalogued publish worker" do
    definitions = Inventory.definitions(ExternalEnqueue, @helper_beam)

    assert_raise RuntimeError, ~r/scheduled worker references.*ExternalEnqueue.*enqueue/, fn ->
      Inventory.verify_worker_references!(ExternalEnqueue, definitions, ScheduledPublishWorker)
    end
  end

  test "moving just resume to another already known worker fails the schedule census" do
    definitions = Inventory.definitions(Barkpark.Content.ScheduledPublishes)
    assert Inventory.verify_schedule!(definitions) == ScheduledPublishWorker

    drifted =
      for {{fun, _} = key, kind, meta, clauses} <- definitions do
        clauses =
          for {info, args, guards, body} <- clauses do
            body =
              Macro.prewalk(body, fn
                ScheduledPublishWorker when fun == :resume -> Barkpark.Workers.Smoke
                node -> node
              end)

            {info, args, guards, body}
          end

        {key, kind, meta, clauses}
      end

    assert_raise RuntimeError, ~r/scheduled enqueue targets drift.*Smoke/, fn ->
      Inventory.verify_schedule!(drifted)
    end
  end

  test "the Mix gate rejects stale JSON even when it still parses", %{
    json: json,
    manifest: manifest
  } do
    stale = Jason.encode!(%{manifest | "routes" => tl(manifest["routes"])})

    assert_raise Mix.Error, ~r/Stale write_routes.json/, fn ->
      Mix.Tasks.Barkpark.Gen.WriteRoutes.check!({:ok, stale}, json)
    end
  end

  test "share writes require admin and authority over the targeted workspace", %{index: index} do
    for {method, suffix} <- [
          {"POST", ""},
          {"DELETE", ""},
          {"POST", "/media"},
          {"POST", "/tokens"},
          {"DELETE", "/tokens/:token_id"}
        ] do
      write(
        index,
        "/v1/shares" <> suffix,
        "share",
        "admin_and_target_workspace_admin",
        false,
        method
      )
    end
  end

  setup_all do
    json = File.read!(WriteRoutesCensus.path())
    manifest = Jason.decode!(json)
    index = Map.new(manifest["routes"], &{{&1["method"], &1["path"]}, &1})
    %{manifest: manifest, index: index, json: json}
  end

  test "each mutating method and path appears exactly once with its compiled handler",
       %{manifest: manifest} do
    expected =
      for r <- Router.__routes__(), r.verb in [:post, :put, :patch, :delete] do
        {String.upcase(to_string(r.verb)), r.path, inspect(r.plug), to_string(r.plug_opts)}
      end

    actual =
      for row <- manifest["routes"] do
        {row["method"], row["path"], row["controller"], row["action"]}
      end

    assert expected -- actual == [], "Missing routes #{inspect(expected -- actual)}"
    assert actual -- expected == [], "Stale or duplicate routes #{inspect(actual -- expected)}"
    keys = Enum.map(actual, fn {method, path, _, _} -> {method, path} end)
    assert keys == Enum.uniq(keys)
  end

  test "the checked-in census matches the router, registered plugin effects and worker",
       %{json: json, manifest: manifest} do
    for section <- ~w(routes actions workers), row <- Map.fetch!(manifest, section) do
      assert is_boolean(row["writes"])
      assert is_boolean(row["revision_required"])

      for key <- ~w(effect role) do
        assert is_binary(row[key]) and
                 String.trim(row[key]) not in ["", "unknown", "unclassified"],
               "Missing #{key} in #{inspect(row)}"
      end
    end

    generated = WriteRoutesCensus.generate() |> WriteRoutesCensus.encode()
    assert json == generated, "Review route changes and run mix barkpark.gen.write_routes"
  end

  test "every task write passes through the controller that sets the live write caller", %{
    manifest: manifest
  } do
    # Each action has a contributor refusal and a member control in TasksControllerTest.
    actions =
      for %{"path" => path} = row <- manifest["routes"], String.contains?(path, "/v1/tasks/") do
        assert row["writes"]
        assert row["controller"] == inspect(BarkparkWeb.TasksController)
        row["action"]
      end

    assert Enum.sort(actions) ==
             ~w(add_edge claim claim_by_id close discharges landed move papers pulse relabel release remove_edge renew sessions stage stamp)
  end

  test "flat and scoped batch, ops, disconnect, restore and scheduling policies", %{index: index} do
    for prefix <- ["", @project] do
      data = prefix <> "/v1/data"
      role = if prefix == "", do: "writer", else: @shared
      doc = data <> "/doc/:dataset/:type/:doc_id"

      write(index, data <> "/mutate/:dataset", "document_mutation_batch", role, false)
      write(index, doc <> "/ops", "document_block_batch", role, true)
      write(index, doc <> "/fields/:field/ops", "field_block_batch", role, true)

      for destination <- ["/ops", "/fields/:field/ops"], action <- ~w(open settle close) do
        write(index, doc <> destination <> "/" <> action, "document_save_request", role, false)
      end

      # Disconnect rewrites other documents and explicitly rejects share-edit callers.
      write(
        index,
        data <> "/disconnect/:dataset/:doc_id",
        "disconnect_references",
        "full_member_writer",
        false
      )

      write(index, data <> "/revision/:dataset/:id/restore", "restore_revision", "writer", false)

      schedules = data <> "/schedules/:dataset"
      schedule = schedules <> "/:schedule_id"
      write(index, schedules, "schedule_publish", "writer", false)
      write(index, schedule, "cancel_publish", "writer", false, "DELETE")
      write(index, schedule <> "/pause", "pause_publish", "writer", false)
      write(index, schedule <> "/resume", "resume_publish", "writer", false)
    end
  end

  test "the versioned aliases and document action dispatch retain distinct permissions",
       %{index: index, manifest: manifest} do
    data = @project <> "/v:api_version/data"
    write(index, data <> "/mutate/:dataset", "document_mutation_batch", @shared, false)
    write(index, data <> "/actions/:dataset", "document_action_batch", @shared, false)

    assert %{"writes" => false, "effect" => "query_documents"} =
             index[{"POST", data <> "/query/:dataset"}]

    dispatch = @project <> "/v1/data/doc/:dataset/:type/:doc_id/actions/:name"
    write(index, dispatch, "plugin_action", "workspace_admin", false)
    assert "scoped_admin" in index[{"POST", dispatch}]["pipelines"]

    assert Enum.map(manifest["actions"], & &1["action"]) == [
             "github_adopt",
             "publish_to_bokbasen"
           ]

    for row <- manifest["actions"] do
      assert %{"writes" => true, "role" => "workspace_admin", "revision_required" => false} = row
    end
  end

  test "scoped_mutate admits the docs edit grant before workspace and write checks", %{
    index: index
  } do
    router =
      Path.expand("../../lib/barkpark_web/router.ex", __DIR__)
      |> File.read!()
      |> Code.string_to_quoted!()

    plugs =
      for {:pipeline, _, [:scoped_mutate, [do: {:__block__, _, body}]]} <-
            Macro.prewalker(router),
          {:plug, _, [{:__aliases__, _, [:BarkparkWeb, :Plugs, name]} | opts]} <- body,
          name in [:RequireShareEditToken, :ResolveWorkspace, :RequireWritePermission],
          do: {name, opts}

    assert plugs == [
             {:RequireShareEditToken, [[surface: :docs]]},
             {:ResolveWorkspace, []},
             {:RequireWritePermission, []}
           ]

    for {_, row} <- index,
        row["role"] == @shared or
          row["path"] == @project <> "/v1/data/disconnect/:dataset/:doc_id" do
      if row["effect"] == "document_save_request" do
        assert row["pipelines"] == ["scoped_save"]
      else
        assert "scoped_mutate" in row["pipelines"]
      end
    end
  end

  test "paper operations distinguish writer batches from plugin ingest and validation", %{
    index: index
  } do
    paper = @project <> "/v1/papers/:slug"
    write(index, paper <> "/ops", "paper_block_batch", @shared, true)
    write(index, paper <> "/masters", "save_paper_master", @shared, false)

    for suffix <- ["/:master_id/insert", "/blocks/:block_id/pin", "/blocks/:block_id/detach"] do
      write(index, paper <> "/masters" <> suffix, "edit_paper_master", @shared, false)
    end

    for base <- ["/v1/paperflow/papers", "/v1/plugins/bulldocs/papers"] do
      write(index, base, "upsert_paper", "ingest_or_admin", false)
      write(index, base <> "/:slug/ops", "paper_block_batch", "ingest_or_admin", false)
      assert index[{"POST", base}]["plugin"] == "bulldocs"
    end

    base = "/v1/plugins/bulldocs/papers"
    write(index, base <> "/:slug/create", "create_paper", "ingest_or_admin", false)
    write(index, base <> "/:slug/sync", "sync_paper_batch", "ingest_or_admin", true)
    write(index, base <> "/:slug/proposals", "propose_paper_batch", "ingest_or_admin", false)

    assert %{"writes" => false, "effect" => "validate_paper"} =
             index[{"POST", base <> "/validate"}]
  end

  test "scheduled publishing runs as the scheduling principal with an optional pin", %{
    manifest: manifest
  } do
    assert Code.ensure_loaded?(ScheduledPublishWorker)
    assert function_exported?(ScheduledPublishWorker, :perform, 1)

    assert manifest["workers"] == [
             %{
               "worker" => inspect(ScheduledPublishWorker),
               "action" => "perform",
               "effect" => "publish_scheduled_draft",
               "role" => "scheduling_principal",
               "revision_required" => false,
               "writes" => true
             }
           ]
  end

  defp write(index, path, effect, role, revision, method \\ "POST") do
    row = Map.fetch!(index, {method, path})

    assert %{
             "writes" => true,
             "effect" => ^effect,
             "role" => ^role,
             "revision_required" => ^revision
           } = row
  end
end
