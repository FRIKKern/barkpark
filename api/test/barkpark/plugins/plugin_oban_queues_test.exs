defmodule Barkpark.Plugins.PluginObanQueuesTest do
  @moduledoc """
  Step 2.2c: a plugin's Oban queues come from its `oban_queues/0`, never from
  `config/config.exs`, so with the plugin off its queue does not exist.

  Read off the sources: the queues `config/config.exs` declares, every
  shipped plugin's declaration (`priv/plugins/*/plugin.json` → module), and
  the queue of every `Oban.Worker` in the app. A worker belongs to a plugin
  when its module sits under the plugin's namespace.
  """
  # Loads every module of the app. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  @config_exs "config/config.exs"

  # Once and in one call, outside any test's clock. `workers/0` asks about the
  # modules one by one, and each first question is a trip through the code server.
  setup_all do
    {:ok, modules} = :application.get_key(:barkpark, :modules)
    _ = Code.ensure_all_loaded(modules)
    :ok
  end

  test "the readers find workers, plugin workers and plugin queues (nothing to check fails)" do
    assert length(workers()) > 10
    assert Enum.any?(workers(), fn {_worker, _queue, owner} -> owner != nil end)
    assert Enum.any?(plugin_queues(), fn {_plugin, queues} -> queues != [] end)
    assert Keyword.has_key?(config_queues(), :default)
  end

  test "config/config.exs names no queue that only one plugin's workers use" do
    plugin_only =
      Enum.flat_map(config_queues(), fn {queue, _} ->
        owners =
          for {_worker, ^queue, owner} <- workers(), uniq: true, do: owner

        case owners do
          [owner] when owner != nil -> [{queue, inspect(owner)}]
          _ -> []
        end
      end)

    assert plugin_only == [], """
    These queues serve one plugin's workers only, so that plugin's
    `oban_queues/0` must declare them, not config/config.exs:
    #{inspect(plugin_only)}
    """
  end

  test "config and the plugins never declare the same queue" do
    declared = for {_plugin, queues} <- plugin_queues(), {name, _} <- queues, do: name
    shared = Enum.filter(declared, &Keyword.has_key?(config_queues(), &1))

    assert shared == []
    assert declared == Enum.uniq(declared), "two plugins declare one queue: #{inspect(declared)}"
  end

  test "every worker's queue is declared: by config, or by its own plugin" do
    declared = Map.new(plugin_queues(), fn {plugin, queues} -> {plugin, Keyword.keys(queues)} end)
    any_plugin = declared |> Map.values() |> List.flatten()

    undeclared =
      for {worker, queue, owner} <- workers(),
          not Keyword.has_key?(config_queues(), queue),
          queue not in Map.get(declared, owner, if(owner, do: [], else: any_plugin)),
          do: {inspect(worker), queue}

    assert undeclared == [], """
    These workers run on a queue nobody starts (a plugin worker's own queue must
    come from its plugin's `oban_queues/0`): #{inspect(undeclared)}
    """
  end

  describe "Barkpark.Application.merge_plugin_queues/2" do
    import Barkpark.Application, only: [merge_plugin_queues: 2]

    test "adds plugin queues after the host's" do
      assert merge_plugin_queues([queues: [default: 10]], indx: 2)[:queues] ==
               [default: 10, indx: 2]
    end

    test "a queue the host already names keeps the host's number" do
      assert merge_plugin_queues([queues: [indx: 5]], indx: 2)[:queues] == [indx: 5]
    end

    test "no contribution, or an inert Oban, leaves the config as it was" do
      assert merge_plugin_queues([queues: [default: 10]], []) == [queues: [default: 10]]
      assert merge_plugin_queues([queues: false], indx: 2) == [queues: false]
    end
  end

  # ── readers ──────────────────────────────────────────────────────────────

  defp config_queues do
    @config_exs
    |> Config.Reader.read!(env: :prod)
    |> Keyword.fetch!(:barkpark)
    |> Keyword.fetch!(Oban)
    |> Keyword.fetch!(:queues)
  end

  defp plugin_modules do
    "priv/plugins/*/plugin.json"
    |> Path.wildcard()
    |> Enum.map(&(&1 |> File.read!() |> Jason.decode!() |> Map.fetch!("module")))
    |> Enum.map(&Module.concat([&1]))
    |> Enum.filter(&Code.ensure_loaded?/1)
  end

  defp plugin_queues do
    for plugin <- plugin_modules() do
      queues = if function_exported?(plugin, :oban_queues, 0), do: plugin.oban_queues(), else: []
      {plugin, queues}
    end
  end

  # `{worker, queue, owning plugin module or nil}` for every Oban worker.
  defp workers do
    {:ok, modules} = :application.get_key(:barkpark, :modules)
    plugins = plugin_modules()

    for module <- modules,
        Code.ensure_loaded?(module),
        function_exported?(module, :__opts__, 0),
        function_exported?(module, :perform, 1) do
      queue = module.__opts__() |> Keyword.get(:queue, :default) |> to_atom()
      owner = Enum.find(plugins, &String.starts_with?(inspect(module), inspect(&1) <> "."))
      {module, queue, owner}
    end
  end

  defp to_atom(queue) when is_atom(queue), do: queue
  defp to_atom(queue) when is_binary(queue), do: String.to_atom(queue)
end
