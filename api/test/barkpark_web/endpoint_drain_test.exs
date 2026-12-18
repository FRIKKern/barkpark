defmodule BarkparkWeb.EndpointDrainTest do
  @moduledoc """
  task-234799142dfd8559: the retiring slot in a blue/green deploy must not
  drop an in-flight ORDINARY HTTP request (reset/502) the instant
  `systemctl disable --now` sends SIGTERM. SIGTERM triggers a graceful OTP
  application stop by default, and Bandit's transport (ThousandIsland) stops
  ACCEPTING new connections immediately but keeps serving one it already
  holds, up to `thousand_island_options: [shutdown_timeout: _]`
  (`config/runtime.exs`) — so a request completes (2xx) as long as it
  finishes within that bound.

  This is the seam a long-lived SSE stream does NOT rely on:
  `Barkpark.Realtime.DrainSignal` (task-2bcada0faa01ebb2) tells those streams
  to end themselves BEFORE the slot stops, because the ordinary drain bound
  here (tens of seconds) is far too short for a connection meant to stay open
  for minutes. This file's subject is the OTHER, much larger share of
  traffic: a short request that happens to be in flight at the wrong moment.

  REAL SOCKET, ON PURPOSE. The property under test is ThousandIsland's own
  connection-draining behaviour — no ConnCase/Plug.Test seam can stand in for
  an actual TCP connection here, the same reasoning
  `listen_backpressure_test.exs` documents for its own real-mailbox tests.
  A throwaway Bandit + Plug, started as a REAL supervised child (not a bare
  `GenServer.start_link/2` outside any supervision tree — a bare one is
  invisible to `Supervisor.stop/3`'s shutdown cascade and silently proves
  nothing), on its own port, never touching the shared `BarkparkWeb.Endpoint`
  the rest of the suite depends on.

  Both arms hold the request inside the Plug before starting shutdown. The
  first releases the response when the listener starts shutting down. The
  second holds the request open until the shutdown timeout cuts it off.

  READINESS IS A HANDSHAKE, NEVER A FIXED SLEEP (#28070). The stop starts only
  after the Plug reports `{:request_in_flight, pid}`. The row used to sleep a
  fixed 300ms after launching curl and then stop; on a busy runner the stop
  won (curl exit 7, `connection refused`). A plant that delays either the
  server's acceptors or the client's start by 1.5s turns that version red and
  leaves this one green.
  """
  use ExUnit.Case, async: true

  defmodule HeldPlug do
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, test_pid) do
      send(test_pid, {:request_in_flight, self()})

      receive do
        :respond -> send_resp(conn, 200, "ok")
      end
    end
  end

  # `port: 0` asks the OS for any free ephemeral port instead of a hand-picked
  # one: a fixed range collided with another test's own Bandit instance in CI
  # (`:eacces` starting the listener — measured on a real run, not guessed),
  # and a free-port race is exactly what port 0 exists to avoid. The actual
  # bound port comes back from ThousandIsland.listener_info/1 on the Bandit
  # child Supervisor.start_link/2 returns among its children.
  defp start_bandit(shutdown_timeout) do
    {:ok, sup} =
      Supervisor.start_link(
        [
          {Bandit,
           plug: {HeldPlug, self()},
           port: 0,
           ip: :loopback,
           startup_log: false,
           thousand_island_options: [shutdown_timeout: shutdown_timeout]}
        ],
        strategy: :one_for_one
      )

    # Bandit's own child_spec id is `{Bandit, make_ref()}`, not the bare atom
    # — and this supervisor starts exactly one child, so take it by position.
    [{_id, bandit_pid, _type, _modules}] = Supervisor.which_children(sup)
    {:ok, {_address, port}} = ThousandIsland.listener_info(bandit_pid)
    on_exit(fn -> if Process.alive?(sup), do: Supervisor.stop(sup) end)
    {:ok, sup, port}
  end

  # Curl's exit code distinguishes a complete response from an empty reply
  # (52) or a connection reset (56). The address is 127.0.0.1, matching the
  # `ip: :loopback` bind: `localhost` can resolve to ::1 first, where this
  # IPv4-only listener is not, and on a shared runner another process may own
  # that port number on ::1.
  defp curl_get(port) do
    System.cmd("curl", [
      "-s",
      "-o",
      "/dev/null",
      "-w",
      "%{http_code}",
      "--max-time",
      "20",
      "http://127.0.0.1:#{port}/"
    ])
  end

  # Returns only once the Plug holds the request, however late the server
  # starts accepting or curl starts connecting.
  defp start_request(port) do
    response = Task.async(fn -> curl_get(port) end)
    assert_receive {:request_in_flight, request}, 10_000
    {request, response}
  end

  test "a request in flight survives a graceful stop within the drain bound" do
    {:ok, sup, port} = start_bandit(5_000)
    {request, response} = start_request(port)
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler,
        [:thousand_island, :listener, :stop],
        fn _, _, metadata, {test_pid, port} ->
          if metadata.local_port == port, do: send(test_pid, {:listener_stopping, port})
        end,
        {self(), port}
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    stop = Task.async(fn -> Supervisor.stop(sup, :normal, 10_000) end)
    assert_receive {:listener_stopping, ^port}, 10_000
    send(request, :respond)

    assert Task.await(stop, 10_000) == :ok
    assert Task.await(response, 10_000) == {"200", 0}
  end

  test "a request that outlives the drain bound is cut, not served stale" do
    {:ok, sup, port} = start_bandit(800)
    {_request, response} = start_request(port)

    t0 = System.monotonic_time(:millisecond)
    assert Supervisor.stop(sup, :normal, 10_000) == :ok
    elapsed = System.monotonic_time(:millisecond) - t0

    assert elapsed < 3_000,
           "the stop waited #{elapsed}ms with the request held open and an 800ms drain bound"

    {_code, exit_status} = Task.await(response, 10_000)
    refute exit_status == 0, "a request past the drain bound must NOT read as a clean 200"
  end
end
