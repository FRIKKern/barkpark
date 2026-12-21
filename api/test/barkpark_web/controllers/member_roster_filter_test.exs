defmodule BarkparkWeb.MemberRosterFilterTest do
  @moduledoc """
  `GET /w/:ws/p/:proj/v1/members` filters (task-f9d583b3c3ee530c, #22998).

  A people picker paged through every revoked token: on one live workspace the
  roster was 17 people, 21 live tokens and 231 revoked tokens. Revoked tokens
  can no longer reach the workspace, so the roster leaves them out unless the
  caller asks with `?include=revoked` (audit views). `?kind=person|token`
  narrows it to one principal kind.

  The line this suite guards: a REVOKED token is hidden, a seat whose identity
  is GONE is not. `Barkpark.Tenancy.Members.list_members/2` keeps a seat whose
  user was deleted or whose token was purged on purpose, so an owner can see
  and remove it. `total` must count the same rows the page shows, or a
  paginator walks into pages that do not exist.
  """
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Auth
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Members
  alias Barkpark.Tenancy.Membership

  @dataset "production"

  setup do
    ws = create_workspace!("roster-filter-#{System.unique_integer([:positive])}")
    project = create_project!(ws)

    admin_raw = "roster-filter-admin-#{System.unique_integer([:positive])}"

    {:ok, admin} =
      Auth.create_token(admin_raw, "admin-token", @dataset, ["read", "write", "admin"])

    {:ok, _} = TenancyAuth.create_membership(ws.id, admin.id, "admin", "api_token")

    person = "person-#{System.unique_integer([:positive])}@example.com"
    {:ok, _} = Members.add_user_member(ws.id, person, "member")

    live = seat_token!(ws, "live-token")
    revoked = seat_token!(ws, "revoked-token")
    {:ok, _} = Auth.revoke_token(revoked)

    # A seat whose user was deleted: the membership row outlives the account.
    # `create_membership/4` refuses a missing user, so the orphan row is
    # written directly, as a deletion after seating leaves it.
    gone_user = Ecto.UUID.generate()

    Repo.insert!(%Membership{
      workspace_id: ws.id,
      principal_id: gone_user,
      principal_type: "user",
      role: "member"
    })

    # A seat whose token row was purged: no token, so no revoked_at to read.
    purged = seat_token!(ws, "purged-token")
    Repo.delete!(purged)

    %{
      base: "/w/#{ws.slug}/p/#{project.slug}/v1/members",
      admin_raw: admin_raw,
      admin: admin,
      person: person,
      live: live,
      revoked: revoked,
      gone_user: gone_user,
      purged: purged
    }
  end

  defp seat_token!(ws, label) do
    raw = "#{label}-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, label, @dataset, ["read"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "member", "api_token")
    token
  end

  defp list(ctx, query) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{ctx.admin_raw}")
    |> get(ctx.base <> query)
  end

  defp ids(body), do: body["members"] |> Enum.map(& &1["principal_id"]) |> Enum.sort()

  describe "revoked tokens" do
    test "are left out by default; people, live tokens and gone identities stay", ctx do
      body = ctx |> list("") |> json_response(200)

      assert ids(body) ==
               Enum.sort([
                 ctx.admin.id,
                 ctx.live.id,
                 ctx.gone_user,
                 ctx.purged.id,
                 person_id(ctx)
               ])

      refute ctx.revoked.id in ids(body)
      assert Enum.all?(body["members"], &(&1["revoked"] != true))
      assert body["total"] == 5
      assert body["count"] == 5
      assert body["hasMore"] == false
    end

    test "come back with ?include=revoked, counted in total", ctx do
      body = ctx |> list("?include=revoked") |> json_response(200)

      assert ctx.revoked.id in ids(body)
      assert Enum.find(body["members"], &(&1["principal_id"] == ctx.revoked.id))["revoked"]
      assert body["total"] == 6
      assert body["count"] == 6
    end

    test "control: with nothing revoked, the default and ?include=revoked agree", ctx do
      {:ok, _} = Members.remove_member(workspace_id(ctx), %{type: :api_token, id: ctx.revoked.id})

      default = ctx |> list("") |> json_response(200)
      included = ctx |> list("?include=revoked") |> json_response(200)

      assert ids(default) == ids(included)
      assert default["total"] == included["total"]
    end

    test "do not leave phantom pages: total and hasMore follow the filtered roster", ctx do
      page = ctx |> list("?limit=4&offset=0") |> json_response(200)
      assert page["total"] == 5
      assert page["hasMore"] == true
      assert page["nextOffset"] == 4

      last = ctx |> list("?limit=4&offset=4") |> json_response(200)
      assert last["count"] == 1
      assert last["hasMore"] == false
      refute Map.has_key?(last, "nextOffset")
    end
  end

  describe "?kind=" do
    test "person lists only human seats, deleted users included", ctx do
      body = ctx |> list("?kind=person") |> json_response(200)

      assert Enum.all?(body["members"], &(&1["principal_type"] == "user"))
      assert ids(body) == Enum.sort([ctx.gone_user, person_id(ctx)])
      assert body["total"] == 2
    end

    test "token lists only token seats, revoked ones left out", ctx do
      body = ctx |> list("?kind=token") |> json_response(200)

      assert Enum.all?(body["members"], &(&1["principal_type"] == "api_token"))
      assert ids(body) == Enum.sort([ctx.admin.id, ctx.live.id, ctx.purged.id])
      assert body["total"] == 3
    end

    test "token with ?include=revoked adds the revoked ones", ctx do
      body = ctx |> list("?kind=token&include=revoked") |> json_response(200)

      assert ids(body) == Enum.sort([ctx.admin.id, ctx.live.id, ctx.purged.id, ctx.revoked.id])
      assert body["total"] == 4
    end
  end

  describe "a bad filter" do
    test "an unknown kind is 422, not a 500 and not the whole roster", ctx do
      body = ctx |> list("?kind=robot") |> json_response(422)
      assert body["error"]["code"] == "unprocessable"
      assert body["error"]["message"] =~ "kind"
    end

    test "an unknown include is 422", ctx do
      body = ctx |> list("?include=deleted") |> json_response(422)
      assert body["error"]["code"] == "unprocessable"
      assert body["error"]["message"] =~ "include"
    end

    test "a repeated or non-string kind is 422", ctx do
      assert ctx |> list("?kind[]=person") |> json_response(422)
    end
  end

  describe "in-process callers" do
    test "Members.list_members/1 still returns every seat, revoked included", ctx do
      ws_id = workspace_id(ctx)
      all = ws_id |> Members.list_members() |> Enum.map(& &1.principal_id)

      assert ctx.revoked.id in all
      assert length(all) == 6
    end
  end

  defp person_id(ctx), do: Barkpark.Accounts.get_user_by_email(ctx.person).id

  defp workspace_id(ctx) do
    [_, slug | _] = String.split(ctx.base, "/", trim: true)
    Repo.get_by!(Barkpark.Tenancy.Workspace, slug: slug).id
  end
end
