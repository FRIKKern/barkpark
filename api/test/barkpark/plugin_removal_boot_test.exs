defmodule Barkpark.Plugins.Quiz.PlantedLeftover do
  @moduledoc false
  # A process in the Quiz namespace, started by hand to prove the check below
  # sees a leftover. Never started outside that one test.
  use Agent
  def start_link(_), do: Agent.start_link(fn -> :planted end, name: __MODULE__)
end

defmodule Barkpark.PluginRemovalBootTest do
  @moduledoc """
  Plugin test 4: switching a plugin off leaves nothing (docs/contracts/product-era.md,
  decision 0020). It answers #3516: nothing booted core with one plugin removed
  at a time.

  For each plugin in `priv/plugins/*/plugin.json` the case boots `:barkpark`
  with every OTHER plugin on (the `BARKPARK_PLUGINS` load order) and lists what
  of the removed plugin is still there:

    * `registered`: the plugin registry still holds it.
    * `route`: a router route to its modules answers. A route `plugin_routes/1`
      emitted is checked through the kill-switch guard; a route wired by hand
      always answers.
    * `socket`: an endpoint socket of its module or path is mounted.
    * `process`: a process in the supervision tree runs one of its modules.
    * `cron` and `queue`: an Oban cron entry runs its worker, or a queue it
      declares or that carries its name, in the options the app started Oban
      with.
    * `tab`: a desk item or top-menu entry of it is offered.

  Who owns what is `Barkpark.CoreBoundary` (test/support/core_boundary.ex).

  The same detector runs first with every plugin on, and must see each plugin
  there, so an empty "left" list is a measurement and not a blind spot.

  `@clean` is the step's matrix: those plugins must leave nothing. The others
  are held to `@known_leftovers`, which may only shrink: a new leftover fails,
  and a plugin whose leftovers are gone is printed so it can join `@clean`.

  Excluded from the default `mix test`: it restarts the app once per plugin.
  The nightly runs it (elixir-nightly.yml) and writes the table to the job
  summary through `BARKPARK_PLUGIN_BOOT_SUMMARY`. Run it on purpose, all
  plugins or a few:

      mix test --only plugin_removal_boot test/barkpark/plugin_removal_boot_test.exs
      BARKPARK_PLUGIN_BOOT_ONLY=pulse,quiz,forms mix test --only plugin_removal_boot test/barkpark/plugin_removal_boot_test.exs
  """

  use ExUnit.Case, async: false

  alias Barkpark.CoreBoundary
  alias Barkpark.Plugins.Registry
  alias BarkparkWeb.Plugs.PluginRouteGuard

  @moduletag :plugin_removal_boot
  @moduletag :capture_log
  @moduletag timeout: 900_000

  # The step's matrix (plan-v2 step 2.2): removed alone, each leaves nothing.
  @clean ~w(barkifact ecosystem_panel forms frt grip media scaffy tickets)

  # What the rest leave today. The cuts in steps 2.2a-2.2c shrink this list.
  # Measured at origin/main f87f84a62 (2026-12-11).
  @known_leftovers %{
    # The Paperflow and workspace paper routes are wired by hand (step 2.2a).
    "bulldocs" => [
      {"route", "GET /v1/paperflow/intents"},
      {"route", "GET /w/:workspace_slug/p/:project_slug/d/:dataset/papers/:slug/source"},
      {"route", "GET /w/:workspace_slug/p/:project_slug/papers/:slug"},
      {"route", "GET /w/:workspace_slug/p/:project_slug/papers/:slug/email"},
      {"route", "GET /w/:workspace_slug/p/:project_slug/papers/:slug/source"},
      {"route", "POST /v1/paperflow/intents/:id/processed"},
      {"route", "POST /v1/paperflow/papers"},
      {"route", "POST /v1/paperflow/papers/:slug/ops"}
    ],
    # Queues configured in config.exs, not by the plugin (step 2.2c).
    "github" => [{"queue", "github_mirror"}],
    "onixedit" => [{"queue", "bokbasen"}],
    # Sockets wired into endpoint.ex by hand (step 2.2b).
    "pulse" => [{"socket", "/v1/plugins/pulse/socket"}],
    "quiz" => [{"socket", "/quiz"}],
    # The Sheets session runtime is a static child of application.ex.
    "sheets" => [
      {"process", "Barkpark.Plugins.Sheets.Session.ReplayRing"},
      {"process", "Barkpark.Plugins.Sheets.SessionRegistry"},
      {"process", "Barkpark.Plugins.Sheets.SessionSupervisor"},
      {"process", "Barkpark.Plugins.Sheets.Supervisor"}
    ],
    # Queues in config.exs, and the /v1/graph routes core serves through the
    # Tasks controller.
    "tasks" => [
      {"queue", "tasks_compact"},
      {"queue", "tasks_ttl"},
      {"route", "GET /v1/graph"},
      {"route", "GET /v1/graph/:id"},
      {"route", "GET /v1/graph/:id/tasks"},
      {"route", "GET /v1/graph/dangling"},
      {"route", "GET /v1/graph/orphans"}
    ]
  }

  # Queues named after a word other than the plugin's own.
  @queue_aliases %{"onixedit" => ["bokbasen"]}

  @snapshot_keys [{Barkpark.Plugins.Registry, :snapshot}]

  setup_all do
    prior = Barkpark.PluginEnv.capture()

    on_exit(fn ->
      Application.stop(:barkpark)
      Barkpark.PluginEnv.restore(prior)
      Enum.each(@snapshot_keys, &:persistent_term.erase/1)
      {:ok, _} = Application.ensure_all_started(:barkpark)
      Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, :manual)
    end)

    plugins = CoreBoundary.plugins()
    assert plugins != [], "no plugin manifests under priv/plugins: nothing to remove"

    # A renamed or removed plugin must not drop out of the matrix unseen.
    unknown = (@clean ++ Map.keys(@known_leftovers)) -- Enum.map(plugins, & &1.name)

    assert unknown == [],
           "@clean or @known_leftovers names no plugin in priv/plugins: #{Enum.join(unknown, ", ")}"

    {:ok, plugins: plugins, static: static_surface(plugins)}
  end

  test "core boots with each plugin removed, and nothing of it is left", %{
    plugins: plugins,
    static: static
  } do
    names = Enum.map(plugins, & &1.name)
    selected = selected(plugins)

    boot!(names)
    on = Map.new(selected, &{&1.name, footprint(&1, static)})

    results =
      for p <- selected do
        boot!(names -- [p.name])
        {p.name, footprint(p, static)}
      end

    write_summary(on, results)

    blind = for {name, seen} <- on, seen == [], do: name

    assert blind == [],
           "with every plugin on, the detector saw nothing of: #{Enum.join(blind, ", ")}"

    failures =
      Enum.flat_map(results, fn {name, left} ->
        allowed = if name in @clean, do: [], else: Map.get(@known_leftovers, name, [])

        case left -- allowed do
          [] -> []
          extra -> ["#{name}: " <> Enum.map_join(extra, "; ", &item_text/1)]
        end
      end)

    assert failures == [],
           "removing a plugin left something of it:\n  " <> Enum.join(failures, "\n  ")
  end

  test "a planted leftover is reported", %{plugins: plugins, static: static} do
    quiz =
      Enum.find(plugins, &(&1.name == "quiz")) ||
        flunk("the quiz plugin is gone; plant in another")

    boot!(Enum.map(plugins, & &1.name) -- ["quiz"])

    {:ok, _} = Supervisor.start_child(Barkpark.Supervisor, Barkpark.Plugins.Quiz.PlantedLeftover)

    try do
      assert {"process", "Barkpark.Plugins.Quiz.PlantedLeftover"} in footprint(quiz, static)
    after
      Supervisor.terminate_child(Barkpark.Supervisor, Barkpark.Plugins.Quiz.PlantedLeftover)
      Supervisor.delete_child(Barkpark.Supervisor, Barkpark.Plugins.Quiz.PlantedLeftover)
    end
  end

  # ── Booting ───────────────────────────────────────────────────────────

  defp selected(plugins) do
    case System.get_env("BARKPARK_PLUGIN_BOOT_ONLY") do
      blank when blank in [nil, ""] ->
        plugins

      only ->
        wanted = only |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
        unknown = wanted -- Enum.map(plugins, & &1.name)

        assert unknown == [],
               "BARKPARK_PLUGIN_BOOT_ONLY names no plugin: #{Enum.join(unknown, ", ")}"

        Enum.filter(plugins, &(&1.name in wanted))
    end
  end

  defp boot!(order) do
    Application.stop(:barkpark)
    Barkpark.PluginEnv.put!(order)
    Enum.each(@snapshot_keys, &:persistent_term.erase/1)
    {:ok, _} = Application.ensure_all_started(:barkpark)

    Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, :manual)
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Barkpark.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, {:shared, self()})
    wait_for_post_boot_tasks(System.monotonic_time(:millisecond) + 10_000)
  end

  # The post-boot registry Task registers plugins asynchronously; read only
  # after it has finished.
  defp wait_for_post_boot_tasks(deadline) do
    cond do
      Task.Supervisor.children(Barkpark.TaskSupervisor) == [] ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("the post-boot tasks did not finish in 10 s")

      true ->
        Process.sleep(25) && wait_for_post_boot_tasks(deadline)
    end
  end

  # ── What of a plugin is there ─────────────────────────────────────────

  # Compiled in, so read once: routes and sockets with their owners, and the
  # modules each plugin's own callbacks name.
  defp static_surface(plugins) do
    names = Enum.map(plugins, & &1.name)
    spec_owners = CoreBoundary.route_spec_owners()

    routes =
      for route <- BarkparkWeb.Router.__routes__(),
          target = route_target(route),
          owner =
            spec_owners[target] || CoreBoundary.module_owner(target) ||
              CoreBoundary.plugins_path_owner(route.path, names) do
        stamp =
          Map.get(
            CoreBoundary.route_private(BarkparkWeb.Router, route),
            PluginRouteGuard.private_key()
          )

        %{
          owner: owner,
          text: "#{route.verb |> to_string() |> String.upcase()} #{route.path}",
          stamp: stamp
        }
      end

    sockets =
      for {path, mod, _} <- BarkparkWeb.Endpoint.__sockets__(),
          owner = CoreBoundary.module_owner(mod) || CoreBoundary.path_owner(path, names),
          do: %{owner: owner, text: path}

    declared = Map.new(plugins, &{&1.name, declared_modules(&1.module)})

    queues =
      Map.new(plugins, fn p ->
        {p.name, call(p.module, :oban_queues, []) |> Enum.map(&queue_name/1) |> MapSet.new()}
      end)

    %{routes: routes, sockets: sockets, declared: declared, queues: queues, names: names}
  end

  defp route_target(%{metadata: %{phoenix_live_view: {mod, _, _, _}}}), do: mod
  defp route_target(%{plug: plug}), do: plug

  defp declared_modules(mod) do
    workers = call(mod, :register_workers, [%{phase: :boot}]) |> Enum.flat_map(&child_names/1)
    cron = call(mod, :oban_crontab, []) |> Enum.map(&elem(&1, 1))

    routes =
      for s <- PluginRouteGuard.scopes(),
          spec <- call(mod, :register_routes, [%{scope: s, phase: :compile}]),
          do: elem(spec, 2)

    [mod | workers ++ cron ++ routes] |> Enum.filter(&app_atom?/1) |> MapSet.new()
  end

  # A generic module such as `Registry` or `DynamicSupervisor` is not the
  # plugin's; the name it registers under is. Keep plain names and our modules.
  defp app_atom?(a) when is_atom(a) and not is_nil(a) do
    not Code.ensure_loaded?(a) or match?("lib/" <> _, CoreBoundary.module_file(a)) or
      match?("priv/" <> _, CoreBoundary.module_file(a))
  end

  defp app_atom?(_), do: false

  defp call(mod, fun, args) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, fun, length(args)) do
      case apply(mod, fun, args) do
        list when is_list(list) -> Enum.filter(list, &(is_atom(&1) or is_tuple(&1) or is_map(&1)))
        _ -> []
      end
    else
      []
    end
  rescue
    _ -> []
  end

  defp queue_name({name, _}), do: name
  defp queue_name(name), do: name

  defp child_names(%{id: id, start: {m, _, _}}), do: [id, m]
  defp child_names(%{start: {m, _, _}}), do: [m]

  defp child_names({m, opts}) when is_atom(m) and is_list(opts),
    do: [m | if(Keyword.keyword?(opts), do: [opts[:name]], else: [])]

  defp child_names({m, _}) when is_atom(m), do: [m]
  defp child_names(m) when is_atom(m), do: [m]
  defp child_names(_), do: []

  defp owns?(p, static, atom) when is_atom(atom) and not is_nil(atom) do
    s = Atom.to_string(atom)
    ns = Atom.to_string(p.module)

    atom == p.module or String.starts_with?(s, ns <> ".") or
      MapSet.member?(static.declared[p.name], atom) or
      CoreBoundary.module_owner(atom) == p.name
  end

  defp owns?(_, _, _), do: false

  defp footprint(p, static) do
    Enum.sort(
      registered(p) ++
        routes(p, static) ++
        Enum.map(Enum.filter(static.sockets, &(&1.owner == p.name)), &{"socket", &1.text}) ++
        processes(p, static) ++ cron(p, static) ++ queues(p, static) ++ tabs(p, static)
    )
  end

  defp registered(p) do
    case Registry.lookup(p.name) do
      {:ok, _} -> [{"registered", p.name}]
      _ -> []
    end
  end

  # A stamped route answers only while the guard lets it through.
  defp routes(p, static) do
    for r <- static.routes,
        r.owner == p.name,
        answers?(r.stamp),
        uniq: true,
        do: {"route", r.text}
  end

  defp answers?(nil), do: true

  defp answers?(stamp) do
    conn =
      Plug.Test.conn(:get, "/") |> Plug.Conn.put_private(PluginRouteGuard.private_key(), stamp)

    PluginRouteGuard.call(conn, [])
    true
  rescue
    Phoenix.Router.NoRouteError -> false
  end

  defp processes(p, static) do
    Barkpark.Supervisor
    |> tree_names()
    |> Enum.filter(&owns?(p, static, &1))
    |> Enum.uniq()
    |> Enum.map(&{"process", inspect(&1)})
  end

  defp tree_names(sup) do
    children =
      try do
        Supervisor.which_children(sup)
      catch
        :exit, _ -> []
      end

    Enum.flat_map(children, fn {id, pid, type, mods} ->
      name = if is_pid(pid), do: registered_name(pid), else: nil
      # A partitioned Registry's partitions carry the scheduler count in
      # their names; the Registry itself is the row.
      own =
        Enum.filter([id, name | List.wrap(mods)], fn a ->
          is_atom(a) and a not in [nil, :dynamic] and
            not Regex.match?(~r/\.PIDPartition\d+$/, Atom.to_string(a))
        end)

      if type == :supervisor and is_pid(pid), do: own ++ tree_names(pid), else: own
    end)
  end

  defp registered_name(pid) do
    case Process.info(pid, :registered_name) do
      {:registered_name, name} when is_atom(name) -> name
      _ -> nil
    end
  end

  # What application.ex handed the Oban child at this boot: the host config
  # with every plugin's crontab (and queues, once plugins declare them) merged
  # in. Not `Oban.config/1` and not the app env: `testing: :manual` empties
  # Oban's own :queues and :plugins, and the app env never holds what a
  # plugin adds, so either would see a fake cut as a clean one.
  defp oban_opts do
    case :supervisor.get_childspec(Barkpark.Supervisor, Oban) do
      {:ok, %{start: {_, _, [opts]}}} when is_list(opts) ->
        opts

      other ->
        flunk(
          "no Oban child in Barkpark.Supervisor to read cron and queues from: #{inspect(other)}"
        )
    end
  end

  defp cron(p, static) do
    crontab =
      oban_opts()
      |> Keyword.get(:plugins, [])
      |> List.wrap()
      |> Enum.flat_map(fn
        {Oban.Plugins.Cron, opts} -> Keyword.get(opts, :crontab, [])
        _ -> []
      end)

    for entry <- crontab,
        owns?(p, static, elem(entry, 1)),
        uniq: true do
      {"cron", inspect(elem(entry, 1))}
    end
  end

  # A queue is the plugin's when its own `oban_queues/0` names it, or when its
  # name is the plugin's word (`github`, `github_mirror`).
  defp queues(p, static) do
    words = [p.name | Map.get(@queue_aliases, p.name, [])]
    declared = static.queues[p.name]

    queues =
      case Keyword.get(oban_opts(), :queues, []) do
        list when is_list(list) -> list
        _ -> []
      end

    for {queue, _} <- queues,
        q = Atom.to_string(queue),
        MapSet.member?(declared, queue) or
          Enum.any?(words, &(q == &1 or String.starts_with?(q, &1 <> "_"))) do
      {"queue", q}
    end
  end

  defp tabs(p, static) do
    %{plugins: groups} = Registry.collect_desk_items_attributed(ctx: %{dataset: "production"})

    desk =
      for {name, nodes} <- groups,
          name == p.name,
          node <- nodes,
          do: {"tab", "desk: #{node[:label] || inspect(node)}"}

    menu =
      for entry <- Registry.collect_top_menu_entries(),
          CoreBoundary.path_owner(entry[:path] || "", static.names) == p.name,
          do: {"tab", "menu: #{entry[:label]}"}

    desk ++ menu
  end

  # ── The summary ───────────────────────────────────────────────────────

  defp item_text({kind, what}), do: "#{kind} #{what}"

  defp write_summary(on, results) do
    rows =
      for {name, left} <- results do
        verdict = if(left == [], do: "clean", else: if(name in @clean, do: "FAIL", else: "known"))

        seen =
          on[name]
          |> Enum.frequencies_by(&elem(&1, 0))
          |> Enum.map_join(", ", fn {k, n} -> "#{k} #{n}" end)

        left_text = if left == [], do: "nothing", else: Enum.map_join(left, "<br>", &item_text/1)

        "| #{name} | #{if name in @clean, do: "yes", else: "no"} | #{verdict} | #{seen} | #{left_text} |"
      end

    promote = for {name, []} <- results, name not in @clean, do: name

    # Held leftovers that no longer show: the list may only shrink, so they
    # are named here for deletion. Not a failure: this runs nightly, after the
    # change that cut them has merged.
    gone =
      for {name, left} <- results,
          name not in @clean,
          item <- Map.get(@known_leftovers, name, []) -- left,
          do: "#{name} #{item_text(item)}"

    text =
      """
      ### Core boots with each plugin removed (plugin test 4, decision 0020)

      | plugin removed | in matrix | result | seen with it on | left with it off |
      |---|---|---|---|---|
      #{Enum.join(rows, "\n")}

      #{length(results)} plugins booted. Clean now and not in the matrix: #{if promote == [], do: "none", else: Enum.join(promote, ", ")}.
      Held leftovers now gone, delete them from @known_leftovers: #{if gone == [], do: "none", else: Enum.join(gone, "; ")}.
      """

    IO.puts(text)

    case System.get_env("BARKPARK_PLUGIN_BOOT_SUMMARY") do
      blank when blank in [nil, ""] -> :ok
      path -> File.write!(path, text, [:append])
    end
  end
end
