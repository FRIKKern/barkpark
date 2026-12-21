defmodule Barkpark.Content.DocumentFieldRevsTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Content.{Document, Envelope, Export}

  test "PostgreSQL supplies an empty map and stores server-written revisions" do
    assert %Document{}.field_revs == %{}
    now = DateTime.utc_now()

    # Omit field_revs from the INSERT so the schema default cannot mask a missing DB default.
    row = %{doc_id: "field-revs", type: "post", rev: "rev-1", inserted_at: now, updated_at: now}
    {1, [doc]} = Repo.insert_all(Document, [row], returning: [:id, :field_revs])
    assert doc.field_revs == %{}

    revisions = %{"title" => "rev-1", "body" => "rev-2"}
    Repo.update!(change(doc, field_revs: revisions))
    assert Repo.reload!(doc).field_revs == revisions
  end

  test "client attributes cannot set or overwrite field revisions" do
    attrs = %{"doc_id" => "field-revs", "type" => "post", "field_revs" => %{"title" => "fake"}}

    for revisions <- [%{}, %{"title" => "server"}] do
      changeset = Document.changeset(%Document{field_revs: revisions}, attrs)
      assert changeset.valid?
      refute Map.has_key?(changeset.changes, :field_revs)
      assert get_field(changeset, :field_revs) == revisions
    end
  end

  test "public reads and published exports omit server revisions" do
    doc =
      Repo.insert!(%Document{
        doc_id: "field-revs",
        type: "field_rev_post",
        dataset: "test",
        status: "published",
        rev: "public-rev",
        field_revs: %{"title" => "private-rev"}
      })

    {:ok, [exported]} =
      Repo.transaction(fn ->
        Export.export_stream(doc.dataset, type: doc.type, perspective: :published)
        |> Enum.to_list()
      end)

    for envelope <- [Envelope.render(doc), exported] do
      assert envelope["_rev"] == "public-rev"
      refute Map.has_key?(envelope, "field_revs")
      refute Map.has_key?(envelope, :field_revs)
      refute Jason.encode!(envelope) =~ "private-rev"
    end
  end
end
