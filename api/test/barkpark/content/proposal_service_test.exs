defmodule Barkpark.Content.ProposalServiceTest do
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.{Broadcast, CallerContext, MutationEvent, ProposalRows, ProposalService}
  alias ProposalService.{Proposal, Receipt}

  @type_name "proposal_article"
  @text "Original free text.\nSecond line — blåbær!"

  setup %{dataset: dataset} do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    opts = [workspace_id: ws.id, project_id: project.id]

    on_exit(fn ->
      Repo.delete_all(
        from p in Proposal, where: p.workspace_id == ^ws.id and p.dataset == ^dataset
      )
    end)

    caller = CallerContext.from_user(Ecto.UUID.generate(), roles: ["editor"], load_grants: false)

    scope = %{
      workspace_id: ws.id,
      project_id: project.id,
      type: @type_name,
      dataset: dataset,
      actor_class: :human,
      caller_context: caller
    }

    agent = %{
      scope
      | actor_class: :b3_propose,
        caller_context: %CallerContext{
          principal_type: :api_token,
          token_id: Ecto.UUID.generate(),
          user_id: caller.user_id
        }
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Article",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "summary", "type" => "text"},
            %{"name" => "note", "type" => "string"},
            %{
              "name" => "body",
              "type" => "richText",
              "editor" => "blocks",
              "blocks" => %{"styles" => ["normal"]}
            }
          ]
        },
        dataset,
        opts
      )

    id = "drafts.article-" <> Ecto.UUID.generate()

    {:ok, _} =
      Content.apply_mutations(
        [
          %{
            "createOrReplace" => %{
              "_id" => id,
              "_type" => @type_name,
              "title" => "Original",
              "summary" => @text,
              "note" => "Untouched"
            }
          }
        ],
        dataset,
        opts
      )

    context = %{scope: scope, agent: agent, opts: opts, dataset: dataset, id: id}
    {:ok, Map.put(context, :rev, read(context).rev)}
  end

  defp read(c) do
    {:ok, doc} = Content.get_document(c.id, @type_name, c.dataset, c.opts)
    doc
  end

  defp edit(c, fields) do
    {:ok, _} =
      Content.apply_mutations(
        [
          %{
            "patch" => %{
              "id" => c.id,
              "type" => @type_name,
              "set" => fields
            }
          }
        ],
        c.dataset,
        c.opts
      )

    read(c)
  end

  defp proposal(c) do
    {:ok, p} =
      ProposalService.propose(c.agent, c.id, c.rev, ["title", "summary"], %{
        "replacements" => ["New title", "Revised text"]
      })

    p
  end

  defp approve(c) do
    p = proposal(c)
    {:ok, receipt} = ProposalService.apply(c.scope, p.id, "review")
    receipt
  end

  defp events(c) do
    Repo.aggregate(
      from(e in MutationEvent, where: e.dataset == ^c.dataset and e.doc_id == ^c.id),
      :count
    )
  end

  defp copy(p, attrs) do
    source = Repo.get!(Proposal, p.id)

    struct!(
      Proposal,
      Map.drop(Map.from_struct(source), [:__meta__, :id, :inserted_at])
    )
    |> struct!(attrs)
    |> Repo.insert!()
  end

  test "builds local rows from the current document without writing it", c do
    p = proposal(c)
    assert p.actor == %{"class" => "b3_propose", "id" => c.agent.caller_context.token_id}
    assert DateTime.after?(p.expires, DateTime.utc_now())

    assert [
             %{"path" => "title", "before" => "Original", "after" => "New title"},
             %{"path" => "summary", "before" => @text, "after" => "Revised text"}
           ] = p.rows

    for row <- p.rows do
      assert row["op"] == "set"
      assert row["ifRevisionID"] == c.rev
      assert is_binary(row["ifFieldRev"]) and row["ifFieldRev"] != ""
    end

    assert read(c).rev == c.rev
    assert Repo.get!(Proposal, p.id).rows == p.rows

    assert_raise Postgrex.Error, ~r/immutable/, fn ->
      Repo.update_all(from(r in Proposal, where: r.id == ^p.id), set: [rows: []])
    end
  end

  test "question is escaped text and cannot create an approval record", c do
    assert {:question, "&lt;b&gt;A &amp; B?&lt;/b&gt;"} =
             ProposalService.propose(c.agent, c.id, c.rev, [], %{"question" => "<b>A & B?</b>"})

    refute Repo.exists?(from p in Proposal, where: p.document_id == ^read(c).id)
  end

  test "rejects URLs, link syntax, markup and structured replacements", c do
    for unsafe <- [
          "https://example.org",
          "HTTP://example.org",
          "www.example.org",
          "example.org",
          "//example",
          "mailto:me@example.org",
          "javascript:run()",
          "data:text/html,hi",
          "ftp://site",
          "[go](relative)",
          "<a href='x'>x</a>",
          "&lt;img&gt;",
          "# Title",
          "**bold**",
          "`code`",
          "a\n- list",
          "＜script＞",
          %{"href" => "/page"},
          %{"_ref" => "other"}
        ] do
      assert {:error, %{status: 400}} =
               ProposalService.propose(c.agent, c.id, c.rev, ["summary"], unsafe)
    end

    assert read(c).rev == c.rev
  end

  test "rejects single-character Setext underlines" do
    for text <- ["Title\n=", "Title\n-", "Title\n  =  \nBody", "Title\n -\nBody"] do
      assert {:error, %{code: :invalid_instruction}} =
               ProposalRows.build(%{"title" => "Old"}, %{rev: "rev"}, ["title"], text)
    end
  end

  test "accepts Norwegian clock times but still rejects hosts and addresses" do
    build = &ProposalRows.build(%{"title" => "Old"}, %{rev: "rev"}, ["title"], &1)

    for text <- [
          "Havlys kl 19.30",
          "09.00",
          "kl. 09.00",
          "19.30–21.00",
          "Slutt 23.59.",
          "(19.30)"
        ] do
      assert {:ok, [%{"after" => ^text}]} = build.(text)
    end

    for text <- [
          "https://example.com",
          "ftp://site",
          "foo.no",
          "example.com",
          "sub.domain.org",
          "me@example.org",
          "127.0.0.1",
          "192.168.1.1",
          "19.30.1.2",
          "19.30.0",
          "kl 19.30.0",
          "24.00.no",
          "19.30.no",
          "19.30:8080",
          "foo:19.30",
          "19.30-example",
          "example-19.30",
          "localhost:4000",
          "10.0.0.1:80"
        ] do
      assert {:error, %{code: :invalid_instruction}} = build.(text)
    end
  end

  test "the instruction cannot supply patches, remote targets, before values or stamps", c do
    for selection <- [
          ["_id"],
          ["status"],
          ["other.title"],
          ["missing"],
          [%{"block_id" => "absent"}],
          [%{"path" => "title", "before" => "forged", "ifFieldRev" => "forged"}]
        ] do
      assert {:error, %{code: :invalid_selection}} =
               ProposalService.propose(c.agent, c.id, c.rev, selection, "Change")
    end

    assert {:error, %{code: :invalid_instruction}} =
             ProposalService.propose(c.agent, c.id, c.rev, ["title"], %{
               "set" => %{"note" => "bad"}
             })

    assert {:error, %{code: :invalid_selection}} =
             ProposalService.propose(c.agent, c.id, c.rev, ["title", "title"], %{
               "replacements" => ["A", "B"]
             })
  end

  test "missing or stale base revision and expired proposal", c do
    assert {:error, %{status: 400, code: :missing_precondition}} =
             ProposalService.propose(c.agent, c.id, nil, ["title"], "T")

    assert {:error, %{status: 409, code: :proposal_stale}} =
             ProposalService.propose(c.agent, c.id, "older", ["title"], "T")

    p = copy(proposal(c), expires: DateTime.add(DateTime.utc_now(), -1))

    assert {:error, %{status: 409, code: :proposal_expired}} =
             ProposalService.apply(c.scope, p.id, "k")

    assert read(c).rev == c.rev
  end

  test "apply checks both preconditions on every row before any patch", c do
    p = proposal(c)

    for field <- ~w(ifRevisionID ifFieldRev), i <- [0, 1] do
      missing = copy(p, rows: List.update_at(p.rows, i, &Map.delete(&1, field)))

      assert {:error, %{status: 400, code: :missing_precondition}} =
               ProposalService.apply(c.scope, missing.id, "k")

      stale = copy(p, rows: List.update_at(p.rows, i, &Map.put(&1, field, "old")))

      assert {:error, %{status: 409, code: :proposal_stale}} =
               ProposalService.apply(c.scope, stale.id, "k")
    end

    assert read(c).rev == c.rev
    changed = edit(c, %{"note" => "Colleague"})

    assert {:error, %{status: 409, code: :proposal_stale}} =
             ProposalService.apply(c.scope, p.id, "k")

    assert read(c).rev == changed.rev
  end

  test "outer rollback drops proposal broadcasts and after-save hooks", c do
    p = proposal(c)
    id = c.id
    topic = Broadcast.workspace_list_topic(c.dataset, c.scope.workspace_id)
    :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
    parent = self()
    previous = Application.fetch_env!(:barkpark, :after_write_listeners)
    on_exit(fn -> Application.put_env(:barkpark, :after_write_listeners, previous) end)
    Application.put_env(:barkpark, :after_write_listeners, [fn event -> send(parent, event) end])

    assert {:error, :cancel} =
             Repo.transaction(fn ->
               assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
               assert read(c).rev == receipt.rev_after
               Repo.rollback(:cancel)
             end)

    assert read(c).rev == c.rev
    refute_received {:document_changed, %{doc_id: ^id}}
    refute_received %{event: :after_save, doc: %{doc_id: ^id}}

    assert {:ok, %{rev_after: rev}} = ProposalService.apply(c.scope, p.id, "k")
    assert_received {:document_changed, %{doc_id: ^id, rev: ^rev}}
    assert_received %{event: :after_save, doc: %{doc_id: ^id, rev: ^rev}}
    refute_received {:document_changed, %{doc_id: ^id}}
    refute_received %{event: :after_save, doc: %{doc_id: ^id}}
  end

  test "discarding an approved draft preserves its scoped receipt", c do
    p = proposal(c)
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
    id = String.replace_prefix(c.id, "drafts.", "")
    assert {:ok, _} = Content.discard_draft(id, @type_name, c.dataset, c.opts)
    assert {:error, :not_found} = Content.get_document(c.id, @type_name, c.dataset, c.opts)
    assert {:ok, ^receipt} = ProposalService.apply(c.scope, p.id, "k")

    assert {:error, %{code: :proposal_already_applied}} =
             ProposalService.apply(c.scope, p.id, "different")

    assert {:error, %{status: 404}} =
             ProposalService.apply(%{c.scope | project_id: Ecto.UUID.generate()}, p.id, "k")

    assert {:error, %{status: 404}} = ProposalService.undo(c.scope, receipt.id, "inverse")
  end

  test "publishing a draft preserves both approval and undo replays", c do
    p = proposal(c)
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
    assert {:ok, rev} = ProposalService.undo(c.scope, receipt.id, "u")
    id = String.replace_prefix(c.id, "drafts.", "")
    assert {:ok, _} = Content.publish_document(id, @type_name, c.dataset, c.opts)
    assert {:ok, ^receipt} = ProposalService.apply(c.scope, p.id, "k")
    assert {:ok, ^rev} = ProposalService.undo(c.scope, receipt.id, "u")
    assert {:error, :not_found} = Content.get_document(c.id, @type_name, c.dataset, c.opts)
  end

  test "one patch, single use, and durable replay for both operations", c do
    p = proposal(c)
    count = events(c)
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "accept")
    assert receipt.doc_id == c.id
    assert receipt.approved_by == c.scope.caller_context.user_id
    assert read(c).rev == receipt.rev_after
    assert read(c).title == "New title"
    assert read(c).content["summary"] == "Revised text"
    assert events(c) == count + 1
    assert {:ok, ^receipt} = ProposalService.apply(c.scope, p.id, "accept")

    assert {:error, %{status: 409, code: :proposal_already_applied}} =
             ProposalService.apply(c.scope, p.id, "different")

    assert {:ok, rev} = ProposalService.undo(c.scope, receipt.id, "inverse")
    assert rev == read(c).rev
    assert rev not in [receipt.rev_after, c.rev]
    assert {:ok, ^rev} = ProposalService.undo(c.scope, receipt.id, "inverse")
    assert {:ok, ^receipt} = ProposalService.apply(c.scope, p.id, "accept")

    assert {:error, %{status: 409, code: :undo_conflict}} =
             ProposalService.undo(c.scope, receipt.id, "different")

    assert events(c) == count + 2
  end

  test "only a human can write or replay, even with a user-bound token", c do
    p = proposal(c)

    forbidden = [
      c.agent,
      %{c.agent | actor_class: :human},
      %{c.scope | actor_class: :agent},
      Map.put(c.scope, :token_class, "b3_propose"),
      Map.delete(c.scope, :actor_class),
      %{c.scope | caller_context: %CallerContext{}},
      %{c.scope | caller_context: %{c.scope.caller_context | actor: %{kind: "agent"}}}
    ]

    for actor <- forbidden do
      assert {:error, %{status: 403}} = ProposalService.apply(actor, p.id, "k")
      assert {:error, %{status: 403}} = ProposalService.reject(actor, p.id, "no")
      assert {:error, %{status: 403}} = ProposalService.publish(actor, p.id)
    end

    for key <- ["", "  ", nil] do
      assert {:error, %{status: 400}} = ProposalService.apply(c.scope, p.id, key)
    end

    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
    assert {:error, %{status: 400}} = ProposalService.undo(c.scope, receipt.id, "")

    for actor <- forbidden do
      assert {:error, %{status: 403}} = ProposalService.apply(actor, p.id, "k")
      assert {:error, %{status: 403}} = ProposalService.reject(actor, p.id, "no")
      assert {:error, %{status: 403}} = ProposalService.publish(actor, p.id)
      assert {:error, %{status: 403}} = ProposalService.undo(actor, receipt.id, "u")
    end

    assert read(c).rev == receipt.rev_after
  end

  test "cannot address a receipt through another workspace, project, dataset or type", c do
    p = proposal(c)
    {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")

    for scope <- [
          %{c.scope | workspace_id: Ecto.UUID.generate()},
          %{c.scope | project_id: Ecto.UUID.generate()},
          %{c.scope | dataset: "elsewhere"},
          %{c.scope | type: "other"}
        ] do
      assert {:error, %{status: 404}} = ProposalService.apply(scope, p.id, "k")
      assert {:error, %{status: 404}} = ProposalService.show(scope, p.id)
      assert {:error, %{status: 404}} = ProposalService.reject(scope, p.id)
      assert {:error, %{status: 404}} = ProposalService.publish(scope, p.id)
      assert {:error, %{status: 404}} = ProposalService.undo(scope, receipt.id, "u")
    end

    assert read(c).rev == receipt.rev_after
  end

  test "exact inverse restores all text and retains unrelated colleague edits", c do
    receipt = approve(c)
    edit(c, %{"note" => "Colleague"})
    edit(c, %{"note" => "Later edit"})
    assert {:ok, rev} = ProposalService.undo(c.scope, receipt.id, "undo")
    doc = read(c)
    assert doc.rev == rev
    assert doc.title == "Original"
    assert doc.content["summary"] == @text
    assert doc.content["note"] == "Later edit"
  end

  test "free text drift refuses the entire inverse and names just that path", c do
    receipt = approve(c)
    doc = edit(c, %{"summary" => "Revised text with an extra sentence"})

    assert {:error, %{status: 409, code: :undo_conflict, paths: ["summary"]}} =
             ProposalService.undo(c.scope, receipt.id, "undo")

    assert read(c).rev == doc.rev
    assert read(c).title == "New title"
    assert read(c).content["summary"] == doc.content["summary"]
    assert Repo.get!(Receipt, receipt.id).undo_rev == nil
  end

  test "a changed stamp conflicts even when the colleague put the same text back", c do
    receipt = approve(c)
    edit(c, %{"summary" => "Temporary"})
    doc = edit(c, %{"summary" => "Revised text", "title" => "Other"})

    assert {:error, %{status: 409, code: :undo_conflict, paths: ["title", "summary"]}} =
             ProposalService.undo(c.scope, receipt.id, "undo")

    assert read(c).rev == doc.rev
  end

  test "paragraph edits and undo resolve the local block id even after a reorder", c do
    para = fn id, text ->
      %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    end

    original = para.("first", "Original paragraph")
    second = para.("second", "Other paragraph")
    doc = edit(c, %{"blocks" => [original, second]})

    assert {:ok, p} =
             ProposalService.propose(
               c.agent,
               c.id,
               doc.rev,
               [%{"block_id" => "first"}],
               "New paragraph"
             )

    assert [%{"block_id" => "first", "before" => "Original paragraph"}] = p.rows
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
    assert [updated, other] = read(c).content["blocks"]
    assert hd(updated["content"])["value"] == "New paragraph"
    edit(c, %{"blocks" => [other, updated]})
    assert {:ok, _} = ProposalService.undo(c.scope, receipt.id, "u")
    assert [^other, restored] = read(c).content["blocks"]
    assert restored["id"] == "first"
    assert hd(restored["content"])["value"] == "Original paragraph"
  end

  test "a gap in the edit trail cannot authorize an inverse", c do
    receipt = approve(c)
    changed = edit(c, %{"note" => "Another field"})

    assert {1, _} =
             Repo.delete_all(
               from e in MutationEvent, where: e.dataset == ^c.dataset and e.rev == ^changed.rev
             )

    assert {:error, %{status: 409, code: :undo_conflict, paths: ["title", "summary"]}} =
             ProposalService.undo(c.scope, receipt.id, "undo")

    assert read(c).rev == changed.rev
  end

  test "a different reviewer cannot reuse a successful key", c do
    p = proposal(c)
    {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
    other = %{c.scope | caller_context: %{c.scope.caller_context | user_id: Ecto.UUID.generate()}}
    assert {:error, %{code: :proposal_already_applied}} = ProposalService.apply(other, p.id, "k")
    assert {:ok, _} = ProposalService.undo(c.scope, receipt.id, "k")
    assert {:error, %{code: :undo_conflict}} = ProposalService.undo(other, receipt.id, "k")
  end

  test "a published base forks a draft and discarding it never re-arms approval", c do
    id = String.replace_prefix(c.id, "drafts.", "")
    {:ok, published} = Content.publish_document(id, @type_name, c.dataset, c.opts)
    p = proposal(%{c | id: id, rev: published.rev})
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "k")
    assert receipt.doc_id == c.id
    assert read(c).title == "New title"
    assert read(%{c | id: id}).rev == published.rev
    assert {:ok, _} = Content.discard_draft(id, @type_name, c.dataset, c.opts)
    assert {:ok, ^receipt} = ProposalService.apply(c.scope, p.id, "k")

    assert {:error, %{code: :proposal_already_applied}} =
             ProposalService.apply(c.scope, p.id, "another")

    assert {:error, :not_found} = Content.get_document(c.id, @type_name, c.dataset, c.opts)
  end

  test "an invalid after stamp alone refuses the entire inverse", c do
    receipt = approve(c)
    rows = List.update_at(receipt.rows, 1, &Map.put(&1, "afterFieldRev", "changed"))
    Repo.update_all(from(r in Receipt, where: r.id == ^receipt.id), set: [rows: rows])

    assert {:error, %{status: 409, code: :undo_conflict, paths: ["summary"]}} =
             ProposalService.undo(c.scope, receipt.id, "undo")

    assert read(c).rev == receipt.rev_after
  end

  test "show never returns before or after text for a field hidden from the reviewer", c do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Article",
          "fields" => [%{"name" => "summary", "type" => "text", "private" => true}]
        },
        c.dataset,
        c.opts
      )

    admin = %{c.scope | caller_context: %{c.scope.caller_context | is_admin: true}}
    assert {:ok, p} = ProposalService.propose(admin, c.id, c.rev, ["summary"], "Private change")
    assert {:ok, %{rows: [%{"before" => @text}]}} = ProposalService.show(admin, p.id)
    assert {:ok, %{rows: []}} = ProposalService.show(c.scope, p.id)
  end

  test "owner-scoped proposal metadata and rejection are unavailable to other users", c do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Article",
          "owner_scoped" => true,
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        c.dataset,
        c.opts
      )

    doc = read(c)
    doc |> Ecto.Changeset.change(owner_id: c.scope.caller_context.user_id) |> Repo.update!()
    assert {:ok, p} = ProposalService.propose(c.scope, c.id, c.rev, ["title"], "New title")
    other = %{c.scope | caller_context: %{c.scope.caller_context | user_id: Ecto.UUID.generate()}}
    assert {:ok, []} = ProposalService.index(other)
    assert {:error, %{status: 404}} = ProposalService.show(other, p.id)
    assert {:error, %{status: 404}} = ProposalService.reject(other, p.id)
    assert {:ok, %{status: :pending}} = ProposalService.show(c.scope, p.id)
  end

  test "rejection is permanent, attributed and writes no document or approval receipt", c do
    p = proposal(c)
    count = events(c)
    assert {:error, %{status: 400}} = ProposalService.reject(c.scope, p.id, %{"actor" => "fake"})
    assert {:ok, rejection} = ProposalService.reject(c.scope, p.id, "Keep original")
    assert rejection.rejected_by == c.scope.caller_context.user_id
    assert %DateTime{} = rejection.rejected_at

    assert {:error, %{code: :proposal_rejected}} = ProposalService.reject(c.scope, p.id)

    assert {:error, %{status: 409, code: :proposal_rejected}} =
             ProposalService.apply(c.scope, p.id, "retry")

    assert {:error, %{status: 409, code: :proposal_rejected}} =
             ProposalService.publish(c.scope, p.id)

    assert {:ok, %{status: :rejected, rejection: saved, receipt: nil}} =
             ProposalService.show(c.scope, p.id)

    assert saved == Map.delete(rejection, :proposal_id)
    assert read(c).rev == c.rev
    assert events(c) == count

    id = String.replace_prefix(c.id, "drafts.", "")
    assert {:ok, _} = Content.discard_draft(id, @type_name, c.dataset, c.opts)
    assert {:error, %{code: :proposal_rejected}} = ProposalService.apply(c.scope, p.id, "again")
  end

  test "reject and approve race to a single decision", c do
    p = proposal(c)
    count = events(c)

    runs =
      run_concurrently(2, fn
        0 -> ProposalService.apply(c.scope, p.id, "approval")
        1 -> ProposalService.reject(c.scope, p.id)
      end)

    assert_genuinely_concurrent!(runs)
    assert [{:ok, _}] = for(%{result: {:ok, _} = ok} <- runs, do: ok)
    assert [code] = for(%{result: {:error, %{status: 409, code: code}}} <- runs, do: code)

    case code do
      :proposal_already_applied ->
        assert {:ok, %{status: :applied, rejection: nil}} = ProposalService.show(c.scope, p.id)
        assert events(c) == count + 1

      :proposal_rejected ->
        assert {:ok, %{status: :rejected, receipt: nil}} = ProposalService.show(c.scope, p.id)
        assert events(c) == count
    end
  end

  defp approval(c) do
    opts = Keyword.put(c.opts, :caller_context, c.scope.caller_context)
    {:ok, review} = Content.PublishApproval.review(c.id, @type_name, c.dataset, opts)
    %{"confirm" => true, "review" => review.review}
  end

  defmodule EditBeforeLock do
    def lifecycle_hooks, do: %{before_publish: [&__MODULE__.run/1]}

    def run(_) do
      if edit = Process.delete(:edit_during_publish), do: Task.await(Task.async(edit))
      :ok
    end
  end

  test "a concurrent edit committed between approval verification and the row lock stops publication",
       c do
    previous = Barkpark.PluginEnv.capture()
    on_exit(fn -> Barkpark.PluginEnv.restore(previous) end)

    Barkpark.PluginEnv.put!(
      Enum.map(Barkpark.Plugins.Registry.all(), & &1.module) ++ [EditBeforeLock]
    )

    opts = [caller_context: c.scope.caller_context, publish_approval: approval(c)] ++ c.opts
    Process.put(:edit_during_publish, fn -> edit(c, %{"note" => "Concurrent edit"}) end)
    id = Content.published_id(c.id)

    assert {:error, :publish_review_stale} =
             Content.publish_document(id, @type_name, c.dataset, opts)

    assert read(c).content["note"] == "Concurrent edit"
    assert {:error, :not_found} = Content.get_document(id, @type_name, c.dataset, c.opts)
    assert is_nil(Repo.get_by(Content.PublishApproval, draft_id: read(c).id))
  end

  test "publication records the live revision once, even on concurrent requests", c do
    p = proposal(c)
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "approval")
    assert {:error, %{code: :proposal_already_applied}} = ProposalService.reject(c.scope, p.id)
    assert read(c).rev == receipt.rev_after
    approval = approval(c)
    runs = run_concurrently(2, fn _ -> ProposalService.publish(c.scope, p.id, approval) end)
    assert_genuinely_concurrent!(runs)
    assert [{:ok, %{_rev: rev}}] = Enum.uniq(Enum.map(runs, & &1.result))
    id = String.replace_prefix(c.id, "drafts.", "")
    assert read(%{c | id: id}).rev == rev
    assert {:ok, %{status: :published, receipt: saved}} = ProposalService.show(c.scope, p.id)
    assert saved.rev_after == receipt.rev_after
    assert {:ok, %{_rev: ^rev}} = ProposalService.publish(c.scope, p.id)
    assert saved.published_rev == rev
    assert saved.published_by == c.scope.caller_context.user_id
    refute Map.has_key?(saved, :apply_key)
    refute Map.has_key?(saved, :undo_key)
  end

  test "a newer revision with identical text still invalidates approval", c do
    p = proposal(c)
    assert {:ok, receipt} = ProposalService.apply(c.scope, p.id, "approval")
    approval = approval(c)
    edit(c, %{"note" => "Temporary"})
    newer = edit(c, %{"note" => "Untouched"})
    refute receipt.rev_after == newer.rev

    assert {:error, %{status: 409, code: :proposal_stale}} =
             ProposalService.publish(c.scope, p.id, approval)

    assert read(c).rev == newer.rev
    assert Repo.get!(Receipt, receipt.id).published_rev == nil
  end

  test "concurrent approval retries return the same receipt", c do
    p = proposal(c)
    count = events(c)
    runs = run_concurrently(2, fn _ -> ProposalService.apply(c.scope, p.id, "same") end)
    assert_genuinely_concurrent!(runs)
    assert [{:ok, receipt}] = Enum.uniq(Enum.map(runs, & &1.result))
    assert read(c).rev == receipt.rev_after
    assert events(c) == count + 1
  end

  test "concurrent approvals commit once and concurrent same-key inverses replay", c do
    p = proposal(c)
    count = events(c)
    runs = run_concurrently(2, &ProposalService.apply(c.scope, p.id, "key-#{&1}"))
    assert_genuinely_concurrent!(runs)
    assert [receipt] = for(%{result: {:ok, r}} <- runs, do: r)
    assert Enum.any?(runs, &match?(%{result: {:error, %{code: :proposal_already_applied}}}, &1))
    undos = run_concurrently(2, fn _ -> ProposalService.undo(c.scope, receipt.id, "undo") end)
    assert_genuinely_concurrent!(undos)
    assert [{:ok, rev}] = Enum.uniq(Enum.map(undos, & &1.result))
    assert read(c).rev == rev
    assert events(c) == count + 2
  end
end
