defmodule Barkpark.Content.Papers.WritersRevisionTest do
  @moduledoc """
  Each writer `Papers.Writers` marks as recording leaves exactly one revision
  row per accepted write, and none for a write it did not accept (#28410).
  The proposal, composition migration and doctrine backfill wrote none before
  #28410.

  Every test names the writer it drives with `@covers`; the last test fails
  when a recording writer has no test here, or a test names one that is not
  recording. A failed revision insert is in `WritersRevisionRollbackTest`
  below.
  """
  use Barkpark.DataCase, async: true

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Document, Revision, Sheets, Writer}
  alias Barkpark.Content.Papers.{CompositionMigration, DoctrineBackfill, Proposals, Writers}
  alias Barkpark.CycleFleet
  alias Barkpark.Repo

  Module.register_attribute(__MODULE__, :covers, accumulate: true)

  @dataset "production"
  # Plain types for the type-agnostic writers (publish, unpublish, supersede,
  # reference rewrite); no Paper wall in the way.
  @plain "writers_revision_test"

  defp rows(doc_id, type) do
    Repo.all(
      from(r in Revision,
        where: r.doc_id == ^doc_id and r.type == ^type,
        order_by: [asc: r.inserted_at, asc: r.id]
      )
    )
  end

  # Runs `write`, then answers the rows it added.
  defp added(doc_id, type \\ "paper", write) do
    before = doc_id |> rows(type) |> Enum.map(& &1.id) |> MapSet.new()
    write.()
    Enum.reject(rows(doc_id, type), &MapSet.member?(before, &1.id))
  end

  defp plain_schemas! do
    Content.upsert_schema(
      %{"name" => "target", "title" => "Target", "visibility" => "public", "fields" => []},
      @plain
    )

    Content.upsert_schema(
      %{
        "name" => "pointer",
        "title" => "Pointer",
        "visibility" => "public",
        "fields" => [%{"name" => "rel", "type" => "reference", "refType" => "target"}]
      },
      @plain
    )
  end

  defp publish_plain!(type, id, attrs \\ %{}) do
    {:ok, _} =
      Content.create_document(type, Map.merge(%{"_id" => id, "title" => id}, attrs), @plain)

    {:ok, doc} = Content.publish_document(id, type, @plain)
    doc
  end

  defp plain_stored(id, type), do: elem(Content.get_document(id, type, @plain), 1)

  defp stored(slug), do: Content.get_paper(slug)

  defp upsert_paper!(slug, blocks) do
    {:ok, doc} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{slug: slug, style: "article", blocks: blocks})
      )

    doc
  end

  defp paragraph(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}

  defp slug(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  describe "BlockOps.write_blocks_doc_row (the Paper upsert)" do
    @covers {Barkpark.Content.Papers.BlockOps, :write_blocks_doc_row}
    test "a create and an update each leave one row of what they wrote" do
      slug = slug("writers-upsert")

      assert [created] = added(slug, fn -> upsert_paper!(slug, [paragraph("p1", "one")]) end)
      assert created.action == "create"
      assert created.rev == stored(slug).rev

      assert [updated] = added(slug, fn -> upsert_paper!(slug, [paragraph("p1", "two")]) end)
      assert updated.action == "update"
      assert updated.rev == stored(slug).rev
    end
  end

  describe "Writer and Lifecycle (the core write path)" do
    @covers {Barkpark.Content.Writer.CreateDestination, :insert}
    @covers {Barkpark.Content.Writer, :fenced_update}
    @covers {Barkpark.Content.Lifecycle, :publish_after_gate}
    test "a draft create, a draft update and a publish each leave one row" do
      slug = slug("writers-core")
      Barkpark.LabelFixtures.register_tags!(@dataset, ["writers-axis", "writers-second"])

      content = %{
        "description" => "A description long enough for the paper wall to pass.",
        "tags" => [
          %{
            "tag" => "writers-axis",
            "strength" => 90,
            "rationale" => "The primary axis of this probe."
          },
          %{
            "tag" => "writers-second",
            "strength" => 40,
            "rationale" => "A second axis so the count fits."
          }
        ]
      }

      assert [%{action: "create"}] =
               added(slug, fn ->
                 {:ok, _} =
                   Content.create_document(
                     "paper",
                     %{"_id" => slug, "title" => "Writers #{slug}", "content" => content},
                     @dataset
                   )
               end)

      assert [%{action: "update"}] =
               added(slug, fn ->
                 {:ok, _} =
                   Content.upsert_document(
                     "paper",
                     %{
                       "doc_id" => "drafts." <> slug,
                       "title" => "Writers again #{slug}",
                       "content" => content
                     },
                     @dataset
                   )
               end)

      assert [%{action: "publish"} = published] =
               added(slug, fn -> {:ok, _} = Content.publish_document(slug, "paper", @dataset) end)

      assert published.rev == stored(slug).rev
    end
  end

  describe "Proposals.write_proposed_blocks" do
    @covers {Barkpark.Content.Papers.Proposals, :write_proposed_blocks}
    test "an accepted proposal leaves one row of the draft; a replay leaves none" do
      slug = slug("writers-proposal")
      source = slug("writers-proposal-source")
      upsert_paper!(slug, [paragraph("intro", "Canonical prose.")])
      upsert_paper!(source, [paragraph("s1", "Source.")])

      ops = [%{"op" => "append-block", "block" => paragraph("proposed-1", "A proposal.")}]
      src = %{"doc_id" => source, "agent" => "agent-x"}

      assert [row] =
               added(slug, fn ->
                 {:ok, _} = Proposals.propose_paper_blocks(slug, ops, src, @dataset)
               end)

      draft = Content.get_paper("drafts." <> slug)
      assert row.action == "proposal"
      assert row.status == "draft"
      assert row.rev == draft.rev

      assert [] =
               added(slug, fn ->
                 {:ok, _} = Proposals.propose_paper_blocks(slug, ops, src, @dataset)
               end)
    end
  end

  describe "CompositionMigration.persist" do
    @covers {Barkpark.Content.Papers.CompositionMigration, :persist}
    test "--apply leaves one row of what it wrote; the second run leaves none" do
      slug = slug("writers-compmig")

      upsert_paper!(slug, [
        %{
          "id" => "wc-1",
          "type" => "cards",
          "items" => [%{"title" => "Alpha", "text" => "First card"}]
        }
      ])

      assert [row] = added(slug, fn -> {:ok, _} = CompositionMigration.run(dry_run: false) end)
      assert row.action == "composition-migration"
      assert row.rev == stored(slug).rev
      assert row.content == stored(slug).content

      assert [] = added(slug, fn -> {:ok, _} = CompositionMigration.run(dry_run: false) end)
    end
  end

  describe "DoctrineBackfill.persist" do
    @covers {Barkpark.Content.Papers.DoctrineBackfill, :persist}
    test "--apply leaves one row of what it wrote; the second run leaves none" do
      slug = slug("writers-doctrine")
      upsert_paper!(slug, [paragraph("p1", "body")])

      assert [row] = added(slug, fn -> {:ok, _} = DoctrineBackfill.run(dry_run: false) end)
      assert row.action == "doctrine-backfill"
      assert row.rev == stored(slug).rev
      assert row.title == stored(slug).title

      assert [] = added(slug, fn -> {:ok, _} = DoctrineBackfill.run(dry_run: false) end)
    end
  end

  describe "InsertOnly.insert (the upsert of a new row)" do
    @covers {Barkpark.Content.InsertOnly, :insert}
    test "an upsert that creates the row leaves one create row" do
      plain_schemas!()
      id = slug("writers-upsert-new")

      assert [%{action: "create"} = row] =
               added(id, "target", fn ->
                 {:ok, _} =
                   Content.upsert_document(
                     "target",
                     %{"doc_id" => "drafts." <> id, "title" => id},
                     @plain
                   )
               end)

      assert row.rev == plain_stored("drafts." <> id, "target").rev
    end
  end

  describe "Lifecycle.insert_published_if_missing (insert-only publish)" do
    @covers {Barkpark.Content.Lifecycle, :insert_published_if_missing}
    test "a publish-if-absent leaves one publish row; a second one is a noop with none" do
      plain_schemas!()
      id = slug("writers-insert-only")
      opts = [insert_only: true, implicit_patch: true]

      publish = fn ->
        {:ok, built} =
          Writer.build_document("target", %{"doc_id" => id, "title" => id}, @plain, opts)

        Content.Lifecycle.publish_built_draft(%{built | id: nil}, "target", @plain, opts)
      end

      assert [%{action: "publish"} = row] =
               added(id, "target", fn -> assert {:ok, _} = publish.() end)

      assert row.rev == plain_stored(id, "target").rev
      assert [] = added(id, "target", fn -> assert {:noop, _} = publish.() end)
    end
  end

  describe "Lifecycle.do_unpublish_document" do
    @covers {Barkpark.Content.Lifecycle, :do_unpublish_document}
    test "an unpublish leaves one unpublish row of the draft it wrote" do
      plain_schemas!()
      id = slug("writers-unpublish")
      publish_plain!("target", id)

      assert [%{action: "unpublish"} = row] =
               added(id, "target", fn ->
                 {:ok, _} = Content.unpublish_document(id, "target", @plain)
               end)

      assert row.rev == plain_stored("drafts." <> id, "target").rev
    end
  end

  describe "Lifecycle.stamp_superseded_by (supersession)" do
    @covers {Barkpark.Content.Lifecycle, :stamp_superseded_by}
    test "the superseded_by stamp leaves one update row on the predecessor" do
      plain_schemas!()
      pred = slug("writers-pred")
      succ = slug("writers-succ")
      publish_plain!("target", pred)

      assert [%{action: "update"} = row] =
               added(pred, "target", fn ->
                 publish_plain!("target", succ, %{"content" => %{"supersedes" => pred}})
               end)

      stamped = plain_stored(pred, "target")
      assert stamped.content["superseded_by"] == succ
      assert row.rev == stamped.rev
      assert row.content == stamped.content
    end
  end

  describe "Edges.rewrite_source (reference rewrite)" do
    @covers {Barkpark.Content.Edges, :rewrite_source}
    test "a stripped reference leaves one update row on the source" do
      plain_schemas!()
      target = slug("writers-tgt")
      pointer = slug("writers-ptr")
      publish_plain!("target", target)
      publish_plain!("pointer", pointer, %{"rel" => target})

      assert [%{action: "update"} = row] =
               added(pointer, "pointer", fn ->
                 Content.disconnect_references(target, @plain)
               end)

      stripped = plain_stored(pointer, "pointer")
      assert Map.get(stripped.content, "rel") == nil
      assert row.rev == stripped.rev
    end
  end

  describe "Sheets.refresh_doc_sheet_snapshots (sheet refresh)" do
    @covers {Barkpark.Content.Sheets, :refresh_doc_sheet_snapshots}
    test "a refreshed embed leaves one update row of the Paper" do
      id = slug("writers-sheet")

      {:ok, doc} =
        %Document{}
        |> Document.changeset(%{
          "doc_id" => id,
          "type" => "paper",
          "dataset" => @plain,
          "title" => id,
          "status" => "draft",
          "content" => %{"blocks" => [%{"type" => "sheet", "ref" => "sheet-w"}]},
          "rev" => "rev-" <> id
        })
        |> Repo.insert()

      assert [%{action: "update"} = row] =
               added(id, fn ->
                 assert :rewritten = Sheets.refresh_doc_sheet_snapshots(doc, ["sheet-w"], %{})
               end)

      refreshed = Repo.get!(Document, doc.id)
      assert row.rev == refreshed.rev
      assert row.content == refreshed.content
    end
  end

  describe "CycleFleet.materialize_release_paper (release materialization)" do
    defp candidate(%Document{} = doc, text) do
      blocks = [paragraph("r1", text)]

      %{
        id: Ecto.UUID.generate(),
        role: "successor",
        document_id: doc.id,
        doc_id: doc.doc_id,
        base_document_rev: doc.rev,
        base_current_revision_id: doc.current_revision_id,
        base_released_revision_id: doc.released_revision_id,
        title: doc.title,
        status: "published",
        content: Map.put(doc.content, "blocks", blocks),
        content_digest: "content-" <> text,
        source_digest: "source-" <> text
      }
    end

    # A released Paper: its last revision is both current and released, as
    # the release gate requires of a base.
    defp released_paper!(slug) do
      doc = upsert_paper!(slug, [paragraph("p1", "base")])
      current = Repo.get!(Document, doc.id).current_revision_id

      {1, _} =
        Repo.update_all(from(d in Document, where: d.id == ^doc.id),
          set: [released_revision_id: current]
        )

      Repo.get!(Document, doc.id)
    end

    defp materialize(candidate) do
      Repo.transaction(fn ->
        case CycleFleet.materialize_release_paper(candidate) do
          {:ok, revision, receipt} -> {revision, receipt}
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end

    # What a release rollback does (`restore_release_document_in_scope`, an
    # exempt writer): the row goes back to the base revision's content and
    # pointers, and no revision row is written.
    defp restore(%Document{} = base) do
      {1, _} =
        Repo.update_all(from(d in Document, where: d.id == ^base.id),
          set: [
            rev: base.rev,
            current_revision_id: base.current_revision_id,
            released_revision_id: base.released_revision_id,
            title: base.title,
            status: base.status,
            content: base.content
          ]
        )

      :ok
    end

    @covers {Barkpark.CycleFleet, :materialize_paper_locked}
    test "the first materialization leaves one publish row, under the candidate id, with its rev" do
      slug = slug("writers-release")
      doc = released_paper!(slug)
      cand = candidate(doc, "released")

      assert [row] = added(slug, fn -> assert {:ok, {_, _}} = materialize(cand) end)

      stored = Repo.get!(Document, doc.id)
      assert row.id == cand.id
      assert row.action == "publish"
      assert row.rev == cand.id
      assert row.rev == stored.rev
      assert row.content == stored.content
      assert stored.current_revision_id == row.id
      assert stored.released_revision_id == row.id
    end

    test "a re-promotion after a rollback is a real write and leaves a new row of its own" do
      slug = slug("writers-release-again")
      base = released_paper!(slug)
      cand = candidate(base, "released")

      assert [first] = added(slug, fn -> assert {:ok, _} = materialize(cand) end)
      :ok = restore(base)

      assert [again] =
               added(slug, fn ->
                 assert {:ok, {revision, receipt}} = materialize(cand)
                 assert receipt["after"]["current_revision_id"] == revision.id
                 assert receipt["after"]["released_revision_id"] == revision.id
               end)

      stored = Repo.get!(Document, base.id)
      assert again.id != first.id
      assert again.action == "publish"
      assert again.rev == cand.id
      assert again.rev == stored.rev
      assert again.content == stored.content
      assert stored.current_revision_id == again.id
      assert stored.released_revision_id == again.id
    end

    test "a stale candidate writes nothing and leaves no row" do
      slug = slug("writers-release-stale")
      doc = released_paper!(slug)
      cand = %{candidate(doc, "released") | base_document_rev: "not-the-rev"}

      assert [] = added(slug, fn -> assert {:error, _} = materialize(cand) end)
      assert Repo.get!(Document, doc.id).rev == doc.rev
    end

    # Called on its own, outside any transaction: the content update runs
    # before the revision check, so a conflict must roll it back (#28410).
    test "a standalone call that hits a conflicting candidate row changes nothing" do
      slug = slug("writers-release-conflict")
      base = released_paper!(slug)
      cand = candidate(base, "released")

      assert [_first] = added(slug, fn -> assert {:ok, _} = materialize(cand) end)
      :ok = restore(base)
      before = Repo.get!(Document, base.id)
      conflicting = %{candidate(base, "other") | id: cand.id}

      refute Repo.in_transaction?()

      assert [] =
               added(slug, fn ->
                 assert {:error, :paper_candidate_conflict} =
                          CycleFleet.materialize_release_paper(conflicting)
               end)

      after_call = Repo.get!(Document, base.id)

      for field <- [:rev, :current_revision_id, :released_revision_id, :title, :status, :content] do
        assert Map.get(after_call, field) == Map.get(before, field), "#{field} changed"
      end
    end
  end

  describe "Derived.Engine.write (a derived-field recompute)" do
    @derived "writers_revision_derived"

    defp derived_scope! do
      ws = Barkpark.TenancyFixtures.create_workspace!()
      project = Barkpark.TenancyFixtures.create_project!(ws)
      scope = [workspace_id: ws.id, project_id: project.id]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "wr_derived",
            "title" => "Derived",
            "visibility" => "public",
            "fields" => [
              %{"name" => "slug", "type" => "string"},
              %{"name" => "parent", "type" => "reference", "refType" => "wr_derived"},
              %{
                "name" => "urlPath",
                "type" => "string",
                "derived" => %{"kind" => "path", "from" => "slug", "via" => "parent"}
              }
            ]
          },
          @derived,
          scope
        )

      {scope, %{"workspace_id" => ws.id, "project_id" => project.id, "dataset" => @derived}}
    end

    @covers {Barkpark.Content.Derived.Engine, :write}
    test "a recompute that changes the row leaves one update row with its rev; a no-op leaves none" do
      {scope, scope_map} = derived_scope!()
      id = slug("writers-derived")

      {:ok, _} =
        Content.create_document(
          "wr_derived",
          %{"_id" => id, "title" => id, "slug" => "a"},
          @derived,
          scope
        )

      {:ok, doc} = Content.publish_document(id, "wr_derived", @derived, scope)

      # Clear the derived value so the recompute has something to write.
      {1, _} =
        Repo.update_all(from(d in Document, where: d.id == ^doc.id),
          set: [content: Map.delete(Repo.get!(Document, doc.id).content, "urlPath")]
        )

      assert [row] =
               added(id, "wr_derived", fn ->
                 assert {:ok, :changed} =
                          Barkpark.Content.Derived.Engine.recompute(scope_map, id, "wr_derived")
               end)

      stored = Repo.get!(Document, doc.id)
      assert stored.content["urlPath"] == "/a"
      assert row.action == "update"
      assert row.rev == stored.rev

      assert [] =
               added(id, "wr_derived", fn ->
                 assert {:ok, :unchanged} =
                          Barkpark.Content.Derived.Engine.recompute(scope_map, id, "wr_derived")
               end)

      assert Repo.get!(Document, doc.id).rev == stored.rev
    end
  end

  test "every recording writer in Papers.Writers has a test here, and only those" do
    recording = MapSet.new(Writers.recording(), &{&1.module, &1.function})
    covered = MapSet.new(@covers)

    assert MapSet.difference(recording, covered) == MapSet.new(),
           "recording writers with no test in WritersRevisionTest"

    assert MapSet.difference(covered, recording) == MapSet.new(),
           "tests here name writers that are not recording"
  end
