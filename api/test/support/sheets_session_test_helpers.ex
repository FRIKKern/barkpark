defmodule Barkpark.SheetsSessionTestHelpers do
  @moduledoc """
  The Sheets session runtime starts from
  `Barkpark.Plugins.Sheets.register_late_workers/1`, so only while Sheets is on.
  Tests that stop every live session in a setup or `on_exit` read the children
  through `session_children/0`: with Sheets off (the plugins-off lane) there is
  no supervisor, so there is no session to stop.
  """

  @supervisor Barkpark.Plugins.Sheets.SessionSupervisor

  @doc "Open an admin session for tests that need debounced edits. Guarded edits persist immediately."
  def admin_conn(conn, dataset) do
    raw = "sheet-peer-" <> Ecto.UUID.generate()

    {:ok, _} =
      Barkpark.Auth.create_token(
        raw,
        "Sheet admin peer",
        dataset,
        ~w(read write admin),
        Barkpark.TenancyFixtures.default_workspace_id!()
      )

    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  @doc "The live session children, or `[]` when the runtime is not running."
  @spec session_children() :: [{term(), pid() | :restarting, atom(), [module()] | :dynamic}]
  def session_children do
    if Process.whereis(@supervisor), do: DynamicSupervisor.which_children(@supervisor), else: []
  end
end
