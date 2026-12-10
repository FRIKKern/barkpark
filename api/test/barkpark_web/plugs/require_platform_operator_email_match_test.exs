defmodule BarkparkWeb.Plugs.RequirePlatformOperatorEmailMatchTest do
  @moduledoc """
  The email arm of `BarkparkWeb.Plugs.RequirePlatformOperator` admits a token
  owner only when the stored email IS an allowlist entry in the plug's one
  canonical form, never when the two only agree after normalisation.

  Each stored email is written straight to the row, past the `User` changeset,
  because rows that predate the stricter email format keep what they hold.

  Every refusal is paired with a control that is admitted through the same
  fixture, so a refusal cannot come from a broken fixture or route.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Repo
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  @password "correct-horse-battery-staple"

  setup :reset_rate_limiter!

  setup do
    prev_emails = Application.get_env(:barkpark, :operator_emails, [])
    prev_ids = Application.get_env(:barkpark, :operator_token_ids, [])

    on_exit(fn ->
      Application.put_env(:barkpark, :operator_emails, prev_emails)
      Application.put_env(:barkpark, :operator_token_ids, prev_ids)
    end)

    n = System.unique_integer([:positive])
    operator = "kops-#{n}@example.com"
    accented = "åse-#{n}@example.com"

    Application.put_env(:barkpark, :operator_emails, [operator, accented])
    Application.put_env(:barkpark, :operator_token_ids, [])

    %{ws: create_workspace!(), operator: operator, accented: accented, n: n}
  end

  # A user whose STORED email is exactly `stored`, seated as admin in `ws`,
  # holding an admin token bound to `ws` and owned by that user.
  defp owned_admin_token(ws, stored) do
    {:ok, user} =
      Accounts.register_user(%{
        email: "fixture-#{System.unique_integer([:positive])}@example.com",
        password: @password
      })

    user = user |> Ecto.Changeset.change(email: stored) |> Repo.update!()
    {:ok, _} = Barkpark.Tenancy.Auth.create_membership(ws.id, user.id, "admin", "user")

    raw = "tok-#{System.unique_integer([:positive])}"

    {:ok, token} =
      Auth.create_token(raw, "lbl-#{raw}", "production", ["read", "write", "admin"], ws.id)

    token = token |> Ecto.Changeset.change(owner_user_id: user.id) |> Repo.update!()
    %{raw: raw, token: token, stored: Repo.reload!(user).email}
  end

  defp get_as(raw, path) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> get(path)
  end

  defp cp(codepoint), do: <<codepoint::utf8>>

  defp variants(ctx) do
    [
      {:trailing_2003, ctx.operator <> cp(0x2003)},
      {:trailing_00a0, ctx.operator <> cp(0x00A0)},
      {:trailing_3000, ctx.operator <> cp(0x3000)},
      {:trailing_0085, ctx.operator <> cp(0x0085)},
      {:leading_00a0, cp(0x00A0) <> ctx.operator},
      {:leading_3000, cp(0x3000) <> ctx.operator},
      {:case_folded_k, cp(0x212A) <> String.slice(ctx.operator, 1..-1//1)},
      {:case_folded_accent, String.upcase(ctx.accented)}
    ]
  end

  test "the exact operator email is admitted (control)", ctx do
    %{raw: raw, token: token, stored: stored} = owned_admin_token(ctx.ws, ctx.operator)
    assert stored == ctx.operator

    assert RequirePlatformOperator.permits?(token)
    assert get_as(raw, "/v1/plugins").status == 200
  end

  test "an email that only matches after normalisation is not an operator", ctx do
    results =
      for {name, stored} <- variants(ctx) do
        %{raw: raw, token: token, stored: actual} = owned_admin_token(ctx.ws, stored)
        # non-vacuity: the row really holds the variant, not the operator email
        assert actual == stored and actual != ctx.operator, "fixture #{name} was rewritten"

        {name, RequirePlatformOperator.permits?(token), get_as(raw, "/v1/plugins").status}
      end

    admitted = for {name, permits, status} <- results, permits or status != 403, do: name

    assert admitted == [],
           "admitted as operator: #{inspect(admitted)}\n#{inspect(results, pretty: true)}"
  end

  test "an admitted control and a refused variant differ only in the stored email", ctx do
    %{token: control} = owned_admin_token(ctx.ws, ctx.operator)
    %{token: variant} = owned_admin_token(ctx.ws, ctx.operator <> cp(0x2003))

    assert RequirePlatformOperator.permits?(control)
    refute RequirePlatformOperator.permits?(variant)
    assert RequirePlatformOperator.listed?(control)
    refute RequirePlatformOperator.listed?(variant)
  end

  test "an allowlist entry in another case still admits its ASCII owner", ctx do
    Application.put_env(:barkpark, :operator_emails, ["  " <> String.upcase(ctx.operator) <> " "])
    %{raw: raw, token: token} = owned_admin_token(ctx.ws, ctx.operator)

    assert RequirePlatformOperator.permits?(token)
    assert get_as(raw, "/v1/plugins").status == 200
  end

  test "an allowlist entry that matches no owner still arms the allowlist", ctx do
    Application.put_env(:barkpark, :operator_emails, [ctx.operator <> cp(0x00A0)])
    %{raw: raw, token: token} = owned_admin_token(ctx.ws, ctx.operator)

    refute RequirePlatformOperator.allowlist() == %{emails: [], token_ids: []}
    refute RequirePlatformOperator.permits?(token)
    assert get_as(raw, "/v1/plugins").status == 403
  end

  describe "the token-id arm" do
    test "a listed token id is admitted whatever its owner's email holds", ctx do
      %{raw: raw, token: token} = owned_admin_token(ctx.ws, ctx.operator <> cp(0x2003))
      Application.put_env(:barkpark, :operator_token_ids, [token.id])

      assert RequirePlatformOperator.permits?(token)
      assert get_as(raw, "/v1/plugins").status == 200
    end

    test "a listed machine token with no owner is admitted", ctx do
      raw = "tok-#{System.unique_integer([:positive])}"

      {:ok, token} =
        Auth.create_token(raw, "lbl-#{raw}", "production", ["read", "write", "admin"], ctx.ws.id)

      Application.put_env(:barkpark, :operator_token_ids, [String.upcase(token.id)])

      assert RequirePlatformOperator.permits?(token)
      assert get_as(raw, "/v1/plugins").status == 200
    end
  end
end