end

defmodule Barkpark.Content.Papers.WritersRevisionRollbackTest do
  @moduledoc """
  A Paper write never commits without its revision (#28410): when the
  revision insert fails, the document write rolls back with it.

  The fault is a test-only trigger on `revisions` that refuses a row for a
  `writers-fail-*` doc id as a foreign-key violation on
  `revisions_dataset_id_fkey`. `Revision.changeset` declares that constraint,
  so `Broadcast.save_revision` answers `{:error, changeset}`, the shape a
  concurrently deleted scope gives in production, with the transaction still
  healthy. The trigger lives in the test's sandbox transaction.

  `async: false`: `CREATE TRIGGER` locks `revisions`, on every write path.
  """
  # sync: `CREATE TRIGGER` locks `revisions`, on every write path
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.{Document, Revision}
  alias Barkpark.Content.Papers.Writers
  alias Barkpark.LabelFixtures
  alias Barkpark.Repo

  import Ecto.Query

  @dataset "production"

  defp refuse_revisions! do
    Repo.query!("""
    CREATE OR REPLACE FUNCTION bp_test_refuse_writers_fail_revision() RETURNS trigger AS $fn$
    BEGIN
      IF NEW.doc_id LIKE 'writers-fail-%' THEN
        RAISE EXCEPTION 'revision refused by WritersRevisionRollbackTest'
          USING ERRCODE = 'foreign_key_violation', CONSTRAINT = 'revisions_dataset_id_fkey';
      END IF;
      RETURN NEW;
    END;
    $fn$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER bp_test_refuse_writers_fail_revision_trg
    BEFORE INSERT ON revisions
    FOR EACH ROW EXECUTE FUNCTION bp_test_refuse_writers_fail_revision()
    """)

    :ok
  end

  defp slug, do: "writers-fail-#{System.unique_integer([:positive])}"

  defp paragraph(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}

  defp upsert_paper(slug, text) do
    Content.upsert_paper(
      LabelFixtures.paper_attrs(%{slug: slug, style: "article", blocks: [paragraph("p1", text)]})
    )
  end

  defp revision_count(slug),
    do: Repo.aggregate(from(r in Revision, where: r.doc_id == ^slug), :count)

  defp text_of(%Document{content: content}),
    do: content["blocks"] |> hd() |> get_in(["content", Access.at(0), "value"])

  test "a Paper upsert that creates the row rolls back when its revision fails" do
    slug = slug()
    refuse_revisions!()

    assert {:error, _} = upsert_paper(slug, "one")
    assert Content.get_paper(slug) == nil
    assert revision_count(slug) == 0
  end

  test "a Paper upsert that updates the row rolls back when its revision fails" do
    slug = slug()
    assert {:ok, _} = upsert_paper(slug, "one")
    before = revision_count(slug)
    refuse_revisions!()

    assert {:error, _} = upsert_paper(slug, "two")
    assert text_of(Content.get_paper(slug)) == "one"
    assert revision_count(slug) == before
  end

  test "a core Paper write (tap_broadcast) raises and rolls back when its revision fails" do
    slug = slug()
    refuse_revisions!()

    assert_raise Ecto.InvalidChangesetError, fn ->
      Content.create_document(
        "paper",
        %{"_id" => slug, "title" => "Writers #{slug}", "content" => %{"blocks" => []}},
        @dataset
      )
    end

    assert {:error, :not_found} = Content.get_document("drafts." <> slug, "paper", @dataset)
    assert revision_count(slug) == 0
  end

  test "a migration write (Writers.update_with_revision) rolls back when its revision fails" do
    slug = slug()
    assert {:ok, doc} = upsert_paper(slug, "one")
    refuse_revisions!()

    changeset =
      doc
      |> Document.changeset(%{
        "content" => Map.put(doc.content, "description", "changed"),
        "rev" => "rev-changed"
      })

    assert {:error, %Ecto.Changeset{}} =
             Writers.update_with_revision(changeset, "doctrine-backfill")

    assert Repo.get!(Document, doc.id).rev == doc.rev
  end

  test "CONTROL: a non-Paper write keeps the logged gap and commits without a row" do
    Content.upsert_schema(
      %{"name" => "target", "title" => "Target", "visibility" => "public", "fields" => []},
      "writers_revision_test"
    )

    id = slug()
    refuse_revisions!()

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:ok, _} =
               Content.create_document(
                 "target",
                 %{"_id" => id, "title" => id},
                 "writers_revision_test"
               )
    end)

    assert {:ok, _} = Content.get_document("drafts." <> id, "target", "writers_revision_test")
    assert revision_count(id) == 0
  end
end
