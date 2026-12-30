defmodule Barkpark.PortReaperTest do
  @moduledoc """
  task-aa975de15eff4e6b — `Barkpark.PortReaper.reap/1` ends the OS process, not
  just the port. The stub (`exec sleep 30`) cannot notice stdin EOF and never
  writes, so it cannot die to SIGPIPE: it is gone only if it was SIGNALLED.
  """
  use ExUnit.Case, async: true

  alias Barkpark.{PortReaper, RawFile, RawPath}
  alias Barkpark.Test.OsProcess

  defp spawn_eof_ignorer do
    port =
      Port.open({:spawn_executable, System.find_executable("bash")}, [
        :binary,
        :exit_status,
        args: ["-c", "exec sleep 30"]
      ])

    {:os_pid, os_pid} = Port.info(port, :os_pid)
    on_exit(fn -> OsProcess.kill(os_pid) end)
    {port, os_pid}
  end

  test "POSITIVE CONTROL: a bare Port.close leaves this child running" do
    # Without this arm the reap test below could pass on a stub that exits on
    # EOF by itself, proving nothing about the kill.
    {port, os_pid} = spawn_eof_ignorer()
    Port.close(port)
    Process.sleep(200)
    assert OsProcess.alive?(os_pid), "the stub died on a bare close; it cannot discriminate"
  end

  test "reap/1 closes the port AND the OS process is gone" do
    {port, os_pid} = spawn_eof_ignorer()
    assert PortReaper.reap(port) == :ok
    assert Port.info(port) == nil

    assert OsProcess.gone_within?(os_pid),
           "os pid #{os_pid} survived reap/1 — closing a port sends the child no signal"
  end

  test "Port.close/1 is called in api/lib ONLY by the reaper" do
    lib = Path.expand("../../lib", __DIR__)
    files = RawPath.wildcard(Path.join(lib, "**/*.ex"))
    # Positive control: the scan reaches the file that MUST contain a call.
    assert Path.join(lib, "barkpark/port_reaper.ex") in files

    callers =
      for file <- files,
          {line, n} <- file |> RawFile.read!() |> String.split("\n") |> Enum.with_index(1),
          not String.starts_with?(String.trim_leading(line), "#"),
          String.contains?(line, "Port.close("),
          do: "#{Path.relative_to(file, lib)}:#{n}"

    only_the_reaper? =
      match?([_], callers) and String.starts_with?(hd(callers), "barkpark/port_reaper.ex:")

    assert only_the_reaper?,
           "a spawned-program port is closed without reaping its OS process: #{inspect(callers)} " <>
             "— route it through Barkpark.PortReaper.reap/1 (task-aa975de15eff4e6b)"
  end

  test "reap/2 kills the remembered pid of a port that died on EPIPE" do
    # The child closes stdin and stays alive; the next write kills the PORT
    # (EPIPE), after which Port.info/2 can no longer name the pid.
    port =
      Port.open({:spawn_executable, System.find_executable("bash")}, [
        :binary,
        :exit_status,
        args: ["-c", "exec 0<&-; echo closed; exec sleep 30"]
      ])

    {:os_pid, os_pid} = Port.info(port, :os_pid)
    on_exit(fn -> OsProcess.kill(os_pid) end)
    assert_receive {^port, {:data, "closed\n"}}, 5_000
    Process.flag(:trap_exit, true)
    Port.command(port, "write into the closed pipe\n")
    await_epipe(port, System.monotonic_time(:millisecond) + 5_000)
    assert PortReaper.os_pid(port) == nil
    assert OsProcess.alive?(os_pid)

    assert PortReaper.reap(port, os_pid) == :ok

    assert OsProcess.gone_within?(os_pid),
           "os pid #{os_pid} survived reap/2 after its port died on EPIPE"
  end

  test "reap/1 on an already-closed port, or a non-port, never raises" do
    {port, _os_pid} = spawn_eof_ignorer()
    PortReaper.reap(port)
    assert PortReaper.reap(port) == :ok
    assert PortReaper.reap(nil) == :ok
  end

  # A write can succeed while another copy of the read end is still open.
  defp await_epipe(port, deadline) do
    remaining = max(0, deadline - System.monotonic_time(:millisecond))

    receive do
      {:EXIT, ^port, reason} -> assert reason == :epipe
    after
      min(25, remaining) ->
        assert System.monotonic_time(:millisecond) < deadline, "no :epipe within 5000 ms"
        send(port, {self(), {:command, "x"}})
        await_epipe(port, deadline)
    end
  end
end
