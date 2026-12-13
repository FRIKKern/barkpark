defmodule Barkpark.PluginSocketsBootTest do
  @moduledoc """
  Plan v2 step 2.2b, journey CA08: boot Barkpark with Pulse removed from
  `BARKPARK_PLUGINS` and every other plugin on, then look for any socket of
  Pulse. Before 2.2b, `endpoint.ex` mounted Pulse's socket by hand, so it was
  there whatever the plugin list said.

  Tagged `:boot_test` like `plugin_free_boot_test.exs`: it stops and restarts
  the whole application, which no async suite survives. Run it on its own:

      mix test --only boot_test test/barkpark/plugin_sockets_boot_test.exs
  """
  use ExUnit.Case, async: false

  @moduletag :boot_test

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Barkpark.Plugins.Registry.Discovery
  alias BarkparkWeb.Endpoint

  @endpoint BarkparkWeb.Endpoint

  setup_all do
    prev_plugins = Barkpark.PluginEnv.capture()

    # What `BARKPARK_PLUGINS` set to every plugin but pulse turns into
    # (`Barkpark.Plugins.EnvConfig.parse/1`, which `config/runtime.exs` calls).
    names = Discovery.manifest_index() |> Enum.map(& &1.name) |> Enum.reject(&(&1 == "pulse"))
    plugins = Barkpark.Plugins.EnvConfig.parse(Enum.join(names, ","))
    assert "quiz" in plugins and "pulse" not in plugins

    Application.stop(:barkpark)
    Barkpark.PluginEnv.put!(plugins)
    :persistent_term.erase({Barkpark.Plugins.Registry, :snapshot})
    {:ok, _} = Application.ensure_all_started(:barkpark)

    Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, :manual)
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Barkpark.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, {:shared, self()})

    on_exit(fn ->
      Application.stop(:barkpark)
      Barkpark.PluginEnv.restore(prev_plugins)
      {:ok, _} = Application.ensure_all_started(:barkpark)
      Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, :manual)
    end)

    :ok
  end

  defp upgrade(path) do
    build_conn()
    # Plug refuses `put_req_header("host", _)`, and the upgrade check wants it.
    |> Map.update!(:req_headers, &[{"host", "www.example.com"} | &1])
    |> put_req_header("connection", "Upgrade")
    |> put_req_header("upgrade", "websocket")
    |> put_req_header("sec-websocket-version", "13")
    |> put_req_header("sec-websocket-key", Base.encode64(:crypto.strong_rand_bytes(16)))
    |> get(path)
  end

  defp mounted?(socket), do: Enum.any?(Endpoint.__sockets__(), &match?({_, ^socket, _}, &1))

  test "the endpoint lists no Pulse socket, and Quiz's socket is there" do
    refute mounted?(BarkparkWeb.PulseSocket)
    assert mounted?(BarkparkWeb.QuizSocket)
  end

  test "the endpoint started no Pulse channel supervisor, and Quiz's is running" do
    assert Process.whereis(Module.concat(Endpoint, BarkparkWeb.PulseSocket)) == nil
    assert Endpoint.config({:socket, BarkparkWeb.PulseSocket}) == nil
    assert is_pid(Process.whereis(Module.concat(Endpoint, BarkparkWeb.QuizSocket)))
  end

  test "a websocket handshake on Pulse's path gets a 404, and Quiz's is accepted" do
    assert upgrade("/v1/plugins/pulse/socket/websocket").status == 404
    assert upgrade("/quiz/websocket").state == :upgraded
  end
end
