defmodule BarkparkWeb.Plugs.RequirePlatformOperatorTokenIdOnlyTest do
  @moduledoc """
  #36489: `BarkparkWeb.Plugs.RequirePlatformOperator` names an operator by
  token id only. An email never makes a bearer or a Studio user an operator,
  and `:operator_emails` (the retired `BARKPARK_OPERATOR_EMAILS`) only keeps
  the tier ARMED: an instance that set emails and no token ids has no operator
  and does not fall back to the UNSET pass-through.

  Every refusal is paired with a control admitted through the same fixture, so
  a refusal cannot come from a broken fixture or route.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Repo
  alias BarkparkWeb.HostExecutionGate
  alias BarkparkWeb.Plugs.AssignWriteCaller
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  @password "correct-horse-battery-staple"
  @keys [:operator_emails, :operator_token_ids, :operator_fail_closed]

  setup :reset_rate_limiter!

  setup do
    prev = for k <- @keys, do: {k, Application.fetch_env(:barkpark, k)}

    on_exit(fn ->
      for {k, v} <- prev do
        case v do
          {:ok, v} -> Application.put_env(:barkpark, k, v)
          :error -> Application.delete_env(:barkpark, k)
        end
      end
    end)

    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])
    Application.delete_env(:barkpark, :operator_fail_closed)

    n = System.unique_integer([:positive])
    %{ws: create_workspace!(), operator: "kops-#{n}@example.com"}
  end

  # A user with `email`, seated as admin in `ws`, holding an admin token bound
  # to `ws` and owned by that user.
  defp owned_admin_token(ws, email) do
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    {:ok, _} = Barkpark.Tenancy.Auth.create_membership(ws.id, user.id, "admin", "user")

    raw = "tok-#{System.unique_integer([:positive])}"

    {:ok, token} =
      Auth.create_token(raw, "lbl-#{raw}", "production", ["read", "write", "admin"], ws.id)

    token = token |> Ecto.Changeset.change(owner_user_id: user.id) |> Repo.update!()
    %{raw: raw, token: token, user: user}
  end

  defp get_as(raw, path) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> get(path)
  end

  describe "an email on the allowlist" do
    test "does not make its owner an operator, with only :operator_emails set", ctx do
      %{raw: raw, token: token, user: user} = owned_admin_token(ctx.ws, ctx.operator)
      Application.put_env(:barkpark, :operator_emails, [ctx.operator])

      refute RequirePlatformOperator.permits?(token)
      refute RequirePlatformOperator.listed?(token)
      refute RequirePlatformOperator.permits?(user)
      refute RequirePlatformOperator.listed?(user)
      assert get_as(raw, "/v1/plugins").status == 403
      refute AssignWriteCaller.build(token).operator?
      refute HostExecutionGate.instance_principal?(token)
    end

    test "does not make its owner an operator next to a token-id list", ctx do
      %{raw: raw, token: token} = owned_admin_token(ctx.ws, ctx.operator)
      %{raw: op_raw, token: op_token} = owned_admin_token(ctx.ws, "other-#{ctx.operator}")
      Application.put_env(:barkpark, :operator_emails, [ctx.operator])
      Application.put_env(:barkpark, :operator_token_ids, [op_token.id])

      refute RequirePlatformOperator.permits?(token)
      assert get_as(raw, "/v1/plugins").status == 403

      # control: same fixture, listed by id
      assert RequirePlatformOperator.permits?(op_token)
      assert get_as(op_raw, "/v1/plugins").status == 200
    end
  end

  describe "the token-id arm" do
    test "a listed token id is an operator, plug and permits?", ctx do
      %{raw: raw, token: token} = owned_admin_token(ctx.ws, ctx.operator)
      Application.put_env(:barkpark, :operator_token_ids, [" #{String.upcase(token.id)} "])

      assert RequirePlatformOperator.permits?(token)
      assert RequirePlatformOperator.listed?(token)
      assert get_as(raw, "/v1/plugins").status == 200
      assert AssignWriteCaller.build(token).operator?
    end

    test "a listed machine token with no owner is an operator", ctx do
      raw = "tok-#{System.unique_integer([:positive])}"

      {:ok, token} =
        Auth.create_token(raw, "lbl-#{raw}", "production", ["read", "write", "admin"], ctx.ws.id)

      Application.put_env(:barkpark, :operator_token_ids, [token.id])

      assert RequirePlatformOperator.permits?(token)
      assert get_as(raw, "/v1/plugins").status == 200
    end
  end

  describe "emails only" do
    test "is ARMED with no operator, not the UNSET pass-through", ctx do
      %{raw: raw, token: token, user: user} = owned_admin_token(ctx.ws, "admin-#{ctx.operator}")

      # control: truly unset, the admin bit alone passes
      refute RequirePlatformOperator.armed?()
      assert RequirePlatformOperator.permits?(token)
      assert get_as(raw, "/v1/plugins").status == 200

      Application.put_env(:barkpark, :operator_emails, [ctx.operator])

      assert RequirePlatformOperator.armed?()
      assert RequirePlatformOperator.allowlist() == %{token_ids: []}
      assert HostExecutionGate.allowlist_armed?()
      refute RequirePlatformOperator.permits?(token)
      refute RequirePlatformOperator.permits?(user)
      assert get_as(raw, "/v1/plugins").status == 403
    end

    test "logs the one boot warning and not the unset one", ctx do
      Application.put_env(:barkpark, :operator_emails, [ctx.operator])

      log =
        capture_log(fn ->
          RequirePlatformOperator.warn_if_legacy_emails()
          RequirePlatformOperator.warn_if_unset()
        end)

      assert log =~ "BARKPARK_OPERATOR_EMAILS is no longer used; set BARKPARK_OPERATOR_TOKEN_IDS"
      refute log =~ "UNSET"
      refute log =~ ctx.operator
    end

    test "no warning when it is not set" do
      Application.put_env(:barkpark, :operator_token_ids, ["x"])
      refute capture_log(fn -> RequirePlatformOperator.warn_if_legacy_emails() end) =~ "no longer"
    end
  end
end
