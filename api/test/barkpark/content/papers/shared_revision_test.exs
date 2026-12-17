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

  defp rename(paper, title) do
    patch = %{
      "id" => paper.doc_id,
      "type" => "paper",
      "ifRevisionID" => paper.rev,
      "set" => %{"title" => title}
    }

    Content.apply_mutations([%{"patch" => patch}], "production")
  end

  defp draft(paper) do
    assert {:ok, _} = rename(paper, "New title")
    Content.get_paper(Content.draft_id(paper.doc_id))
  end

  defp patch(id, text), do: %{"op" => "patch-block", "id" => id, "patch" => %{"text" => text}}

  defp edit(paper, rev) do
    Content.apply_paper_block_op(paper.doc_id, patch("body", "Changed body"), "production",
      if_rev: rev
    )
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

  test "body ops preserve a row-only title" do
    paper = draft(seed())
    assert paper.title == "New title"
    assert {:ok, _} = edit(paper, paper.content["rev"])
    assert Content.get_paper(paper.doc_id).title == "New title"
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
