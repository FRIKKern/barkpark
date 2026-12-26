defmodule BarkparkWeb.StudioBrowserReads do
  @moduledoc """
  What a browser test does with the reads of the desk's panes. Installed by
  `Barkpark.DataCase.setup_sandbox/1` for every test tagged for the browser.

  Such a test and its pages share one database connection. A process that dies
  while it holds that connection takes it along: from then on every query of
  the test raises `DBConnection.OwnershipError`. The connection says so only at
  `:info` ("client #PID<…> exited"), which the test config leaves out.

  Here that line is let through, and each pane read says its process and its
  pane first, so the two can be compared in a failed run's log.
  """

  alias BarkparkWeb.Studio.Desk.PaneComponent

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
      Logger.delete_module_level(DBConnection.Connection)

      if before,
        do: Application.put_env(:barkpark, PaneComponent, before),
        else: Application.delete_env(:barkpark, PaneComponent)
    end)
  end

  @doc "The pane reader `read`, saying which process reads which pane."
  def wrap(read) when is_function(read, 5) do
    fn pane, node, dataset, scope, title ->
      IO.puts("pane read by #{inspect(self())}: #{inspect(Map.take(pane, [:kind, :type, :id]))}")
      read.(pane, node, dataset, scope, title)
    end
  end
end
