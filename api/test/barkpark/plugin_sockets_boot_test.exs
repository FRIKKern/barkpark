defmodule Barkpark.PluginSocketsBootTest do
  @moduledoc """
  Journey CA08. Boot Barkpark twice, removing Pulse and Quiz in turn from `BARKPARK_PLUGINS`.
  Only the enabled plugin should have a mounted socket, a running channel
  supervisor and a working websocket handshake.

  Tagged `:boot_test` like `plugin_free_boot_test.exs`: it stops and restarts
  the whole application, which no async suite survives. Run it on its own:

      mix test --only boot_test test/barkpark/plugin_sockets_boot_test.exs
  """
  @pulse %{name: "pulse", socket: BarkparkWeb.PulseSocket, path: "/v1/plugins/pulse/socket"}
  @quiz %{name: "quiz", socket: BarkparkWeb.QuizSocket, path: "/quiz"}

  use ExUnit.Case,
    async: false,
    parameterize: [%{removed: @pulse, kept: @quiz}, %{removed: @quiz, kept: @pulse}]

  @moduletag :boot_test

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Barkpark.Plugins.Registry.Discovery
  alias BarkparkWeb.Endpoint

  @endpoint BarkparkWeb.Endpoint

  setup_all %{removed: removed, kept: kept} do
    names = Enum.map(Discovery.manifest_index(), & &1.name)
    assert removed.name in names
    plugins = Barkpark.Plugins.EnvConfig.parse(Enum.join(names -- [removed.name], ","))
    assert kept.name in plugins and removed.name not in plugins

    prev_plugins = Barkpark.PluginEnv.capture()

    on_exit(fn ->
      Application.stop(:barkpark)
      Barkpark.PluginEnv.restore(prev_plugins)
      :persistent_term.erase({Barkpark.Plugins.Registry, :snapshot})
      {:ok, _} = Application.ensure_all_started(:barkpark)
      Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, :manual)
    end)

    Application.stop(:barkpark)
    Barkpark.PluginEnv.put!(plugins)
    :persistent_term.erase({Barkpark.Plugins.Registry, :snapshot})
    {:ok, _} = Application.ensure_all_started(:barkpark)

    Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, :manual)
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Barkpark.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Barkpark.Repo, {:shared, self()})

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

  test "the endpoint drops every socket declared by the removed plugin", %{
    removed: removed,
    kept: kept
  } do
    owners = Barkpark.CoreBoundary.declared_sockets()
    assert owners[removed.socket] == removed.name
    assert owners[kept.socket] == kept.name

    sockets = Endpoint.__sockets__()

    refute Enum.any?(sockets, fn {path, socket, _} ->
             path == removed.path or owners[socket] == removed.name
           end)

    assert {kept.path, kept.socket, [websocket: true, longpoll: false]} in sockets
  end

  test "only the enabled plugin's channel supervisor runs", %{removed: removed, kept: kept} do
    assert Process.whereis(Module.concat(Endpoint, removed.socket)) == nil
    assert Endpoint.config({:socket, removed.socket}) == nil
    assert is_pid(Process.whereis(Module.concat(Endpoint, kept.socket)))
  end

  test "the removed plugin returns 404 and the other accepts the websocket handshake", %{
    removed: removed,
    kept: kept
  } do
    assert upgrade(removed.path <> "/websocket").status == 404
    assert upgrade(kept.path <> "/websocket").state == :upgraded
  end
end
