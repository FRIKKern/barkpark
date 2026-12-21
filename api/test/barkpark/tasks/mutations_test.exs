defmodule Barkpark.Tasks.MutationsTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.Envelope
  alias Barkpark.Tasks.{Internal, Mutations}

  setup do
    {:ok, task} =
      Content.create_document(
        "task",
        %{
          "doc_id" => "task-field-revs",
          "title" => "Track changes",
          "content" => %{
            "labels" => ["one"],
            "kind" => "task",
            "lifecycle_status" => "open",
            "disposition" => "open",
            "disposition_reason" => "Check field revisions on task writes",
            "acceptance_criteria" => [%{"criterion" => "Track labels", "met" => false}]
          }
        },
        "production"
      )

    %{task: task}
  end

  test "relabel and ref updates return the saved field revisions", %{task: task} do
    assert {:ok, labeled} = Mutations.relabel_by_id(task.id, ["two"], [])
    assert labeled.rev != task.rev
    assert labeled.field_revs == Map.put(task.field_revs, "labels", labeled.rev)

    assert {:ok, linked} = Mutations.update_paper_refs_by_id(task.id, ["paper"], [])
    assert linked.field_revs == Map.put(labeled.field_revs, "papers", linked.rev)
    stored = Repo.reload!(task)
    assert stored.field_revs == linked.field_revs
    result = stored |> Envelope.render() |> Envelope.with_field_revs(stored, :v0_2)
    assert result["_fieldRevs"]["labels"] == labeled.rev
    assert result["_fieldRevs"]["papers"] == result["_rev"]
    assert result["_fieldRevs"]["title"] == task.rev
  end

  test "a fenced write handles partial stamps, removals and a lost fence", %{task: task} do
    base = Repo.update!(change(task, field_revs: %{"kind" => "older", "labels" => task.rev}))

    content =
      base.content |> Map.delete("labels") |> Map.put("notes", ["edit"]) |> Map.put("extra", nil)

    rev = Internal.generate_rev()
    assert {:ok, saved} = Internal.fenced_content_write(base, base.rev, content, rev)
    assert saved.field_revs["kind"] == "older"
    assert saved.field_revs["title"] == base.rev
    assert saved.field_revs["notes"] == rev
    assert Map.fetch!(saved.field_revs, "extra") == rev
    refute Map.has_key?(saved.field_revs, "labels")

    assert :stale =
             Internal.fenced_content_write(base, base.rev, base.content, Internal.generate_rev())

    assert Repo.reload!(base).field_revs == saved.field_revs
  end
end
