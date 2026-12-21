defmodule Barkpark.Plugins.Sheets.SessionRuntimeOffTest do
  @moduledoc """
  The Sheets-off fallbacks in `Barkpark.Plugins.Sheets.Session`.

  With Sheets off, `register_late_workers/1` is never asked, so no session
  registry or supervisor runs. The public calls must answer without crashing
  on the missing registry: the reads that only ask a live session find none,
  and the calls that would start one answer `{:error, :session_unavailable}`.

  The test takes the real runtime down by stopping `Sheets.Supervisor` under
  `Barkpark.Plugins.LateSupervisor`, and restarts it afterwards.

  `async: false`: it stops a globally registered supervisor tree.
  """
  use ExUnit.Case, async: false

  # Plugins-off: stops and restarts the Sheets session runtime
  # (Sheets.register_late_workers/1), so it needs that runtime running first.
  @moduletag :requires_plugins

  alias Barkpark.Plugins.LateSupervisor
  alias Barkpark.Plugins.Sheets.Session

  @runtime Barkpark.Plugins.Sheets.Supervisor
  @slug "session-runtime-off"
  @dataset "production"

  setup do
    on_exit(fn ->
      case Supervisor.restart_child(LateSupervisor, @runtime) do
        {:ok, _} -> :ok
        {:error, :running} -> :ok
      end
    end)

    :ok
  end

  test "with the runtime stopped, every Session call falls back; restarting brings it back" do
    assert Session.running?()

    assert :ok = Supervisor.terminate_child(LateSupervisor, @runtime)
    refute Session.running?()

    # The reads that only ask a live session find none.
    assert Session.whereis(@slug, @dataset) == nil
    assert Session.whereis(@slug, @dataset, "ws-1") == nil
    assert Session.peek(@slug, @dataset) == {:error, :no_session}
    assert Session.flush(@slug, @dataset, nil) == :ok
    assert Session.flush(@slug, @dataset) == :ok
    assert Session.discard(@slug, @dataset, nil) == :ok
    assert Session.stop(@slug, @dataset) == :ok

    # The calls that would start a session cannot.
    op = %{"op" => "set_cell", "tab" => 0, "cell" => "A1", "v" => "x"}
    assert Session.apply_ops(@slug, @dataset, [op]) == {:error, :session_unavailable}
    assert Session.set_title(@slug, @dataset, "T", nil) == {:error, :session_unavailable}

    # A restore still runs its write; the reload it announces finds no session.
    assert Session.restore(@slug, @dataset, nil, fn -> {:ok, :written} end) == {:ok, :written}

    assert {:ok, _pid} = Supervisor.restart_child(LateSupervisor, @runtime)
    assert Session.running?()
  end
end
