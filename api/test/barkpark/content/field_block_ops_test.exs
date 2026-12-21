defmodule Barkpark.Content.FieldBlockOpsTest do
  @moduledoc """
  Gyldendal parity stage E1 — the field-scoped block op path
  (`Content.apply_field_block_ops/6`). A `richText` field with
  `"editor": "blocks"` is edited as a portable-doc block array stored in the
  projected body shape `%{"blocks", "html"}`; the document-level
  `content["blocks"]` partition is never touched.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.DraftId
  alias Barkpark.Tenancy

  @dataset "production"

  @vocab %{
    "styles" => ["normal", "h2", "h3", "blockquote"],
    "lists" => ["bullet", "number"],
    "marks" => ["strong", "em"],
    "annotations" => [%{"name" => "link"}],
    "of" => ["image"]
  }

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "e1-ws-#{suffix}", name: "E1 #{suffix}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "publication",
          "title" => "Utgivelse",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Tittel", "type" => "string"},
            %{
              "name" => "description",
              "title" => "Beskrivelse",
              "type" => "richText",
              "editor" => "blocks",
              "blocks" => @vocab
            },
            %{"name" => "notes", "title" => "Notes", "type" => "richText"}
          ]
        },
        @dataset,
        scope
      )

    {:ok, scope: scope}
  end

  defp create!(scope, content) do
    {:ok, doc} =
      Content.create_document(
        "publication",
        Map.merge(
          %{"doc_id" => "pub-#{System.unique_integer([:positive])}", "title" => "T"},
          content
        ),
        @dataset,
        scope
      )

    doc
  end

  defp para(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}

  test "append-block writes content[field] as the projected body shape and re-renders html", %{
    scope: scope
  } do
    doc = create!(scope, %{})

    assert {:ok, %{field: "description", blocks: [%{"id" => "p1"}], written_doc_id: written}} =
             Content.apply_field_block_ops(
               doc.doc_id,
               "publication",
               "description",
               [%{"op" => "append-block", "block" => para("p1", "Hello")}],
               @dataset,
               scope
             )

    {:ok, saved} = Content.get_document(written, "publication", @dataset, scope)

    assert %{"blocks" => [%{"id" => "p1", "type" => "paragraph"}], "html" => html} =
             saved.content["description"]

    assert html =~ "Hello"
    refute Map.has_key?(saved.content, "blocks"), "the document-level partition must not appear"
  end

  test "a document with BOTH a document-level blocks partition and a block field keeps both", %{
    scope: scope
  } do
    top = [
      %{"id" => "t1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => "top"}]}
    ]

    doc = create!(scope, %{"blocks" => top})

    {:ok, %{written_doc_id: written}} =
      Content.apply_field_block_ops(
        doc.doc_id,
        "publication",
        "description",
        [%{"op" => "append-block", "block" => para("p1", "field")}],
        @dataset,
        scope
      )

    {:ok, saved} = Content.get_document(written, "publication", @dataset, scope)
    assert saved.content["blocks"] == top
    assert [%{"id" => "p1"}] = saved.content["description"]["blocks"]
  end

  test "a legacy plain-string value is upgraded to one paragraph on the first op", %{scope: scope} do
    doc = create!(scope, %{"description" => "Old prose"})

    {:ok, %{blocks: blocks}} =
      Content.apply_field_block_ops(
        doc.doc_id,
        "publication",
        "description",
        [%{"op" => "append-block", "block" => para("p2", "New")}],
        @dataset,
        scope
      )

    assert [%{"type" => "paragraph", "content" => [%{"value" => "Old prose"}]}, %{"id" => "p2"}] =
             blocks
  end

  # task-839f9bebf5628c03 — the mirror image of the richText validation gap
  # fixed in #22575. A raw `set` patch (or any write bypassing this field's
  # own op path) can leave a block-editor field holding a BARE list rather
  # than the `%{"blocks", "html"}` wrapper this module always writes.
  # `field_blocks/1`'s catch-all used to read that bare list as EMPTY, so the
  # first block op afterward silently DISCARDED the existing content instead
  # of extending it.
  test "a bare-list value (set directly, bypassing the block editor) is preserved on the first op",
       %{scope: scope} do
    doc = create!(scope, %{"description" => [para("p0", "Existing")]})

    {:ok, %{blocks: blocks}} =
      Content.apply_field_block_ops(
        doc.doc_id,
        "publication",
        "description",
        [%{"op" => "append-block", "block" => para("p2", "New")}],
        @dataset,
        scope
      )

    assert [%{"id" => "p0"}, %{"id" => "p2"}] = blocks
  end

  test "an out-of-vocabulary block is refused BY NAME and nothing is written", %{scope: scope} do
    doc = create!(scope, %{})

    assert {:error, {:out_of_vocabulary, "heading level 1" <> _}} =
             Content.apply_field_block_ops(
               doc.doc_id,
               "publication",
               "description",
               [
                 %{
                   "op" => "append-block",
                   "block" => %{"id" => "h", "type" => "heading", "level" => 1, "text" => "x"}
                 }
               ],
               @dataset,
               scope
             )

    case Content.get_document(DraftId.draft_id(doc.doc_id), "publication", @dataset, scope) do
      {:ok, d} -> refute Map.has_key?(d.content || %{}, "description")
      _ -> :ok
    end
  end

  test "a richText field WITHOUT editor: blocks is refused — the Classic form owns it", %{
    scope: scope
  } do
    doc = create!(scope, %{})

    assert {:error, {:not_a_blocks_field, "notes"}} =
             Content.apply_field_block_ops(
               doc.doc_id,
               "publication",
               "notes",
               [%{"op" => "append-block", "block" => para("p1", "x")}],
               @dataset,
               scope
             )
  end

  test "Content.doc_to_form keeps the block field as its map and flattens the plain richText to html",
       %{
         scope: scope
       } do
    doc =
      create!(scope, %{
        "description" => %{"blocks" => [para("p1", "b")], "html" => "<p>b</p>"},
        "notes" => %{"blocks" => [], "html" => "<p>n</p>"}
      })

    {:ok, schema} = Content.resolve_schema("publication", @dataset, scope)
    form = Content.doc_to_form(doc, schema)
    assert %{"blocks" => [%{"id" => "p1"}], "html" => _} = form["description"]
    assert form["notes"] == "<p>n</p>"
  end

  # task-c46967eb3dc49e77 — site (4), block_ops.ex `apply_field_block_ops/6`.
  # The projected field body is read on a SCREEN, so the caller names
  # `:article`; before this row it handed style-less opts and
  # `Render.render_block/2`'s `Map.get(opts, :style, :email)` default stamped
  # mail typography into a persisted field. Siblings: #15973, #16037.
  test "the projected field html names the ARTICLE surface, not the :email default", %{
    scope: scope
  } do
    doc = create!(scope, %{})
    blocks = [para("p1", "field body copy that must not carry mail type")]

    {:ok, %{written_doc_id: written}} =
      Content.apply_field_block_ops(
        doc.doc_id,
        "publication",
        "description",
        [
          %{
            "op" => "append-block",
            "block" => para("p1", "field body copy that must not carry mail type")
          }
        ],
        @dataset,
        scope
      )

    {:ok, saved} = Content.get_document(written, "publication", @dataset, scope)
    stored = saved.content["description"]["html"]

    article_html = Barkpark.PortableDoc.Render.render_blocks(blocks, %{style: :article})
    email_html = Barkpark.PortableDoc.Render.render_blocks(blocks, %{style: :email})

    # Not one byte of the `:email` paragraph stamp is persisted.
    refute stored =~ "font-family:"
    refute stored =~ "font-size:"
    refute stored =~ "line-height:"

    assert stored == article_html

    # ANTI-VACUITY: the two surfaces really do differ for this very block, so
    # the equality above is a CHOICE of surface, not two renders coincidentally
    # agreeing (pre-stamp they were the same bytes, which is why this hid).
    refute stored == email_html
    assert email_html =~ "font-size:17px"
  end

  # #28388: a batch naming the published id while a draft exists reads, fences and
  # writes the draft row — not the published row's content and rev.
  test "a batch naming the published id while a draft exists reads and fences the draft row",
       %{scope: scope} do
    seed = create!(scope, %{"content" => %{"description" => %{"blocks" => [para("p0", "Pub")]}}})
    {:ok, pub} = Content.publish_document(seed.doc_id, "publication", @dataset, scope)
    assert pub.doc_id == DraftId.published_id(pub.doc_id)

    {:ok, draft} =
      Content.upsert_document(
        "publication",
        %{
          "doc_id" => DraftId.draft_id(pub.doc_id),
          "title" => "T",
          "content" => %{"description" => %{"blocks" => [para("d0", "Draft")]}}
        },
        @dataset,
        scope
      )

    refute draft.rev == pub.rev

    assert {:ok, %{blocks: [%{"id" => "d0"}, %{"id" => "p1"}], written_doc_id: written}} =
             Content.apply_field_block_ops(
               pub.doc_id,
               "publication",
               "description",
               [%{"op" => "append-block", "block" => para("p1", "Hello")}],
               @dataset,
               Keyword.put(scope, :if_rev, draft.rev)
             )

    assert written == draft.doc_id

    # The published rev is stale against the row the batch writes: the answer names
    # the draft's rev, the one the next batch must send.
    {:ok, now} = Content.get_document(written, "publication", @dataset, scope)

    assert {:error, {:rev_mismatch, %{expected: stale, actual: actual}}} =
             Content.apply_field_block_ops(
               pub.doc_id,
               "publication",
               "description",
               [%{"op" => "append-block", "block" => para("p2", "Again")}],
               @dataset,
               Keyword.put(scope, :if_rev, pub.rev)
             )

    assert {stale, actual} == {pub.rev, now.rev}
  end
end
