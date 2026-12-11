defmodule BarkparkWeb.Studio.PairDeviceLiveTest do
  @moduledoc """
  **Pair a device** in Studio (`…/studio/_pair`, `BarkparkWeb.Studio.PairDeviceLive`).

  The signed-in user types the app's code, sees the device name, passes
  step-up and approves. The token goes to the app's poll and never into the
  page.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Barkpark.AccountsFixtures, only: [register_user: 1]

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Auth.{AppPairing, AppPairings}
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @password "correct-horse-battery"
  @secret String.duplicate("p", 40)

  setup %{conn: conn} do
    # The page meters lookups per IP, and every LiveView test connects from
    # 127.0.0.1: start each test with that bucket full.
    for {{:app_pairing, _, _} = key, _} <- :ets.tab2list(:barkpark_rate_limiter),
        do: :ets.delete(:barkpark_rate_limiter, key)

    {:ok, ws} =
      Tenancy.create_workspace(%{
        slug: "pair-ui-#{System.unique_integer([:positive])}",
        name: "P"
      })

    {:ok, _proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    user = register_user("pair-ui-#{System.unique_integer([:positive])}@example.test")
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "owner", "user")

    %{conn: conn, ws: ws, user: user, path: "/w/#{ws.slug}/p/default/d/production/studio/_pair"}
  end

  defp mount!(ctx, session_opts \\ []) do
    {:ok, raw} = Accounts.create_user_session_token(ctx.user, session_opts)
    {:ok, view, html} = live(init_test_session(ctx.conn, %{"user_session" => raw}), ctx.path)
    {view, html}
  end

  defp lookup(view, code), do: view |> form("#pair-code-form", %{code: code}) |> render_submit()

  defp approve(view, params \\ %{}),
    do: view |> form("#pair-approve-form", params) |> render_submit()

  test "code, device name, password, approved: the app collects a self-minted token the page never shows",
       ctx do
    {:ok, %{pairing: pairing, code: code}} = AppPairings.start("Ada's Pixel", @secret)
    {view, html} = mount!(ctx)
    assert html =~ "Pair a device"
    assert html =~ ctx.user.email

    html = lookup(view, code)
    assert html =~ "Ada&#39;s Pixel"
    assert has_element?(view, "input[name=password][type=password]")

    html = approve(view, %{password: @password})
    assert html =~ ~s(data-test-id="pair-done")
    refute html =~ @password

    assert {:ok, %{token: raw}} = AppPairings.collect(pairing.id, @secret)
    {:ok, token} = Auth.verify_token(raw)
    assert token.self_minted
    assert token.owner_user_id == ctx.user.id
    assert token.workspace_id == ctx.ws.id

    refute render(view) =~ raw
    refute render(view) =~ "bpapp_"
  end

  test "approving without the password is refused and approves nothing", ctx do
    {:ok, %{pairing: pairing, code: code}} = AppPairings.start("Pixel", @secret)
    {view, _html} = mount!(ctx)
    lookup(view, code)

    html = approve(view, %{password: ""})
    assert html =~ "Enter your current password to approve."
    assert Repo.get!(AppPairing, pairing.id).status == "pending"

    html = approve(view, %{password: "wrong-password"})
    assert html =~ "That password is not correct."
    assert Repo.get!(AppPairing, pairing.id).status == "pending"
    assert AppPairings.collect(pairing.id, @secret) == :pending
  end

  test "an MFA-fresh session approves without a password field", ctx do
    {:ok, %{pairing: pairing, code: code}} = AppPairings.start("Pixel", @secret)
    {view, _html} = mount!(ctx, mfa_verified: true)
    lookup(view, code)

    refute has_element?(view, "input[name=password]")
    assert approve(view) =~ ~s(data-test-id="pair-done")
    assert Repo.get!(AppPairing, pairing.id).status == "approved"
  end

  test "the confirm step shows when the code was started and its network, coarsely", ctx do
    {:ok, %{pairing: pairing, code: code}} =
      AppPairings.start("Pixel", @secret, "203.0.113.77")

    {view, _html} = mount!(ctx)
    html = lookup(view, code)
    assert html =~ "less than a minute ago"
    assert html =~ "203.0.113.0/24"
    refute html =~ "203.0.113.77"

    Repo.get!(AppPairing, pairing.id)
    |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(), -3 * 60))
    |> Repo.update!()

    view |> element("button", "Cancel") |> render_click()
    html = lookup(view, code)
    assert html =~ "3 minutes ago"
  end

  test "a code started from an address that did not parse shows an unknown network", ctx do
    {:ok, %{code: code}} = AppPairings.start("Pixel", @secret, "unknown")
    {view, _html} = mount!(ctx)

    lookup(view, code)
    assert view |> element(~s([data-test-id="pair-network"])) |> render() =~ "unknown"
  end

  test "a session revoked between the lookup and the approval approves nothing", ctx do
    {:ok, %{pairing: pairing, code: code}} = AppPairings.start("Pixel", @secret)
    {:ok, raw} = Accounts.create_user_session_token(ctx.user)
    {:ok, view, _html} = live(init_test_session(ctx.conn, %{"user_session" => raw}), ctx.path)
    lookup(view, code)
    assert has_element?(view, "#pair-approve-form")

    # The revocation lands before any teardown reaches the page.
    hash = Accounts.UserSession.hash_token(raw)

    {1, _} =
      from(s in Accounts.UserSession, where: s.token_hash == ^hash)
      |> Repo.update_all(set: [revoked_at: DateTime.utc_now()])

    assert {:error, {:redirect, %{to: "/login"}}} = approve(view, %{password: @password})

    row = Repo.get!(AppPairing, pairing.id)
    assert row.status == "pending"
    assert row.approved_by_user_id == nil
    assert AppPairings.collect(pairing.id, @secret) == :pending
  end

  test "an expired code matches nothing", ctx do
    {:ok, %{pairing: pairing, code: code}} = AppPairings.start("Pixel", @secret)

    Repo.get!(AppPairing, pairing.id)
    |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(), -1))
    |> Repo.update!()

    {view, _html} = mount!(ctx)
    assert lookup(view, code) =~ "No device is waiting with that code."
    refute has_element?(view, "#pair-approve-form")
  end

  test "guessing codes runs out: the eleventh lookup is refused even with the right code", ctx do
    {:ok, %{code: code}} = AppPairings.start("Pixel", @secret)
    {view, _html} = mount!(ctx)

    for _ <- 1..10, do: assert(lookup(view, "AAAA-AAAA") =~ "No device is waiting")

    assert lookup(view, code) =~ "Too many attempts."
    refute has_element?(view, "#pair-approve-form")
  end
end
