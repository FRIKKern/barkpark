defmodule BarkparkCloud.Web.RouterAdminTokenRotateTest.FakeBox do
  @moduledoc """
  A box with a token table, for `:studio_link_http_client`. It answers by
  bearer: a live token reads admin, a revoked or unknown one gets 401. The
  mint and revoke routes change the table, so the test can ask the box what
  the old token gets after a rotation. `fail/1` makes one route answer 500;
  `{:revoke, id}` fails the revoke of that one id.

  Seats follow the box's rule. A minted token is seated in the mint's
  workspace and in each `workspaces` entry where the minter holds an admin
  seat; a `workspaces` entry where it does not refuses the mint 403. A revoke
  needs an actor seated in every workspace the target is seated in (403
  otherwise). `old_box/0` makes the mint ignore `workspaces`, as a box from
  before that field does.

  A revoke's `?successor=` query is kept (`revoke_queries/0`). A box from
  #36511 on answers `operator_slot_to` with it when the revoked id is on its
  operator list (`operator_listed/1`); `old_box/0` drops it.
  """

  def start(tokens, seats, roles \\ %{}),
    do:
      Agent.start_link(
        fn ->
          %{
            live: tokens,
            seats: seats,
            roles: roles,
            n: 0,
            fail: nil,
            old_box: false,
            mints: [],
            operator: [],
            revoke_queries: []
          }
        end,
        name: __MODULE__
      )

  def fail(route), do: Agent.update(__MODULE__, &%{&1 | fail: route})
  def old_box, do: Agent.update(__MODULE__, &%{&1 | old_box: true})
  def live?(token), do: Agent.get(__MODULE__, &Map.has_key?(&1.live, token))
  def seats(id), do: Agent.get(__MODULE__, &Map.get(&1.seats, id, []))
  def mints, do: Agent.get(__MODULE__, & &1.mints)
  def operator_listed(id), do: Agent.update(__MODULE__, &%{&1 | operator: [id]})
  def revoke_queries, do: Agent.get(__MODULE__, & &1.revoke_queries)

  def request(%{method: method, url: url, headers: headers} = req) do
    bearer =
      Enum.find_value(headers, fn {k, v} ->
        if String.downcase(k) == "authorization", do: String.replace_prefix(v, "Bearer ", "")
      end)

    body =
      case Jason.decode(req[:body] || "") do
        {:ok, %{} = map} -> map
        _ -> %{}
      end

    uri = URI.parse(url)
    query = URI.decode_query(uri.query || "")

    # Only a revoke reads its query; it rides in the body under "__query".
    route = route(method, uri.path)
    body = if match?({:revoke, _}, route), do: Map.put(body, "__query", query), else: body

    Agent.get_and_update(__MODULE__, fn s -> handle(s, route, bearer, body) end)
  end

  defp handle(s, {:revoke, _} = route, bearer, body),
    do:
      handle_gated(
        %{s | revoke_queries: s.revoke_queries ++ [body["__query"]]},
        route,
        bearer,
        body
      )

  defp handle(s, route, bearer, body) when route == :mint,
    do: handle_gated(%{s | mints: s.mints ++ [body]}, route, bearer, body)

  defp handle(s, route, bearer, body), do: handle_gated(s, route, bearer, body)

  defp handle_gated(%{live: live} = s, route, bearer, body) do
    cond do
      # As on a real box: capabilities answers any bearer, a dead one as public.
      route == :capabilities and not Map.has_key?(live, bearer) ->
        {reply(200, %{auth_tier: "public"}), s}

      not Map.has_key?(live, bearer) ->
        {reply(401, %{error: "unauthorized"}), s}

      s.fail == route ->
        {reply(500, %{error: "boom"}), s}

      route == :mint ->
        mint(s, bearer, body)

      true ->
        act(s, route, bearer, body["__query"])
    end
  end

  defp route(:get, "/v1/capabilities"), do: :capabilities
  defp route(:get, "/v1/tokens/current"), do: :current
  defp route(:post, "/w/acme/p/default/v1/tokens/elevated"), do: :mint
  defp route(:delete, "/w/acme/p/default/v1/tokens/" <> id), do: {:revoke, id}
  defp route(_, _), do: :other

  defp act(s, {:revoke, id}, bearer, query), do: revoke(s, id, bearer, query)
  defp act(s, route, bearer, _query), do: act(s, route, bearer)

  defp act(s, :capabilities, _bearer), do: {reply(200, %{auth_tier: "admin"}), s}

  defp act(s, :current, bearer),
    do:
      {reply(200, %{
         token: %{id: s.live[bearer], workspace: "acme"},
         memberships:
           for(
             ws <- Map.get(s.seats, s.live[bearer], []),
             do: %{workspace_slug: ws, role: role(s, s.live[bearer], ws)}
           )
       }), s}

  defp act(s, _, _bearer), do: {reply(404, %{}), s}

  defp revoke(s, id, bearer, query) do
    if Map.get(s.seats, id, []) -- Map.get(s.seats, s.live[bearer], []) == [] do
      live = s.live |> Enum.reject(fn {_raw, tid} -> tid == id end) |> Map.new()
      successor = query["successor"]

      body =
        if is_binary(successor) and id in s.operator and not s.old_box,
          do: %{revoked: %{id: id}, operator_slot_to: successor},
          else: %{revoked: %{id: id}}

      {reply(200, body), %{s | live: live}}
    else
      {reply(403, %{error: %{code: "forbidden"}}), s}
    end
  end

  defp role(s, id, ws), do: get_in(s.roles, [id, ws]) || "admin"

  defp mint(s, bearer, body) do
    actor = s.live[bearer]
    also = if s.old_box, do: [], else: List.wrap(body["workspaces"]) -- ["acme"]

    refused =
      Enum.find(also, fn ws ->
        ws not in Map.get(s.seats, actor, []) or role(s, actor, ws) not in ["owner", "admin"]
      end)

    if refused do
      {reply(403, %{error: %{code: "forbidden", reason: "not_workspace_admin"}}), s}
    else
      n = s.n + 1
      raw = "successor-secret-#{n}"
      id = "tok-successor-#{n}"

      {reply(201, %{token: raw, id: id}),
       %{s | n: n, live: Map.put(s.live, raw, id), seats: Map.put(s.seats, id, ["acme" | also])}}
    end
  end

  defp reply(status, map), do: {:ok, %{status: status, body: Jason.encode!(map)}}
