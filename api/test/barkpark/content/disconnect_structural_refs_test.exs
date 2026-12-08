defmodule Barkpark.Content.DisconnectStructuralRefsTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.{Document, Query, Writer}

  @dataset "disconnect_structural_refs_test"
  @target "target-doc"
  @reference %{"name" => "linkedDoc", "type" => "reference", "refType" => "person"}

  setup do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "article",
          "title" => "Article",
          "visibility" => "public",
          "fields" => [
            %{
              "name" => "notes",
              "type" => "richText",
              "format" => "portableText",
              "blocks" => %{
                "of" => [
                  "image",
                  "file",
                  %{
                    "name" => "callout",
                    "fields" => [
                      @reference,
                      %{"name" => "photo", "type" => "image"},
                      %{"name" => "attachment", "type" => "file"},
                      %{"name" => "caption", "type" => "string"}
                    ]
                  }
                ]
              }
            },
            %{"name" => "body", "type" => "richText", "format" => "portableDoc"},
            %{
              "name" => "gallery",
              "type" => "arrayOf",
              "of" => [
                %{"type" => "image"},
                %{"type" => "file", "fields" => [@reference]},
                %{"type" => "object", "fields" => [@reference]}
              ]
            }
          ]
        },
        @dataset
      )

    :ok
  end

  test "disconnect strips rich text media and object refs while retaining surrounding content" do
    span = %{"_type" => "span", "_key" => "span", "text" => @target, "marks" => ["strong"]}
    inline_ref = %{"_type" => "mention", "_key" => "mention", "_ref" => @target}
    inline_media = media("image", "inline-media", "drafts." <> @target)
    sibling_inline = %{inline_ref | "_key" => "sibling", "_ref" => "other-doc"}

    block = %{
      "_type" => "block",
      "_key" => "text",
      "children" => [inline_ref, span, inline_media, sibling_inline],
      "markDefs" => []
    }

    image = media("image", "image", @target)
    file = media("file", "file", "drafts." <> @target)
    sibling_image = media("image", "sibling-image", "other-doc")
    custom_ref = %{"_type" => "documentCard", "_key" => "card", "_ref" => @target}

    callout = %{
      "_type" => "callout",
      "_key" => "callout",
      "linkedDoc" => @target,
      "photo" => image,
      "attachment" => file,
      "caption" => @target
    }

    doc = store(%{"notes" => [image, block, file, custom_ref, callout, sibling_image]})
    assert Enum.any?(Content.extract_edges(doc, dangling: :skip), &(&1.to_id == @target))
    assert_candidate(doc)

    assert :ok = Content.disconnect_references(@target, @dataset)

    assert Repo.reload!(doc).content["notes"] == [
             %{block | "children" => [span, sibling_inline]},
             Map.drop(callout, ["linkedDoc", "photo", "attachment"]),
             sibling_image
           ]
  end

  test "disconnect finds an unprojected custom block whose only ref is a declared bare id" do
    callout = %{"_type" => "callout", "_key" => "callout", "linkedDoc" => @target}
    doc = store(%{"notes" => [callout]})
    assert [%{to_id: @target}] = Content.extract_edges(doc, dangling: :skip)

    assert :ok = Content.disconnect_references(@target, @dataset)
    assert Repo.reload!(doc).content["notes"] == [Map.delete(callout, "linkedDoc")]
  end

  test "disconnect finds an attrs-wrapped wikilink block and keeps its alias" do
    wikilink = %{
      "id" => "link",
      "type" => "wikilink",
      "attrs" => %{"docId" => @target, "target" => "Target title", "alias" => "Label"}
    }

    doc = store(%{"body" => [wikilink]})
    assert_candidate(doc)
    assert :ok = Content.disconnect_references(@target, @dataset)

    assert Repo.reload!(doc).content["body"] == [
             %{"id" => "link", "type" => "paragraph", "content" => [text("Label")]}
           ]
  end

  test "disconnect finds an inline wikilink with doc_id and keeps its label and siblings" do
    label = Map.put(text("Label"), "marks", ["italic"])

    wikilink = %{
      "type" => "wikilink",
      "doc_id" => "drafts." <> @target,
      "target" => "Target title",
      "children" => [label]
    }

    sibling = %{wikilink | "doc_id" => "other-doc", "target" => "Other title"}
    paragraph = %{"type" => "paragraph", "content" => [text("Lead "), wikilink, sibling]}
    doc = store(%{"body" => [paragraph]})
    assert_candidate(doc)
    assert :ok = Content.disconnect_references(@target, @dataset)

    assert Repo.reload!(doc).content["body"] == [
             %{paragraph | "content" => [text("Lead "), label, sibling]}
           ]
  end

  test "disconnect keeps the child text of an attrs-wrapped inline wikilink" do
    label = %{"type" => "text", "text" => "TipTap label", "marks" => [%{"type" => "bold"}]}

    wikilink = %{
      "type" => "wikilink",
      "attrs" => %{"doc_id" => @target, "target" => "Target title"},
      "content" => [label]
    }

    paragraph = %{"type" => "paragraph", "content" => [wikilink]}
    doc = store(%{"body" => [paragraph]})
    assert_candidate(doc)
    assert :ok = Content.disconnect_references(@target, @dataset)
    assert Repo.reload!(doc).content["body"] == [%{paragraph | "content" => [label]}]
  end

  for key <- ~w(docId doc_id target) do
    test "disconnect discovers TipTap marks with attrs.#{key} and strips only the target mark" do
      key = unquote(key)
      wikilink = %{"type" => "wikilink", "attrs" => %{key => @target}}
      marks = [%{"type" => "bold"}, put_in(wikilink, ["attrs", key], "other-doc")]
      label = %{"type" => "text", "text" => "Linked text", "marks" => [wikilink | marks]}
      paragraph = %{"type" => "paragraph", "content" => [label]}
      doc = store(%{"body" => [paragraph]})
      assert_candidate(doc)
      assert :ok = Content.disconnect_references(@target, @dataset)

      assert Repo.reload!(doc).content["body"] == [
               %{paragraph | "content" => [%{label | "marks" => marks}]}
             ]
    end
  end

  test "disconnect uses the discriminator of unnamed file and object array members" do
    image = media("image", "image", "other-doc")
    link = %{"_ref" => @target}
    file = Map.put(media("file", "file", "other-doc"), "linkedDoc", link)
    object = %{"_type" => "object", "_key" => "object", "linkedDoc" => link}
    doc = store(%{"gallery" => [image, file, object]})
    assert_candidate(doc)

    assert :ok = Content.disconnect_references(@target, @dataset)

    assert Repo.reload!(doc).content["gallery"] == [
             image,
             Map.delete(file, "linkedDoc"),
             Map.delete(object, "linkedDoc")
           ]
  end

  defp media(type, key, target),
    do: %{"_type" => type, "_key" => key, "asset" => %{"_ref" => target}}

  defp text(value), do: %{"type" => "text", "value" => value}

  # Persist the stored shapes without running the edge projector.
  defp store(content) do
    Repo.insert!(%Document{
      doc_id: "drafts.source",
      type: "article",
      dataset: @dataset,
      title: "Source",
      rev: Writer.generate_rev(),
      content: content
    })
  end

  defp assert_candidate(doc) do
    assert {doc.doc_id, doc.type} in Query.structural_reference_candidates(@target, @dataset, [])
  end
end
