# The database of the "Barkpark in CI" action: what api/entrypoint.sh does on a
# first boot, then one workspace, two page types and two keys.
alias Barkpark.{Auth, Content, Release, Tenancy}

Logger.configure(level: :warning)
Release.migrate()
Release.seed()

{:ok, ws} = Tenancy.create_workspace(%{slug: "ci", name: "CI"})
{:ok, project} = Tenancy.create_project_with_dataset(ws, %{slug: "site", name: "Site"})
scope = [workspace_id: ws.id, project_id: project.id]

for schema <- [
      %{"name" => "page", "title" => "Page", "fields" => []},
      %{"name" => "livePage", "title" => "Live page", "fields" => [], "liveEdit" => true}
    ] do
  {:ok, _} = Content.upsert_schema(schema, "production", scope)
end

for {env, label, permissions} <- [
      {"EDITOR_KEY", "CI editor", ["read", "write"]},
      {"PUBLISHER_KEY", "CI publisher", ["read", "write", "publish"]}
    ] do
  {:ok, _} =
    Auth.create_token(System.fetch_env!(env), label, "production", permissions, ws.id)
end
