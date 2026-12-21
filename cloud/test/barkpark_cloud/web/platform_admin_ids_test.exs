defmodule BarkparkCloud.Web.PlatformAdminIdsTest do
  @moduledoc """
  Platform-admin status comes from the user-id allowlist
  (`:platform_admin_user_ids`, fed by `PLATFORM_ADMIN_USER_IDS`) and from
  nothing else. The legacy email list (`:platform_admin_emails`) is set in
  several cases here to show it does not take part.

  `async: false`: both keys are node-global Application config.
  """
  use BarkparkCloud.DataCase, async: false
  import Plug.Test
  import Plug.Conn

  alias BarkparkCloud.{Accounts, PlatformAdmins}
  alias BarkparkCloud.Web.Router

  @opts Router.init([])
  @password "correct-horse-battery"

  setup do
    BarkparkCloud.DeviceAuth.RateLimiter.reset()
    prior_emails = Application.get_env(:barkpark_cloud, :platform_admin_emails, [])
    prior_ids = Application.get_env(:barkpark_cloud, :platform_admin_user_ids, [])

    on_exit(fn ->
      Application.put_env(:barkpark_cloud, :platform_admin_emails, prior_emails)
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, prior_ids)
    end)

    Application.put_env(:barkpark_cloud, :platform_admin_emails, [])
    Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [])
    :ok
  end

  defp unique_email(tag), do: "#{tag}-#{System.unique_integer([:positive])}@example.test"

  defp user_fixture(tag \\ "user") do
    {:ok, user} = Accounts.register_user(%{email: unique_email(tag), password: @password})
    user
  end

  defp call(method, path, body \\ nil, token \\ nil) do
    conn =
      case body do
        nil ->
          conn(method, path)

        b ->
          conn(method, path, Jason.encode!(b))
          |> put_req_header("content-type", "application/json")
      end

    conn = if token, do: put_req_header(conn, "authorization", "Bearer #{token}"), else: conn
    Router.call(conn, @opts)
  end

  defp session_token(user) do
    {:ok, token} = Accounts.create_user_session_token(user)
    token
  end

  defp me_operator?(token) do
    conn = call(:get, "/v1/me", nil, token)
    assert conn.status == 200
    Jason.decode!(conn.resp_body)["user"]["platform_operator"]
  end

  defp operator_status(token), do: call(:get, "/v1/operator/autoupdate", nil, token).status

  describe "through the router" do
    test "a user on the email list but not on the id list is not a platform admin" do
      user = user_fixture()
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [user.email])
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [Ecto.UUID.generate()])
      token = session_token(user)

      assert me_operator?(token) == false
      assert operator_status(token) == 403
    end

    test "a user on the id list is a platform admin" do
      user = user_fixture()
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [user.id])
      token = session_token(user)

      assert me_operator?(token) == true
      assert operator_status(token) == 200
    end

    test "an id-listed entry matches in any letter case and with surrounding entries" do
      user = user_fixture()

      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [
        "not-a-uuid",
        String.upcase(user.id)
      ])

      assert operator_status(session_token(user)) == 200
    end

    test "an email-only configuration has no platform admin" do
      user = user_fixture()
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [user.email])
      token = session_token(user)

      assert me_operator?(token) == false
      conn = call(:get, "/v1/operator/autoupdate", nil, token)
      assert conn.status == 403
      assert Jason.decode!(conn.resp_body)["allowlist"] == "unconfigured"
    end

    test "an id list of only invalid entries has no platform admin" do
      user = user_fixture()
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [user.email])
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, ["not-a-uuid", "12345"])
      token = session_token(user)

      assert me_operator?(token) == false
      assert operator_status(token) == 403
    end

    test "registering an address on the email list grants nothing" do
      email = unique_email("listed")
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [email])

      conn = call(:post, "/v1/auth/register", %{email: email, password: @password})
      assert conn.status == 201
      token = Jason.decode!(conn.resp_body)["token"]

      assert me_operator?(token) == false
      assert operator_status(token) == 403
    end

    test "with neither list set, nobody is a platform admin" do
      user = user_fixture()
      token = session_token(user)

      assert me_operator?(token) == false
      conn = call(:get, "/v1/operator/autoupdate", nil, token)
      assert conn.status == 403
      assert Jason.decode!(conn.resp_body)["allowlist"] == "unconfigured"
    end
  end

  describe "PlatformAdmins" do
    test "parse_env trims entries and drops blanks; unset is empty" do
      assert PlatformAdmins.parse_env(nil) == []
      assert PlatformAdmins.parse_env("") == []
      assert PlatformAdmins.parse_env(" a , b ,, ") == ["a", "b"]
    end

    test "user_ids keeps valid UUIDs only, lowercased and de-duplicated" do
      id = Ecto.UUID.generate()

      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [
        String.upcase(id),
        "junk",
        id
      ])

      assert PlatformAdmins.user_ids() == [id]
    end

    test "a 16-character entry is not taken as a binary id" do
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, ["sixteen-chars-xx"])

      assert PlatformAdmins.user_ids() == []
      assert PlatformAdmins.normalize_id("sixteen-chars-xx") == :error
    end

    test "admin? is false for a non-user and for a user off the list" do
      user = user_fixture()
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [Ecto.UUID.generate()])

      refute PlatformAdmins.admin?(user)
      refute PlatformAdmins.admin?(nil)
      refute PlatformAdmins.admin?(%{id: user.id})
    end

    test "emails are derived from the id list, skipping ids with no user" do
      a = user_fixture("a")
      b = user_fixture("b")
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [unique_email("other")])

      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [
        b.id,
        Ecto.UUID.generate(),
        a.id
      ])

      assert PlatformAdmins.emails() == [b.email, a.email]
    end

    test "boot warning: email list set and id list unset" do
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [unique_email("legacy")])

      assert PlatformAdmins.boot_warnings() == [
               "PLATFORM_ADMIN_EMAILS is no longer used for authorization; set PLATFORM_ADMIN_USER_IDS"
             ]
    end

    test "boot warning: invalid id entries are counted, never echoed" do
      Application.put_env(:barkpark_cloud, :platform_admin_emails, [unique_email("legacy")])

      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [
        "canary-entry-one",
        "canary-entry-two"
      ])

      assert [warning] = PlatformAdmins.boot_warnings()
      assert warning =~ "2 entries"
      refute warning =~ "canary"
    end

    test "no boot warning with valid ids, or with nothing set" do
      assert PlatformAdmins.boot_warnings() == []

      Application.put_env(:barkpark_cloud, :platform_admin_emails, [unique_email("legacy")])
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [Ecto.UUID.generate()])
      assert PlatformAdmins.boot_warnings() == []
    end
  end
end
