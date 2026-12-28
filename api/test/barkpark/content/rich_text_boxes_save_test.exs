defmodule Barkpark.Content.RichTextBoxesSaveTest do
  @moduledoc """
  Studio saves of a rich text with two custom blocks of one `_key`, one after the
  other from a page that is not drawn again: both are stored as they were. With
  `:canonical_shape_writes` off, as Barkpark is delivered, and on: at the top of a
  document, in an object and in a list row. `portable_text_boxes_test.exs` tests
  the reading by itself.

  Synchronous: it flips an application-wide flag for its own duration.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.{Forms, PortableText}

  @ds "rich-text-boxes"

  @text %{"name" => "text", "type" => "richText"}
  @object %{"type" => "composite", "fields" => [@text]}
  @fields [
    %{"name" => "title", "type" => "string"},
    @text,
    Map.put(@object, "name", "object"),
    %{"name" => "rows", "type" => "arrayOf", "of" => @object}
  ]
  @schema %{fields: @fields}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "boxes", "title" => "D", "visibility" => "public", "fields" => @fields},
        @ds
      )

    :ok
  end

  defp block(key, children) do
    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => [],
      "children" => children
    }
  end

  defp span(key, text),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => []}

  defp page,
    do: [
      block("k1", [span("a", "one")]),
      %{"_type" => "pic", "_key" => "m", "caption" => "First", "crop" => %{"x" => 0.5}},
      block("k2", [span("a", "two")]),
      %{"_type" => "pic", "_key" => "m", "caption" => "Second", "crop" => nil}
    ]

  defp put(:top, text), do: %{"text" => text}
  defp put(:object, text), do: %{"object" => %{"text" => text}}
  defp put(:row, text), do: %{"rows" => [%{"_key" => "r", "text" => text}]}

  defp post(:row, html), do: %{"rows" => %{"0" => %{"_key" => "r", "text" => html}}}
  defp post(place, html), do: put(place, html)

  defp save!(doc, params) do
    {:ok, saved, _} =
      Forms.upsert_draft(doc, "boxes", @schema, Map.put(params, "title", "T"), @ds)

    saved
  end

  defp doc!(content) do
    {:ok, doc} =
      Content.upsert_document(
        "boxes",
        %{
          "doc_id" => "drafts.boxes-#{System.unique_integer([:positive])}",
          "title" => "T",
          "content" => content
        },
        @ds
      )

    doc
  end

  for shapes <- [false, true], place <- [:top, :object, :row] do
    @shapes shapes
    @place place

    test "canonical shapes #{shapes}, #{place}: five saves of a word, then a box taken out" do
      Application.put_env(:barkpark, :canonical_shape_writes, @shapes)
      html = PortableText.to_html(page())
      doc = doc!(put(@place, page()))

      saved =
        Enum.reduce(["onex", "onexy", "onexyz", "one more", "one"], doc, fn word, doc ->
          saved = save!(doc, post(@place, String.replace(html, "one", word)))
          want = [block("k1", [span("a", word)]) | tl(page())]
          assert saved.content == put(@place, want), word
          saved
        end)

      # With a word: a box taken out alone is not stored with the setting on, which is
      # another matter (#37412).
      [box, _] = Regex.run(~r|(<div [^>]*><strong>pic</strong> Second</div>)|, html)
      left = String.replace(html, box, "")

      Enum.reduce(["one less", "one lesser"], saved, fn word, doc ->
        saved = save!(doc, post(@place, String.replace(left, "one", word)))
        want = [block("k1", [span("a", word)]) | page() |> tl() |> Enum.take(2)]
        assert saved.content == put(@place, want), word
        saved
      end)
    end
  end
end
