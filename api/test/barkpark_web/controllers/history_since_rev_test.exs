defmodule BarkparkWeb.HistorySinceRevTest do
  @moduledoc """
  barkpark#36447 slice 2 — `GET …/v1/data/history/:dataset/:type/:doc_id?sinceRev=`,
  the per-paper history pull of offline sync (barkdown#7).

  A client holding a document at some `_rev` pulls the revisions written after
  it, oldest first, with content, and pages on with `next_since_rev`. Inside
  the caller's scope, a document it cannot see answers 404 whatever the reason
  (unknown, another workspace's, another owner's), and a rev the visible
  document never had answers 404 naming `sinceRev`. The pipeline's own
  refusals stay as they are: 403 `dataset_not_bound` and 403 `not_a_member`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Auth, Content}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "sync_hist_ds"
  @other "sync_hist_other_ds"
  @password "synthetic-history-since-rev-password"

  setup :reset_rate_limiter!

  setup do
    {ws_a, proj_a, tok_a} = workspace_with_token("a")
    {ws_b, proj_b, tok_b} = workspace_with_token("b")

    for ds <- [@dataset, @other] do
      {:ok, _} = Content.upsert_schema(post_schema(), ds, scope(ws_a, proj_a))
    end

    %{ws_a: ws_a, proj_a: proj_a, tok_a: tok_a, ws_b: ws_b, proj_b: proj_b, tok_b: tok_b}
  end

  describe "pulling since a rev" do
    test "returns the later revisions oldest first, with content, then nothing", ctx do
      {:ok, v1} = save(ctx, "h1", "first")
      {:ok, v2} = save(ctx, "h1", "second")
      {:ok, v3} = save(ctx, "h1", "third")

      body = since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "h1", v1.rev)
      assert body["since_rev"] == v1.rev
      assert Enum.map(body["revisions"], & &1["rev"]) == [v2.rev, v3.rev]
      assert Enum.map(body["revisions"], & &1["title"]) == ["second", "third"]
      assert Enum.all?(body["revisions"], &is_map(&1["content"]))
      assert body["has_more"] == false
      assert body["next_since_rev"] == nil

      assert since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "h1", v3.rev)["revisions"] == []
    end

    test "?limit pages through next_since_rev", ctx do
      {:ok, v1} = save(ctx, "pg", "r1")
      revs = for n <- 2..4, do: elem(save(ctx, "pg", "r#{n}"), 1).rev

      walk = fn walk, from, acc ->
        page = since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "pg", from, limit: 1)
        acc = acc ++ Enum.map(page["revisions"], & &1["rev"])

        if page["has_more"] do
          assert page["next_since_rev"] == List.last(page["revisions"])["id"]
          walk.(walk, page["next_since_rev"], acc)
        else
          acc
        end
      end

      assert walk.(walk, v1.rev, []) == revs
    end

    test "a delete after the rev comes back as the delete revision", ctx do
      {:ok, v1} = save(ctx, "del", "alive")

      {:ok, _} =
        Content.delete_document("drafts.del", "post", @dataset, scope(ctx.ws_a, ctx.proj_a))

      # The delete's snapshot repeats v1's _rev; the client holding v1 still gets it.
      assert [%{"action" => "delete", "rev" => rev, "id" => del_id}] =
               since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "del", v1.rev)["revisions"]

      assert rev == v1.rev
      # Continuing from the delete's revision id is exact: nothing after it.
      assert since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "del", del_id)["revisions"] == []
    end

    test "paging with limit 1 over a repeated _rev still ends", ctx do
      {:ok, v1} = save(ctx, "rep", "one")
      {:ok, v2} = save(ctx, "rep", "two")

      {:ok, _} =
        Content.delete_document("drafts.rep", "post", @dataset, scope(ctx.ws_a, ctx.proj_a))

      first = since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "rep", v1.rev, limit: 1)
      assert [%{"rev" => r2}] = first["revisions"]
      assert r2 == v2.rev
      assert first["has_more"]

      second = since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "rep", first["next_since_rev"], limit: 1)
      assert [%{"action" => "delete"}] = second["revisions"]
      refute second["has_more"]
    end

    test "without ?sinceRev the listing is unchanged: newest first, offset paging", ctx do
      {:ok, _} = save(ctx, "plain", "one")
      {:ok, v2} = save(ctx, "plain", "two")

      body =
        ctx.tok_a
        |> as()
        |> get(history_path(ctx.ws_a, ctx.proj_a, "plain"))
        |> json_response(200)

      assert hd(body["revisions"])["rev"] == v2.rev
      assert Map.has_key?(body, "offset")
      refute Map.has_key?(body, "since_rev")
    end

    test "a 16-character _rev anchors as a _rev, not as a raw 16-byte UUID", ctx do
      {:ok, v1} = save(ctx, "short", "one")
      {:ok, v2} = save(ctx, "short", "two")
      short = "sixteen-chars-ok"
      assert byte_size(short) == 16

      # Revisions are append-only, so add one carrying the short `_rev` right
      # after v1's (a copy of it, one microsecond later, still before v2's).
      r1 =
        Barkpark.Repo.one!(
          from(r in Barkpark.Content.Revision, where: r.doc_id == "short" and r.rev == ^v1.rev)
        )

      Barkpark.Repo.insert!(%{
        r1
        | __meta__: %Ecto.Schema.Metadata{r1.__meta__ | state: :built},
          id: nil,
          # Unbound, like a delete's revision, so the live-row match trigger
          # does not apply to this synthetic snapshot.
          document_id: nil,
          rev: short,
          inserted_at: DateTime.add(r1.inserted_at, 1, :microsecond)
      })

      assert [%{"rev" => rev}] =
               since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "short", short)["revisions"]

      assert rev == v2.rev
    end

    test "an empty sinceRev, or sinceRev with offset, is a 400", ctx do
      {:ok, v1} = save(ctx, "bad", "x")

      for q <- ["sinceRev=", "sinceRev=#{v1.rev}&offset=1"] do
        conn = ctx.tok_a |> as() |> get(history_path(ctx.ws_a, ctx.proj_a, "bad") <> "?" <> q)
        assert json_response(conn, 400)["error"]["code"] == "malformed"
      end
    end
  end

  describe "what the caller cannot see is a 404" do
    test "an unknown paper", ctx do
      conn = ctx.tok_a |> as() |> get(history_path(ctx.ws_a, ctx.proj_a, "nope") <> "?sinceRev=x")
      assert json_response(conn, 404)["error"]["code"] == "not_found"
    end

    test "another workspace's paper, scoped and flat, the same as an unknown one", ctx do
      {:ok, v1} = save(ctx, "theirs", "a")
      {:ok, _} = save(ctx, "theirs", "b")

      # Positive control: A reads it.
      assert [_] = since(ctx.tok_a, ctx.ws_a, ctx.proj_a, "theirs", v1.rev)["revisions"]

      scoped =
        ctx.tok_b
        |> as()
        |> get(history_path(ctx.ws_b, ctx.proj_b, "theirs") <> "?sinceRev=#{v1.rev}")

      flat =
        ctx.tok_b
        |> as()
        |> get("/v1/data/history/#{@dataset}/post/theirs?sinceRev=#{v1.rev}")

      for conn <- [scoped, flat] do
        body = json_response(conn, 404)
        assert body["error"]["code"] == "not_found"
        assert body["error"]["message"] == "document not found"
      end
    end

    test "another member's owner_scoped paper", ctx do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "note", "title" => "Note", "owner_scoped" => true, "fields" => []},
          @dataset,
          scope(ctx.ws_a, ctx.proj_a)
        )

      {user_a, _} = member!(ctx.ws_a)
      {_user_b, session_b} = member!(ctx.ws_a)

      {:ok, note} =
        Content.create_document(
          "note",
          %{"_id" => "mine", "title" => "a"},
          @dataset,
          scope(ctx.ws_a, ctx.proj_a) ++ [caller_context: CallerContext.from_user(user_a.id)]
        )

      url = "/w/#{ctx.ws_a.slug}/p/#{ctx.proj_a.slug}/v1/data/history/#{@dataset}/note/mine"

      assert json_response(get(as(ctx.tok_a), url <> "?sinceRev=#{note.rev}"), 200)
      assert json_response(get(as(session_b), url <> "?sinceRev=#{note.rev}"), 404)
    end

    test "a rev the visible paper never had is a 404 naming sinceRev", ctx do
      {:ok, _} = save(ctx, "known", "x")
      {:ok, other} = save(ctx, "unrelated", "y")

      for rev <- ["no-such-rev", other.rev] do
        conn =
          ctx.tok_a
          |> as()
          |> get(history_path(ctx.ws_a, ctx.proj_a, "known") <> "?sinceRev=#{rev}")

        body = json_response(conn, 404)
        assert body["error"]["code"] == "not_found"
        assert body["error"]["details"]["parameter"] == "sinceRev"
      end
    end
  end

  describe "inherited pipeline refusals" do
    test "a dataset-bound token keeps 403 dataset_not_bound on another dataset", ctx do
      raw = "hist-bound-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Auth.create_token(raw, "bound", @dataset, ["read"], ctx.ws_a.id, dataset_bound: true)

      {:ok, v1} = save(ctx, "b1", "x")
      {:ok, _} = save(ctx, "b1", "y")

      assert [_] = since(raw, ctx.ws_a, ctx.proj_a, "b1", v1.rev)["revisions"]

      conn =
        raw
        |> as()
        |> get(history_path(ctx.ws_a, ctx.proj_a, "b1", @other) <> "?sinceRev=#{v1.rev}")

      assert json_response(conn, 403)["error"]["reason"] == "dataset_not_bound"
    end

    test "a workspace admin seat token pulls in its workspace and keeps 403 not_a_member elsewhere",
         ctx do
      seat = seat_token!(ctx.ws_a)
      {:ok, v1} = save(ctx, "s1", "x")
      {:ok, _} = save(ctx, "s1", "y")

      assert [_] = since(seat, ctx.ws_a, ctx.proj_a, "s1", v1.rev)["revisions"]

      conn =
        seat
        |> as()
        |> get(history_path(ctx.ws_b, ctx.proj_b, "s1") <> "?sinceRev=#{v1.rev}")

      assert json_response(conn, 403)["error"]["reason"] == "not_a_member"
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp workspace_with_token(seed) do
    ws = create_workspace!()
    proj = create_project!(ws)
    raw = "hist-#{seed}-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "hist #{seed}", @dataset, ["read", "write"], ws.id)
    {ws, proj, raw}
  end

  defp member!(ws, role \\ "member") do
    email = "hist-#{Ecto.UUID.generate()}@example.test"
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, role, "user")

    session =
      post(scoped_conn(), "/v1/auth/login", %{"email" => email, "password" => @password})
      |> json_response(201)
      |> Map.fetch!("token")

    {user, session}
  end

  # A workspace admin seat token, minted the way #36375 mints one.
  defp seat_token!(ws) do
    {_user, session} = member!(ws, "admin")

    session
    |> as()
    |> post(
      "/v1/auth/tokens",
      Jason.encode!(%{
        "workspace" => ws.slug,
        "seat" => "admin",
        "name" => "hist seat",
        "ttl_seconds" => 3600,
        "current_password" => @password
      })
    )
    |> json_response(201)
    |> Map.fetch!("token")
  end

  defp post_schema,
    do: %{"name" => "post", "title" => "Post", "visibility" => "private", "fields" => []}

  defp scope(ws, proj), do: [workspace_id: ws.id, project_id: proj.id]

  defp save(ctx, id, title),
    do:
      Content.upsert_document(
        "post",
        %{"_id" => "drafts." <> id, "title" => title},
        @dataset,
        scope(ctx.ws_a, ctx.proj_a)
      )

  defp as(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp history_path(ws, proj, id, ds \\ @dataset),
    do: "/w/#{ws.slug}/p/#{proj.slug}/v1/data/history/#{ds}/post/#{id}"

  defp since(raw, ws, proj, id, rev, opts \\ []) do
    query = URI.encode_query([{"sinceRev", rev} | opts])
    raw |> as() |> get(history_path(ws, proj, id) <> "?" <> query) |> json_response(200)
  end
end
