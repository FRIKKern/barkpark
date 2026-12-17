defmodule BarkparkWeb.Studio.OrgAdminLiveUnknownEventTest do
  # task-98f0a51d52aaf59c (#26651): once `OrgScope.guard` passes for the
  # viewer's own organization, an event no handler matches (an unknown name,
  # or `toggle_require_mfa` without `to`) raised FunctionClauseError and killed
  # the viewer's socket. It must be refused with a flash, write nothing, and
  # leave the page alive.
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Repo, Tenancy}
  alias Barkpark.Scim.Token

  @unsupported "That action is not available on this page."

  setup do
    prev =
      {Application.get_env(:barkpark, :operator_emails),
       Application.get_env(:barkpark, :operator_token_ids)}

    on_exit(fn ->
      {emails, ids} = prev
      restore(:operator_emails, emails)
      restore(:operator_token_ids, ids)
    end)

    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])

    n = System.unique_integer([:positive])
    {:ok, org} = Tenancy.create_organization(%{slug: "unk-ev-#{n}", name: "unk-ev-#{n}"})
    {:ok, ws} = Tenancy.create_workspace(%{slug: "unk-ev-#{n}-ws", name: "unk-ev-#{n}"})
    {:ok, ws} = Tenancy.assign_workspace_to_organization(ws, org.id)

    raw = "unk-ev-#{n}"
    {:ok, _} = Auth.create_token(raw, "admin of org", "production", ~w(read write admin), ws.id)

    {:ok, view, _html} =
      live(init_test_session(build_conn(), %{"api_token" => raw}), "/studio/org-admin")

    %{view: view, org: org}
  end

  defp restore(key, nil), do: Application.delete_env(:barkpark, key)
  defp restore(key, value), do: Application.put_env(:barkpark, key, value)

  defp unchanged?(org) do
    now = Repo.reload!(org)

    now.require_mfa == org.require_mfa and
      now.session_idle_timeout_seconds == org.session_idle_timeout_seconds and
      now.session_absolute_lifetime_seconds == org.session_absolute_lifetime_seconds and
      now.allowed_auth_methods == org.allowed_auth_methods and
      Repo.aggregate(from(t in Token, where: t.organization_id == ^org.id), :count) == 0
  end

  test "an unknown event for the viewer's own organisation is refused, not a crash",
       %{view: view, org: org} do
    html = render_click(view, "no_such_event", %{"org" => org.id})

    assert html =~ @unsupported
    refute html =~ "no_such_event"
    assert Process.alive?(view.pid)
    assert unchanged?(org)
  end

  test "toggle_require_mfa without `to` for the viewer's own organisation is refused",
       %{view: view, org: org} do
    html = render_click(view, "toggle_require_mfa", %{"org" => org.id})

    assert html =~ @unsupported
    assert Process.alive?(view.pid)
    assert unchanged?(org)

    # The same socket still takes a well-formed event afterwards.
    render_click(view, "toggle_require_mfa", %{"org" => org.id, "to" => "true"})
    assert Repo.reload!(org).require_mfa
  end
end
