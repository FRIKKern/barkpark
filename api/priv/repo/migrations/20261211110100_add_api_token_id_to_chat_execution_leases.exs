defmodule Barkpark.Repo.Migrations.AddApiTokenIdToChatExecutionLeases do
  @moduledoc """
  A registered-host lease records the API token whose request started the
  turn, so host-execution turns can be told apart per token.

  Additive only: one nullable column with no default, so Postgres adds it
  without rewriting the table. Existing rows and leases started without a token
  (a Studio session, an internal resend) read NULL. No backfill. No foreign
  key: a lease keeps the id after its token is revoked or removed, and a
  workspace bundle import may carry leases whose token stayed behind.

  No index yet: nothing reads leases by token. The first reader adds one,
  built concurrently.
  """
  use Ecto.Migration

  def change do
    alter table(:chat_execution_leases) do
      add :api_token_id, :binary_id
    end
  end
end
