defmodule BarkparkWeb.BulldocsOpsChangeFeedTest do
  @moduledoc """
  barkdown#218: a Bulldocs block op (`POST /v1/plugins/bulldocs/papers/:slug/ops`)
  moved the paper's `rev` but wrote no `mutation_events` row and no history
  revision. `GET /v1/data/changes/:dataset` and `/v1/data/listen` never saw the
  edit, and `bp doc history` stood still. The route left the op on the canvas
  autosave default: a settled event scheduled 10 s later in an Oban job, and
  no revision.

  The route now records the change the way a core document update does, in
  the op's own transaction: one `mutation_events` row (`"update"`, the opaque
  rev it replaced) and one revision (`"bulldocs-ops"`) per request, single op
  or batch. A refused op writes neither. The listen frame and webhooks go out
  after commit, carrying that event's id.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Content, LabelFixtures, Repo}
  alias Barkpark.Content.{Broadcast, MutationEvent}

  @dataset "production"

  setup do
    ws = create_workspace!("bdcf-#{System.unique_integer([:positive])}")
    proj = create_project!(ws)
    raw = "bdcf-#{System.unique_integer([:positive])}"

    {:ok, token} =
      Auth.create_token(raw, "bulldocs change feed", @dataset, ["read", "write", "admin"], ws.id)

    slug = "bdcf-paper-#{System.unique_integer([:positive])}"

    {:ok, paper} =
      LabelFixtures.paper_attrs(%{
        slug: slug,
        blocks: [
          %{
            "id" => "t",
            "type" => "heading",
            "level" => 1,
            "role" => "title",
            "locked" => true,
            "text" => "T"
          },
          %{"id" => "lead", "type" => "paragraph", "text" => "Lead"}
        ],
        workspace_id: ws.id,
        project_id: proj.id
      })
      |> Content.upsert_paper()

    %{ws: ws, proj: proj, raw: raw, token: token, slug: slug, paper: paper}
  end

  describe "a block op is in the changes feed and in history" do
    test "a single op: listed after the previous cursor, one event, one revision", ctx do
      c0 = cursor(ctx)
      before = paper(ctx)

      body =
        ops(ctx, %{"op" => "append-block", "block" => para("s1", "single")})
        |> json_response(200)

      after_op = paper(ctx)
      assert body["rev"] == get_in(after_op.content, ["rev"])
      assert after_op.rev != before.rev

      page = changes(ctx, since: c0)
      assert [change] = page["changes"]
      assert change["doc_id"] == ctx.slug
      assert change["type"] == "paper"
      assert change["mutation"] == "update"
      assert change["rev"] == after_op.rev
      assert change["previous_rev"] == before.rev
      assert change["deleted"] == false

      assert [ev] = events_since(ctx, before.rev)
      assert ev.xact_id_set?

      [latest | _] = history(ctx)
      assert latest.action == "bulldocs-ops"
      assert latest.rev == after_op.rev
      assert latest.actor_kind == "api_token"
      assert latest.actor_id == ctx.token.id
      assert block_ids(latest.content) == ["t", "lead", "s1"]
    end

    test "a batch is ONE event and ONE revision, at the batch's final state", ctx do
      c0 = cursor(ctx)
      before = paper(ctx)
      revisions_before = length(history(ctx))
      {:ok, bpml} = Content.Papers.BpmlView.print(before, @dataset)

      ops(ctx, %{
        "bpmlView" => Content.Papers.BpmlView.hash(bpml),
        "ops" => [
          %{"op" => "append-block", "block" => para("b1", "one")},
          %{"op" => "append-block", "block" => para("b2", "two")},
          %{"op" => "remove-block", "id" => "lead"}
        ],
        "ifRev" => get_in(before.content, ["rev"])
      })
      |> json_response(200)

      after_op = paper(ctx)

      assert [%{"doc_id" => slug, "rev" => rev, "previous_rev" => prev}] =
               changes(ctx, since: c0)["changes"]

      assert {slug, rev, prev} == {ctx.slug, after_op.rev, before.rev}
      assert [_one] = events_since(ctx, before.rev)

      revisions = history(ctx)
      assert length(revisions) == revisions_before + 1
      assert hd(revisions).action == "bulldocs-ops"
      assert block_ids(hd(revisions).content) == ["t", "b1", "b2"]
    end

    test "a stale ifRev (412) writes no event and no revision", ctx do
      c0 = cursor(ctx)
      before = paper(ctx)
      revisions_before = length(history(ctx))

      conn =
        ops(ctx, %{
          "ops" => [%{"op" => "append-block", "block" => para("x", "stale")}],
          "ifRev" => get_in(before.content, ["rev"]) + 7
        })

      assert json_response(conn, 412)["error"]["code"] == "precondition_failed"
      assert paper(ctx).rev == before.rev
      assert changes(ctx, since: c0)["changes"] == []
      assert events_since(ctx, before.rev) == []
      assert length(history(ctx)) == revisions_before
    end

    test "a refused op (422) writes no event", ctx do
      c0 = cursor(ctx)

      conn =
        ops(ctx, %{
          "ops" => [
            %{"op" => "append-block", "block" => para("ok", "would land")},
            %{"op" => "replace-block", "id" => "no-such-block", "block" => para("r", "r")}
          ]
        })

      assert json_response(conn, 422)["error"]["code"] == "block_not_found"
      assert changes(ctx, since: c0)["changes"] == []
      refute "ok" in block_ids(paper(ctx).content)
    end

    test "the feed keeps write order across a core write, a paper op and a core write", ctx do
      {:ok, _} = Content.upsert_schema(post_schema(), @dataset, scope(ctx))
      c0 = cursor(ctx)

      {:ok, _} =
        Content.create_document(
          "post",
          %{"_id" => "order-a", "title" => "a"},
          @dataset,
          scope(ctx)
        )

      c1 = cursor(ctx)
      ops(ctx, %{"op" => "append-block", "block" => para("o1", "middle")}) |> json_response(200)

      {:ok, _} =
        Content.create_document(
          "post",
          %{"_id" => "order-b", "title" => "b"},
          @dataset,
          scope(ctx)
        )

      assert ids(changes(ctx, since: c0)) == ["drafts.order-a", ctx.slug, "drafts.order-b"]
      assert ids(changes(ctx, since: c1)) == [ctx.slug, "drafts.order-b"]

      # Paged one at a time, the walk visits each once, in the same order.
      assert walk(ctx, c0) == ["drafts.order-a", ctx.slug, "drafts.order-b"]
    end
  end

  describe "listen" do
    test "the op's document_changed frame carries the event's id", ctx do
      Phoenix.PubSub.subscribe(
        Barkpark.PubSub,
        Broadcast.workspace_list_topic(@dataset, ctx.ws.id)
      )

      before = paper(ctx)
      ops(ctx, %{"op" => "append-block", "block" => para("l1", "live")}) |> json_response(200)

      slug = ctx.slug

      assert_receive {:document_changed,
                      %{doc_id: ^slug, type: "paper", mutation: "update", event_id: event_id} =
                        msg}

      assert msg.previous_rev == before.rev
      assert msg.rev == paper(ctx).rev
      assert [%{id: ^event_id}] = events_since(ctx, before.rev)
    end
  end

  describe "create through Bulldocs" do
    test "a created paper is in the feed with one create event and one create revision", ctx do
      c0 = cursor(ctx)
      slug = "bdcf-created-#{System.unique_integer([:positive])}"

      payload =
        LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "title" => slug,
          "blocks" => [
            %{"id" => "heading", "type" => "heading", "level" => 1, "text" => slug},
            %{"id" => "body", "type" => "paragraph", "text" => "Synthetic body."}
          ]
        })

      ctx.raw
      |> as()
      |> post("/v1/plugins/bulldocs/papers/#{slug}/create", payload)
      |> json_response(201)

      created = Content.get_paper(slug, @dataset, workspace_id: ctx.ws.id)

      assert [%{"doc_id" => ^slug, "mutation" => "create", "rev" => rev}] =
               changes(ctx, since: c0)["changes"]

      assert rev == created.rev

      assert [%{mutation: "create"}] =
               Repo.all(
                 from(e in MutationEvent,
                   where: e.doc_id == ^slug and e.type == "paper" and e.workspace_id == ^ctx.ws.id
                 )
               )

      assert [%{action: "create"}] =
               Content.list_revisions(slug, "paper", @dataset, workspace_id: ctx.ws.id)
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp para(id, text), do: %{"id" => id, "type" => "paragraph", "text" => text}

  defp as(raw) do
    Phoenix.ConnTest.build_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp ops(ctx, body),
    do: ctx.raw |> as() |> post("/v1/plugins/bulldocs/papers/#{ctx.slug}/ops", body)

  defp scope(ctx), do: [workspace_id: ctx.ws.id, project_id: ctx.proj.id]

  defp paper(ctx), do: Content.get_paper(ctx.slug, @dataset, scope(ctx))

  defp history(ctx), do: Content.list_revisions(ctx.slug, "paper", @dataset, scope(ctx))

  defp block_ids(content), do: Enum.map(content["blocks"], & &1["id"])

  # The paper's events newer than the row that carried `prev_rev`.
  defp events_since(ctx, prev_rev) do
    Repo.all(
      from(e in MutationEvent,
        where:
          e.doc_id == ^ctx.slug and e.type == "paper" and e.workspace_id == ^ctx.ws.id and
            e.previous_rev == ^prev_rev,
        select: %{id: e.id, xact_id_set?: not is_nil(e.xact_id)}
      )
    )
  end

  defp changes(ctx, opts) do
    query = URI.encode_query(opts)

    ctx.raw
    |> as()
    |> get("/w/#{ctx.ws.slug}/p/#{ctx.proj.slug}/v1/data/changes/#{@dataset}?#{query}")
    |> json_response(200)
  end

  # The head of the feed: walk every page, so a long backlog never hides it.
  defp cursor(ctx, since \\ "0") do
    page = changes(ctx, since: since, limit: 500)
    if page["has_more"], do: cursor(ctx, page["cursor"]), else: page["cursor"]
  end

  defp ids(page), do: Enum.map(page["changes"], & &1["doc_id"])

  defp walk(ctx, since, acc \\ []) do
    page = changes(ctx, since: since, limit: 1)
    acc = acc ++ ids(page)
    if page["has_more"], do: walk(ctx, page["cursor"], acc), else: acc
  end

  defp post_schema,
    do: %{"name" => "post", "title" => "Post", "visibility" => "private", "fields" => []}
end
