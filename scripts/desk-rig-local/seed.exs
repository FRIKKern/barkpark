# The scope a local desk-rig run needs (scripts/desk-rig-local.sh): the instance-default
# workspace and project, the e2e lane dataset, and an admin token for the rig's seed and
# sign-in. Runs with MIX_ENV=test (Barkpark.TenancyFixtures lives in test/support) against
# the rig's own database. Idempotent. The raw token comes in RIG_TOKEN and is never printed.
alias Barkpark.{Auth, Tenancy}

raw = System.fetch_env!("RIG_TOKEN")
dataset = System.get_env("RIG_DATASET", "e2e-local-desk")
{ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
{:ok, _} = Tenancy.get_or_create_dataset(project, dataset)

case Auth.verify_token(raw) do
  {:ok, _} -> :ok
  _ -> {:ok, _} = Auth.create_token(raw, "desk-rig-local", "production", ["read", "write", "admin"], ws.id)
end

IO.puts("RIG_SCOPE #{ws.slug} #{project.slug}")
