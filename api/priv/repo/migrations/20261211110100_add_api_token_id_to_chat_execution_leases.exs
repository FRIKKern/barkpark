defmodule Barkpark.Repo.Migrations.AddApiTokenIdToChatExecutionLeases do
  @moduledoc """
  A registered-host lease records the API token whose request started the
  turn, so host-execution turns can be told apart per token.

  Additive only: one nullable column with no default, so Postgres adds it
  without rewriting the table. Existing rows and leases started without a token
  (a Studio session, an internal resend) read NULL. No backfill. No foreign
  key: a lease keeps the id after its token is revoked or removed, and a
  workspace bundle import may carry leases whose token stayed behind.
  """
  use Ecto.Migration

  def change do
    alter table(:chat_execution_leases) do
      add :api_token_id, :binary_id
    end

    create index(:chat_execution_leases, [:api_token_id], where: "api_token_id IS NOT NULL")
  end
end
