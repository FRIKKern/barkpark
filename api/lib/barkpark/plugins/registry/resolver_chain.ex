defmodule Barkpark.Plugins.Registry.ResolverChain do
  @moduledoc """
  The resolver-chain core for `Barkpark.Plugins.Registry`.

  Extracted (Goal modularity-registry) as a behavior-preserving facade split.
  `reduce_resolvers/3` is the single internal driver every collector funnels
  through: it picks plugins via the documented source-of-truth order, then
  threads `prev` through each plugin's resolver call. Module location only,
  NO logic change to resolution semantics or plugin iteration order.

  ## Plugin iteration source of truth

  `reduce_resolvers/3` iterates plugins via this precedence:

    1. `Application.get_env(:barkpark, :plugins, [])` — the explicit
       load-order list per plan §0 Q2, when configured.
    2. Otherwise the GenServer-backed `Registry.all/0`, sorted alphabetically
       by plugin name — the legacy behaviour, preserved so dev/test plugins
       that register without an Application config entry continue to work.

  Whichever source provides the names, each name is resolved to its
  registered entry by `Barkpark.Content.PluginLoadOrder.plugins/3`; an entry
  that is not a registered plugin (an unknown name, a loadable module that
  never registered, a malformed entry) is skipped with a `Logger.warning`
  naming it.
  """

  require Logger

  alias Barkpark.Plugins.Registry

  # Resolver-callback ↔ additive-callback metadata. Used by `reduce_resolvers/3`
  # to know how to lift the additive form when a plugin only exports it, and by
  # `warn_duplicate_forms/0` to flag plugins that define both.
  #
  # Shape: %{resolver_name => {additive_name, additive_arity, additive_default, lift_kind}}
  #   * lift_kind :: :list_concat | :map_merge | :none (no additive lift, identity default)
  @resolver_callbacks %{
    resolve_checkers: {:checkers, 0, [], :list_concat},
    resolve_action_handlers: {:action_handlers, 0, %{}, :map_merge},
    resolve_external_sync_entries: {:external_sync_entries, 0, %{}, :map_merge},
    resolve_codelist_seeders: {:codelist_seeders, 0, [], :list_concat},
    resolve_settings_schema: {:settings_schema, 0, [], :list_concat},
    resolve_top_menu_entries: {:top_menu_entries, 0, [], :list_concat},
    resolve_desk_items: {:desk_items, 1, [], :list_concat},
    resolve_doc_actions: {nil, nil, nil, :none},
    # {nil, nil, nil, :none} — the resolve_doc_actions precedent: NO additive
    # lift. The `__using__` default `resolve_extract_edges/2` provides the lift
    # `prev ++ extract_edges(ctx.doc, ctx)` itself, so the registry threads ONLY
    # the resolver form. The nil additive makes `apply_resolver/8`'s additive
    # branch (guarded `is_atom(additive) and not is_nil(additive)`) and
    # `warn_duplicate_forms/0` (same guard) both skip this entry — so
    # `resolver_is_default_lift?/4` (whose Map.fetch! case has clauses ONLY for
    # :map_merge/[] defaults) is NEVER reached for it.
    resolve_extract_edges: {nil, nil, nil, :none},
    resolve_api_tests: {:api_tests, 0, [], :list_concat},
    resolve_cli_commands: {:cli_commands, 0, [], :list_concat}
  }

  # The three SURFACING collectors (charter Decision 5). Only these skip
  # per-workspace-disabled plugins — and only when `ctx` carries a
  # `:workspace_id`. Lifecycle hooks, content renderers, routes, workers, and
  # capabilities are deliberately NOT filtered: an installed plugin's
  # data-integrity gates and public rendering always run.
  @surfacing_callbacks [:resolve_desk_items, :resolve_top_menu_entries, :resolve_doc_actions]

  # Upper bound on the "is this plugin enabled in some OTHER workspace?" scan
  # (task-e34595f816cd4bd2). The disabled-tab affordance is a courtesy, not a
  # correctness gate, so it is better to under-report on a huge tenant roster
  # than to make every Studio nav render walk it.
  @elsewhere_scan_limit 50

  # ─── Resolver chain core ────────────────────────────────────────────────
  #
  # `reduce_resolvers/3` is the single internal driver every collector funnels
  # through. It picks plugins via the documented source-of-truth order, then
  # threads `prev` through each plugin's resolver call.

  @doc false
  @spec reduce_resolvers(atom(), term(), map()) :: term()
  def reduce_resolvers(callback_name, baseline, ctx) when is_atom(callback_name) do
    {additive, additive_arity, default, lift_kind} =
      Map.fetch!(@resolver_callbacks, callback_name)

    Enum.reduce(enablement_filtered_plugins(callback_name, ctx), baseline, fn entry, prev ->
      apply_resolver(
        entry,
        callback_name,
        additive,
        additive_arity,
        default,
        lift_kind,
        prev,
        ctx
      )
    end)
  end

  # Per-workspace enablement filter (ssp-w1-plugin-enablement; nil-workspace
  # top-menu leak closed snav-w1-gating-determinism). Resolves the ordered
  # plugin list, then — ONLY for a SURFACING callback — drops plugins the
  # effective enablement map does not surface.
  #
  # A workspace_id in `ctx` resolves that workspace's effective map (legacy
  # ssp-w1 behaviour, unchanged). The determinism fix is the NIL-workspace arm,
  # and it is deliberately scoped to the TOP-MENU callback only:
  #
  #   * `:resolve_top_menu_entries` — nav.ex renders `collect_top_menu_entries`
  #     DIRECTLY with NO downstream enablement filter, and the cached snapshot
  #     is computed workspace-less at registration. So on any surface where
  #     `current_workspace` did not resolve (unseeded tenancy;
  #     `layouts/studio.html.heex` passes `workspace_id` only when present) a
  #     nil workspace_id used to return the RAW installed list → every
  #     off-by-default plugin tab leaked (nav entries appearing on some pages,
  #     vanishing on others). Now a nil workspace_id resolves declaration
  #     defaults via `Enablement.effective(nil)` (structure-polish Decision 4 —
  #     bulldocs/sheets/tasks/media on, onixedit/tickets/pulse/frt/github off).
  #
  #   * `:resolve_desk_items` / `:resolve_doc_actions` — KEEP the legacy
  #     nil→unfiltered contract. Their sole consumer, `Barkpark.Structure`,
  #     collects UNFILTERED on purpose (it passes scope nested under `:scope`,
  #     not a top-level `:workspace_id`) and does its OWN per-plugin enablement
  #     tiering in `split_attributed/5` using the workspace's effective map —
  #     including a `gating: :none` resolution mode (PaneBuilder) that must see
  #     EVERY plugin so a disabled plugin's deep link still resolves. Filtering
  #     here would drop a workspace-enabled plugin before Structure could tier
  #     it. Enablement of the desk is structure-polish's turf; we don't touch it.
  #
  # Deadlock-safe on the Registry GenServer registration path
  # (`refresh_snapshot/1` drives `compute_top_menu_entries([], %{})` with
  # `ctx = %{}`): `Enablement.effective(nil)` does NO Repo read
  # (`workspace_overrides(nil) -> %{}`) and reads the plugin list from the
  # `:persistent_term` snapshot (`Registry.all/0`, which `refresh_snapshot/1`
  # installs BEFORE driving the chain), never a `GenServer.call` to self.
  #
  # Non-surfacing callbacks (lifecycle hooks, content renderers, routes,
  # workers, capabilities) are NEVER filtered — an installed plugin's
  # data-integrity gates and public rendering always run — so their returned
  # list stays byte-identical to `load_ordered_plugins/0`.
  @doc false
  def enablement_filtered_plugins(callback_name, ctx) do
    plugins = load_ordered_plugins()

    cond do
      callback_name not in @surfacing_callbacks ->
        plugins

      (workspace_id = ctx_workspace_id(ctx)) != nil ->
        effective = Barkpark.Plugins.Enablement.effective(workspace_id)
        Enum.filter(plugins, &Barkpark.Plugins.Enablement.enabled?(effective, &1.name))

      callback_name == :resolve_top_menu_entries ->
        # Nil/absent workspace on the direct-rendered top menu → declaration
        # defaults, never the raw installed list (the leak this slice closed).
        effective = Barkpark.Plugins.Enablement.effective(nil)
        Enum.filter(plugins, &Barkpark.Plugins.Enablement.enabled?(effective, &1.name))

      true ->
        # Desk items / doc actions on a nil workspace: unfiltered — the consumer
        # (Barkpark.Structure) re-filters by the workspace's effective map.
        plugins
    end
  end

  @doc """
  The action names whose handlers belong to plugins DISABLED in `ctx`'s
  workspace (task-a11fcaa6d46a5fa4). A schema may declare such an action
  (a fixture `volume` declares OnixEdit's `publish_to_bokbasen`), but where the
  plugin is off the action is neither listed nor dispatched:
  `StudioLive.DocActions` drops these names from the doc-action list and
  refuses them at dispatch. Handler resolution itself stays unfiltered (a
  non-surfacing callback), so this is the one place that answers "is this
  action's plugin on here?". No workspace in `ctx` → `MapSet.new()`, the same
  nil→unfiltered contract `:resolve_doc_actions` keeps.
  """
  @spec disabled_action_names(map()) :: MapSet.t(String.t())
  def disabled_action_names(ctx) do
    case ctx_workspace_id(ctx) do
      nil ->
        MapSet.new()

      workspace_id ->
        effective = Barkpark.Plugins.Enablement.effective(workspace_id)

        {additive, arity, default, lift} =
          Map.fetch!(@resolver_callbacks, :resolve_action_handlers)

        load_ordered_plugins()
        |> Enum.reject(&Barkpark.Plugins.Enablement.enabled?(effective, &1.name))
        |> Enum.flat_map(fn entry ->
          entry
          |> apply_resolver(:resolve_action_handlers, additive, arity, default, lift, %{}, ctx)
          |> Map.keys()
        end)
        |> MapSet.new()
    end
  end

  defp ctx_workspace_id(ctx) when is_map(ctx) do
    case Map.get(ctx, :workspace_id) do
      id when is_binary(id) and id != "" -> id
      _ -> nil
    end
  end

  defp ctx_workspace_id(_), do: nil

  # Resolve the in-order list of registered plugin entries, source of truth
  # documented in the moduledoc. Application config wins when set; otherwise
  # fall back to alphabetical-by-name over the GenServer state (legacy).
  @doc false
  def load_ordered_plugins do
    case Application.get_env(:barkpark, :plugins, []) do
      [] ->
        Registry.all() |> Enum.sort_by(& &1.name)

      configured when is_list(configured) ->
        # Resolve names against the snapshot-backed `all/0`, NOT the
        # GenServer-backed `lookup/1`. `refresh_snapshot/1` installs the new
        # plugin list into `:persistent_term` BEFORE driving the resolver chain,
        # so `all/0` returns ground truth here WITHOUT a GenServer.call. That is
        # load-bearing: this branch runs INSIDE the Registry process during
        # `register/2`, and routing through `lookup/1` (a `GenServer.call` to
        # self) deadlocks the registry — "process attempted to call itself" — on
        # any boot with `:barkpark, :plugins` configured (e.g. BARKPARK_PLUGINS).
        #
        # Entries are interpreted by `Barkpark.Content.PluginLoadOrder.plugins/3`
        # (task-3fbd48182b1d35ea): this is a plugin-RECORD reader, so a loadable
        # module that is not registered is skipped — and, like every other
        # skipped entry, logged by name at warning level (it was a `debug` line,
        # invisible at the default level, before).
        #
        # Quiet INSIDE the Registry process: there this runs from
        # `refresh_snapshot/1` mid-registration, and with a configured
        # `BARKPARK_PLUGINS="a,b"` boot, "b" is simply not registered YET while
        # "a" registers. Every other caller warns.
        Barkpark.Content.PluginLoadOrder.plugins(configured, Registry.all(), __MODULE__,
          warn: self() != Process.whereis(Registry)
        )
    end
  end

  # Per-plugin resolver dispatch. Three paths:
  #
  #   1. Plugin overrode `resolve_X/2`  →  call it directly.
  #   2. Plugin only exports the additive form  →  call it and lift into the
  #      resolver shape (concat for lists, Map.merge for maps).
  #   3. Plugin exports neither  →  return prev unchanged.
  #
  # Path 1 covers `use Barkpark.Plugin` plugins (whose `__using__` ships a
  # default `resolve_X/2` that already does the additive lift internally) AND
  # plugins that explicitly override the resolver to mutate.
  #
  # Path 2 covers bare test fakes that define just `top_menu_entries/0`
  # without `use Barkpark.Plugin`. These never hit path 1 because the
  # `__using__` macro is the only thing that exports `resolve_X/2` by default.
  defp apply_resolver(
         entry,
         resolver,
         additive,
         additive_arity,
         default,
         lift_kind,
         prev,
         ctx
       ) do
    mod = entry.module

    cond do
      not Code.ensure_loaded?(mod) ->
        prev

      function_exported?(mod, resolver, 2) ->
        safe_resolver_call(mod, resolver, prev, ctx)

      is_atom(additive) and not is_nil(additive) and is_integer(additive_arity) and
          function_exported?(mod, additive, additive_arity) ->
        result =
          if additive_arity == 0 do
            safe_call(mod, additive, [], default)
          else
            # Only `desk_items/1` has arity 1 today; the arg is dataset.
            dataset = Map.get(ctx, :dataset, "production")
            safe_call(mod, additive, [dataset], default)
          end

        lift(prev, result, lift_kind)

      true ->
        prev
    end
  end

  defp safe_resolver_call(module, resolver, prev, ctx) do
    try do
      apply(module, resolver, [prev, ctx])
    rescue
      e ->
        Logger.warning(
          "Barkpark.Plugins.Registry: #{inspect(module)}.#{resolver}/2 raised — " <>
            Exception.message(e)
        )

        prev
    catch
      kind, reason ->
        Logger.warning(
          "Barkpark.Plugins.Registry: #{inspect(module)}.#{resolver}/2 threw " <>
            "#{kind} #{inspect(reason)}"
        )

        prev
    end
  end

  defp lift(prev, result, :list_concat) when is_list(prev) and is_list(result),
    do: prev ++ result

  defp lift(prev, result, :map_merge) when is_map(prev) and is_map(result),
    do: Map.merge(prev, result)

  # Defensive: a misbehaving additive return falls through to prev so a
  # malformed plugin can't corrupt the accumulator.
  defp lift(prev, _result, _lift_kind), do: prev

  # ─── Attributed desk-item compute (ssp-w1-plugin-enablement) ────────────
  #
  # `collect_desk_items_attributed/2` returns the host baseline and each
  # ENABLED plugin's own desk nodes, keyed by plugin name, so the tiered-tree
  # builder can slot every plugin's tree under the "Plugins" node (or promote
  # it per placement). Attribution is per-plugin: each plugin's resolver runs
  # against an EMPTY `prev`, yielding exactly that plugin's contribution — the
  # `use Barkpark.Plugin` default `resolve_desk_items([], ctx)` returns
  # `desk_items(dataset)`. The enablement filter is applied via
  # `enablement_filtered_plugins/2`, so a workspace-disabled plugin never
  # appears. Plugins that contribute nothing are dropped.
  #
  # The chained `collect_desk_items/1` is UNCHANGED and stays byte-identical
  # for the all-enabled case — this is a separate, additive entry point.
  @doc false
  @spec collect_desk_items_attributed([term()], map()) ::
          %{host: [term()], plugins: [{String.t(), [term()]}]}
  def collect_desk_items_attributed(baseline, ctx) do
    {additive, additive_arity, default, lift_kind} =
      Map.fetch!(@resolver_callbacks, :resolve_desk_items)

    plugin_groups =
      for entry <- enablement_filtered_plugins(:resolve_desk_items, ctx),
          nodes =
            apply_resolver(
              entry,
              :resolve_desk_items,
              additive,
              additive_arity,
              default,
              lift_kind,
              [],
              ctx
            ),
          is_list(nodes) and nodes != [] do
        {entry.name, nodes}
      end

    %{host: baseline, plugins: plugin_groups}
  end

  # ─── Top-menu compute ───────────────────────────────────────────────────

  # Top-menu collection adds normalisation + sort on top of the bare chain
  # so plugin-supplied entries get a stable `:order` default and the final
  # output is sorted by `{order, label}` regardless of registration order.
  @doc false
  def compute_top_menu_entries(baseline, ctx) do
    surfaced =
      :resolve_top_menu_entries
      |> reduce_resolvers(baseline, ctx)
      |> Enum.map(&normalize_top_menu_entry/1)

    (surfaced ++ disabled_top_menu_entries(ctx))
    |> Enum.sort_by(fn e -> {e.order, e.label} end)
  end

  defp normalize_top_menu_entry(entry) when is_map(entry) do
    %{
      label: to_string(entry[:label] || entry["label"] || ""),
      path: to_string(entry[:path] || entry["path"] || "/"),
      icon: entry[:icon] || entry["icon"],
      order: entry[:order] || entry["order"] || 100,
      active_when: entry[:active_when] || entry["active_when"],
      # The disabled signal the surfacing filter used to destroy. Every entry
      # carries the pair so nav.ex reads ONE shape: an entry the current
      # workspace surfaces is `disabled: false, reason: nil`; a
      # disabled-here-but-enabled-elsewhere entry carries `true` + the
      # human sentence naming the workspace that DOES enable it.
      disabled: false,
      reason: nil,
      # task-aa4f50a406951fae: `enabled_in` carries the SAME fact `reason`
      # composes into a sentence, as data — nil here, the enabling
      # workspace's label on the disabled-elsewhere arm below. Always
      # present, same invariant as disabled/reason, so a translating reader
      # never has to branch on whether the key exists.
      enabled_in: nil
    }
    |> then(fn tab ->
      if entry[:desk_tool?] == true or entry["desk_tool?"] == true,
        do: Map.put(tab, :desk_tool?, true),
        else: tab
    end)
  end

  # ─── Disabled-but-enabled-elsewhere top-menu entries ────────────────────
  #
  # task-e34595f816cd4bd2. `enablement_filtered_plugins/2` DROPS a plugin the
  # current workspace does not surface, so its tab used to VANISH — which
  # reads as a broken app, not a scoping decision. This adds the entries back
  # in an explicit disabled state, for exactly one population:
  #
  #   * the plugin is NOT surfaced by the current workspace, AND
  #   * some OTHER workspace DOES surface it (its override says enabled, or
  #     it has no override there and its declaration default is enabled).
  #
  # DELIBERATE SCOPE (the row is about "enabled elsewhere"):
  #
  #   * A plugin disabled EVERYWHERE — the off-by-default roster
  #     (onixedit/tickets/pulse/frt/github) on a stock install — still
  #     vanishes. Nothing is "missing" for the user to be confused about, and
  #     surfacing five permanently-dead tabs would undo the leak fix
  #     (snav-w1-gating-determinism).
  #   * A ctx with NO `:workspace_id` produces NOTHING. That keeps the
  #     registration path (`refresh_snapshot/1` drives `ctx = %{}`) and the
  #     cached workspace-less snapshot byte-identical, and — load-bearing —
  #     Repo-free: the "enabled elsewhere" predicate is the only Repo read in
  #     this chain beyond `Enablement.effective/1`, and it never runs there.
  #   * Routing is untouched: a disabled plugin's deep link still resolves
  #     (non-surfacing callbacks were never filtered).
  #
  # Fails CLOSED: any raise/throw/exit resolves to `[]` — i.e. exactly
  # today's vanish behaviour — so a DB hiccup can never break the top bar.
  @doc false
  @spec disabled_top_menu_entries(map()) :: [map()]
  def disabled_top_menu_entries(ctx) do
    case ctx_workspace_id(ctx) do
      nil -> []
      workspace_id -> do_disabled_top_menu_entries(workspace_id, ctx)
    end
  rescue
    _ -> []
  catch
    _, _ -> []
  end

  defp do_disabled_top_menu_entries(workspace_id, ctx) do
    effective = Barkpark.Plugins.Enablement.effective(workspace_id)

    hidden =
      load_ordered_plugins()
      |> Enum.reject(&Barkpark.Plugins.Enablement.enabled?(effective, &1.name))

    case hidden do
      [] ->
        []

      hidden ->
        elsewhere = enabled_elsewhere(Enum.map(hidden, & &1.name), workspace_id)

        {additive, additive_arity, default, lift_kind} =
          Map.fetch!(@resolver_callbacks, :resolve_top_menu_entries)

        for entry <- hidden,
            workspace_label = Map.get(elsewhere, entry.name),
            is_binary(workspace_label),
            raw <-
              entry
              |> apply_resolver(
                :resolve_top_menu_entries,
                additive,
                additive_arity,
                default,
                lift_kind,
                [],
                ctx
              )
              |> List.wrap(),
            is_map(raw) do
          raw
          |> normalize_top_menu_entry()
          |> Map.merge(%{
            disabled: true,
            # task-aa4f50a406951fae: `reason` stays a finished English sentence
            # (kept one release for any reader still on it, additive-only
            # change) — `enabled_in` carries the SAME fact as data, so a
            # translating reader (Studio's nav.ex) can compose its own
            # sentence instead of displaying this one verbatim.
            reason: "Disabled in this workspace — enabled in #{workspace_label}",
            enabled_in: workspace_label
          })
        end
    end
  end

  # For each hidden plugin name, the label of the FIRST other workspace that
  # surfaces it (nil/absent when none does). One `list_workspaces/0` read per
  # collect, never per plugin; bounded by @elsewhere_scan_limit so a large
  # tenant roster cannot turn a nav render into an unbounded scan.
  defp enabled_elsewhere(hidden_names, workspace_id) do
    defaults = Barkpark.Plugins.Enablement.effective(nil)

    others =
      Barkpark.Tenancy.list_workspaces()
      |> Enum.reject(&(&1.id == workspace_id))
      |> Enum.take(@elsewhere_scan_limit)
      |> Enum.map(&{&1.name || &1.slug, Barkpark.Tenancy.workspace_plugin_settings(&1)})

    for name <- hidden_names,
        label =
          Enum.find_value(others, fn {label, overrides} ->
            if enabled_in_overrides?(overrides, defaults, name), do: label
          end),
        is_binary(label),
        into: %{} do
      {name, label}
    end
  end

  # One workspace's verdict on one plugin: its override when the override
  # carries a boolean `enabled`, else the declaration default. Mirrors
  # `Enablement.effective/1`'s merge for the single field we need, without a
  # per-workspace `effective/1` (which would be one Repo.get each).
  defp enabled_in_overrides?(overrides, defaults, name) when is_map(overrides) do
    case override_enabled_flag(Map.get(overrides, name)) do
      flag when is_boolean(flag) -> flag
      _ -> Barkpark.Plugins.Enablement.enabled?(defaults, name)
    end
  end

  defp enabled_in_overrides?(_overrides, defaults, name),
    do: Barkpark.Plugins.Enablement.enabled?(defaults, name)

  defp override_enabled_flag(override) when is_map(override) do
    case Map.fetch(override, "enabled") do
      {:ok, flag} -> flag
      :error -> Map.get(override, :enabled)
    end
  end

  defp override_enabled_flag(_), do: nil

  # ─── Duplicate-form warning ─────────────────────────────────────────────

  @doc """
  Iterate registered plugins; for each (plugin, resolver-callback) pair
  where the plugin exports BOTH the resolver and the additive form, log
  one `Logger.warning` line naming the plugin and callback. The resolver
  always wins — this warning exists to nudge plugin authors toward
  removing the dead additive code.

  Idempotent and cheap (read-only loop). Called from `Registry.init/1` after
  the first discovery sweep, and again on every `register/2` so a runtime
  addition gets flagged.
  """
  @spec warn_duplicate_forms() :: :ok
  def warn_duplicate_forms do
    for entry <- Registry.all() do
      mod = entry.module

      if Code.ensure_loaded?(mod) do
        for {resolver, {additive, additive_arity, _default, _lift}} <- @resolver_callbacks,
            is_atom(additive) and not is_nil(additive) and is_integer(additive_arity),
            function_exported?(mod, resolver, 2),
            function_exported?(mod, additive, additive_arity) do
          # Only flag when the plugin has OVERRIDDEN the resolver — the
          # `use Barkpark.Plugin` default exports `resolve_X/2` for every
          # plugin, so a bare `function_exported?` check would warn on every
          # plugin that uses the additive form. Compare bytecode equality
          # against the additive lift: if the resolver is the synthesised
          # default, skip the warning.
          unless resolver_is_default_lift?(mod, resolver, additive, additive_arity) do
            Logger.warning(
              "Barkpark.Plugins.Registry: plugin #{entry.name} defines both " <>
                "#{resolver}/2 and #{additive}/#{additive_arity} — preferring resolver"
            )
          end
        end
      end
    end

    :ok
  end

  # Check whether the plugin's `resolve_X/2` is the macro-injected default
  # lift supplied by `Barkpark.Plugin.__using__/1`. This is deliberately a
  # BEHAVIORAL fingerprint, not a static check: `__using__/1` injects a
  # default `resolve_X/2` for EVERY plugin, so `function_exported?` cannot
  # distinguish an author override from the injected default — they're both
  # exported functions. There is no AST at runtime to inspect either. The
  # only signal left is to RUN the callbacks and compare results: call the
  # additive form and the resolver with a known empty `prev` + ctx, then test
  # whether the resolver returned exactly `prev ++ additive_result` (lists) or
  # `Map.merge(prev, additive_result)` (maps). Equal → it's the default lift,
  # no warning. Different → the author overrode it, warn.
  #
  # This runs ONCE per plugin at registration (from `warn_duplicate_forms/0`),
  # not on any hot path. It relies on the additive callbacks being
  # side-effect-free pure data returns — which the plugin contract requires —
  # since invoking them here for the fingerprint must be safe to repeat.
  #
  # Avoids false positives on the wide ecosystem of plugins that legitimately
  # use only the additive form.
  defp resolver_is_default_lift?(module, resolver, additive, additive_arity) do
    {empty_prev, ctx} =
      case Map.fetch!(@resolver_callbacks, resolver) do
        {_, _, %{} = empty, :map_merge} -> {empty, %{dataset: "production"}}
        {_, _, [], _} -> {[], %{dataset: "production"}}
      end

    try do
      additive_result =
        if additive_arity == 0 do
          apply(module, additive, [])
        else
          apply(module, additive, ["production"])
        end

      resolver_result = apply(module, resolver, [empty_prev, ctx])

      expected =
        cond do
          is_list(empty_prev) and is_list(additive_result) ->
            empty_prev ++ additive_result

          is_map(empty_prev) and is_map(additive_result) ->
            Map.merge(empty_prev, additive_result)

          true ->
            :not_a_default_lift
        end

      expected != :not_a_default_lift and fingerprint_equal?(resolver_result, expected)
    rescue
      _ -> false
    catch
      _, _ -> false
    end
  end

  # Regex sigils compile a fresh `:re_pattern` reference each time the
  # additive callback runs. Two semantically identical entries therefore fail
  # raw term equality even though the default resolver returned precisely the
  # additive lift. Normalize only that runtime artifact; every other value
  # keeps ordinary structural equality semantics.
  defp fingerprint_equal?(left, right),
    do: normalize_regex_fingerprint(left) == normalize_regex_fingerprint(right)

  defp normalize_regex_fingerprint(%Regex{} = regex),
    do: {:regex, regex.source, regex.opts}

  defp normalize_regex_fingerprint(value) when is_list(value),
    do: Enum.map(value, &normalize_regex_fingerprint/1)

  defp normalize_regex_fingerprint(value) when is_map(value) do
    Map.new(value, fn {key, item} ->
      {normalize_regex_fingerprint(key), normalize_regex_fingerprint(item)}
    end)
  end

  defp normalize_regex_fingerprint(value) when is_tuple(value) do
    value
    |> Tuple.to_list()
    |> Enum.map(&normalize_regex_fingerprint/1)
    |> List.to_tuple()
  end

  defp normalize_regex_fingerprint(value), do: value

  # Invoke `module.function(args)` only when exported. Errors / non-export
  # fall back to the supplied default. Centralised so all collectors share
  # the same defensive shape.
  @doc false
  def safe_call(module, fun, args, default) do
    try do
      if Code.ensure_loaded?(module) and function_exported?(module, fun, length(args)) do
        apply(module, fun, args)
      else
        default
      end
    rescue
      e ->
        Logger.warning(
          "Barkpark.Plugins.Registry: #{inspect(module)}.#{fun}/#{length(args)} raised — " <>
            Exception.message(e)
        )

        default
    end
  end
end
