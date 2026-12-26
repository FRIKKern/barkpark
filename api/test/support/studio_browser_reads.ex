defmodule BarkparkWeb.StudioBrowserReads do
  @moduledoc """
  What a browser test does with the reads of the desk's panes. Installed by
  `Barkpark.DataCase.setup_sandbox/1` for every test tagged for the browser.

  Such a test and its pages share one database connection. A process that dies
  while it holds that connection takes it along: from then on every query of
  the test raises `DBConnection.OwnershipError`. A pane reads in a task linked
  to its page, so a page the browser leaves takes a read under way with it.

  Here such a read is let finish, and `finish_reads/0` waits for the last ones
  before the test gives its connection back. Only the pane reads: any other
  process that dies holding the connection still takes it along.

  The connection says who died only at `:info` ("client #PID<…> exited"),
  which the test config leaves out. That line is let through, and each pane
  read says its process and its pane first, so the two can be compared in a
  failed run's log.
  """

  alias BarkparkWeb.Studio.Desk.PaneComponent

  require Logger

  @reading {__MODULE__, :reading}
  @finish_ms 10_000

  @doc """
  Puts `wrap/1` around the reader in place, until the test is over. A test that
  sets a reader of its own afterwards replaces this one; it wraps its own.
  """
  def install do
    before = Application.get_env(:barkpark, PaneComponent)
    read = (before || [])[:reader] || (&PaneComponent.read/5)
    Application.put_env(:barkpark, PaneComponent, reader: wrap(read))
    Logger.put_module_level(DBConnection.Connection, :info)

    ExUnit.Callbacks.on_exit(fn ->
      # The reader first: a read that starts now dies with its page, as before.
      if before,
        do: Application.put_env(:barkpark, PaneComponent, before),
        else: Application.delete_env(:barkpark, PaneComponent)

      finish_reads()
      Logger.delete_module_level(DBConnection.Connection)
    end)
  end

  @doc """
  The pane reader `read`, saying which process reads which pane, and not
  stopped by the end of its page.
  """
  def wrap(read) when is_function(read, 5) do
    fn pane, node, dataset, scope, title ->
      Process.put(@reading, true)
      trapped = Process.flag(:trap_exit, true)

      try do
        IO.puts(
          "pane read by #{inspect(self())}: #{inspect(Map.take(pane, [:kind, :type, :id]))}"
        )

        read.(pane, node, dataset, scope, title)
      after
        Process.flag(:trap_exit, trapped)
        Process.delete(@reading)
      end
    end
  end

  @doc """
  Waits until no wrapped read is under way. One still out after #{@finish_ms} ms
  is killed and named, so it never reaches into the next test.
  """
  def finish_reads(deadline \\ System.monotonic_time(:millisecond) + @finish_ms) do
    case Enum.filter(Process.list(), &reading?/1) do
      [] ->
        :ok

      pids ->
        Enum.each(pids, &finish(&1, deadline))
        finish_reads(deadline)
    end
  end

  defp reading?(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dictionary} -> List.keymember?(dictionary, @reading, 0)
      nil -> false
    end
  end

  defp finish(pid, deadline) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        Logger.warning("a pane read was still out when its test ended: #{inspect(pid)}")
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        end
    end
  end
end
