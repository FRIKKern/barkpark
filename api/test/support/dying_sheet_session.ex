defmodule Barkpark.DyingSheetSession do
  @moduledoc """
  Makes every sheet session that starts die inside the call window.

  A session reads its row while it starts. Here it also gets its own
  `:idle_stop` then, so that message is ahead of the caller's in the mailbox and
  the session ends before it reads the call. A delete or a restore does the same
  to somebody else's edit: it discards the session on both sides of its write.
  """

  @registry Barkpark.Plugins.Sheets.SessionRegistry

  @doc "Runs `fun` while every session that starts dies before its first call."
  def while_dying(fun) do
    id = {__MODULE__, make_ref()}
    :ok = :telemetry.attach(id, [:barkpark, :repo, :query], &__MODULE__.stop_starting/4, nil)

    try do
      fun.()
    after
      :telemetry.detach(id)
    end
  end

  @doc false
  def stop_starting(_event, _measurements, _meta, _config) do
    if Registry.keys(@registry, self()) != [], do: send(self(), :idle_stop)
  end
end
