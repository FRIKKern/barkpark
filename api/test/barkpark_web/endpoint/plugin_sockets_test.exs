defmodule BarkparkWeb.Endpoint.PluginSocketsTest.FakeSocket do
  @moduledoc false
  use Phoenix.Socket

  @impl true
  def connect(_params, socket, _connect_info), do: {:ok, socket}

  @impl true
  def id(_socket), do: nil
end

defmodule BarkparkWeb.Endpoint.PluginSocketsTest.FakePlugin do
  @moduledoc false
  # A loadable module is a valid load-order entry (`PluginLoadOrder.modules/3`),
  # so this stands in for a plugin with one good socket and four bad ones.
  alias BarkparkWeb.Endpoint.PluginSocketsTest.FakeSocket

  def sockets do
    [
      {"/socket", FakeSocket, websocket: true},
      {"/fake/:id", FakeSocket, websocket: true},
      {"/fake", Enum, websocket: true},
      :not_a_spec,
      {"/fake", FakeSocket, websocket: true, longpoll: false}
    ]
  end
end

defmodule BarkparkWeb.Endpoint.PluginSocketsTest do
  @moduledoc """
  Plan v2 step 2.2b: a plugin declares its sockets (`sockets/0`) and
  `BarkparkWeb.Endpoint.PluginSockets` mounts those of the plugins that are
  on. Before it, `endpoint.ex` mounted the Pulse and Quiz sockets by hand, so
  both answered with their plugin off. The full boot with Pulse removed is in
  `test/barkpark/plugin_sockets_boot_test.exs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias Barkpark.Plugins.Registry.Discovery
  alias BarkparkWeb.Endpoint
  alias BarkparkWeb.Endpoint.PluginSocketsTest.FakePlugin

  @pulse {"/v1/plugins/pulse/socket", BarkparkWeb.PulseSocket, [websocket: true, longpoll: false]}
  @quiz {"/quiz", BarkparkWeb.QuizSocket, [websocket: true, longpoll: false]}

  @pulse_ws "/v1/plugins/pulse/socket/websocket"
  @quiz_ws "/quiz/websocket"

  defp every_plugin_but(name) do
    Discovery.manifest_index() |> Enum.map(& &1.name) |> Enum.reject(&(&1 == name))
  end

  defp plugin_sockets, do: Endpoint.__sockets__() -- core_sockets()

  defp core_sockets do
    Enum.filter(Endpoint.__sockets__(), fn {path, _, _} -> path in ["/live", "/socket"] end)
  end

  # A real websocket handshake request. The Plug test adapter records the
  # upgrade, so `conn.state == :upgraded` means the socket accepted it.
  defp upgrade(conn, path) do
    conn
    # Plug refuses `put_req_header("host", _)`, and the upgrade check wants it.
    |> Map.update!(:req_headers, &[{"host", "www.example.com"} | &1])
    |> put_req_header("connection", "Upgrade")
    |> put_req_header("upgrade", "websocket")
    |> put_req_header("sec-websocket-version", "13")
    |> put_req_header("sec-websocket-key", Base.encode64(:crypto.strong_rand_bytes(16)))
    |> get(path)
  end

  test "endpoint.ex names no plugin socket: only /live and /socket are compiled in" do
    assert Enum.sort(Enum.map(core_sockets(), &elem(&1, 0))) == ["/live", "/socket"]

    source = File.read!(Path.join(File.cwd!(), "lib/barkpark_web/endpoint.ex"))
    refute source =~ ~r/Pulse|Quiz/
  end

  describe "with every plugin on" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins(every_plugin_but(nil), ctx)

    test "Pulse and Quiz mount their sockets with the options endpoint.ex had" do
      assert @pulse in plugin_sockets()
      assert @quiz in plugin_sockets()
    end

    test "both sockets accept a websocket handshake", %{conn: conn} do
      assert upgrade(conn, @pulse_ws).state == :upgraded
      assert upgrade(build_conn(), @quiz_ws).state == :upgraded
    end

    test "both channel supervisors are running" do
      for {_, socket, _} <- [@pulse, @quiz] do
        assert is_pid(Process.whereis(Module.concat(Endpoint, socket)))
      end
    end
  end

  describe "with Pulse removed from the plugin list" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins(every_plugin_but("pulse"), ctx)

    test "no Pulse socket is mounted, and Quiz's still is" do
      refute Enum.any?(Endpoint.__sockets__(), &match?({_, BarkparkWeb.PulseSocket, _}, &1))
      assert @quiz in plugin_sockets()
    end

    test "the Pulse socket path falls through to the router's 404", %{conn: conn} do
      assert upgrade(conn, @pulse_ws).status == 404
      assert upgrade(build_conn(), @quiz_ws).state == :upgraded
    end
  end

  describe "with Quiz removed from the plugin list" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins(every_plugin_but("quiz"), ctx)

    test "no Quiz socket is mounted, and its path 404s", %{conn: conn} do
      refute Enum.any?(Endpoint.__sockets__(), &match?({_, BarkparkWeb.QuizSocket, _}, &1))
      assert @pulse in plugin_sockets()
      assert upgrade(conn, @quiz_ws).status == 404
    end
  end

  describe "under the kill switch (:plugins [])" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins([], ctx)

    test "no plugin socket is mounted" do
      assert plugin_sockets() == []
      assert upgrade(build_conn(), @pulse_ws).status == 404
      assert upgrade(build_conn(), @quiz_ws).status == 404
    end
  end

  describe "a declared socket the endpoint cannot mount" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins([FakePlugin], ctx)

    test "is skipped with a warning; the valid one mounts and answers" do
      log = capture_log(fn -> assert plugin_sockets() == [List.last(FakePlugin.sockets())] end)

      assert log =~ "/socket is already mounted"
      assert log =~ "no :param or * segment"
      assert log =~ "Enum is not a loaded Phoenix.Socket"
      assert log =~ "not a {path, socket, opts} tuple"

      assert upgrade(build_conn(), "/fake/websocket").state == :upgraded
    end
  end
end
