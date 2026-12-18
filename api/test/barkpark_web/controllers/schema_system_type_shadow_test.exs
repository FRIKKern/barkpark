defmodule BarkparkWeb.SchemaSystemTypeShadowTest do
  # #23079 — Barkpark's own document types (`Content.Writer.system_types/0`)
  # share one name space with customer content types. Schema apply refuses a
  # customer type that takes one of those names, and names it. A row a
  # workspace already holds keeps serving; the migration off it is
  # docs/ops/system-type-shadowing.md.
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content}
  alias Barkpark.Content.Writer

  @dataset "production"
  @token "barkpark-test-system-type-shadow"

  setup do
    ws = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(@token, "shadow", @dataset, ["read", "write", "admin"], ws)
    %{ws: ws}
  end

  defp schema(name, extra \\ %{}) do
    Map.merge(
      %{
        "name" => name,
        "title" => "Customer #{name}",
        "visibility" => "public",
        "fields" => [%{"name" => "title", "type" => "string"}]
      },
      extra
    )
  end

  defp apply_schema(conn, body, query \\ "") do
    conn
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/schemas/#{@dataset}#{query}", Jason.encode!(body))
  end

  defp own_row(name, ws) do
    case Content.Schema.get_schema_raw(name, @dataset, workspace_id: ws) do
      {:ok, %{workspace_id: ^ws} = row} -> row
      _ -> nil
    end
  end

  test "a new customer type named after a system type is refused, naming it", %{
    conn: conn,
    ws: ws
  } do
    for name <- Writer.system_types() do
      before = own_row(name, ws)
      resp = apply_schema(conn, schema(name))
      assert resp.status == 422, "#{name}: #{resp.resp_body}"

      body = Jason.decode!(resp.resp_body)
      err = body["error"] || body
      assert err["code"] == "validation_failed"
      assert [msg] = err["details"]["name"]
      assert msg =~ ~s("#{name}") and msg =~ "system type"
      assert err["hint"] =~ "docs/ops/system-type-shadowing.md"
      assert own_row(name, ws) == before, "#{name} must not be written"
    end
  end

  test "validate_only gives the same refusal", %{conn: conn} do
    resp = apply_schema(conn, schema("task"), "?validate_only=true")
    assert resp.status == 422, resp.resp_body
    assert resp.resp_body =~ ~s(\\"task\\")
  end

  test "a prefixed customer name is accepted", %{conn: conn, ws: ws} do
    assert apply_schema(conn, schema("acme_task")).status == 201
    assert own_row("acme_task", ws)
  end

  test "a customer apply can no longer overwrite the platform's own schema", %{conn: conn, ws: ws} do
    before = Content.Schema.get_schema_raw("task", @dataset, workspace_id: ws)

    assert apply_schema(conn, schema("task")).status == 422

    assert Content.Schema.get_schema_raw("task", @dataset, workspace_id: ws) == before
  end

  test "a workspace's existing shadowing row keeps serving and can be migrated off",
       %{conn: conn, ws: ws} do
    # The row a workspace may already hold from before #23079.
    {:ok, _} = Content.upsert_schema(schema("ticket"), @dataset, workspace_id: ws)
    authed = put_req_header(conn, "authorization", "Bearer " <> @token)

    # Reads keep working.
    assert get(authed, "/v1/schemas/#{@dataset}/ticket").status == 200

    # Re-applying it is refused, naming the type …
    resp = apply_schema(conn, schema("ticket", %{"title" => "Support ticket v2"}))
    assert resp.status == 422
    assert resp.resp_body =~ ~s(\\"ticket\\")
    assert own_row("ticket", ws).title == "Customer ticket"

    # … and the documented migration goes through: apply the prefixed name,
    # then delete the old row.
    assert apply_schema(conn, schema("acme_ticket")).status == 201
    assert delete(authed, "/v1/schemas/#{@dataset}/ticket").status == 200
    assert own_row("ticket", ws) == nil
  end
end
