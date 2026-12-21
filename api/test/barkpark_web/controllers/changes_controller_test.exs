defmodule BarkparkWeb.ChangesControllerTest do
  @moduledoc """
  barkpark#36447 slice 1 — `GET /v1/data/changes/:dataset`, the changed-since
  cursor per dataset (the server half of barkdown#7).

  The walk test drives the cursor across a create, an update and a delete the
  way an offline client would: resume from the last cursor, see only what
  changed since. The scoping tests pin that the route inherits the existing
  gates unchanged — a dataset-bound token on another dataset keeps its 403
  `dataset_not_bound`, a workspace admin seat token on another workspace keeps
  its 403 `not_a_member` — and that what the caller cannot see inside its own
  scope (another workspace's or project's documents) is never listed.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Auth, Content}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "sync_ds"
  @other "sync_other_ds"
  @password "synthetic-changes-cursor-password"

  setup :reset_rate_limiter!

  setup do
    {ws_a, proj_a, tok_a} = workspace_with_token("a")
    {ws_b, proj_b, tok_b} = workspace_with_token("b")

    for ds <- [@dataset, @other] do
      {:ok, _} = Content.upsert_schema(post_schema(), ds, scope(ws_a, proj_a))
    end

    %{ws_a: ws_a, proj_a: proj_a, tok_a: tok_a, ws_b: ws_b, proj_b: proj_b, tok_b: tok_b}
  end

  describe "walking the cursor" do
    test "create, update and delete each show up once, after the cursor that preceded them",
         ctx do
      # An empty dataset: no changes, and the cursor stays where it was.
      empty = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)
      assert empty["changes"] == []
      assert empty["since"] == "0"
      assert empty["cursor"] == "0"
      assert empty["has_more"] == false

      # Insert two documents.
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "p1", "one")
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "p2", "two")

      page1 = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)
      assert ids(page1) == ["drafts.p1", "drafts.p2"]
      assert Enum.all?(page1["changes"], &(&1["mutation"] == "create" and &1["deleted"] == false))
      assert Enum.all?(page1["changes"], &is_binary(&1["rev"]))
      assert page1["cursor"] == List.last(page1["changes"])["cursor"]
      c1 = page1["cursor"]

      # Nothing new since c1.
      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: c1)["changes"] == []
      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: c1)["cursor"] == c1

      # Update p1: only p1 comes back after c1, at its new rev, naming the old one.
      [%{"rev" => p1_rev}] = Enum.filter(page1["changes"], &(&1["doc_id"] == "drafts.p1"))
      {:ok, updated} = update_doc(ctx.ws_a, ctx.proj_a, "drafts.p1", "one, edited")

      page2 = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: c1)
      assert [%{"doc_id" => "drafts.p1"} = change] = page2["changes"]
      assert change["mutation"] == "update"
      assert change["rev"] == updated.rev
      assert change["previous_rev"] == p1_rev
      assert change["deleted"] == false
      c2 = page2["cursor"]
      assert c2 != c1

      # Delete p2: it comes back after c2, flagged deleted.
      {:ok, _} =
        Content.delete_document("drafts.p2", "post", @dataset, scope(ctx.ws_a, ctx.proj_a))

      page3 = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: c2)
      assert [%{"doc_id" => "drafts.p2", "deleted" => true}] = page3["changes"]
      c3 = page3["cursor"]

      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: c3)["changes"] == []

      # From the start, each document appears once, at its latest state.
      all = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)
      assert ids(all) == ["drafts.p1", "drafts.p2"]
      assert %{"deleted" => false, "rev" => rev} = by_id(all, "drafts.p1")
      assert rev == updated.rev
      assert %{"deleted" => true} = by_id(all, "drafts.p2")
      assert all["cursor"] == c3
    end

    test "events=true retains every write and resumes between mutations of one document", ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "p1", "one")
      {:ok, _} = update_doc(ctx.ws_a, ctx.proj_a, "drafts.p1", "edited")

      {:ok, _} =
        Content.delete_document("drafts.p1", "post", @dataset, scope(ctx.ws_a, ctx.proj_a))

      page = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, events: true)
      assert [create, update, delete] = page["changes"]
      assert Enum.map(page["changes"], & &1["mutation"]) == ["create", "update", "delete"]
      assert delete["deleted"]
      assert page["cursor"] == delete["cursor"]
      resumed = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, events: true, since: create["cursor"])
      assert resumed["changes"] == [update, delete]
      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["changes"] == [delete]
    end

    test "a publish lists the new published document and flags the folded draft deleted", ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "pub", "to publish")
      c0 = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["cursor"]

      {:ok, published} =
        Content.publish_document("pub", "post", @dataset, scope(ctx.ws_a, ctx.proj_a))

      after_publish = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: c0)
      assert %{"deleted" => false, "rev" => rev} = by_id(after_publish, "pub")
      assert rev == published.rev
      # The draft row is gone whether or not its own event was in this page.
      all = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)
      assert %{"deleted" => true} = by_id(all, "drafts.pub")
    end

    test "?limit pages the events; has_more and the cursor walk them all", ctx do
      for n <- 1..3, do: {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "l#{n}", "#{n}")

      walk = fn walk, since, acc ->
        page = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: since, limit: 1)
        assert page["limit"] == 1
        assert page["count"] <= 1
        acc = acc ++ ids(page)
        if page["has_more"], do: walk.(walk, page["cursor"], acc), else: {acc, page["cursor"]}
      end

      {seen, last} = walk.(walk, "0", [])
      assert seen == ["drafts.l1", "drafts.l2", "drafts.l3"]
      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: last)["changes"] == []
    end

    test "the flat route reads the token's own workspace", ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "flat-a", "flat")

      body =
        ctx.tok_a
        |> as()
        |> get("/v1/data/changes/#{@dataset}")
        |> json_response(200)

      assert "drafts.flat-a" in ids(body)
    end

    test "a non-integer ?since or ?limit is a 400 naming it", ctx do
      for {key, q} <- [{"since", "since=abc"}, {"limit", "limit=x"}] do
        conn = ctx.tok_a |> as() |> get(changes_path(ctx.ws_a, ctx.proj_a) <> "?" <> q)
        body = json_response(conn, 400)
        assert body["error"]["code"] == "malformed"
        assert body["error"]["details"]["parameter"] == key
      end
    end
  end

  describe "the opaque cursor" do
    test "a cursor is opaque, and every change names its listen event id", ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "op", "op")
      page = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)
      [change] = page["changes"]

      assert "c1." <> _ = page["cursor"]
      assert change["cursor"] == page["cursor"]
      assert Integer.parse(page["cursor"]) == :error
      assert {_id, ""} = Integer.parse(change["event_id"])
    end

    test "a garbage, edited, cut or other-dataset cursor is a 400 malformed, never a skip",
         ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "t1", "t1")
      good = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["cursor"]
      "c1." <> body = good

      # Flip one character of the signed body.
      flipped =
        body
        |> String.graphemes()
        |> List.update_at(3, &if(&1 == "A", do: "B", else: "A"))
        |> Enum.join()

      other_ds = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, [], @other)["cursor"]
      {:ok, _} = create_doc_in(ctx.ws_a, ctx.proj_a, @other, "o1", "o1")
      other_ds = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, [since: other_ds], @other)["cursor"]
      assert "c1." <> _ = other_ds

      for bad <- [
            "garbage",
            "c1.",
            "c1.!!!!",
            "c1." <> flipped,
            "c1." <> String.slice(body, 0..-3//1),
            "c2." <> body,
            "-1",
            "1.5",
            other_ds
          ] do
        conn =
          ctx.tok_a
          |> as()
          |> get(changes_path(ctx.ws_a, ctx.proj_a) <> "?" <> URI.encode_query(since: bad))

        body = json_response(conn, 400)
        assert body["error"]["code"] == "malformed", "cursor #{inspect(bad)}"
        assert body["error"]["details"]["parameter"] == "since"
      end

      # The good one still reads.
      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: good)["changes"] == []
    end

    test "a bare event id (the cursor before #36447 R3) still reads, re-listing rather than skipping",
         ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "legacy-1", "1")
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "legacy-2", "2")
      [first, _] = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["changes"]

      page = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: first["event_id"])
      # Both events carry a transaction id, so both sort after any bare id:
      # read again, never lost.
      assert ids(page) == ["drafts.legacy-1", "drafts.legacy-2"]
      assert "c1." <> _ = page["cursor"]
    end
  end

  describe "a cursor is bound to the scope it was read under (R2)" do
    # Positions are global across the database. A cursor from another scope
    # with a same-named dataset, at a later position, would skip this scope's
    # earlier events with a 200. It must be a 400 instead.

    test "another workspace's cursor for a same-named dataset is a 400 malformed", ctx do
      {:ok, _} = Content.upsert_schema(post_schema(), @dataset, scope(ctx.ws_b, ctx.proj_b))
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "a-early", "a")
      {:ok, _} = create_doc(ctx.ws_b, ctx.proj_b, "b-late", "b")

      b_cursor = changes(ctx.tok_b, ctx.ws_b, ctx.proj_b)["cursor"]
      assert "c1." <> _ = b_cursor

      assert_malformed(ctx.tok_a, changes_path(ctx.ws_a, ctx.proj_a), b_cursor)
      assert_malformed(ctx.tok_a, "/v1/data/changes/#{@dataset}", b_cursor)
      assert ids(changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)) == ["drafts.a-early"]
    end

    test "a sibling project's cursor is a 400 malformed", ctx do
      proj_a2 = create_project!(ctx.ws_a)
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "p1-early", "p1")
      {:ok, _} = create_doc(ctx.ws_a, proj_a2, "p2-late", "p2")

      p2_cursor = changes(ctx.tok_a, ctx.ws_a, proj_a2)["cursor"]
      assert "c1." <> _ = p2_cursor

      assert_malformed(ctx.tok_a, changes_path(ctx.ws_a, ctx.proj_a), p2_cursor)
      assert ids(changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)) == ["drafts.p1-early"]
    end

    test "a project URL's cursor on the flat route is a 400 malformed, and the reverse", ctx do
      proj_a2 = create_project!(ctx.ws_a)
      {:ok, _} = create_doc(ctx.ws_a, proj_a2, "flat-early", "p2")
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "proj-late", "p1")

      flat = "/v1/data/changes/#{@dataset}"
      project_cursor = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["cursor"]
      flat_cursor = ctx.tok_a |> as() |> get(flat) |> json_response(200) |> Map.fetch!("cursor")
      assert "c1." <> _ = project_cursor
      assert "c1." <> _ = flat_cursor

      assert_malformed(ctx.tok_a, flat, project_cursor)
      assert_malformed(ctx.tok_a, changes_path(ctx.ws_a, ctx.proj_a), flat_cursor)

      # Each cursor still reads where it was minted.
      assert changes(ctx.tok_a, ctx.ws_a, ctx.proj_a, since: project_cursor)["changes"] == []

      assert ctx.tok_a
             |> as()
             |> get(flat <> "?" <> URI.encode_query(since: flat_cursor))
             |> json_response(200)
             |> Map.fetch!("changes") == []
    end

    test "0 and a bare event id still read on every scope", ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "bare-1", "1")
      [first] = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["changes"]

      for path <- [changes_path(ctx.ws_a, ctx.proj_a), "/v1/data/changes/#{@dataset}"],
          since <- ["0", first["event_id"]] do
        body =
          ctx.tok_a
          |> as()
          |> get(path <> "?" <> URI.encode_query(since: since))
          |> json_response(200)

        assert "drafts.bare-1" in ids(body), "#{path} since=#{since}"
      end
    end
  end

  describe "scoping" do
    test "another workspace's documents in a same-named dataset are never listed", ctx do
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "only-a", "a")

      assert "drafts.only-a" in ids(changes(ctx.tok_a, ctx.ws_a, ctx.proj_a))

      b = changes(ctx.tok_b, ctx.ws_b, ctx.proj_b)
      refute "drafts.only-a" in ids(b)

      flat_b = ctx.tok_b |> as() |> get("/v1/data/changes/#{@dataset}") |> json_response(200)
      refute "drafts.only-a" in ids(flat_b)
    end

    test "a sibling project's documents are not listed on a project URL", ctx do
      proj_a2 = create_project!(ctx.ws_a)
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "in-p1", "p1")
      {:ok, _} = create_doc(ctx.ws_a, proj_a2, "in-p2", "p2")

      assert ids(changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)) == ["drafts.in-p1"]
      assert ids(changes(ctx.tok_a, ctx.ws_a, proj_a2)) == ["drafts.in-p2"]
    end

    test "a token of another workspace keeps the existing 403 not_a_member", ctx do
      conn = ctx.tok_b |> as() |> get(changes_path(ctx.ws_a, ctx.proj_a))
      assert json_response(conn, 403)["error"]["reason"] == "not_a_member"
    end

    test "a dataset-bound token keeps the existing 403 dataset_not_bound on another dataset",
         ctx do
      raw = "changes-bound-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Auth.create_token(raw, "bound", @dataset, ["read"], ctx.ws_a.id, dataset_bound: true)

      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "bound-own", "own")

      # Positive control: its own dataset answers, so the 403 is the binding.
      assert "drafts.bound-own" in ids(changes(raw, ctx.ws_a, ctx.proj_a))

      conn = raw |> as() |> get(changes_path(ctx.ws_a, ctx.proj_a, @other))
      assert json_response(conn, 403)["error"]["reason"] == "dataset_not_bound"

      flat = raw |> as() |> get("/v1/data/changes/#{@other}")
      assert json_response(flat, 403)["error"]["reason"] == "dataset_not_bound"
    end

    test "a workspace admin seat token reads its workspace and keeps 403 not_a_member elsewhere",
         ctx do
      seat = seat_token!(ctx.ws_a)
      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "seat-a", "a")
      {:ok, _} = create_doc(ctx.ws_b, ctx.proj_b, "seat-b", "b")

      own = changes(seat, ctx.ws_a, ctx.proj_a)
      assert "drafts.seat-a" in ids(own)
      refute "drafts.seat-b" in ids(own)

      conn = seat |> as() |> get(changes_path(ctx.ws_b, ctx.proj_b))
      assert json_response(conn, 403)["error"]["reason"] == "not_a_member"
    end
  end

  describe "document identity (R2: id + type + project)" do
    test "the same id in two projects, one deleted: each project's feed is right, the flat feed has both",
         ctx do
      proj_b = create_project!(ctx.ws_a)
      {:ok, _} = Content.upsert_schema(post_schema(), @dataset, scope(ctx.ws_a, proj_b))

      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "settings", "A")
      {:ok, _} = create_doc(ctx.ws_a, proj_b, "settings", "B")

      {:ok, _} =
        Content.delete_document("drafts.settings", "post", @dataset, scope(ctx.ws_a, ctx.proj_a))

      # Project A: its own copy is gone, though B's same-id row still exists.
      assert %{"deleted" => true, "project_id" => pa} =
               by_id(changes(ctx.tok_a, ctx.ws_a, ctx.proj_a), "drafts.settings")

      assert pa == ctx.proj_a.id

      # Project B: untouched.
      assert %{"deleted" => false, "mutation" => "create"} =
               by_id(changes(ctx.tok_a, ctx.ws_a, proj_b), "drafts.settings")

      # The flat feed spans the workspace: A's delete AND B's create, apart.
      flat = ctx.tok_a |> as() |> get("/v1/data/changes/#{@dataset}") |> json_response(200)

      settings =
        flat["changes"]
        |> Enum.filter(&(&1["doc_id"] == "drafts.settings"))
        |> Map.new(&{&1["project_id"], {&1["mutation"], &1["deleted"]}})

      assert settings == %{ctx.proj_a.id => {"delete", true}, proj_b.id => {"create", false}}
    end

    test "the same id with two types: both appear", ctx do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "page", "title" => "Page", "visibility" => "private", "fields" => []},
          @dataset,
          scope(ctx.ws_a, ctx.proj_a)
        )

      {:ok, _} = create_doc(ctx.ws_a, ctx.proj_a, "dup", "post")

      {:ok, _} =
        Content.create_document(
          "page",
          %{"_id" => "dup", "title" => "page"},
          @dataset,
          scope(ctx.ws_a, ctx.proj_a)
        )

      {:ok, _} =
        Content.delete_document("drafts.dup", "page", @dataset, scope(ctx.ws_a, ctx.proj_a))

      dup =
        changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)["changes"]
        |> Enum.filter(&(&1["doc_id"] == "drafts.dup"))
        |> Map.new(&{&1["type"], &1["deleted"]})

      # The page is gone; the post with the same id is not.
      assert dup == %{"post" => false, "page" => true}
    end

    test "a since past the largest cursor is a 400, not a 500", ctx do
      conn =
        ctx.tok_a
        |> as()
        |> get(changes_path(ctx.ws_a, ctx.proj_a) <> "?since=99999999999999999999")

      body = json_response(conn, 400)
      assert body["error"]["code"] == "malformed"
      assert body["error"]["details"]["parameter"] == "since"
    end
  end

  describe "owner_scoped tombstones (R2)" do
    setup ctx do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "note", "title" => "Note", "owner_scoped" => true, "fields" => []},
          @dataset,
          scope(ctx.ws_a, ctx.proj_a)
        )

      {user_a, session_a} = member!(ctx.ws_a)
      {user_b, session_b} = member!(ctx.ws_a)
      owner = scope(ctx.ws_a, ctx.proj_a) ++ [caller_context: CallerContext.from_user(user_a.id)]

      for id <- ["secret-del", "secret-pub"] do
        {:ok, _} = Content.create_document("note", %{"_id" => id, "title" => id}, @dataset, owner)
      end

      {:ok, _} = Content.delete_document("drafts.secret-del", "note", @dataset, owner)

      {:ok, _} =
        BarkparkWeb.PublishReviewTestHelpers.publish_document(
          "secret-pub",
          "note",
          @dataset,
          owner
        )

      %{session_a: session_a, session_b: session_b, user_b: user_b}
    end

    test "another member sees none of the owner's deletes or publishes", ctx do
      b = changes(ctx.session_b, ctx.ws_a, ctx.proj_a)

      for id <- ["drafts.secret-del", "drafts.secret-pub", "secret-pub"] do
        refute by_id(b, id), "member B was told about #{id}: #{inspect(by_id(b, id))}"
      end
    end

    test "the owner still sees their own delete and publish", ctx do
      a = changes(ctx.session_a, ctx.ws_a, ctx.proj_a)
      assert %{"deleted" => true} = by_id(a, "drafts.secret-del")
      assert %{"deleted" => true} = by_id(a, "drafts.secret-pub")
      assert %{"deleted" => false} = by_id(a, "secret-pub")
    end

    test "an UNOWNED owner_scoped row's delete reaches every member, on /changes and on listen",
         ctx do
      # A service token writes with no user behind it, so the row is unowned
      # (owner_id NULL), which scope_to_owner/2 shows every member.
      mutate = fn body ->
        ctx.tok_a
        |> as()
        |> post(
          "/w/#{ctx.ws_a.slug}/p/#{ctx.proj_a.slug}/v1/data/mutate/#{@dataset}",
          Jason.encode!(%{"mutations" => [body]})
        )
        |> json_response(200)
      end

      mutate.(%{"create" => %{"_id" => "shared-note", "_type" => "note", "title" => "s"}})

      # Positive control: B reads the live row.
      assert %{"deleted" => false} =
               by_id(changes(ctx.session_b, ctx.ws_a, ctx.proj_a), "drafts.shared-note")

      mutate.(%{"delete" => %{"id" => "drafts.shared-note", "type" => "note"}})

      # /changes: B learns of the delete; an offline copy does not live on.
      assert %{"deleted" => true} =
               by_id(changes(ctx.session_b, ctx.ws_a, ctx.proj_a), "drafts.shared-note")

      # listen: the stored delete event reaches B through the same chokepoint.
      ev =
        Barkpark.Repo.one!(
          from(e in Barkpark.Content.MutationEvent,
            where: e.doc_id == "drafts.shared-note" and e.mutation == "delete"
          )
        )

      assert ev.owner_recorded == true and is_nil(ev.owner_id)
      b_ctx = CallerContext.from_user(ctx.user_b.id)
      b_scope = scope(ctx.ws_a, ctx.proj_a) ++ [caller_context: b_ctx]

      assert %{"_id" => "drafts.shared-note"} =
               BarkparkWeb.ListenController.redacted_result(ev, @dataset, b_ctx, b_scope)
    end

    test "a token that sees every owner sees all three", ctx do
      all = changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)

      for id <- ["drafts.secret-del", "drafts.secret-pub", "secret-pub"],
          do: assert(by_id(all, id))
    end
  end

  describe "rows the caller cannot read" do
    test "another member's owner_scoped document is left out, not reported as deleted", ctx do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "note", "title" => "Note", "owner_scoped" => true, "fields" => []},
          @dataset,
          scope(ctx.ws_a, ctx.proj_a)
        )

      {user_a, _} = member!(ctx.ws_a)
      {user_b, session_b} = member!(ctx.ws_a)

      for {user, id} <- [{user_a, "note-a"}, {user_b, "note-b"}] do
        {:ok, _} =
          Content.create_document(
            "note",
            %{"_id" => id, "title" => id},
            @dataset,
            scope(ctx.ws_a, ctx.proj_a) ++ [caller_context: CallerContext.from_user(user.id)]
          )
      end

      # The machine token sees every owner's row; the member sees only her own.
      assert ids(changes(ctx.tok_a, ctx.ws_a, ctx.proj_a)) == ["drafts.note-a", "drafts.note-b"]
      assert ids(changes(session_b, ctx.ws_a, ctx.proj_a)) == ["drafts.note-b"]
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp workspace_with_token(seed) do
    ws = create_workspace!()
    proj = create_project!(ws)
    raw = "changes-#{seed}-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "changes #{seed}", @dataset, ["read", "write"], ws.id)
    {ws, proj, raw}
  end

  # A workspace admin seat token, minted the way #36375 mints one: a seated
  # admin's login session asks `POST /v1/auth/tokens` for `seat: "admin"`.
  defp seat_token!(ws) do
    email = "changes-#{Ecto.UUID.generate()}@example.test"
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")

    session =
      post(scoped_conn(), "/v1/auth/login", %{"email" => email, "password" => @password})
      |> json_response(201)
      |> Map.fetch!("token")

    session
    |> as()
    |> post(
      "/v1/auth/tokens",
      Jason.encode!(%{
        "workspace" => ws.slug,
        "seat" => "admin",
        "name" => "changes seat",
        "ttl_seconds" => 3600,
        "current_password" => @password
      })
    )
    |> json_response(201)
    |> Map.fetch!("token")
  end

  defp member!(ws) do
    email = "changes-#{Ecto.UUID.generate()}@example.test"
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "member", "user")

    session =
      post(scoped_conn(), "/v1/auth/login", %{"email" => email, "password" => @password})
      |> json_response(201)
      |> Map.fetch!("token")

    {user, session}
  end

  defp post_schema,
    do: %{"name" => "post", "title" => "Post", "visibility" => "private", "fields" => []}

  defp scope(ws, proj), do: [workspace_id: ws.id, project_id: proj.id]

  defp create_doc(ws, proj, id, title), do: create_doc_in(ws, proj, @dataset, id, title)

  defp create_doc_in(ws, proj, ds, id, title),
    do: Content.create_document("post", %{"_id" => id, "title" => title}, ds, scope(ws, proj))

  defp update_doc(ws, proj, id, title),
    do:
      Content.upsert_document("post", %{"_id" => id, "title" => title}, @dataset, scope(ws, proj))

  defp as(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp changes_path(ws, proj, ds \\ @dataset),
    do: "/w/#{ws.slug}/p/#{proj.slug}/v1/data/changes/#{ds}"

  defp changes(raw, ws, proj, opts \\ [], ds \\ @dataset) do
    query = URI.encode_query(opts)
    path = changes_path(ws, proj, ds)
    url = if query == "", do: path, else: path <> "?" <> query
    raw |> as() |> get(url) |> json_response(200)
  end

  defp ids(body), do: Enum.map(body["changes"], & &1["doc_id"])

  defp assert_malformed(raw, path, since) do
    conn = raw |> as() |> get(path <> "?" <> URI.encode_query(since: since))
    body = json_response(conn, 400)
    assert body["error"]["code"] == "malformed", "#{path} since=#{since}"
    assert body["error"]["details"]["parameter"] == "since"
  end

  defp by_id(body, id), do: Enum.find(body["changes"], &(&1["doc_id"] == id))
end