end

defmodule BarkparkCloud.Web.RouterAdminTokenRotateTest.NotAdminSuccessor do
  @moduledoc "FakeBox, except a minted successor reads as a member on /v1/capabilities."
  alias BarkparkCloud.Web.RouterAdminTokenRotateTest.FakeBox

  def request(%{method: :get, url: url, headers: headers} = req) do
    successor? =
      Enum.any?(headers, fn {k, v} ->
        String.downcase(k) == "authorization" and String.contains?(v, "successor-secret")
      end)

    if URI.parse(url).path == "/v1/capabilities" and successor?,
      do: {:ok, %{status: 200, body: Jason.encode!(%{auth_tier: "member"})}},
      else: FakeBox.request(req)
  end

  def request(req), do: FakeBox.request(req)
end

defmodule BarkparkCloud.Web.RouterAdminTokenRotateTest do
  @moduledoc """
  `POST /v1/operator/barkparks/:id/admin-token/rotate` against a fake box that
  keeps a token table (`FakeBox` above), through the real router:

    * success: the successor is stored, seated in every workspace the old
      token was, the old token gets 401 from the box, the response carries
      ids and no secret, an audit row lands
    * a box that does not carry every seat, or a seat the old token does not
      administer, refuses the rotation and keeps the old token
    * a failure before the revoke completes (the mint, the successor's check,
      the revoke itself) leaves the old token stored and working, and no
      successor live
    * only a platform operator reaches it
  """
  use BarkparkCloud.DataCase, async: false
  import Plug.Test
  import Plug.Conn

  alias BarkparkCloud.{Accounts, Registry, Repo}
  alias BarkparkCloud.Accounts.AuditEvent
  alias BarkparkCloud.Registry.Vault
  alias BarkparkCloud.Web.Router
  alias __MODULE__.FakeBox

  @opts Router.init([])
  @password "correct-horse-battery"
  @old "held-admin-secret"
  @old_id "tok-held-1"

  setup do
    prior_client = Application.get_env(:barkpark_cloud, :studio_link_http_client)
    prior_ops = Application.get_env(:barkpark_cloud, :platform_admin_user_ids, [])
    Application.put_env(:barkpark_cloud, :studio_link_http_client, FakeBox)

    on_exit(fn ->
      Application.put_env(:barkpark_cloud, :studio_link_http_client, prior_client)
      Application.put_env(:barkpark_cloud, :platform_admin_user_ids, prior_ops)
    end)

    # The held token is seated in two workspaces, as gyl's is: only the old
    # token itself administers both, so only it can revoke itself.
    {:ok, _} = FakeBox.start(%{@old => @old_id}, %{@old_id => ["acme", "other"]})
    :ok
  end

  defp session(operator?) do
    {:ok, user} =
      Accounts.register_user(%{
        email: "user-#{System.unique_integer([:positive])}@example.com",
        password: @password
      })

    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "Team #{n}", slug: "team-#{n}"})
    {:ok, _} = Accounts.add_member(team, user, "owner")
    if operator?, do: Application.put_env(:barkpark_cloud, :platform_admin_user_ids, [user.id])
    {:ok, token} = Accounts.create_user_session_token(user)
    {team, token}
  end

  defp box(team) do
    n = System.unique_integer([:positive])
    {:ok, bp} = Registry.register_barkpark(team, %{name: "BP #{n}", slug: "bp-#{n}"})

    bp
    |> Ecto.Changeset.change(
      url: "https://box-#{n}.example.test",
      admin_token_encrypted: Vault.encrypt(@old)
    )
    |> Repo.update!()
    |> BarkparkCloud.UrlClaimFixtures.claim_url_host!()
  end

  defp rotate(id, token) do
    conn(:post, "/v1/operator/barkparks/#{id}/admin-token/rotate", "")
    |> put_req_header("authorization", "Bearer #{token}")
    |> Router.call(@opts)
  end

  defp stored(bp), do: Registry.reveal_admin_token(Registry.get_barkpark(bp.id))

  defp assert_old_kept(bp, conn, code) do
    assert Jason.decode!(conn.resp_body)["error"] == code, conn.resp_body
    assert stored(bp) == {:ok, @old}
    assert FakeBox.live?(@old)
    refute FakeBox.live?("successor-secret-1")
    refute Repo.get_by(AuditEvent, target_id: bp.id, action: "barkpark.admin_token_rotated")
  end

  test "success: the successor is stored and the old token gets 401" do
    {team, token} = session(true)
    bp = box(team)

    conn = rotate(bp.id, token)
    assert conn.status == 200, conn.resp_body
    refute conn.resp_body =~ @old
    refute conn.resp_body =~ "successor-secret"

    assert %{
             "ok" => true,
             "rotated" => %{
               "old_token_id" => @old_id,
               "new_token_id" => "tok-successor-1",
               "label" => "barkpark cloud admin",
               "workspace" => "acme",
               "seats_carried" => ["acme", "other"],
               "operator_slot_moved" => false,
               "old_token_status" => 401
             }
           } = Jason.decode!(conn.resp_body)

    # The old token names its successor when it revokes itself (#36511).
    assert FakeBox.revoke_queries() == [%{"successor" => "tok-successor-1"}]

    assert stored(bp) == {:ok, "successor-secret-1"}
    refute FakeBox.live?(@old)
    assert FakeBox.live?("successor-secret-1")

    # Every seat of the old token is carried, through the mint's `workspaces`.
    assert Enum.sort(FakeBox.seats("tok-successor-1")) == ["acme", "other"]
    assert [%{"workspaces" => ["other"]} = mint] = FakeBox.mints()

    # No `dataset` in the mint: the box would bind the successor to it, and the
    # operator's `bp setup` token would then 403 on every other dataset.
    refute Map.has_key?(mint, "dataset")

    audit = Repo.get_by!(AuditEvent, target_id: bp.id, action: "barkpark.admin_token_rotated")
    assert audit.team_id == team.id
    assert audit.metadata["old_token_id"] == @old_id
    assert audit.metadata["new_token_id"] == "tok-successor-1"
    assert audit.metadata["seats_carried"] == ["acme", "other"]
    refute inspect(audit.metadata) =~ "secret"
  end

  # #36511: a box whose operator token-id list names the old token moves the
  # slot to the successor in the revoke; Cloud reports and audits it.
  test "a box that lists the old token moves its operator slot to the successor" do
    {team, token} = session(true)
    bp = box(team)
    FakeBox.operator_listed(@old_id)

    conn = rotate(bp.id, token)
    assert conn.status == 200, conn.resp_body

    assert %{"operator_slot_moved" => true, "new_token_id" => "tok-successor-1"} =
             Jason.decode!(conn.resp_body)["rotated"]

    assert FakeBox.revoke_queries() == [%{"successor" => "tok-successor-1"}]

    audit = Repo.get_by!(AuditEvent, target_id: bp.id, action: "barkpark.admin_token_rotated")
    assert audit.metadata["operator_slot_moved"] == true
  end

  # A box from before #36511 ignores `?successor=`: the rotation still
  # succeeds and says the slot did not move.
  test "a box from before #36511 rotates and reports operator_slot_moved false" do
    {team, token} = session(true)
    bp = box(team)
    Agent.stop(FakeBox)
    # One seat only: an old box would not carry a second one.
    {:ok, _} = FakeBox.start(%{@old => @old_id}, %{@old_id => ["acme"]})
    FakeBox.operator_listed(@old_id)
    FakeBox.old_box()

    conn = rotate(bp.id, token)
    assert conn.status == 200, conn.resp_body
    assert Jason.decode!(conn.resp_body)["rotated"]["operator_slot_moved"] == false
    assert stored(bp) == {:ok, "successor-secret-1"}
  end

  test "a box that does not carry the seats is refused, and the old token is kept" do
    {team, token} = session(true)
    bp = box(team)
    FakeBox.old_box()

    conn = rotate(bp.id, token)
    assert conn.status == 409
    assert Jason.decode!(conn.resp_body)["seats_not_carried"] == ["other"]
    assert_old_kept(bp, conn, "box_too_old")
    # The successor was minted, found short of a seat, and revoked.
    assert FakeBox.seats("tok-successor-1") == ["acme"]
  end

  test "a seat the old token holds only as a member is not carried; the mint is refused" do
    {team, token} = session(true)
    bp = box(team)
    Agent.stop(FakeBox)

    {:ok, _} =
      FakeBox.start(%{@old => @old_id}, %{@old_id => ["acme", "other"]}, %{
        @old_id => %{"other" => "member"}
      })

    conn = rotate(bp.id, token)
    assert conn.status == 502
    assert Jason.decode!(conn.resp_body)["reason"] == "not_workspace_admin"
    assert_old_kept(bp, conn, "mint_refused")
    assert FakeBox.seats("tok-successor-1") == []
  end

  test "a refused mint keeps the old token stored and working" do
    {team, token} = session(true)
    bp = box(team)
    FakeBox.fail(:mint)

    assert_old_kept(bp, rotate(bp.id, token), "mint_refused")
  end

  test "a successor that does not read admin is revoked and the old token kept" do
    {team, token} = session(true)
    bp = box(team)
    Application.put_env(:barkpark_cloud, :studio_link_http_client, __MODULE__.NotAdminSuccessor)

    assert_old_kept(bp, rotate(bp.id, token), "minted_token_not_admin")
  end

  test "a refused revoke puts the old token back and revokes the successor" do
    {team, token} = session(true)
    bp = box(team)
    FakeBox.fail({:revoke, @old_id})

    assert_old_kept(bp, rotate(bp.id, token), "revoke_refused")
  end

  test "a team owner who is not an operator is refused and nothing changes" do
    {team, token} = session(false)
    bp = box(team)

    conn = rotate(bp.id, token)
    assert conn.status == 403
    assert stored(bp) == {:ok, @old}
    assert FakeBox.live?(@old)
  end

  test "an unknown id is a 404" do
    {_team, token} = session(true)
    assert rotate(Ecto.UUID.generate(), token).status == 404
  end
end
