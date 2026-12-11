defmodule Barkpark.Plugins.Barkifact.CapabilitiesTest do
  # Plugins-off: these requests exercise Barkifact's entry in the manifest.
  use BarkparkWeb.ConnCase, async: false

  @moduletag :requires_plugins

  alias Barkpark.{Accounts, Auth, Tenancy}
  alias Barkpark.Plugins.Registry
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  defmodule WorkspaceCommandPlugin do
    def default_enabled?, do: false

    def cli_commands do
      [
        %{
          id: "workspace-example.get",
          noun: "workspace-example",
          verb: "get",
          summary: "Read the workspace example.",
          auth_tier: "read",
          writes: false,
          http: %{method: "GET", path_template: "/v1/plugins/example"}
        }
      ]
    end
  end

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, ensure_default_scope!: 0]

  test "enablement changes the entry and ETag only in the token's workspace", %{conn: conn} do
    a = create_workspace!()
    b = create_workspace!()
    token_a = token!(a.id)
    writer_a = token!(a.id, ["read", "write"])
    token_b = token!(b.id)

    initial = request(conn, token_a)
    refute advertised?(initial)
    assert command_ids(initial) == []
    refute advertised?(request(conn, token_b))
    [initial_etag] = get_resp_header(initial, "etag")

    set_enabled!(a, true)

    enabled = request(conn, token_a, initial_etag)
    assert advertised?(enabled)
    assert json_response(enabled, 200)["auth_tier"] == "read"

    assert Enum.count(json_response(enabled, 200)["nouns"], &(&1["name"] == "barkifact")) == 1

    assert command_ids(enabled) ==
             ~w(barkifact.files barkifact.list barkifact.read barkifact.read-revision barkifact.versions)

    assert command_ids(request(conn, writer_a)) ==
             ~w(barkifact.delete barkifact.files barkifact.list barkifact.publish barkifact.read barkifact.read-revision barkifact.rollback barkifact.update barkifact.versions)

    assert %{"writes" => false} =
             request(conn, writer_a)
             |> json_response(200)
             |> Map.fetch!("commands")
             |> Enum.find(&(&1["id"] == "barkifact.delete"))

    [enabled_etag] = get_resp_header(enabled, "etag")
    refute enabled_etag == initial_etag
    assert request(conn, token_a, enabled_etag).status == 304

    refute advertised?(request(conn, token_b, enabled_etag))
    refute advertised?(request(conn, token_b, nil, "?workspace_slug=" <> a.slug))

    set_enabled!(a, false)

    disabled = request(conn, token_a, enabled_etag)
    refute advertised?(disabled)
    assert command_ids(disabled) == []
    assert get_resp_header(disabled, "etag") == [initial_etag]
  end

  test "an enabled default workspace is hidden from callers without read access", %{conn: conn} do
    {workspace, _project} = ensure_default_scope!()
    set_enabled!(workspace, true)

    refute advertised?(get(conn, "/v1/capabilities"))
    refute advertised?(request(conn, "invalid-token"))
    refute advertised?(request(conn, token!(nil, ["read", "admin"])))

    user = Barkpark.AccountsFixtures.register_user("barkifact-reader@example.com")
    {:ok, session} = Accounts.create_user_session_token(user)
    refute advertised?(request(conn, session))

    {:ok, _} = TenancyAuth.create_membership(workspace.id, user.id, "member", "user")
    assert advertised?(request(conn, session))
  end

  test "a workspace gate hides a plugin's command-derived nouns and commands", %{conn: conn} do
    name = "workspace-command-plugin"

    assert :ok =
             Registry.register(WorkspaceCommandPlugin, %{
               "plugin_name" => name,
               "description" => "Workspace command.",
               "workspace_capability" => true,
               "nouns" => ["workspace-example"]
             })

    on_exit(fn -> Registry.reset() end)

    a = create_workspace!()
    b = create_workspace!()
    token_a = token!(a.id)
    token_b = token!(b.id)

    assert {:ok, _} =
             Tenancy.set_workspace_plugin_settings(a.id, %{name => %{"enabled" => true}})

    enabled = json_response(request(conn, token_a), 200)

    assert Enum.any?(enabled["nouns"], fn noun ->
             noun["name"] == "workspace-example" and noun["plugin"] == name
           end)

    assert Enum.any?(enabled["commands"], &(&1["id"] == "workspace-example.get"))

    disabled = json_response(request(conn, token_b), 200)
    refute Enum.any?(disabled["nouns"], &(&1["name"] == "workspace-example"))
    refute Enum.any?(disabled["commands"], &(&1["id"] == "workspace-example.get"))
  end

  defp set_enabled!(workspace, enabled) do
    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(workspace.id, %{
        "barkifact" => %{"enabled" => enabled}
      })
  end

  defp token!(workspace_id, permissions \\ ["read"]) do
    raw = "barkifact-test-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "Barkifact test", "production", permissions, workspace_id)
    raw
  end

  defp advertised?(conn) do
    Enum.any?(json_response(conn, 200)["nouns"], fn noun ->
      noun["name"] == "barkifact" and noun["plugin"] == "barkifact"
    end)
  end

  defp command_ids(conn) do
    json_response(conn, 200)["commands"]
    |> Enum.filter(&(&1["noun"] == "barkifact"))
    |> Enum.map(& &1["id"])
    |> Enum.sort()
  end

  defp request(conn, token, etag \\ nil, query \\ "") do
    conn = put_req_header(conn, "authorization", "Bearer " <> token)
    conn = if etag, do: put_req_header(conn, "if-none-match", etag), else: conn
    get(conn, "/v1/capabilities" <> query)
  end
end
