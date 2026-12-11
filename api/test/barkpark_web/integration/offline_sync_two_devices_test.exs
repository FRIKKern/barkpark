defmodule BarkparkWeb.Integration.OfflineSyncTwoDevicesTest do
  @moduledoc """
  barkpark#36447 slice 4 — the server half of barkdown#7's acceptance, end to
  end over HTTP against this server acting as "the cloud":

  > Edit the same paper offline on the laptop and on cloud; reconnect; both
  > edits land or the conflict card shows the diff; nothing silently lost.

  Two devices hold their own tokens in one workspace and talk only HTTP:
  `GET …/changes` (the cursor), `GET …/history?sinceRev=` (the pull),
  `POST …/mutate` with `ifRevisionID` (the replay, 412 on collision) and an
  `Idempotency-Key` (repeated delivery). Every call goes through the endpoint's
  router and plug pipelines in-process (ConnTest, no socket); nothing reaches
  into `Content` except the schema seed.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content}

  @dataset "two_devices"

  setup :reset_rate_limiter!

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "private",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "string"}
          ]
        },
        @dataset,
        workspace_id: ws.id,
        project_id: proj.id
      )

    laptop = device_token!(ws, "laptop")
    cloud = device_token!(ws, "cloud")

    %{base: "/w/#{ws.slug}/p/#{proj.slug}/v1/data", laptop: laptop, cloud: cloud}
  end

  test "offline edit + cloud edit on one paper: 412 with the diff, rebase, both land, nothing lost",
       ctx do
    # ── Both devices start in sync on paper p (and on q, deleted later). ──
    r0 = create!(ctx, ctx.laptop, "p", %{"title" => "T0", "body" => "B0"})
    _ = create!(ctx, ctx.laptop, "q", %{"title" => "doomed"})

    laptop_sync = changes(ctx, ctx.laptop, "0")
    cloud_sync = changes(ctx, ctx.cloud, "0")
    assert ids(laptop_sync) == ["drafts.p", "drafts.q"]
    assert ids(cloud_sync) == ids(laptop_sync)
    laptop_cursor = laptop_sync["cursor"]
    cloud_cursor = cloud_sync["cursor"]

    # ── The laptop goes offline and edits the title, based on r0. ──
    local_op = %{"id" => "p", "type" => "post", "set" => %{"title" => "T-laptop"}}

    # ── Meanwhile the cloud edits the body and deletes q. ──
    r1 =
      patch!(
        ctx,
        ctx.cloud,
        %{"id" => "p", "type" => "post", "set" => %{"body" => "B-cloud"}},
        r0
      )

    delete!(ctx, ctx.cloud, "q")

    # ── The laptop reconnects. 1: what changed since its cursor? ──
    seen = changes(ctx, ctx.laptop, laptop_cursor)
    p_change = by_id(seen, "drafts.p")
    assert p_change["rev"] == r1
    assert p_change["previous_rev"] == r0
    assert p_change["deleted"] == false
    # Deletion is told apart from missing access: q is reported, and deleted.
    assert %{"deleted" => true} = by_id(seen, "drafts.q")

    # ── 2: pull p's history since the laptop's base: the cloud's edit, with content. ──
    pulled = history_since(ctx, ctx.laptop, "p", r0)
    assert [%{"rev" => ^r1, "content" => remote}] = pulled["revisions"]
    assert remote["body"] == "B-cloud"

    # ── 3: replay the offline op under its base rev: a 412 naming both revs. ──
    stale = mutate(ctx, ctx.laptop, [%{"patch" => Map.put(local_op, "ifRevisionID", r0)}])
    assert stale.status == 412
    err = Jason.decode!(stale.resp_body)["error"]
    assert err["code"] == "precondition_failed"
    assert err["details"]["expected"] == r0
    assert err["details"]["actual"] == r1

    # The conflict card has everything it needs: base r0, the remote revision's
    # content from the pull (body B-cloud), and the local op (title T-laptop).
    # The fields do not overlap, so the client rebases onto r1 and replays.
    key = "laptop-op-#{System.unique_integer([:positive])}"
    rebased = [%{"patch" => Map.put(local_op, "ifRevisionID", r1)}]
    first = mutate(ctx, ctx.laptop, rebased, key)
    assert first.status == 200
    r2 = rev_of(first)
    refute r2 in [r0, r1]

    # ── Repeated delivery: the same request and key replays, writing nothing. ──
    again = mutate(ctx, ctx.laptop, rebased, key)
    assert again.status == 200
    assert rev_of(again) == r2
    assert history_since(ctx, ctx.laptop, "p", r2)["revisions"] == []

    # ── Both devices converge on one document holding both edits. ──
    for device <- [ctx.laptop, ctx.cloud] do
      doc = get_doc(ctx, device, "p")
      assert doc["_rev"] == r2
      assert doc["title"] == "T-laptop"
      assert doc["body"] == "B-cloud"
    end

    # The cloud's own cursor shows the laptop's landed edit, and q's delete.
    cloud_seen = changes(ctx, ctx.cloud, cloud_cursor)
    assert %{"rev" => ^r2, "previous_rev" => ^r1} = by_id(cloud_seen, "drafts.p")
    assert %{"deleted" => true} = by_id(cloud_seen, "drafts.q")

    # ── Second round: the laptop goes offline again from the cursor its resync
    # handed out, and the edits cross the other way (the laptop takes the body,
    # the cloud the title). A cursor issued mid-resync must not skip what follows.
    laptop_op2 = %{"id" => "p", "type" => "post", "set" => %{"body" => "B-laptop"}}

    r3 =
      patch!(
        ctx,
        ctx.cloud,
        %{"id" => "p", "type" => "post", "set" => %{"title" => "T-cloud"}},
        r2
      )

    seen2 = changes(ctx, ctx.laptop, seen["cursor"])
    assert %{"rev" => ^r3, "previous_rev" => ^r2, "deleted" => false} = by_id(seen2, "drafts.p")
    # q's delete was already handed to the laptop; a later cursor does not repeat it.
    assert by_id(seen2, "drafts.q") == nil

    # A revision carries `title` beside its id and the other fields in `content`.
    assert [%{"rev" => ^r3, "title" => "T-cloud"}] =
             history_since(ctx, ctx.laptop, "p", r2)["revisions"]

    stale2 = mutate(ctx, ctx.laptop, [%{"patch" => Map.put(laptop_op2, "ifRevisionID", r2)}])
    assert stale2.status == 412
    assert Jason.decode!(stale2.resp_body)["error"]["details"]["actual"] == r3
    r4 = patch!(ctx, ctx.laptop, laptop_op2, r3)

    for device <- [ctx.laptop, ctx.cloud] do
      assert %{"_rev" => ^r4, "title" => "T-cloud", "body" => "B-laptop"} =
               get_doc(ctx, device, "p")
    end

    assert %{"rev" => ^r4, "previous_rev" => ^r3} =
             by_id(changes(ctx, ctx.cloud, cloud_seen["cursor"]), "drafts.p")

    # Nothing silently lost: p's full history since r0 is every write, in order,
    # and each revision's content holds the edit that made it.
    full = history_since(ctx, ctx.cloud, "p", r0)["revisions"]
    assert Enum.map(full, & &1["rev"]) == [r1, r2, r3, r4]

    assert Enum.map(full, &{&1["title"], &1["content"]["body"]}) == [
             {"T0", "B-cloud"},
             {"T-laptop", "B-cloud"},
             {"T-cloud", "B-cloud"},
             {"T-cloud", "B-laptop"}
           ]
  end

  # ── HTTP helpers ───────────────────────────────────────────────────────────

  defp device_token!(ws, name) do
    raw = "device-#{name}-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "device #{name}", @dataset, ["read", "write"], ws.id)
    raw
  end

  defp as(raw, key \\ nil) do
    conn =
      scoped_conn()
      |> put_req_header("authorization", "Bearer #{raw}")
      |> put_req_header("content-type", "application/json")

    if key, do: put_req_header(conn, "idempotency-key", key), else: conn
  end

  defp mutate(ctx, raw, mutations, key \\ nil),
    do:
      raw
      |> as(key)
      |> post("#{ctx.base}/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))

  defp rev_of(conn) do
    [%{"document" => %{"_rev" => rev}}] = Jason.decode!(conn.resp_body)["results"]
    rev
  end

  defp create!(ctx, raw, id, fields) do
    conn = mutate(ctx, raw, [%{"create" => Map.merge(%{"_id" => id, "_type" => "post"}, fields)}])
    assert conn.status == 200, conn.resp_body
    rev_of(conn)
  end

  defp patch!(ctx, raw, op, if_rev) do
    conn = mutate(ctx, raw, [%{"patch" => Map.put(op, "ifRevisionID", if_rev)}])
    assert conn.status == 200, conn.resp_body
    rev_of(conn)
  end

  defp delete!(ctx, raw, id) do
    conn = mutate(ctx, raw, [%{"delete" => %{"id" => id, "type" => "post"}}])
    assert conn.status == 200, conn.resp_body
  end

  defp changes(ctx, raw, since),
    do: raw |> as() |> get("#{ctx.base}/changes/#{@dataset}?since=#{since}") |> json_response(200)

  defp history_since(ctx, raw, id, rev) do
    raw
    |> as()
    |> get(
      "#{ctx.base}/history/#{@dataset}/post/#{id}?" <> URI.encode_query(%{"sinceRev" => rev})
    )
    |> json_response(200)
  end

  defp get_doc(ctx, raw, id) do
    raw
    |> as()
    |> get("#{ctx.base}/doc/#{@dataset}/post/#{id}?perspective=drafts")
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp ids(body), do: Enum.map(body["changes"], & &1["doc_id"])
  defp by_id(body, id), do: Enum.find(body["changes"], &(&1["doc_id"] == id))
end
