defmodule BarkparkWeb.WriteRoutesInventory do
  @moduledoc """
  Compile-time registrations behind document actions and scheduled publishing.
  The census runs against a Mix build with debug info, before runtime plugin
  selection. Missing definitions and unfamiliar dispatch shapes fail the gate.
  """

  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Content.Workers.ScheduledPublishWorker

  # Keep removable modules as names only. The compiled app and manifests
  # supply the actual modules without introducing core-to-plugin xref edges.
  # Even plugins inheriting both empty callbacks need explicit review.
  @empty [
    "Barkpark.Plugins.Barkifact",
    "Barkpark.Plugins.Bulldocs",
    "Barkpark.Plugins.EcosystemPanel",
    "Barkpark.Plugins.Forms",
    "Barkpark.Plugins.Frt",
    "Barkpark.Plugins.Grip",
    "Barkpark.Plugins.Indx",
    "Barkpark.Plugins.Media",
    "Barkpark.Plugins.Pulse",
    "Barkpark.Plugins.Quiz",
    "Barkpark.Plugins.Sheets",
    "Barkpark.Plugins.Tasks",
    "Barkpark.Plugins.Tickets"
  ]
  @actions %{
    "Barkpark.Plugins.Github" => {"github", "github_adopt", :adopt_issue},
    "Barkpark.Plugins.OnixEdit" => {"onixedit", "publish_to_bokbasen", :publish_to_bokbasen}
  }

  # Other queues (including Bokbasen delivery, covered by its plugin action)
  # are not scheduled draft publishing. Additions AND removals require review.
  @other_workers [
    "Barkpark.Audit.ExportWorker",
    "Barkpark.Auth.LoginTicketSweeper",
    "Barkpark.Auth.PublicReadRotationWorker",
    "Barkpark.Auth.RotationRetireWorker",
    "Barkpark.Auth.TokenExpiryWarningWorker",
    "Barkpark.Auth.TokenSessionSweeper",
    "Barkpark.Content.Derived.Worker",
    "Barkpark.Content.Papers.ChangeEvents.SettleWorker",
    "Barkpark.Content.Workers.CancelledScheduleSweeper",
    "Barkpark.Content.Workers.DeletedPayloadSweeper",
    "Barkpark.Content.Workers.DocumentSaveSweeper",
    "Barkpark.Content.Workers.PaperAccessSweeper",
    "Barkpark.EdgeProjector.ProjectorWorker",
    "Barkpark.EdgeProjector.ReprojectLinkersWorker",
    "Barkpark.Idempotency.Sweeper",
    "Barkpark.Plugins.Barkifact.PurgeJob",
    "Barkpark.Plugins.Github.MirrorJob",
    "Barkpark.Plugins.Github.RestripJob",
    "Barkpark.Plugins.Github.RetireJob",
    "Barkpark.Plugins.Indx.IndexerWorker",
    "Barkpark.Plugins.Media.StuckProcessingSweeper",
    "Barkpark.Plugins.OnixEdit.Bokbasen.PublishWorker",
    "Barkpark.PreviewToken.Sweeper",
    "Barkpark.Pulse.SweepWorker",
    "Barkpark.Search.Workers.Crystallize",
    "Barkpark.Search.Workers.Prune",
    "Barkpark.Search.Workers.SearchRefresh",
    "Barkpark.Search.Workers.ViewsRollup",
    "Barkpark.Sso.FlowSweeper",
    "Barkpark.Sso.OidcSecretExpiryWarningWorker",
    "Barkpark.Tasks.Compactor",
    "Barkpark.Tasks.TtlSweeper",
    "Barkpark.Tenancy.Workers.PlaygroundReaper",
    "Barkpark.Webhooks.RetryWorker",
    "Barkpark.Webhooks.StuckDeliverySweeper",
    "Barkpark.Workers.FindabilityPosttest",
    "Barkpark.Workers.SearchAnalyticsCrystallize",
    "Barkpark.Workers.SearchAnalyticsPrune",
    "Barkpark.Workers.Smoke",
    "Barkpark.Workers.TagDistribution"
  ]

  def discover!(plugins) do
    modules = Application.spec(:barkpark, :modules) || raise "missing :barkpark application"
    {resolvers, workers} = registrations(modules)
    verify_registrations!(plugins, resolvers, workers)
    worker = verify_schedule!(definitions(ScheduledPublishes))
    Enum.each(modules, &verify_worker_references!(&1, definitions(&1), worker))

    for mod <- resolvers do
      verify_callbacks!(mod, definitions(mod))
    end

    # Exercise the entire installed chain with the same accumulator shape as
    # Studio, including when a runtime whitelist hides a plugin.
    for ctx <- [
          %{},
          %{
            dataset: "production",
            doc_id: "sample",
            doc_type: "book",
            doc: %{},
            workspace_id: 1,
            scope: [workspace_id: 1, project_id: 2]
          }
        ] do
      Enum.reduce(plugins, %{}, fn %{module: mod}, prev ->
        names =
          case @actions[inspect(mod)] do
            nil -> []
            {_, name, _} -> [name]
          end

        handlers = mod.resolve_action_handlers(prev, ctx)

        unless Map.keys(mod.action_handlers()) == names and
                 Enum.sort(Map.keys(handlers)) == Enum.sort(Map.keys(prev) ++ names) and
                 Map.take(handlers, Map.keys(prev)) == prev and
                 Enum.all?(names, &is_function(handlers[&1], 3)) do
          raise "unexpected action handlers for #{inspect(mod)}"
        end

        handlers
      end)
    end

    {Map.values(@actions), worker}
  end

  @doc false
  def registrations(modules) do
    Enum.reduce(modules, {[], []}, fn mod, {resolvers, workers} ->
      attrs = mod.module_info(:attributes)

      resolver =
        function_exported?(mod, :resolve_action_handlers, 2) or
          function_exported?(mod, :action_handlers, 0)

      worker = Oban.Worker in List.flatten(Keyword.get_values(attrs, :behaviour))

      {if(resolver, do: [mod | resolvers], else: resolvers),
       if(worker, do: [mod | workers], else: workers)}
    end)
  end

  @doc false
  def verify_registrations!(plugins, resolvers, workers) do
    registered = Enum.map(plugins, & &1.module)
    same!("plugin manifest", Enum.map(registered, &inspect/1), @empty ++ Map.keys(@actions))
    # Test builds also compile the sample plugin outside the installed tree.
    fixtures =
      for mod <- resolvers,
          inspect(mod) == "Barkpark.Plugins.Hello",
          String.ends_with?(
            to_string(mod.module_info(:compile)[:source]),
            "/test/support/fixtures/plugins/hello/lib/hello.ex"
          ),
          do: mod

    same!("action resolvers", resolvers, registered ++ fixtures)

    same!("Oban workers", Enum.map(workers, &inspect/1), [
      inspect(ScheduledPublishWorker) | @other_workers
    ])

    for {mod, {name, _, _}} <- @actions do
      unless Enum.any?(plugins, &(inspect(&1.module) == mod and &1.name == name)),
        do: raise("renamed plugin #{name}")
    end
  end

  defp same!(label, actual, expected) do
    if Enum.sort(actual) != Enum.sort(expected) do
      raise "#{label} drift: unexpected #{inspect(actual -- expected)}, missing #{inspect(expected -- actual)}"
    end
  end

  # Inspect expanded definitions so aliases, imports and macro-generated
  # callbacks are resolved. A finite set of probes cannot rule out a branch
  # which adds keys only for one particular document or tenant.
  @doc false
  def definitions(mod), do: definitions(mod, :code.which(mod))

  @doc false
  def definitions(mod, beam) do
    with {:ok, {^mod, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(beam, [:debug_info]),
         {:ok, %{definitions: definitions}} <- backend.debug_info(:elixir_v1, mod, data, []) do
      definitions
    else
      _ -> raise "cannot inspect #{inspect(mod)}: expected matching BEAM with Elixir debug info"
    end
  end

  @doc false
  def verify_callbacks!(mod, definitions) do
    additive = List.keyfind(definitions, {:action_handlers, 0}, 0)
    resolver = List.keyfind(definitions, {:resolve_action_handlers, 2}, 0)

    valid =
      case @actions[inspect(mod)] do
        nil ->
          match?({_, :def, _, [{_, [], [], {:%{}, _, []}}]}, additive) and
            default_resolver?(mod, resolver)

        {_, name, _} ->
          match?({_, :def, _, [{_, [], [], {:%{}, _, [{^name, _}]}}]}, additive) and
            single_action?(resolver, name)
      end

    unless valid, do: raise("unreviewed action resolver #{inspect(mod)}")
  end

  # Compare the complete expanded callback with an independent copy of the
  # reviewed merge. Deriving the expectation from another plugin would let a
  # change in the shared macro alter both sides of the comparison.
  defp default_resolver?(mod, {_, :def, meta, [{_, args, [], body}]}) do
    expected =
      quote context: Barkpark.Plugin do
        case :erlang.function_exported(unquote(mod), :action_handlers, 0) do
          false ->
            prev

          true ->
            result = unquote(mod).action_handlers()

            case :erlang.is_map(result) do
              false -> prev
              true -> :maps.merge(prev, result)
            end
        end
      end

    meta[:context] == Barkpark.Plugin and
      without_metadata(args) == [{:prev, [], Barkpark.Plugin}, {:_ctx, [], Barkpark.Plugin}] and
      without_metadata(body) == without_metadata(expected)
  end

  defp default_resolver?(_, _), do: false

  defp without_metadata(ast) do
    Macro.prewalk(ast, fn
      {form, meta, args} when is_list(meta) -> {form, [], args}
      node -> node
    end)
  end

  # Context may select a handler, but every path must return exactly one
  # literal key added to the ORIGINAL accumulator (check its variable version).
  defp single_action?({_, :def, _, [{_, [{var, meta, context}, _], [], body}]}, name) do
    last =
      case body do
        {:__block__, _, expressions} -> List.last(expressions)
        expression -> expression
      end

    case last do
      {{:., _, [:maps, :put]}, _, [^name, _, {^var, ref, ^context}]} ->
        Keyword.fetch!(meta, :version) == Keyword.fetch!(ref, :version)

      _ ->
        false
    end
  end

  defp single_action?(_, _), do: false

  # Count references, not just Oban.insert calls. Construction and insertion
  # can live in different helpers, and Oban.Job.new accepts a worker name.
  # Keep multiplicity so a second construction in an approved function fails.
  @doc false
  def verify_worker_references!(mod, definitions, worker) do
    worker_names = [worker, inspect(worker), to_string(worker)]

    references =
      for {key, _, _, clauses} <- definitions,
          {_, _, _, body} <- clauses,
          node <- Macro.prewalker(body),
          node in worker_names or
            match?({{:., _, [Barkpark.Content.ScheduledPublish, :new]}, _, _}, node),
          do: key

    expected =
      case mod do
        ScheduledPublishes -> [schedule: 5, resume: 4, rearm: 1, cancel_job: 1]
        ^worker -> [__opts__: 0]
        __MODULE__ -> [verify_registrations!: 3, verify_schedule!: 1]
        _ -> []
      end

    same!("scheduled worker references in #{inspect(mod)}", references, expected)
  end

  @doc false
  def verify_schedule!(definitions) do
    targets =
      for {{fun, _}, _, _, clauses} <- definitions,
          {_, _, _, body} <- clauses,
          {{:., _, [Oban, op]}, _, args} <- Macro.prewalker(body),
          op in [:insert, :insert!, :insert_all] do
        case args do
          [{{:., _, [worker, :new]}, _, _}] -> {fun, worker}
          _ -> raise "unrecognized scheduled enqueue in #{fun}"
        end
      end

    same!(
      "scheduled enqueue targets",
      targets,
      Enum.map([:schedule, :resume, :rearm], &{&1, ScheduledPublishWorker})
    )

    [{_, worker} | _] = targets
    {_, :def, _, clauses} = List.keyfind(definitions(worker), {:perform, 1}, 0)

    calls =
      for {_, _, _, body} <- clauses,
          {{:., _, [ScheduledPublishes, :run]}, _, [_]} <- Macro.prewalker(body),
          do: :run

    unless calls == [:run],
      do: raise("scheduled worker no longer delegates once to ScheduledPublishes.run/1")

    worker
  end
end
