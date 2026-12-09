defmodule Barkpark.Webhooks.AuditWebhooksTest do
  @moduledoc """
  Auth-event webhooks (era-w7): matching semantics + the Audit.emit → dispatcher
  bridge, riding the existing signed/retried delivery machine.
  """
  use Barkpark.DataCase, async: false

  import Ecto.Query
  import Barkpark.AccountsFixtures

  alias Barkpark.{Audit, Repo, Scim, Sso, Tenancy, Webhooks}
  alias Barkpark.Audit.Event
  alias Barkpark.Scim.Group
  alias Barkpark.Tenancy.Auth
  alias Barkpark.Webhooks.Dispatcher

  # A module-based adapter whose `post/3` echoes to a pid stored in config, so a
  # synchronous `deliver/3` is observable.
  defmodule PidEcho do
    def post(url, body, _headers) do
      case Application.get_env(:barkpark, :audit_webhook_test_pid) do
        pid when is_pid(pid) -> send(pid, {:delivered, url, body})
        _ -> :ok
      end

      {:ok, 200}
    end
  end

  setup do
    prev = Application.get_env(:barkpark, :webhook_http_adapter)

    # `fetch_env/2`, not `get_env/2`. The SSRF kill switch is a BOOLEAN: a
    # `false` default is indistinguishable from "never set", and putting an
    # explicit `false` back where there was no key leaves the guard in a state
    # this module chose rather than the one it found.
    prev_private = Application.fetch_env(:barkpark, :allow_private_outbound)

    Application.put_env(:barkpark, :webhook_http_adapter, PidEcho)
    Application.put_env(:barkpark, :audit_webhook_test_pid, self())
    Application.put_env(:barkpark, :allow_private_outbound, true)

    on_exit(fn ->
      if prev,
        do: Application.put_env(:barkpark, :webhook_http_adapter, prev),
        else: Application.delete_env(:barkpark, :webhook_http_adapter)

      # Application env is VM-global. Leaked ON, the SSRF guard is disarmed for
      # whatever module ExUnit shuffles in next, and one of its tests can then
      # pass for the wrong reason.
      case prev_private do
        {:ok, v} -> Application.put_env(:barkpark, :allow_private_outbound, v)
        :error -> Application.delete_env(:barkpark, :allow_private_outbound)
      end

      Application.delete_env(:barkpark, :audit_webhook_test_pid)
    end)

    {:ok, org} = Tenancy.create_organization(%{slug: "auditwh", name: "Audit WH"})
    %{org: org}
  end

  defp sub(attrs) do
    {:ok, wh} =
      Webhooks.create_webhook(
        Map.merge(
          %{"name" => "audit-sub", "url" => "https://sink.example/hook", "secret" => "sek"},
          attrs
        )
      )

    wh
  end

  describe "audit_webhooks_for matching" do
    test "matches on category; content webhooks are excluded", %{org: org} do
      a = sub(%{"audit_categories" => ["auth"], "organization_id" => org.id})
      _content = sub(%{"events" => ["publish"], "audit_categories" => []})

      ids = Webhooks.audit_webhooks_for("auth", "sso_login", org.id) |> Enum.map(& &1.id)
      assert a.id in ids
      assert length(ids) == 1
    end

    test "audit_actions narrows within the category", %{org: org} do
      only_login =
        sub(%{
          "audit_categories" => ["auth"],
          "audit_actions" => ["sso_login"],
          "organization_id" => org.id
        })

      assert [%{id: id}] = Webhooks.audit_webhooks_for("auth", "sso_login", org.id)
      assert id == only_login.id
      assert [] == Webhooks.audit_webhooks_for("auth", "mfa_failed", org.id)
    end

    test "org scope: org-scoped fires only for its org; global sees all", %{org: org} do
      {:ok, other} = Tenancy.create_organization(%{slug: "other", name: "Other"})
      scoped = sub(%{"audit_categories" => ["token"], "organization_id" => org.id})
      global = sub(%{"audit_categories" => ["token"]})

      for_org = Webhooks.audit_webhooks_for("token", "minted", org.id) |> Enum.map(& &1.id)
      assert scoped.id in for_org and global.id in for_org

      for_other = Webhooks.audit_webhooks_for("token", "minted", other.id) |> Enum.map(& &1.id)
      assert global.id in for_other
      refute scoped.id in for_other

      # An event with NO org only reaches global subscriptions.
      no_org = Webhooks.audit_webhooks_for("token", "minted", nil) |> Enum.map(& &1.id)
      assert no_org == [global.id]
    end

    test "an audit webhook is NOT selected for content fan-out", %{org: org} do
      _a = sub(%{"audit_categories" => ["content_mutation"], "organization_id" => org.id})
      assert Webhooks.active_webhooks_for("production", "publish", "post") == []
    end
  end

  describe "Audit.emit → webhook bridge" do
    test "emit selects the matching subscription + builds the audit payload (via audit_targets)",
         %{org: org} do
      auth_sub = sub(%{"audit_categories" => ["auth"], "organization_id" => org.id})
      _token_sub = sub(%{"audit_categories" => ["token"], "organization_id" => org.id})

      {:ok, event} =
        Audit.emit(%{
          category: "auth",
          action: "sso_login",
          subject: "u1",
          metadata: %{"organization_id" => org.id, "provider" => "oidc"}
        })

      # The bridge fires inside emit (fire-and-forget); the SELECTION + PAYLOAD
      # it uses are exercised synchronously here.
      {webhooks, body} = Dispatcher.audit_targets(event)
      assert Enum.map(webhooks, & &1.id) == [auth_sub.id]

      payload = Jason.decode!(body)
      assert payload["kind"] == "audit_event"
      assert payload["category"] == "auth"
      assert payload["action"] == "sso_login"
      assert payload["organization_id"] == org.id
    end

    test "the emit bridge delivers a matching audit event through a durable audit row", %{
      org: org
    } do
      wh = sub(%{"audit_categories" => ["auth"], "organization_id" => org.id})

      {:ok, _event} =
        Audit.emit(%{
          category: "auth",
          action: "sso_login",
          subject: "u3",
          metadata: %{"organization_id" => org.id}
        })

      # The post-commit bridge fires the signed delivery through the same durable
      # state machine content webhooks use (source_kind "audit").
      assert_receive {:delivered, "https://sink.example/hook", body}, 2000
      assert Jason.decode!(body)["action"] == "sso_login"

      [d] = Repo.all(from d in Barkpark.Webhooks.Delivery, where: d.endpoint_id == ^wh.id)
      assert d.source_kind == "audit"
      assert d.status == "ok"
    end

    test "a SCIM role webhook waits for the outer commit and is discarded on rollback", %{
      org: org
    } do
      {:ok, workspace} = Tenancy.create_workspace(%{slug: "scim-audit-hook", name: "SCIM"})
      {:ok, workspace} = Tenancy.assign_workspace_to_organization(workspace, org.id)
      user = register_user("scim-audit-hook@example.com")
      {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")

      group =
        Repo.insert!(%Group{organization_id: org.id, display_name: "Admins", role_name: "admin"})

      wh = sub(%{"audit_categories" => ["membership"], "audit_actions" => ["role_changed"]})

      assert {:error, :later_failure} =
               Scim.group_transaction(org, fn scope ->
                 assert {:ok, _} = Scim.add_group_member(scope, group, user.id)
                 {:error, :later_failure}
               end)

      refute_received {:delivered, _, _}
      assert Auth.membership(user, workspace.id).role == "member"
      refute Repo.exists?(from e in Event, where: e.workspace_id == ^workspace.id)

      assert {:ok, _} =
               Scim.group_transaction(org, fn scope ->
                 result = Scim.add_group_member(scope, group, user.id)
                 refute_received {:delivered, _, _}
                 result
               end)

      assert_receive {:delivered, "https://sink.example/hook", body}
      assert %{"action" => "role_changed", "id" => event_id} = Jason.decode!(body)
      assert Repo.get!(Event, event_id).workspace_id == workspace.id
      assert Auth.membership(user, workspace.id).role == "admin"

      assert [%{status: "ok"}] =
               Repo.all(from d in Barkpark.Webhooks.Delivery, where: d.endpoint_id == ^wh.id)

      refute_received {:delivered, _, _}
    end

    for provider <- [:scim, :oidc] do
      @provider provider

      test "#{provider} role transitions reach the organization audit feed and scoped webhook", %{
        org: org
      } do
        {:ok, workspace} = Tenancy.create_workspace(%{slug: "org-role-hook", name: "Directory"})
        {:ok, workspace} = Tenancy.assign_workspace_to_organization(workspace, org.id)
        user = register_user("org-role-hook@example.com")
        {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")

        wh =
          sub(%{
            "audit_categories" => ["membership"],
            "audit_actions" => ["role_changed"],
            "organization_id" => org.id
          })

        case @provider do
          :scim ->
            group =
              Repo.insert!(%Group{
                organization_id: org.id,
                display_name: "Admins",
                role_name: "admin"
              })

            assert {:ok, 1} = Scim.add_group_member(org, group, user.id)

          :oidc ->
            assert 1 = Sso.set_org_member_role(org.id, user.id, "admin")
        end

        feed = Enum.filter(Audit.recent_for_org(org.id), &(&1.action == "role_changed"))
        delivery = Repo.one(from d in Barkpark.Webhooks.Delivery, where: d.endpoint_id == ^wh.id)

        assert {[%{id: id, subject: subject, actor_type: actor, workspace_id: ws}],
                %{status: "ok"}} =
                 {feed, delivery}

        assert {subject, actor, ws} == {user.id, Atom.to_string(@provider), workspace.id}
        assert_receive {:delivered, "https://sink.example/hook", body}

        assert %{"id" => ^id, "organization_id" => org_id, "action" => "role_changed"} =
                 Jason.decode!(body)

        assert org_id == org.id
      end
    end

    test "only the role change that survives a SQL savepoint rollback fires a webhook", %{
      org: org
    } do
      {:ok, workspace} = Tenancy.create_workspace(%{slug: "savepoint-audit-hook", name: "SCIM"})
      {:ok, workspace} = Tenancy.assign_workspace_to_organization(workspace, org.id)
      rolled_back = register_user("savepoint-rolled-back@example.com")
      kept = register_user("savepoint-kept@example.com")

      for user <- [rolled_back, kept] do
        assert {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
      end

      group =
        Repo.insert!(%Group{organization_id: org.id, display_name: "Admins", role_name: "admin"})

      wh = sub(%{"audit_categories" => ["membership"], "audit_actions" => ["role_changed"]})

      events =
        from e in Event, where: e.workspace_id == ^workspace.id and e.action == "role_changed"

      assert {:ok, rolled_back_event_id} =
               Repo.transaction(fn ->
                 Repo.query!("SAVEPOINT discard_role_change")
                 assert {:ok, 1} = Scim.add_group_member(org, group, rolled_back.id)
                 discarded = Repo.one!(events)
                 Repo.query!("ROLLBACK TO SAVEPOINT discard_role_change")
                 assert {:ok, 1} = Scim.add_group_member(org, group, kept.id)
                 refute_received {:delivered, _, _}
                 discarded.id
               end)

      refute Repo.get(Event, rolled_back_event_id)
      assert Auth.membership(rolled_back, workspace.id).role == "member"
      assert Auth.membership(kept, workspace.id).role == "admin"
      assert %{subject: kept_id, id: kept_event_id} = Repo.one!(events)
      assert kept_id == kept.id

      assert_receive {:delivered, "https://sink.example/hook", body}
      assert %{"action" => "role_changed", "id" => ^kept_event_id} = Jason.decode!(body)
      refute_received {:delivered, _, _}

      assert [%{status: "ok"}] =
               Repo.all(from d in Barkpark.Webhooks.Delivery, where: d.endpoint_id == ^wh.id)
    end

    test "an event for another org yields no targets (no cross-tenant delivery)", %{org: org} do
      {:ok, other} = Tenancy.create_organization(%{slug: "nope", name: "Nope"})
      _other_sub = sub(%{"audit_categories" => ["auth"], "organization_id" => other.id})

      {:ok, event} =
        Audit.emit(%{
          category: "auth",
          action: "sso_login",
          subject: "u2",
          metadata: %{"organization_id" => org.id}
        })

      assert {[], _body} = Dispatcher.audit_targets(event)
    end
  end
end
