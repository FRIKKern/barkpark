# The scope a local desk-rig run needs (scripts/desk-rig-local.sh): the instance-default
# workspace and project, the e2e lane dataset, and an admin token for the rig's seed and
# sign-in. Runs with MIX_ENV=test (Barkpark.TenancyFixtures lives in test/support) against
# the rig's own database. Idempotent. The raw token comes in RIG_TOKEN and is never printed.
#
# The token is bound to RIG_DATASET (`dataset_bound: true`), the same binding a mint that
# names a dataset gets, so the rig reaches its own dataset and no other (#33673). A row
# already holding RIG_TOKEN is kept only when it is live and bound to this dataset and
# workspace; any other is revoked and replaced, never reused across datasets.
alias Barkpark.{Auth, Repo, Tenancy}
alias Barkpark.Auth.ApiToken

raw = System.fetch_env!("RIG_TOKEN")
dataset = System.get_env("RIG_DATASET", "e2e-local-desk")
{ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
{:ok, _} = Tenancy.get_or_create_dataset(project, dataset)

mint = fn ->
  {:ok, _} =
    Auth.create_token(raw, "desk-rig-local", dataset, ["read", "write", "admin"], ws.id,
      dataset_bound: true
    )
end

case {Auth.verify_token(raw), Repo.get_by(ApiToken, token_hash: ApiToken.hash_token(raw))} do
  {{:ok, %ApiToken{dataset: ^dataset, dataset_bound: true, workspace_id: ws_id}}, _}
  when ws_id == ws.id ->
    :ok

  {_, nil} ->
    mint.()

  {live, %ApiToken{} = stale} ->
    # token_hash is unique: the old row goes (revoked first, for its audit row and socket
    # teardown) before the same raw token is minted for this dataset.
    if match?({:ok, _}, live), do: {:ok, _} = Auth.revoke_token(stale)
    Repo.delete!(stale)
    mint.()
end

IO.puts("RIG_SCOPE #{ws.slug} #{project.slug}")
