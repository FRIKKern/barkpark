defmodule Barkpark.Content.DeskWriteLocksTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias Barkpark.Repo

  @dataset "production"

  setup do
    ws = Barkpark.TenancyFixtures.create_workspace!()
    proj = Barkpark.TenancyFixtures.create_project!(ws)
    {:ok, scope: [workspace_id: ws.id, project_id: proj.id]}
  end

  test "a save can edit a nested sibling, but cannot change or remove a protected value", c do
    schema!("lock_test", [object([locked("fixed"), field("note", "string")])], c.scope)

    doc =
      write!("lock_test", "drafts.lock-test", %{"details" => %{"fixed" => "original"}}, c.scope)

    opts = [desk_field_locks: true] ++ c.scope
    content = %{"details" => %{"fixed" => "original", "note" => "updated"}}

    assert {:ok, saved} =
             Content.upsert_document(doc.type, attrs(doc.doc_id, content), @dataset, opts)

    for changed <- [%{"details" => %{"fixed" => "changed"}}, %{}] do
      assert {:error, {:read_only_fields, ["details.fixed"]}} =
               Content.upsert_document(doc.type, attrs(doc.doc_id, changed), @dataset, opts)
    end

    assert Repo.reload!(doc).content == saved.content
  end

  test "a keyed array item can move while its locked value stays with it", c do
    array = %{
      "name" => "entries",
      "type" => "arrayOf",
      "of" => [%{"type" => "object", "fields" => [locked("fixed")]}]
    }

    schema!("lock_test", [array], c.scope)
    a = %{"_key" => "a", "fixed" => "one"}
    b = %{"_key" => "b", "fixed" => "two"}
    doc = write!("lock_test", "drafts.lock-test", %{"entries" => [a, b]}, c.scope)
    opts = [desk_field_locks: true] ++ c.scope

    assert {:ok, _} =
             Content.upsert_document(
               doc.type,
               attrs(doc.doc_id, %{"entries" => [b, a]}),
               @dataset,
               opts
             )

    assert {:error, {:read_only_fields, ["entries.fixed"]}} =
             Content.upsert_document(
               doc.type,
               attrs(doc.doc_id, %{"entries" => [%{b | "fixed" => "changed"}, a]}),
               @dataset,
               opts
             )
  end

  test "write locks prefer an exact array member name to an earlier type alias", c do
    array = %{
      "name" => "entries",
      "type" => "arrayOf",
      "of" => [
        %{"name" => "public", "type" => "object"},
        %{"name" => "object", "type" => "object", "fields" => [locked("fixed")]}
      ]
    }

    schema!("lock_test", [array], c.scope)
    entry = %{"_key" => "a", "_type" => "object", "fixed" => "original"}
    doc = write!("lock_test", "drafts.lock-test", %{"entries" => [entry]}, c.scope)
    changed = %{"entries" => [%{entry | "fixed" => "changed"}]}

    assert {:error, {:read_only_fields, ["entries.fixed"]}} =
             Content.upsert_document(
               doc.type,
               attrs(doc.doc_id, changed),
               @dataset,
               [desk_field_locks: true] ++ c.scope
             )

    assert Repo.reload!(doc).content["entries"] == [entry]
  end

  test "restoring a revision checks a nested value against the stored draft", c do
    schema!("lock_test", [object([locked("fixed")])], c.scope)
    doc = write!("lock_test", "drafts.lock-test", %{"details" => %{"fixed" => "old"}}, c.scope)
    assert {:ok, rev} = Broadcast.save_revision(doc, doc.type, @dataset, "update")
    doc = write!(doc.type, doc.doc_id, %{"details" => %{"fixed" => "new"}}, c.scope)

    assert {:error, {:read_only_fields, ["details.fixed"]}} =
             Content.restore_revision(
               rev.id,
               doc.type,
               @dataset,
               [desk_field_locks: true] ++ c.scope
             )

    assert Repo.reload!(doc).content == doc.content
  end

  test "disconnect cannot remove a protected nested reference", c do
    reference = %{
      "name" => "parent",
      "type" => "reference",
      "refType" => "lock_test",
      "readOnly" => true
    }

    schema!("lock_test", [object([reference])], c.scope)
    write!("lock_test", "lock-target", %{}, c.scope)
    {:ok, target} = Content.publish_document("lock-target", "lock_test", @dataset, c.scope)

    source =
      write!("lock_test", "lock-source", %{"details" => %{"parent" => target.doc_id}}, c.scope)

    assert {:error, {:read_only_fields, ["details.parent"]}} =
             Content.disconnect_references(
               target.doc_id,
               @dataset,
               [desk_field_locks: true] ++ c.scope
             )

    assert Repo.reload!(source).content == source.content
  end

  test "disconnect propagates a rewrite refusal when a condition changes after the preflight",
       c do
    condition = %{"field" => "state", "operator" => "eq", "value" => "locked"}

    reference = %{
      "name" => "parent",
      "type" => "reference",
      "refType" => "lock_test",
      "readOnly" => condition
    }

    schema!("lock_test", [reference, field("state", "string")], c.scope)
    write!("lock_test", "lock-target", %{}, c.scope)
    {:ok, target} = Content.publish_document("lock-target", "lock_test", @dataset, c.scope)
    content = %{"state" => "open", "parent" => target.doc_id}
    source = write!("lock_test", "lock-source", content, c.scope)

    # The source guard runs after the preflight. Have the stored condition
    # change there to exercise the second check on the locked source row.
    guard = fn _, _ ->
      source
      |> Ecto.Changeset.change(content: %{content | "state" => "locked"})
      |> Repo.update!()

      true
    end

    assert {:error, {:read_only_fields, ["parent"]}} =
             Content.disconnect_references(
               target.doc_id,
               @dataset,
               [desk_field_locks: true, source_guard: guard] ++ c.scope
             )

    assert Repo.reload!(source).content["parent"] == target.doc_id
  end

  test "saving rich text preserves locked fields when keyed blocks move", c do
    schema!(
      "lock_test",
      [rich_text("portableText", [locked("fixed"), field("note", "string")])],
      c.scope
    )

    a = %{"_type" => "callout", "_key" => "a", "fixed" => "Original A"}
    b = %{"_type" => "callout", "_key" => "b", "fixed" => "Original B"}
    doc = write!("lock_test", "drafts.lock-test", %{"body" => [a, b]}, c.scope)
    opts = [desk_field_locks: true] ++ c.scope
    content = %{"body" => [Map.put(b, "note", "Updated"), a]}

    assert {:ok, saved} =
             Content.upsert_document(doc.type, attrs(doc.doc_id, content), @dataset, opts)

    for blocks <- [[b, %{a | "fixed" => "Changed"}], [b]] do
      assert {:error, {:read_only_fields, ["body.fixed"]}} =
               Content.upsert_document(
                 doc.type,
                 attrs(doc.doc_id, %{"body" => blocks}),
                 @dataset,
                 opts
               )
    end

    assert Repo.reload!(doc).content == saved.content
  end

  test "Desk writes preserve readOnly fields declared on rich text inline objects", c do
    marker = %{"name" => "marker", "fields" => [locked("signature"), field("label", "string")]}
    body = rich_text("portableDoc", []) |> put_in(["blocks", "inline"], [marker])
    schema!("lock_test", [body], c.scope)

    content = fn signature, label ->
      inline = %{"type" => "marker", "signature" => signature, "label" => label}

      %{
        "body" => %{
          "blocks" => [%{"type" => "paragraph", "id" => "paragraph-1", "content" => [inline]}]
        }
      }
    end

    doc = write!("lock_test", "drafts.lock-test", content.("original", "first"), c.scope)
    opts = [source: :studio, desk_field_locks: true] ++ c.scope
    edited = content.("original", "renamed")

    assert {:ok, %{content: ^edited}} =
             Content.upsert_document(doc.type, attrs(doc.doc_id, edited), @dataset, opts)

    changed = attrs(doc.doc_id, content.("overwritten", "renamed"))

    assert {:error, {:read_only_fields, ["body.signature"]}} =
             Content.upsert_document(doc.type, changed, @dataset, opts)

    assert Repo.reload!(doc).content == edited
  end

  test "restoring rich text checks locked PortableDoc block fields", c do
    schema!("lock_test", [rich_text("portableDoc", [locked("fixed")])], c.scope)

    content = fn fixed ->
      %{"body" => %{"blocks" => [%{"type" => "callout", "id" => "a", "fixed" => fixed}]}}
    end

    doc = write!("lock_test", "drafts.lock-test", content.("Old"), c.scope)
    assert {:ok, rev} = Broadcast.save_revision(doc, doc.type, @dataset, "update")
    doc = write!(doc.type, doc.doc_id, content.("Current"), c.scope)

    assert {:error, {:read_only_fields, ["body.fixed"]}} =
             Content.restore_revision(
               rev.id,
               doc.type,
               @dataset,
               [desk_field_locks: true] ++ c.scope
             )

    assert Repo.reload!(doc).content == doc.content
  end

  test "disconnect preserves locked references in declared rich text blocks", c do
    reference = %{
      "name" => "parent",
      "type" => "reference",
      "refType" => "lock_test",
      "readOnly" => true
    }

    schema!("lock_test", [rich_text("portableText", [reference])], c.scope)
    write!("lock_test", "lock-target", %{}, c.scope)
    {:ok, target} = Content.publish_document("lock-target", "lock_test", @dataset, c.scope)
    block = %{"_type" => "callout", "_key" => "a", "parent" => target.doc_id}
    source = write!("lock_test", "lock-source", %{"body" => [block]}, c.scope)

    assert {:error, {:read_only_fields, ["body.parent"]}} =
             Content.disconnect_references(
               target.doc_id,
               @dataset,
               [desk_field_locks: true] ++ c.scope
             )

    assert Repo.reload!(source).content == source.content
  end

  test "a locked paper title also protects the value derived from a heading", c do
    slug = "paper-title-lock-#{System.unique_integer([:positive])}"
    first = %{"id" => "first", "type" => "heading", "level" => 1, "text" => "Original"}
    second = %{first | "id" => "second", "text" => "Section"}
    blocks = [first, second, paragraph("body", "Original body")]
    attrs = Map.merge(Map.new(c.scope), %{slug: slug, blocks: blocks})
    {:ok, paper} = Content.upsert_paper(Barkpark.LabelFixtures.paper_attrs(attrs))
    assert paper.title == "Original"

    schema!("paper", [locked("title")], c.scope)
    opts = [desk_field_locks: true] ++ c.scope
    op = %{"op" => "patch-block", "id" => "first", "patch" => %{"text" => "Changed"}}

    assert {:error, {:read_only_fields, ["title"]}} =
             Content.apply_paper_block_op(slug, op, @dataset, opts)

    move = %{"op" => "move-block", "id" => "second", "after" => nil}

    assert {:error, {:read_only_fields, ["title"]}} =
             Content.apply_paper_block_ops(slug, [move], @dataset, opts)

    assert Repo.reload!(paper).rev == paper.rev
    assert {:ok, _} = Content.apply_paper_block_op(slug, %{op | "id" => "second"}, @dataset, opts)
    saved = Repo.reload!(paper)
    assert saved.title == "Original"
    assert Enum.at(saved.content["blocks"], 1)["text"] == "Changed"
  end

  test "paper block ops check the protected body projection for single and batch writes", c do
    slug = "paper-lock-#{System.unique_integer([:positive])}"

    attrs =
      c.scope
      |> Map.new()
      |> Map.merge(%{
        slug: slug,
        title: "Paper field lock",
        blocks: [paragraph("before", "Original body")]
      })
      |> Barkpark.LabelFixtures.paper_attrs()

    {:ok, paper} = Content.upsert_paper(attrs)

    schema!("paper", [%{"name" => "body", "type" => "richText", "readOnly" => true}], c.scope)
    op = %{"op" => "append-block", "block" => paragraph("after", "An addition")}
    opts = [desk_field_locks: true] ++ c.scope

    assert {:error, {:read_only_fields, ["body"]}} =
             Content.apply_paper_block_op(slug, op, @dataset, opts)

    assert {:error, {:read_only_fields, ["body"]}} =
             Content.apply_paper_block_ops(slug, [op], @dataset, opts)

    assert Repo.reload!(paper).rev == paper.rev
  end

  defp schema!(type, fields, scope) do
    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => type, "title" => type, "visibility" => "public", "fields" => fields},
               @dataset,
               scope
             )
  end

  defp write!(type, id, content, scope) do
    assert {:ok, doc} = Content.upsert_document(type, attrs(id, content), @dataset, scope)
    doc
  end

  defp attrs(id, content), do: %{"doc_id" => id, "title" => id, "content" => content}
  defp field(name, type), do: %{"name" => name, "type" => type}
  defp locked(name), do: Map.put(field(name, "string"), "readOnly", true)
  defp object(fields), do: %{"name" => "details", "type" => "object", "fields" => fields}

  defp rich_text(format, fields) do
    %{
      "name" => "body",
      "type" => "richText",
      "format" => format,
      "blocks" => %{"of" => [%{"name" => "callout", "fields" => fields}]}
    }
  end

  defp paragraph(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
end
