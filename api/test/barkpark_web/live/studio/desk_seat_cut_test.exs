defmodule BarkparkWeb.Studio.DeskSeatCutTest do
  @moduledoc """
  `/_desk` admits only workspace admins, at mount. An admin whose seat is
  cut while the desk is open leaves it, as one is sent off at mount
  (`DeskLive.seats_rechecked/1`, run by `LiveScope` on the seat change it
  hears). Before, the desk stayed open and its editor kept the form it read
  for the admin, private fields included, through later refreshes and
  patches.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Members, Role, RolePermission}

  @dataset "production"
  @secret "draft-private@example.invalid"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dsc-#{n}", name: "Desk seat cut #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    # A read-only custom role: no built-in role lacks `write`.
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    user = user!(ws, "admin", n)
    {:ok, raw} = Accounts.create_user_session_token(user)

    type = "dsc_#{n}"
    id = "dsc-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Seat cut #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(id),
          "title" => "Ada draft",
          "content" => %{"bio" => "Draft biography", "email" => @secret}
        },
        @dataset,
        scope
      )

    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     ws: ws,
     user: user,
     n: n,
     studio: studio,
     at: "#{studio}/_desk/#{type};#{id}"}
  end

  defp user!(ws, role, n) do
    email = "dsc-#{role}-#{n}-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, role, "user")
    user
  end

  defp open(c) do
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    # CONTROL: the admin's editor holds the draft's private field.
    assert render(view) =~ @secret
    view
  end

  defp left?(view) do
    ref = Process.monitor(view.pid)
    assert_receive {:DOWN, ^ref, :process, _pid, reason}, 2_000
    reason
  end

  test "an admin whose seat is cut to a read-only role leaves the desk", c do
    view = open(c)
    {:ok, _} = Members.update_role(c.ws.id, %{type: :user, id: c.user.id}, "reader")

    assert {:shutdown, {:live_redirect, %{to: to}}} = left?(view)
    assert to == c.studio
  end

  test "an admin made a plain member (write, no admin) leaves the desk too", c do
    view = open(c)
    {:ok, _} = Members.update_role(c.ws.id, %{type: :user, id: c.user.id}, "member")

    assert {:shutdown, {:live_redirect, %{to: to}}} = left?(view)
    assert to == c.studio
  end

  test "a token seat cut from admin leaves the desk", c do
    raw = "dsc-token-" <> Ecto.UUID.generate()
    {:ok, token} = Barkpark.Auth.create_token(raw, "dsc", @dataset, ~w(read write admin), c.ws.id)

    case TenancyAuth.membership(token.id, c.ws.id, :api_token) do
      nil -> {:ok, _} = TenancyAuth.create_membership(c.ws.id, token.id, "admin", "api_token")
      _ -> :ok
    end

    {:ok, _} = Members.update_role(c.ws.id, %{type: :api_token, id: token.id}, "admin")
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    view = open(%{c | conn: conn})
    {:ok, _} = Members.update_role(c.ws.id, %{type: :api_token, id: token.id}, "reader")

    assert {:shutdown, {:live_redirect, %{to: to}}} = left?(view)
    assert to == c.studio
  end

  test "CONTROL: another seat's change keeps the admin on the desk", c do
    view = open(c)
    other = user!(c.ws, "member", c.n)
    {:ok, _} = Members.update_role(c.ws.id, %{type: :user, id: other.id}, "reader")

    # The seat change was heard (the LiveView has handled it), and the
    # desk is still open with its editor.
    :sys.get_state(view.pid)
    assert Process.alive?(view.pid)
    assert render(view) =~ @secret
  end
end
