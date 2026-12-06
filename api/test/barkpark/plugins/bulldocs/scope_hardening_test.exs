defmodule Barkpark.Plugins.Bulldocs.ScopeHardeningTest do
  @moduledoc """
  Two Bulldocs boundaries, each pinned by a test that failed before the fix.

    * A detached master insert copies the master's PUBLISHED row, never its
      draft (0010 §5b). The insert needs write access to the paper only and
      the copy ships with the paper, so copying the draft let a paper editor
      publish master content they could not publish. The old lookup picked
      "the first row by doc_id", and `drafts.` sorts before the published id.
    * `paper_events` never crosses a workspace: the decision audit joins a
      request only from the decision's own scope, a linked event id
      (`request_event_id` / `parent_event_id`) must name an event in the same
      scope at write time, and `mark_processed/2` scopes its own lookup.
  """
  # async: false — the paper op path's idempotency store is a shared table.
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Plugins.Bulldocs.{Event, Events, Masters}
  alias Barkpark.Repo
  alias Barkpark.TenancyFixtures

  @dataset "production"

  @section %{
    "id" => "sec",
    "type" => "section",
    "blocks" => [
      %{"id" => "sec-h", "type" => "heading", "level" => 2, "text" => "Pricing"},
      %{"id" => "sec-p", "type" => "paragraph", "text" => "Published body"}
    ]
  }

  setup do
    ws = TenancyFixtures.create_workspace!()
    project = TenancyFixtures.create_project!(ws)
    other_ws = TenancyFixtures.create_workspace!()
    other_project = TenancyFixtures.create_project!(other_ws)
    %{ws: ws, project: project, other_ws: other_ws, other_project: other_project}
  end

  defp scope_opts(%{workspace_id: ws, project_id: p}), do: [workspace_id: ws, project_id: p]

  defp seed_paper!(blocks, scope) do
    slug = "scope-hardening-#{System.unique_integer([:positive])}"

    attrs =
      Barkpark.LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks})
      |> Map.merge(Map.new(scope, fn {k, v} -> {Atom.to_string(k), v} end))

    {:ok, paper} = Content.upsert_paper(attrs)
    {slug, paper}
  end

  defp edit_master!(master, node) do
    {:ok, edited} =
      Content.upsert_document(
        Masters.type_name(),
        %{
          "doc_id" => master.doc_id,
          "title" => master.title,
          "content" => Map.put(master.content, "node", node)
        },
        @dataset,
        scope_opts(master)
      )

    edited
  end

  defp texts(%{"blocks" => blocks}), do: Enum.map(blocks, & &1["text"])

  describe "detached insert never copies a master draft (0010 §5b)" do
    test "with a pending draft, the copy is the PUBLISHED master and records its rev", ctx do
      scope = [workspace_id: ctx.ws.id, project_id: ctx.project.id]
      {src_slug, src} = seed_paper!([@section], scope)
      {:ok, master} = Masters.save_master(src_slug, "sec", @dataset, scope_opts(src))
      published_rev = master.rev

      draft =
        edit_master!(master, put_in(@section, ["blocks", Access.at(1), "text"], "Draft only"))

      assert draft.doc_id =~ ~r/^drafts\./
      refute draft.rev == published_rev

      {slug, paper} = seed_paper!([%{"id" => "a", "type" => "paragraph", "text" => "A"}], scope)

      # The pure seam the Studio socket uses …
      assert {:ok, %{"block" => block}} =
               Masters.insert_op(paper, Masters.master_id(master), "a", Ecto.UUID.generate())

      assert texts(block) == ["Pricing", "Published body"]
      assert block["master"]["rev"] == published_rev

      # … and the HTTP door, end to end: the stored paper carries no draft text.
      assert {:ok, _receipt, :applied} =
               Masters.insert_detached(
                 slug,
                 Masters.master_id(master),
                 "a",
                 @dataset,
                 Ecto.UUID.generate(),
                 "user:scope-hardening",
                 [if_rev: paper.content["rev"] || 0] ++ scope_opts(paper)
               )

      stored = Content.get_paper(slug, @dataset, scope_opts(paper))
      refute inspect(stored.content) =~ "Draft only"

      # Naming the master by its DRAFT id changes nothing.
      assert {:ok, %{"block" => by_draft_id}} =
               Masters.insert_op(paper, draft.doc_id, "a", Ecto.UUID.generate())

      assert texts(by_draft_id) == ["Pricing", "Published body"]
    end

    test "a master that exists only as a draft is refused, a withdrawn one too", ctx do
      scope = [workspace_id: ctx.ws.id, project_id: ctx.project.id]

      {:ok, draft_only} =
        Content.create_document(
          Masters.type_name(),
          %{"title" => "D", "content" => %{"tier" => "widget", "node" => @section}},
          @dataset,
          scope
        )

      {_slug, paper} = seed_paper!([%{"id" => "a", "type" => "paragraph", "text" => "A"}], scope)

      assert {:error, :master_unpublished} =
               Masters.insert_op(paper, Masters.master_id(draft_only), "a", Ecto.UUID.generate())

      {src_slug, src} = seed_paper!([@section], scope)
      {:ok, withdrawn} = Masters.save_master(src_slug, "sec", @dataset, scope_opts(src))

      {:ok, _} =
        Content.unpublish_document(
          Masters.master_id(withdrawn),
          Masters.type_name(),
          @dataset,
          scope_opts(withdrawn)
        )

      assert {:error, :master_unpublished} =
               Masters.insert_op(paper, Masters.master_id(withdrawn), "a", Ecto.UUID.generate())
    end
  end

  describe "the insert picker lists published masters only" do
    test "a draft-only master is not listed and a pending edit does not list twice", ctx do
      scope = [workspace_id: ctx.ws.id, project_id: ctx.project.id]

      {:ok, _draft_only} =
        Content.create_document(
          Masters.type_name(),
          %{"title" => "Secret draft", "content" => %{"tier" => "widget", "node" => @section}},
          @dataset,
          scope
        )

      {src_slug, src} = seed_paper!([@section], scope)
      {:ok, master} = Masters.save_master(src_slug, "sec", @dataset, scope_opts(src))
      edit_master!(master, put_in(@section, ["blocks", Access.at(1), "text"], "Draft only"))

      assert [listed] = Masters.list_for_paper(src)
      assert listed.doc_id == Masters.master_id(master)
    end

    test "a save the caller's grant does not admit writes no master", ctx do
      scope = [workspace_id: ctx.ws.id, project_id: ctx.project.id]
      {src_slug, src} = seed_paper!([@section], scope)
      deny = fn type, _doc_id -> type != Masters.type_name() end

      assert {:error, :outside_grant} =
               Masters.save_master(
                 src_slug,
                 "sec",
                 @dataset,
                 [authorize: deny] ++ scope_opts(src)
               )

      assert Masters.list_for_paper(src) == []
    end

    test "a save never overwrites an existing master through a chosen doc_id", ctx do
      scope = [workspace_id: ctx.ws.id, project_id: ctx.project.id]
      {src_slug, src} = seed_paper!([@section], scope)
      {:ok, master} = Masters.save_master(src_slug, "sec", @dataset, scope_opts(src))

      assert {:error, :doc_id_taken} =
               Masters.save_master(
                 src_slug,
                 "sec",
                 @dataset,
                 [doc_id: Masters.master_id(master)] ++ scope_opts(src)
               )
    end
  end

  defp raw_event!(attrs) do
    # Straight through the schema changeset: a LEGACY row, written before linked
    # ids were checked at write time.
    {:ok, event} = %Event{} |> Event.changeset(attrs) |> Repo.insert()
    event
  end

  describe "decision_audit/2 never shows another workspace's request" do
    test "a decision naming a foreign request shows neither its actor nor its branch", ctx do
      slug = "audit-twin-#{System.unique_integer([:positive])}"

      foreign_request =
        raw_event!(%{
          "event_type" => "simplify-request",
          "paper_slug" => slug,
          "goal_id" => "g-foreign",
          "branch" => "foreign-secret-branch",
          "actor_kind" => "user",
          "actor_id" => "foreign-user",
          "workspace_id" => ctx.other_ws.id,
          "project_id" => ctx.other_project.id
        })

      raw_event!(%{
        "event_type" => "simplify-accept",
        "paper_slug" => slug,
        "branch" => "own-branch",
        "actor_kind" => "user",
        "actor_id" => "local-user",
        "request_event_id" => foreign_request.id,
        "workspace_id" => ctx.ws.id,
        "project_id" => ctx.project.id
      })

      for opts <- [[workspace_id: ctx.ws.id, project_id: ctx.project.id], []] do
        assert [row] =
                 slug
                 |> Events.decision_audit(opts)
                 |> Enum.filter(&(&1.decided_by == {"user", "local-user"}))

        assert row.requested_by == nil
        assert row.branch == "own-branch"
        refute inspect(row) =~ "foreign-user"
        refute inspect(row) =~ "foreign-secret-branch"
      end
    end
  end

  describe "record_decision/1 ignores decisions from another scope" do
    test "a foreign row stamped authorized cannot block the real decision", ctx do
      {:ok, request} =
        Events.create_event(%{
          "event_type" => "simplify-request",
          "paper_slug" => "undecided-paper",
          "goal_id" => "g-undecided",
          "actor_kind" => "user",
          "actor_id" => "local-user",
          "workspace_id" => ctx.ws.id,
          "project_id" => ctx.project.id
        })

      # A legacy row in another workspace, stamped authorized before
      # create_event/1 stopped taking that verdict.
      raw_event!(%{
        "event_type" => "simplify-accept",
        "paper_slug" => "undecided-paper",
        "request_event_id" => request.id,
        "authorization" => "authorized",
        "workspace_id" => ctx.other_ws.id,
        "project_id" => ctx.other_project.id
      })

      assert {:ok, decision} =
               Events.record_decision(%{
                 "event_type" => "simplify-accept",
                 "paper_slug" => "undecided-paper",
                 "request_event_id" => request.id,
                 "actor_kind" => "user",
                 "actor_id" => "local-user",
                 "workspace_id" => ctx.ws.id,
                 "project_id" => ctx.project.id
               })

      assert decision.authorization == "authorized"
    end
  end

  describe "linked event ids must name an event in the same scope" do
    setup ctx do
      foreign =
        raw_event!(%{
          "event_type" => "simplify-request",
          "paper_slug" => "linked-paper",
          "actor_kind" => "user",
          "actor_id" => "foreign-user",
          "workspace_id" => ctx.other_ws.id,
          "project_id" => ctx.other_project.id
        })

      local =
        raw_event!(%{
          "event_type" => "simplify-request",
          "paper_slug" => "linked-paper",
          "actor_kind" => "user",
          "actor_id" => "local-user",
          "workspace_id" => ctx.ws.id,
          "project_id" => ctx.project.id
        })

      %{foreign: foreign, local: local}
    end

    defp local_attrs(ctx, extra) do
      Map.merge(
        %{
          "event_type" => "simplify-reject",
          "paper_slug" => "linked-paper",
          "workspace_id" => ctx.ws.id,
          "project_id" => ctx.project.id
        },
        extra
      )
    end

    test "request_event_id of another workspace is refused and writes nothing", ctx do
      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_event(local_attrs(ctx, %{"request_event_id" => ctx.foreign.id}))

      assert {"does not exist", _} = cs.errors[:request_event_id]
      assert Events.decision_audit("linked-paper", workspace_id: ctx.ws.id) == []
    end

    test "parent_event_id of another workspace is refused", ctx do
      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_event(local_attrs(ctx, %{"parent_event_id" => ctx.foreign.id}))

      assert {"does not exist", _} = cs.errors[:parent_event_id]
    end

    test "request_event_id of another paper in the same workspace is refused", ctx do
      assert {:error, %Ecto.Changeset{} = cs} =
               Events.create_event(
                 local_attrs(ctx, %{
                   "paper_slug" => "a-different-paper",
                   "request_event_id" => ctx.local.id
                 })
               )

      assert {"does not exist", _} = cs.errors[:request_event_id]
    end

    test "POSITIVE CONTROL: same-scope linked ids still insert", ctx do
      assert {:ok, event} =
               Events.create_event(
                 local_attrs(ctx, %{
                   "request_event_id" => ctx.local.id,
                   "parent_event_id" => ctx.local.id
                 })
               )

      assert event.request_event_id == ctx.local.id
    end

    test "create_event/1 cannot stamp a decision authorized", ctx do
      assert {:ok, event} =
               Events.create_event(
                 local_attrs(ctx, %{
                   "request_event_id" => ctx.local.id,
                   "authorization" => "authorized"
                 })
               )

      assert event.authorization == "unverified"
      refute Events.authoritative_decision?(event)
    end
  end

  describe "mark_processed/2 refuses another workspace's intent" do
    test "a scoped caller cannot mark a foreign intent; its own scope can", ctx do
      intent =
        raw_event!(%{
          "event_type" => "action:build",
          "paper_slug" => "intent-paper",
          "workspace_id" => ctx.other_ws.id,
          "project_id" => ctx.other_project.id
        })

      assert {:error, :not_found} = Events.mark_processed(intent.id, workspace_id: ctx.ws.id)

      assert {:error, :not_found} =
               Events.mark_processed(intent.id,
                 workspace_id: ctx.ws.id,
                 project_id: ctx.project.id
               )

      assert Repo.get(Event, intent.id).processed_at == nil

      assert {:ok, marked} = Events.mark_processed(intent.id, workspace_id: ctx.other_ws.id)
      assert marked.processed_at
    end
  end
end
