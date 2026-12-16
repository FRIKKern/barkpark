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
  # so this stands in for a plugin with one good socket and the bad ones.
  alias BarkparkWeb.Endpoint.PluginSocketsTest.FakeSocket

  def sockets do
    [
      {"/socket", FakeSocket, websocket: true},
      {"/fake/:id", FakeSocket, websocket: true},
      {"/fake", Enum, websocket: true},
      :not_a_spec,
      # A core socket's transport path, reached through `path:`.
      {"/", FakeSocket, websocket: [path: "live/websocket"]},
      {"/open", FakeSocket, websocket: [check_origin: false]},
      {"/csrf", FakeSocket, longpoll: [check_csrf: false]},
      {"/typo", FakeSocket, websocket: [max_frame_sise: 1]},
      {"/fake", FakeSocket, websocket: true, longpoll: false},
      # The valid socket's transport path, claimed again by a later socket.
      {"/", FakeSocket, websocket: [path: "fake/websocket"]}
    ]
  end
end

defmodule BarkparkWeb.Endpoint.PluginSocketsTest.RaisingPlugin do
  @moduledoc false
  def sockets, do: raise("boom")
end

defmodule BarkparkWeb.Endpoint.PluginSocketsTest.NonListPlugin do
  @moduledoc false
  def sockets, do: :nope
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

  alias BarkparkWeb.Endpoint.PluginSocketsTest.{
    FakePlugin,
    FakeSocket,
    NonListPlugin,
    RaisingPlugin
  }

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
    refute File.read!("lib/barkpark_web/endpoint.ex") =~ ~r/Pulse|Quiz/
    assert Enum.sort(core_sockets()) == Enum.sort(Endpoint.__core_sockets__())
    assert Enum.sort(Enum.map(core_sockets(), &elem(&1, 0))) == ["/live", "/socket"]

    # Every plugin, not only Pulse and Quiz: no `socket/3` line in the
    # endpoint may mount a socket a plugin owns or declares.
    assert Barkpark.CoreBoundary.endpoint_socket_rows(Endpoint) == %{}
  end

  describe "with every plugin on" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins(every_plugin_but(nil), ctx)

    test "Pulse and Quiz mount their sockets with the options endpoint.ex had" do
      assert @pulse in Barkpark.Plugins.Pulse.sockets()
      assert @quiz in Barkpark.Plugins.Quiz.sockets()
      assert @pulse in plugin_sockets()
      assert @quiz in plugin_sockets()
    end

    test "both sockets accept a websocket handshake", %{conn: conn} do
      assert upgrade(conn, @pulse_ws).state == :upgraded
      assert upgrade(build_conn(), @quiz_ws).state == :upgraded
    end

    # Plugins-off: the channel supervisors start at boot, so this needs
    # Pulse and Quiz on when the app boots.
    @tag :requires_plugins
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

    test "is skipped with an error; the valid one mounts and answers" do
      valid = {"/fake", FakeSocket, [websocket: true, longpoll: false]}
      log = capture_log(fn -> assert plugin_sockets() == [valid] end)

      assert log =~ "[error]"
      assert log =~ "/socket is already mounted"
      assert log =~ "no :param or * segment"
      assert log =~ "Enum is not a loaded Phoenix.Socket"
      assert log =~ "not a {path, socket, opts} tuple"
      assert log =~ "/live/websocket is already mounted"
      assert log =~ "websocket: sets its own :check_origin"
      assert log =~ "longpoll: sets its own :check_csrf"
      assert log =~ "unknown option :max_frame_sise"
      assert log =~ "/fake/websocket is already mounted"

      assert upgrade(build_conn(), "/fake/websocket").state == :upgraded
    end
  end

  describe "a plugin whose sockets/0 fails" do
    setup ctx, do: Barkpark.PluginEnv.with_plugins([RaisingPlugin, NonListPlugin, "quiz"], ctx)

    test "mounts nothing of its own, logs an error, and the others still mount" do
      log = capture_log(fn -> assert plugin_sockets() == [@quiz] end)

      assert log =~ "[error]"
      assert log =~ "RaisingPlugin.sockets/0 failed"
      assert log =~ "boom"
      assert log =~ "NonListPlugin.sockets/0 returned non-list :nope"
    end
  end

  # PluginSockets overrides `__sockets__/0` and `socket_dispatch/2` and
  # mirrors `socket_paths/4` and `put_socket_opts/2`, none of them public
  # Phoenix API. A Phoenix upgrade that touches them must be read against
  # plugin_sockets.ex before this pin moves.
  test "the Phoenix internals PluginSockets mirrors are the ones it was written against" do
    dir = Mix.Project.deps_paths()[:phoenix]
    endpoint = File.read!(Path.join(dir, "lib/phoenix/endpoint.ex"))
    supervisor = File.read!(Path.join(dir, "lib/phoenix/endpoint/supervisor.ex"))

    [_, mirrored] = String.split(endpoint, "  defp socket_paths(", parts: 2)
    [mirrored, _] = String.split(mirrored, "  defp socket_path(", parts: 2)
    hash = :crypto.hash(:sha256, mirrored) |> Base.encode16(case: :lower)

    assert hash == "b09cb1a9505a8fe0bb9f8c258eee1a409e3d1b368771f78617b19c4fb7c47224",
           "Phoenix's socket_paths/4 or put_socket_opts/2 changed (#{hash}): " <>
             "re-read BarkparkWeb.Endpoint.PluginSockets against it, then move the pin"

    assert endpoint =~ "def __sockets__, do: unquote(Macro.escape(sockets))"
    assert endpoint =~ "def socket_dispatch(%{path_info: path} = conn, _opts)"
    assert endpoint =~ "plug :socket_dispatch"
    assert supervisor =~ "endpoint.__sockets__()"
  end
end
