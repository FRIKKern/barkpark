defmodule BarkparkWeb.DocumentSaveCapacityTest do
  # Sharing.refresh/0 updates the application-wide share registry.
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.DocumentSaveFixtures
  import Barkpark.RateLimiterSandbox
  import Ecto.Query

  alias Barkpark.{Accounts, AccountsFixtures, Auth, Repo, Sharing, Tenancy}
  alias Barkpark.Content.{CallerContext, DocumentSaveRequest, DocumentSaves}
  alias Barkpark.Content.Workers.DocumentSaveSweeper

  setup :reset_rate_limiter!
  setup :setup_save

  defp member(ctx) do
    user = AccountsFixtures.register_user(Ecto.UUID.generate() <> "@" <> "example.invalid")
    {:ok, _} = Tenancy.Auth.create_membership(ctx.ws.id, user.id, "member", "user")
    user
  end

  defp login(user) do
    {:ok, raw} = Accounts.create_user_session_token(user)

    # Mint the endpoint cookie on a separate conn. A preloaded test session
    # on the request would hide a limiter running before fetch_session.
    signed =
      scoped_conn()
      |> Map.put(:secret_key_base, @endpoint.config(:secret_key_base))
      |> Plug.Session.call(Plug.Session.init(@endpoint.session_options()))
      |> fetch_session()
      |> put_session("user_session", raw)
      |> send_resp(200, "")

    %{cookie: signed.resp_cookies[@endpoint.session_key()].value}
  end

  defp share(ctx) do
    for key <- [:shares, :shares_env] do
      previous = Application.get_env(:barkpark, key)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:barkpark, key),
          else: Application.put_env(:barkpark, key, previous)
      end)
    end

    Application.put_env(:barkpark, :shares_env, [])
    name = "#{ctx.ws.slug}/#{ctx.project.slug}/#{ctx.dataset}"
    {:ok, _} = Sharing.add_share(name <> ":docs:edit")

    mint = fn ->
      {:ok, {raw, token}} =
        Auth.create_share_token(ctx.ws.slug, ctx.project.slug, ctx.dataset, ["docs"])

      %{ctx | raw: raw, token: token}
    end

    {name, mint.(), mint.()}
  end

  # Exercise the real lock, reads and writes without exhausting the separate
  # HTTP requests-per-minute budget in high-volume setup loops.
  defp call(ctx, action, field \\ "body") do
    caller = ctx[:caller] || CallerContext.from_token(ctx.token)
    opts = [caller_context: caller, source: :api] ++ ctx.scope
    DocumentSaves.run(action, ctx.doc.doc_id, ctx.doc.type, ctx.dataset, field, opts)
  end

  defp slots(ctx) do
    doc = ctx.doc

    key =
      DocumentSaveRequest.document(ctx.ws.id, ctx.project.id, ctx.dataset, doc.type, doc.doc_id)

    from r in DocumentSaveRequest, where: r.document == ^key
  end

  defp expire(query) do
    time = DateTime.add(DocumentSaveRequest.now(), -1)
    Repo.update_all(query, set: [expires_at: time])
  end

  test "scoped save calls charge each signed-in member at one address independently", ctx do
    original = Application.get_env(:barkpark, :rate_limits, [])
    on_exit(fn -> Application.put_env(:barkpark, :rate_limits, original) end)
    limits = [write_per_minute: 1, session_write_per_minute: 3]
    Application.put_env(:barkpark, :rate_limits, limits)

    for path <- [ctx.base <> "/ops", ctx.base <> "/fields/body/ops"] do
      account = login(member(ctx))
      id = open_id(account, path)
      receipt = result(settle(account, path, id))
      assert close_id(account, path, receipt["next"]).status == 204
      refused = submit(account, path <> "/open", %{})
      assert json_response(refused, 429)["error"]["code"] == "rate_limited"
    end
  end

  test "members settle across logins and personal credentials, never across accounts", ctx do
    path = ctx.base <> "/ops"
    user = member(ctx)
    a = login(user)
    id = open_id(a, path)
    {personal, _} = service(ctx.ws, ctx.dataset, owner_user_id: user.id)
    saved = result(submit(%{ctx | raw: personal}, path, batch(id, ctx.rev)))
    assert result(settle(login(user), path, id)) == saved
    assert settle(login(member(ctx)), path, id).status == 404
    assert settle(ctx, path, id).status == 404
    assert {:error, :forbidden} = call(Map.put(ctx, :caller, CallerContext.anonymous()), :open)
  end

  test "the live edit grant is required even for a committed receipt", ctx do
    {name, a, b} = share(ctx)
    path = ctx.base <> "/fields/body/ops"
    id = open_id(a, path)
    saved = result(submit(a, path, batch(id, ctx.rev)))
    assert result(settle(a, path, id)) == saved
    assert settle(b, path, id).status == 404
    assert {:ok, _} = Sharing.add_share(name <> ":docs:read")
    assert settle(a, path, id).status == 403
    assert close_id(a, path, saved["next"]).status == 403
    assert submit(a, path <> "/open", %{}).status == 403
    assert submit(a, path, batch(id, ctx.rev)).status == 403
    assert {:ok, _} = Sharing.add_share(name <> ":docs:edit")
    assert result(settle(a, path, id)) == saved
  end

  test "a service credential supports 65 simultaneous canvases and independent receipts", ctx do
    {_, receipts} =
      Enum.reduce(1..65, {ctx.rev, []}, fn i, {rev, receipts} ->
        {:ok, %{next: id}} = call(ctx, :open)
        save = batch(id, rev, "Meet #{i}")["save"]
        {:ok, receipt} = call(ctx, {:write, id, save})
        {receipt.rev, [receipt | receipts]}
      end)

    assert length(Enum.uniq_by(receipts, & &1.requestId)) == 65

    for receipt <- receipts do
      assert {:ok, ^receipt} = call(ctx, {:settle, receipt.requestId})
    end

    assert read(ctx)["body"]["blocks"] == [para("Meet 65")]
  end

  @tag timeout: 120_000
  test "an open loop displaces only this share's oldest undecided slot across fields", ctx do
    {_, a, b} = share(ctx)
    path = ctx.base <> "/fields/body/ops"
    first = open_id(a, path)
    second = open_id(a, path)
    receipt = result(settle(a, path, second))

    for _ <- 3..512, do: assert({:ok, _} = call(a, :open))

    next = open_id(a, ctx.base <> "/ops")
    assert submit(a, path, batch(first, ctx.rev)).status == 410
    assert settle(a, path, first).status == 410
    assert close_id(a, path, first).status == 204
    assert result(settle(a, path, second)) == receipt
    assert result(submit(a, ctx.base <> "/ops", batch(next, ctx.rev)))["rev"] != ctx.rev
    assert Repo.aggregate(slots(ctx), :count) == 512
    assert is_binary(open_id(b, path))

    undecided = from r in slots(ctx), where: r.caller_id == ^a.token.id and is_nil(r.decided_id)

    for row <- Repo.all(undecided), do: assert({:ok, _} = call(a, {:settle, row.next_id}))

    limited = submit(a, path <> "/open", %{})
    assert json_response(limited, 429)["error"]["code"] == "save_capacity"
    assert result(settle(a, path, second)) == receipt
    assert result(settle(a, path, receipt["next"]))["outcome"] == "retired"
  end

  @tag timeout: 120_000
  test "768 decided token slots leave 256 slots for members on this document", ctx do
    {_, second} = service(ctx.ws, ctx.dataset)
    {_, third} = service(ctx.ws, ctx.dataset)

    for {token, count} <- [{ctx.token, 512}, {second, 256}] do
      fill(ctx, {:token, token.id}, count)
    end

    assert {:error, {:capacity, _}} = call(%{ctx | token: third}, :open)

    for _ <- 1..4 do
      uid = Ecto.UUID.generate()
      caller = CallerContext.from_user(uid, load_grants: false)
      member = Map.put(ctx, :caller, caller)
      fill(ctx, {:member, uid}, 63)
      {:ok, %{next: id}} = call(member, :open)
      assert {:ok, _} = call(member, {:settle, id})
      assert {:error, {:capacity, _}} = call(member, :open)
    end

    assert Repo.aggregate(slots(ctx), :count) == 1024
    another = CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
    assert {:error, {:capacity, _}} = call(Map.put(ctx, :caller, another), :open)
  end

  defp fill(ctx, {_, id} = principal, count) do
    key =
      DocumentSaveRequest.scope(
        ctx.ws.id,
        ctx.project.id,
        ctx.dataset,
        ctx.doc.type,
        ctx.doc.doc_id,
        "body",
        principal
      )

    time = DocumentSaveRequest.now()

    rows =
      for _ <- 1..count do
        Map.merge(key, %{
          next_id: Ecto.UUID.generate(),
          opened_at: time,
          expires_at: DateTime.add(time, 86_400)
        })
      end

    {^count, _} = Repo.insert_all(DocumentSaveRequest, rows)

    query =
      from r in slots(ctx),
        where: r.caller_id == ^id,
        update: [set: [decided_id: r.next_id, next_id: fragment("gen_random_uuid()")]]

    {^count, _} = Repo.update_all(query, [])
  end

  test "clean exits free slots, missed closes pause only that member until expiry", ctx do
    user = member(ctx)
    account = login(user)
    member = Map.put(ctx, :caller, CallerContext.from_user(user.id, load_grants: false))
    path = ctx.base <> "/fields/body/ops"
    assert read(ctx)["_rev"] == ctx.rev
    refute Repo.exists?(slots(ctx))

    for _ <- 1..65 do
      {:ok, %{next: id}} = call(member, :open)
      {:ok, receipt} = call(member, {:write, id, batch(id, ctx.rev, "Meet")["save"]})
      assert receipt.no_op
      assert {:ok, :closed} = call(member, {:close, receipt.next})
      assert {:error, :request_gone} = call(member, {:settle, id})
    end

    refute Repo.exists?(slots(ctx))

    ids =
      for i <- 1..64 do
        field = Enum.at(~w(body description intro field_revs), rem(i, 4))
        {:ok, %{next: id}} = call(member, :open, field)
        {:ok, _} = call(member, {:settle, id}, field)
        id
      end

    last = List.last(ids)
    first = hd(ids)
    expiry = DateTime.add(DocumentSaveRequest.now(), 300)
    Repo.update_all(where(slots(ctx), [r], r.decided_id == ^first), set: [expires_at: expiry])
    limited = submit(account, path <> "/open", %{})
    assert json_response(limited, 429)["error"]["code"] == "save_capacity"
    [seconds] = get_resp_header(limited, "retry-after")
    assert String.to_integer(seconds) in 1..300
    assert result(settle(account, path, last))["outcome"] == "retired"
    assert is_binary(open_id(ctx, path))
    expire(where(slots(ctx), [r], r.decided_id == ^first))
    assert is_binary(open_id(account, path))
    refute Repo.get_by(DocumentSaveRequest, decided_id: first)
  end

  test "replay never renews, expired IDs are gone before and after the hourly sweep", ctx do
    path = ctx.base <> "/ops"
    id = open_id(ctx, path)
    body = batch(id, ctx.rev)
    saved = result(submit(ctx, path, body))
    row = Repo.get_by!(DocumentSaveRequest, decided_id: id)
    assert DateTime.diff(row.expires_at, row.opened_at) >= 86_400
    assert result(submit(ctx, path, body)) == saved
    assert result(settle(ctx, path, id)) == saved
    assert Repo.reload!(row).expires_at == row.expires_at
    live = open_id(ctx, path)
    expire(where(slots(ctx), [r], r.decided_id == ^id))
    assert settle(ctx, path, id).status == 410
    assert submit(ctx, path, body).status == 410
    assert Repo.reload!(row)
    assert :ok = DocumentSaveSweeper.perform(%Oban.Job{})
    refute Repo.get(DocumentSaveRequest, row.id)
    assert settle(ctx, path, id).status == 410
    assert submit(ctx, path, body).status == 410
    assert result(settle(ctx, path, live))["outcome"] == "retired"
    assert read(ctx)["_rev"] == saved["rev"]
  end
end
