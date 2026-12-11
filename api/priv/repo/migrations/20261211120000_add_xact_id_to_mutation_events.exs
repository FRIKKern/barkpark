defmodule Barkpark.Repo.Migrations.AddXactIdToMutationEvents do
  @moduledoc """
  The id of the transaction that wrote each event, for the gap-free
  changed-since cursor (barkpark#36447).

  `mutation_events.id` comes from a sequence, taken when the row is inserted,
  not when its transaction commits. Two writers can commit out of id order, so
  a reader paging by `id > cursor` can pass an id whose row is still
  uncommitted and never see it. `xact_id` (`pg_current_xact_id()`, 64-bit and
  wraparound-safe) lets the reader hold back every event whose transaction may
  still be open: the snapshot's `xmin`. See `Content.EventLog.changes_page/4`.

  Two statements: a nullable column with no default, then a default for new
  rows. Neither rewrites the table (2.2 GB on guerrilla), and a one-step
  `ADD COLUMN ... DEFAULT pg_current_xact_id()` would not either:
  `pg_current_xact_id()` is STABLE, not volatile, so Postgres stores the
  default once instead of rewriting. The two steps are for the old rows. One
  step would stamp every existing row with this migration's xid; two steps
  leave them NULL. NULL sorts as `'0'`, before every new row, and those rows
  all committed long ago, so the feed is still gap-free across the boundary.

  `ADD COLUMN` takes ACCESS EXCLUSIVE on a table every document write inserts
  into, so `lock_timeout` bounds the wait; rerun the migration if it times out.
  """
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("ALTER TABLE mutation_events ADD COLUMN xact_id xid8")
    execute("ALTER TABLE mutation_events ALTER COLUMN xact_id SET DEFAULT pg_current_xact_id()")
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("ALTER TABLE mutation_events DROP COLUMN xact_id")
  end
end
