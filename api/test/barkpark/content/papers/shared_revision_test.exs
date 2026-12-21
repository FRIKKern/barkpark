defmodule Barkpark.Content.Papers.SharedRevisionTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Content

  defp seed(extra \\ []) do
    slug = "shared-rev-#{System.unique_integer([:positive])}"
    body = %{"id" => "body", "type" => "paragraph", "text" => "Original body"}

    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{slug: slug, blocks: extra ++ [body]})
      )

    paper
  end

  defp rename(paper, title), do: set_fields(paper, %{"title" => title})

  defp set_fields(paper, fields) do
    patch = %{
      "id" => paper.doc_id,
      "type" => "paper",
      "ifRevisionID" => paper.rev,
      "set" => fields
    }

    Content.apply_mutations([%{"patch" => patch}], "production")
  end

  defp draft(paper) do
    assert {:ok, _} = rename(paper, "New title")
    Content.get_paper(Content.draft_id(paper.doc_id))
  end

  # Current renames record an authored content title. Recreate the old
  # column-only state without teaching the writer to make it again.
  defp legacy_draft(paper) do
    assert {:ok, _} = set_fields(paper, %{"description" => "Before the rename"})
    draft = Content.get_paper(Content.draft_id(paper.doc_id))

    legacy =
      Repo.update!(Ecto.Changeset.change(draft, title: "New title", paper_title_attestation: nil))

    refute Map.has_key?(legacy.content, "title")
    assert is_nil(legacy.paper_title_attestation)
    legacy
  end

  defp patch(id, text), do: %{"op" => "patch-block", "id" => id, "patch" => %{"text" => text}}

  defp edit(paper, rev) do
    Content.apply_paper_block_op(paper.doc_id, patch("body", "Changed body"), "production",
      if_rev: rev
    )
  end

  test "the upsert fence reuses a draft snapshot stored under its published id" do
    paper = seed()
    draft = draft(paper)
    draft = Repo.update!(Ecto.Changeset.change(draft, title: "Column rename"))
    {:ok, prior} = Content.Broadcast.save_revision(draft, "paper", draft.dataset, "update")
    assert prior.doc_id == paper.doc_id
    scope = [workspace_id: draft.workspace_id, project_id: draft.project_id]
    before = Content.list_revisions(paper.doc_id, "paper", draft.dataset, scope)
    assert prior in before

    assert :ok =
             Content.Papers.BlockOps.RevisionFence.prepare_upsert(
               draft,
               draft.content,
               paper.title,
               %{},
               []
             )

    assert Content.list_revisions(paper.doc_id, "paper", draft.dataset, scope) == before
  end

  test "mutate invalidates the previous ops revision on fork and on update" do
    paper = seed()
    first = draft(paper)
    assert {:error, :precondition_failed} = edit(first, paper.content["rev"])
    assert first.content["rev"] == paper.content["rev"] + 1
    assert {:ok, _} = rename(first, "Another title")
    assert {:error, :precondition_failed} = edit(first, first.content["rev"])
    assert Content.get_paper(first.doc_id).content["rev"] == first.content["rev"] + 1
  end

  test "a whole-document replacement cannot supply its own streaming revision" do
    paper = seed()

    attrs = %{
      "doc_id" => paper.doc_id,
      "title" => paper.title,
      "content" => Map.put(paper.content, "rev", 99)
    }

    assert {:ok, first} = Content.create_document("paper", attrs, "production")
    assert first.content["rev"] == paper.content["rev"] + 1
    assert {:ok, second} = Content.create_document("paper", attrs, "production")
    assert second.content["rev"] == first.content["rev"] + 1
  end

  test "ops invalidates the previous mutate revision" do
    paper = seed()
    assert {:ok, _} = edit(paper, paper.content["rev"])
    refute Content.get_paper(paper.doc_id).rev == paper.rev
    assert {:error, {:rev_mismatch, _}} = rename(paper, "Stale")
  end

  test "restoring a snapshot twice never reopens an old ops revision" do
    paper = seed()
    first = draft(paper)
    assert {:ok, %{rev: current}} = edit(first, first.content["rev"])

    assert {:ok, snapshot} =
             Content.get_revision_by_rev(paper.rev, "production",
               workspace_id: paper.workspace_id,
               project_id: paper.project_id
             )

    assert {:ok, restored} = Content.restore_revision(snapshot.id, "paper", "production")
    assert {:error, :precondition_failed} = edit(restored, paper.content["rev"])
    assert restored.content["rev"] == current + 1
    assert {:ok, again} = Content.restore_revision(snapshot.id, "paper", "production")
    assert again.content["rev"] == current + 2

    assert {:ok, _} = Content.discard_draft(paper.doc_id, "paper", "production")
    assert {:ok, recreated} = Content.restore_revision(snapshot.id, "paper", "production")
    assert recreated.content["rev"] > again.content["rev"]
    assert {:error, :precondition_failed} = edit(recreated, again.content["rev"])
  end

  test "restoring a discarded draft keeps empty blocks and leaves a row-only title in history" do
    paper = seed()
    first = legacy_draft(paper)
    attrs = %{"doc_id" => first.doc_id, "title" => first.title, "content" => %{"blocks" => []}}
    assert {:ok, empty} = Content.create_document("paper", attrs, "production")

    assert {:ok, snapshot} =
             Content.get_revision_by_rev(empty.rev, "production",
               workspace_id: empty.workspace_id,
               project_id: empty.project_id
             )

    assert snapshot.content["blocks"] == []
    refute Map.has_key?(snapshot.content, "title")
    assert {:ok, _} = Content.discard_draft(paper.doc_id, "paper", "production")
    assert {:ok, restored} = Content.restore_revision(snapshot.id, "paper", "production")
    assert snapshot.title == "New title"
    assert restored.title == paper.doc_id
    refute Jason.encode!(restored.content) =~ snapshot.title
    assert Barkpark.Repo.reload!(snapshot).title == snapshot.title
    assert restored.content["blocks"] == []
    assert restored.content["body_html"] == ""
    assert restored.content["rev"] > empty.content["rev"]
  end

  test "body ops preserve a row-only title" do
    paper = legacy_draft(seed())
    assert paper.title == "New title"
    assert {:ok, _} = edit(paper, paper.content["rev"])
    assert Content.get_paper(paper.doc_id).title == "New title"
  end

  test "removing the only heading on a draft uses the public slug through publish" do
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Intro"}
    paper = seed([heading])
    slug = paper.doc_id
    draft_id = Content.draft_id(slug)
    assert {:ok, _} = set_fields(paper, %{"description" => "Updated description for this draft."})
    assert Content.get_paper(draft_id).title == "Intro"

    remove = %{"op" => "remove-block", "id" => "h"}
    assert {:ok, _} = Content.apply_paper_block_op(draft_id, remove)
    assert Content.get_paper(draft_id).title == slug
    assert {:ok, published} = Content.publish_document(slug, "paper", "production")
    assert published.title == slug
    assert Content.get_paper(slug).title == slug
  end

  test "a draft with the slug as its title picks up its first heading" do
    paper = seed()
    assert paper.title == paper.doc_id
    assert {:ok, _} = set_fields(paper, %{"description" => "Updated description for this draft."})
    draft_id = Content.draft_id(paper.doc_id)
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Intro"}
    append = %{"op" => "append-block", "block" => heading}
    assert {:ok, _} = Content.apply_paper_block_ops(draft_id, [append])
    assert Content.get_paper(draft_id).title == "Intro"
    assert {:ok, _} = Content.apply_paper_block_op(draft_id, patch("h", ""))
    assert Content.get_paper(draft_id).title == paper.doc_id
  end

  test "a rename survives inserting, moving and removing the first heading" do
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Original"}
    paper = draft(seed([heading]))
    added = %{heading | "id" => "added", "text" => "Inserted"}

    ops = [
      %{"op" => "insert-after", "afterId" => "h", "block" => added},
      %{"op" => "move-block", "id" => "added", "after" => nil},
      %{"op" => "remove-block", "id" => "added"}
    ]

    for op <- ops do
      assert {:ok, _} = Content.apply_paper_block_op(paper.doc_id, op)
      assert Content.get_paper(paper.doc_id).title == "New title"
    end
  end

  test "a bound title wins over heading edits and still follows its own value" do
    bound = %{"id" => "t", "type" => "field-string", "fieldName" => "title", "value" => "Bound"}
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Original"}
    paper = seed([bound, heading])
    assert paper.title == "Bound"
    assert {:ok, _} = Content.apply_paper_block_op(paper.doc_id, patch("h", "Edited"))
    assert Content.get_paper(paper.doc_id).title == "Bound"

    op = %{"op" => "patch-block", "id" => "t", "patch" => %{"value" => "Updated"}}
    assert {:ok, _} = Content.apply_paper_block_ops(paper.doc_id, [op])
    saved = Content.get_paper(paper.doc_id)
    assert saved.title == "Updated"
    assert saved.content["title"] == "Updated"
  end

  test "batch ops only change the renamed title when editing its title block" do
    title = %{
      "id" => "tpl-title",
      "type" => "heading",
      "level" => 1,
      "locked" => true,
      "role" => "title",
      "text" => "Old title"
    }

    paper = draft(seed([title]))
    assert paper.title == "New title"
    assert {:ok, _} = Content.apply_paper_block_ops(paper.doc_id, [patch("body", "Edited")])
    assert Content.get_paper(paper.doc_id).title == "New title"

    assert {:ok, _} =
             Content.apply_paper_block_ops(paper.doc_id, [patch("tpl-title", "Edited title")])

    assert Content.get_paper(paper.doc_id).title == "Edited title"
  end
end
