defmodule BarkparkWeb.WriteRoutesInventory do
  @moduledoc """
  Compile-time registrations behind document actions and scheduled publishing.
  The census runs against a Mix build with debug info, before runtime plugin
  selection. Missing definitions and unfamiliar dispatch shapes fail the gate.
  """

  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Content.Workers.ScheduledPublishWorker
  alias Barkpark.Plugins

  # Even plugins inheriting both empty callbacks need explicit review.
  @empty [
    Plugins.Barkifact,
    Plugins.Bulldocs,
    Plugins.EcosystemPanel,
    Plugins.Forms,
    Plugins.Frt,
    Plugins.Grip,
    Plugins.Indx,
    Plugins.Media,
    Plugins.Pulse,
    Plugins.Quiz,
    Plugins.Scaffy,
    Plugins.Sheets,
    Plugins.Tasks,
    Plugins.Tickets
  ]
  @actions %{
    Plugins.Github => {"github", "github_adopt", :adopt_issue},
    Plugins.OnixEdit => {"onixedit", "publish_to_bokbasen", :publish_to_bokbasen}
  }

  # Other queues (including Bokbasen delivery, covered by its plugin action)
  # are not scheduled draft publishing. Additions AND removals require review.
  @other_workers [
    Barkpark.Audit.ExportWorker,
    Barkpark.Auth.LoginTicketSweeper,
    Barkpark.Auth.PublicReadRotationWorker,
    Barkpark.Auth.RotationRetireWorker,
    Barkpark.Auth.TokenExpiryWarningWorker,
    Barkpark.Auth.TokenSessionSweeper,
    Barkpark.Content.Papers.ChangeEvents.SettleWorker,
    Barkpark.Content.Workers.CancelledScheduleSweeper,
    Barkpark.Content.Workers.DeletedPayloadSweeper,
    Barkpark.Content.Workers.PaperAccessSweeper,
    Barkpark.EdgeProjector.ProjectorWorker,
    Barkpark.EdgeProjector.ReprojectLinkersWorker,
    Barkpark.Idempotency.Sweeper,
    Barkpark.Plugins.Barkifact.PurgeJob,
    Barkpark.Plugins.Github.MirrorJob,
    Barkpark.Plugins.Github.RestripJob,
    Barkpark.Plugins.Github.RetireJob,
    Barkpark.Plugins.Indx.IndexerWorker,
    Barkpark.Plugins.Media.StuckProcessingSweeper,
    Barkpark.Plugins.OnixEdit.Bokbasen.PublishWorker,
    Barkpark.PreviewToken.Sweeper,
    Barkpark.Pulse.SweepWorker,
    Barkpark.Search.Workers.Crystallize,
    Barkpark.Search.Workers.Prune,
    Barkpark.Search.Workers.SearchRefresh,
    Barkpark.Search.Workers.ViewsRollup,
    Barkpark.Sso.FlowSweeper,
    Barkpark.Sso.OidcSecretExpiryWarningWorker,
    Barkpark.Tasks.Compactor,
    Barkpark.Tasks.TtlSweeper,
    Barkpark.Tenancy.Workers.PlaygroundReaper,
    Barkpark.Webhooks.RetryWorker,
    Barkpark.Webhooks.StuckDeliverySweeper,
    Barkpark.Workers.FindabilityPosttest,
    Barkpark.Workers.SearchAnalyticsCrystallize,
    Barkpark.Workers.SearchAnalyticsPrune,
    Barkpark.Workers.Smoke,
    Barkpark.Workers.TagDistribution
  ]

  def discover!(plugins) do
    modules = Application.spec(:barkpark, :modules) || raise "missing :barkpark application"
    {resolvers, workers} = registrations(modules)
    verify_registrations!(plugins, resolvers, workers)
    worker = verify_schedule!(definitions(ScheduledPublishes))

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
          case @actions[mod] do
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
    same!("plugin manifest", registered, @empty ++ Map.keys(@actions))
    # Test builds also compile the sample plugin outside the installed tree.
    fixtures =
      for mod <- resolvers,
          mod == Plugins.Hello,
          String.ends_with?(
            to_string(mod.module_info(:compile)[:source]),
            "/test/support/fixtures/plugins/hello/lib/hello.ex"
          ),
          do: mod

    same!("action resolvers", resolvers, registered ++ fixtures)
    same!("Oban workers", workers, [ScheduledPublishWorker | @other_workers])

    for {mod, {name, _, _}} <- @actions do
      unless %{module: mod, name: name} in plugins, do: raise("renamed plugin #{name}")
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
  def definitions(mod) do
    {:ok, {^mod, [debug_info: {:debug_info_v1, backend, data}]}} =
      :beam_lib.chunks(:code.which(mod), [:debug_info])

    {:ok, %{definitions: definitions}} = backend.debug_info(:elixir_v1, mod, data, [])
    definitions
  end

  @doc false
  def verify_callbacks!(mod, definitions) do
    additive = List.keyfind(definitions, {:action_handlers, 0}, 0)
    resolver = List.keyfind(definitions, {:resolve_action_handlers, 2}, 0)

    valid =
      case @actions[mod] do
        nil ->
          match?({_, :def, _, [{_, [], [], {:%{}, _, []}}]}, additive) and
            default_resolver?(resolver)

        {_, name, _} ->
          match?({_, :def, _, [{_, [], [], {:%{}, _, [{^name, _}]}}]}, additive) and
            single_action?(resolver, name)
      end

    unless valid, do: raise("unreviewed action resolver #{inspect(mod)}")
  end

  # The inherited resolver lifts an empty additive map and ignores context.
  # Reject even a change in the shared macro that starts reading context.
  defp default_resolver?({_, :def, meta, [{_, [_, {var, _, context}], [], body}]}) do
    meta[:context] == Barkpark.Plugin and
      not Enum.any?(Macro.prewalker(body), &match?({^var, _, ^context}, &1))
  end

  defp default_resolver?(_), do: false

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
