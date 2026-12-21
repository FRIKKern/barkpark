defmodule BarkparkWeb.TasksScopeManifestTest do
  @moduledoc """
  `GET /v1/capabilities` for a `["read", "tasks"]` token (gh-36514, round R3).

  `bp` builds every verb from this manifest, and the manifest hides commands
  above the caller's tier. A `tasks` token ranks `read` and the task writes are
  declared `auth_tier: "write"`, so before R3 `bp task claim` failed in the
  client. The `+tasks` suffix on the caller tier lets the projection show the
  verbs `BarkparkWeb.Plugs.TasksScope` admits, the way `+chat` shows `chat`.

  Pinned here:

    * the tasks manifest lists exactly those verbs above `read`, and nothing
      else above `read`;
    * the `read` and `write` manifests are what they were: the tasks routes
      change neither projection;
    * every route TasksScope admits is a manifest command, so none can go
      missing from `bp` without this file going red.
  """

  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the task verbs come from the tasks plugin, so with
  # BARKPARK_PLUGINS=, the manifest has none of them and TasksScope admits
  # routes that are not commands. The weekly plugins-off core suite
  # (core-without-owned-tables.yml) runs with --exclude requires_plugins.
  @moduletag :requires_plugins

  alias Barkpark.{Auth, TenancyFixtures}
  alias Barkpark.Plugins.Capabilities
  alias BarkparkWeb.Plugs.TasksScope

  @task_verbs ~w(task.next task.claim task.pulse task.renew task.stamp task.close
                 task.release fleet.beat)

  setup do
    {ws, _project} = TenancyFixtures.ensure_default_scope!()

    %{
      tasks: token!(["read", "tasks"], ws),
      read: token!(["read"], ws),
      write: token!(["read", "write"], ws)
    }
  end

  test "a tasks token sees exactly the task verbs above read", %{conn: conn, tasks: tasks} do
    manifest = manifest!(conn, tasks)
    assert manifest["auth_tier"] == "read"

    above_read =
      for cmd <- manifest["commands"],
          not Capabilities.visible?(cmd["auth_tier"], "read"),
          do: cmd["id"]

    assert Enum.sort(above_read) == Enum.sort(@task_verbs)
  end

  test "below the task verbs, the tasks manifest is the read manifest",
       %{conn: conn, tasks: tasks, read: read} do
    tasks_ids = ids(manifest!(conn, tasks)) -- @task_verbs
    assert tasks_ids == ids(manifest!(conn, read))
  end

  test "the read and write manifests are unchanged by the tasks routes" do
    routes = TasksScope.manifest_routes()

    for tier <- ["read", "write", "read+chat"] do
      with_routes = Capabilities.manifest(tier, tasks_routes: routes, generated_at: "t")
      without = Capabilities.manifest(tier, generated_at: "t")
      assert with_routes == without, "#{tier}: the tasks routes changed the projection"
    end
  end

  test "a read token sees no task write; a write token sees them all",
       %{conn: conn, read: read, write: write} do
    assert ids(manifest!(conn, read)) -- @task_verbs == ids(manifest!(conn, read))
    assert @task_verbs -- ids(manifest!(conn, write)) == []
  end

  test "the tier suffix is +tasks for a token holding tasks without write" do
    assert Capabilities.tier_for_token(%Barkpark.Auth.ApiToken{permissions: ["read", "tasks"]}) ==
             "read+tasks"

    for perms <- [["read"], ["read", "write"], ["read", "write", "tasks"], ["admin", "tasks"]] do
      tier = Capabilities.tier_for_token(%Barkpark.Auth.ApiToken{permissions: perms})
      refute tier =~ "+tasks", "#{inspect(perms)} ranked #{tier}"
    end
  end

  test "every route TasksScope admits is a manifest command" do
    full = Capabilities.manifest("admin", project: false)
    http = for cmd <- full["commands"], do: {cmd["http"]["method"], cmd["http"]["path_template"]}

    for route <- TasksScope.manifest_routes() do
      assert Enum.count(http, &(&1 == route)) == 1,
             "#{inspect(route)} is admitted by TasksScope but is not exactly one manifest command"
    end

    assert length(TasksScope.manifest_routes()) == length(@task_verbs)
  end

  defp token!(perms, ws) do
    raw = "ts-manifest-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "ts-manifest", "production", perms, ws.id)
    raw
  end

  defp manifest!(conn, raw) do
    conn
    |> put_req_header("authorization", "Bearer " <> raw)
    |> get("/v1/capabilities")
    |> json_response(200)
  end

  defp ids(manifest), do: Enum.map(manifest["commands"], & &1["id"])
end
