defmodule Barkpark.Repo.Migrations.AddTurnCommandToChatExecutionLeases do
  @moduledoc """
  A message sent while the bot answers waits on the server
  (`Barkpark.ChatHosts.WaitingMessage`, task-99aabf1cbf8c059d).

  `chat_execution_leases.turn_command` is the message as it was sent, so it
  outlives a restart. It is NULL again when its turn ends. `registered_chat_hosts.lists_held_leases` says whether the host's last
  heartbeat named the turns it runs: only then can the server tell a dead turn.

  Additive only: a nullable column, and one with a constant default, so
  Postgres rewrites neither table. No backfill: a turn from before has no
  stored message, and nothing waits for it.
  """
  use Ecto.Migration

  def change do
    alter table(:chat_execution_leases) do
      add(:turn_command, :map)
    end

    alter table(:registered_chat_hosts) do
      add(:lists_held_leases, :boolean, null: false, default: false)
    end
  end
end
