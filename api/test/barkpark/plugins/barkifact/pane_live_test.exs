defmodule Barkpark.Plugins.Barkifact.PaneLiveTest do
  @moduledoc "The Studio Barkifacts pane: list, history, roll back, and the typed-id delete."
  use BarkparkWeb.ConnCase, async: false

  @moduletag :capture_log

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Tenancy}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Barkifact.Pages
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  setup do
    prior = Application.get_env(:barkpark, :barkifact_allow_plain_http)
    Application.put_env(:barkpark, :barkifact_allow_plain_http, true)
    on_exit(fn -> Application.put_env(:barkpark, :barkifact_allow_plain_http, prior) end)

    ws = create_workspace!("bfp-#{System.unique_integer([:positive])}")
    project = create_project!(ws)
    {:ok, _} = Tenancy.set_workspace_plugin_settings(ws, %{"barkifact" => %{"enabled" => true}})

    {:ok, user} =
      Accounts.register_user(%{
        email: "bfp-#{System.unique_integer([:positive])}@example.com",
        password: "correct horse battery"
      })

    user = Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "member", "user")
    {:ok, session} = Accounts.create_user_session_token(user)

    scope = [
      workspace_id: ws.id,
      project_id: project.id,
      caller_context: CallerContext.from_user(user.id, roles: ["member"], load_grants: false)
    ]

    {:ok, v1} = Pages.create(scope, %{"title" => "Pane test", "entry" => "<p>one</p>"})
    {:ok, v2} = Pages.publish(scope, v1.doc_id, v1.rev, %{"entry" => "<p>two</p>"})

    conn = scoped_conn() |> init_test_session(%{"user_session" => session})
    base = "/w/#{ws.slug}/p/#{project.slug}/studio/barkifacts"
    %{conn: conn, base: base, v1: v1, v2: v2, scope: scope}
  end

  test "the list shows my page", ctx do
    {:ok, _view, html} = live(ctx.conn, ctx.base)
    assert html =~ "Pane test"
  end

  test "history rolls back to v1 as a new version", ctx do
    {:ok, view, html} = live(ctx.conn, ctx.base <> "/" <> ctx.v1.doc_id)
    assert html =~ "Roll back to v1"

    view |> element("button[phx-value-rev='#{ctx.v1.rev}']") |> render_click()
    {:ok, doc} = Pages.get(ctx.scope, ctx.v1.doc_id)
    assert doc.content["version"] == 3
  end

  test "delete needs the typed id", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.base <> "/" <> ctx.v1.doc_id <> "?confirm=delete")

    view |> form("[data-test-id=barkifact-delete] form", %{"typed" => "nope"}) |> render_submit()
    assert {:ok, _} = Pages.get(ctx.scope, ctx.v1.doc_id)

    view
    |> form("[data-test-id=barkifact-delete] form", %{"typed" => ctx.v1.doc_id})
    |> render_submit()

    assert {:error, :not_found} = Pages.get(ctx.scope, ctx.v1.doc_id)
  end
end
