defmodule BarkparkWeb.FreshBoxReadsTest do
  @moduledoc """
  What a fresh box answers before a caller holds a credential.

  Cases, one test each:

    1. `GET /v1/meta` with no `?dataset=` returns an empty dataset map, while
       datasets exist in the Default workspace and in another workspace. The
       handshake keeps its other keys.
    2. `GET /v1/meta?dataset=<name>` still returns that dataset's 16-hex hash.
    3. `GET /.well-known/oauth-protected-resource/mcp` returns RFC 9728
       metadata: JSON, no token needed, `resource` is this box's absolute URL
       ending in `/mcp`, `bearer_methods_supported` is `["header"]`, and no
       workspace or dataset name appears in it.
    4. The bearer check the `/mcp` door runs before serving (`GET
       /v1/auth/token`): an unknown bearer gets 401, a live token gets 200.
       The door turns that 401 into its own 401 with
       `WWW-Authenticate: Bearer error="invalid_token", resource_metadata="…"`
       naming the document in case 3 (Go side:
       `internal/cli/mcp_bearer_gate_test.go`).
    5. `/v1/meta` reads no credentials: a caller with a live token gets the
       same answers as case 1 and case 2 (an empty map, and the named hash).
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content, Tenancy}

  @default_ds "fresh-box-default-ds"
  @other_ds "fresh-box-other-ds"

  setup do
    default = [
      workspace_id: Tenancy.get_default_workspace().id,
      project_id: Tenancy.get_default_project().id
    ]

    other_ws = create_workspace!("fresh-box-other")
    other = [workspace_id: other_ws.id, project_id: create_project!(other_ws, "fb-p").id]

    {:ok, _} = Content.upsert_schema(%{"name" => "post", "title" => "Post"}, @default_ds, default)
    {:ok, _} = Content.upsert_schema(%{"name" => "post", "title" => "Post"}, @other_ds, other)
    :ok
  end

  defp get_json(path, status, headers \\ []) do
    headers
    |> Enum.reduce(scoped_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> get(path)
    |> json_response(status)
  end

  test "1. /v1/meta with no dataset named returns an empty dataset map" do
    body = get_json("/v1/meta", 200)

    assert body["currentDatasetSchemaHash"] == %{}
    assert is_binary(body["minApiVersion"])
    assert is_binary(body["maxApiVersion"])
    assert {:ok, _, _} = DateTime.from_iso8601(body["serverTime"])
    assert is_boolean(body["production"])

    raw = Jason.encode!(body)
    refute raw =~ @default_ds
    refute raw =~ @other_ds
  end

  test "2. /v1/meta?dataset= still returns the named dataset's hash" do
    hash = get_json("/v1/meta?dataset=#{@default_ds}", 200)["currentDatasetSchemaHash"]

    assert hash =~ ~r/^[0-9a-f]{16}$/
  end

  test "5. /v1/meta answers a token holder the same as an anonymous caller" do
    raw = "fresh-box-meta-#{System.unique_integer([:positive])}"
    ws_id = default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "fresh box meta", "production", ["read", "write"], ws_id)
    auth = [{"authorization", "Bearer " <> raw}]

    assert get_json("/v1/meta", 200, auth)["currentDatasetSchemaHash"] == %{}

    assert get_json("/v1/meta?dataset=#{@default_ds}", 200, auth)["currentDatasetSchemaHash"] ==
             get_json("/v1/meta?dataset=#{@default_ds}", 200)["currentDatasetSchemaHash"]
  end

  test "3. the MCP door's RFC 9728 metadata parses and needs no token" do
    conn = get(scoped_conn(), "/.well-known/oauth-protected-resource/mcp")
    body = json_response(conn, 200)

    assert [content_type | _] = get_resp_header(conn, "content-type")
    assert content_type =~ "application/json"

    %URI{scheme: scheme, host: host, path: path} = URI.parse(body["resource"])
    assert scheme in ["http", "https"]
    assert is_binary(host) and host != ""
    assert path == "/mcp"
    assert body["resource"] == BarkparkWeb.Endpoint.url() <> "/mcp"

    assert body["bearer_methods_supported"] == ["header"]
    assert is_binary(body["resource_name"])
    refute Map.has_key?(body, "authorization_servers")

    raw = Jason.encode!(body)
    refute raw =~ @default_ds
    refute raw =~ @other_ds
    refute raw =~ "fresh-box-other"
  end

  test "4. the bearer check the MCP door runs: unknown 401, live 200" do
    assert get_json("/v1/auth/token", 401, [{"authorization", "Bearer not-a-real-token"}])

    raw = "fresh-box-#{System.unique_integer([:positive])}"
    ws_id = default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "fresh box reader", "production", ["read"], ws_id)

    assert %{"id" => _} = get_json("/v1/auth/token", 200, [{"authorization", "Bearer " <> raw}])
  end
end
