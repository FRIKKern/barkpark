# Phoenix for the desk rig (scripts/desk-rig-local.sh): the test build, but on a plain
# connection pool. config/test.exs gives the Repo the SQL Sandbox, whose :auto mode lets
# every long-lived process (Pulse.Metrics, Validation.Rules, Quiz.Bridge, each LiveView)
# keep a connection for up to 120 s: a small pool starves, and a big one per rig runs the
# Mini's Postgres out of clients. A plain pool hands each connection back after the query.
# Run with `mix run --no-start --no-halt`; PORT and PHX_SERVER come from the environment.
repo = Application.get_env(:barkpark, Barkpark.Repo)

Application.put_env(
  :barkpark,
  Barkpark.Repo,
  Keyword.merge(repo,
    pool: DBConnection.ConnectionPool,
    pool_size: String.to_integer(System.get_env("RIG_POOL_SIZE", "5"))
  )
)

{:ok, _} = Application.ensure_all_started(:barkpark)
