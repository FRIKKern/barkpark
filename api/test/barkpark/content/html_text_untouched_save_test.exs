defmodule Barkpark.Content.HtmlTextUntouchedSaveTest do
  @moduledoc """
  task-17e71e1567aa0ab3: a rich text stored as an HTML string that no one edited
  stays byte for byte through a save, wherever it sits. The whole stored
  document is compared. The posts are the form's own, a list as a map of its
  places.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.{Forms, PortableText}

  @ds "html-text-untouched"

  @table "<table>\r\n<tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>"
  @plain "<p>Bl&aring;b&aelig;r &ndash; <b>5 kr</b></p>"

  @note %{"name" => "note", "type" => "string"}
  @story %{"name" => "story", "type" => "richText"}
  @inside %{"type" => "composite", "fields" => [@note, @story]}

  @fields [
    %{"name" => "title", "type" => "string"},
    @note,
    @story,
    Map.put(@inside, "name", "object"),
    %{"name" => "rows", "type" => "arrayOf", "of" => @inside},
    %{"name" => "keyless", "type" => "arrayOf", "of" => @inside},
    %{
      "name" => "deep",
      "type" => "arrayOf",
      "of" => %{
        "type" => "composite",
        "fields" => [@note, %{"name" => "in", "type" => "arrayOf", "of" => @inside}]
      }
    }
  ]
  @schema %{fields: @fields}

  @places [:top, :object, :rows, :keyless, :deep]

  # The document with `note` beside the text `story`, in one place.
  defp content(:top, note, story), do: %{"note" => note, "story" => story}
  defp content(:object, note, story), do: %{"object" => %{"note" => note, "story" => story}}

  defp content(:rows, note, story) do
    %{
      "rows" => [
        %{"_key" => "a", "note" => note, "story" => story},
        %{"_key" => "b", "note" => "x", "story" => @table}
      ]
    }
  end

  defp content(:keyless, note, story),
    do: %{"keyless" => [%{"note" => note, "story" => story}, %{"note" => "x", "story" => @table}]}

  defp content(:deep, note, story) do
    row = %{"_key" => "c", "note" => note, "story" => story}
    %{"deep" => [%{"_key" => "a", "note" => "x", "in" => [row]}]}
  end

  # The path of the text in the document, as the page names it.
  defp path(:top), do: ["story"]
  defp path(:object), do: ["object", "story"]
  defp path(:deep), do: ["deep", 0, "in", 0, "story"]
  defp path(list), do: [to_string(list), 0, "story"]

  setup do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "kept", "title" => "K", "visibility" => "public", "fields" => @fields},
        @ds
      )

    :ok
  end

  defp doc!(content), do: store!("drafts.kept-#{System.unique_integer([:positive])}", content)

  # Also another editor, a script or the API, straight into the store.
  defp store!(id, content) do
    attrs = %{"doc_id" => id, "title" => "T", "content" => content}
    {:ok, doc} = Content.upsert_document("kept", attrs, @ds)
    doc
  end

  defp save!(doc, content, opts \\ []) do
    {:ok, saved, _} =
      Forms.upsert_draft(doc, "kept", @schema, Map.put(post(content), "title", "T"), @ds, opts)

    saved
  end

  defp post(list) when is_list(list),
    do: list |> Enum.with_index() |> Map.new(fn {v, i} -> {to_string(i), post(v)} end)

  defp post(%{} = map), do: Map.new(map, fn {k, v} -> {k, post(v)} end)
  defp post(value), do: value

  for place <- @places do
    @place place

    for {name, html} <- [{"a table", @table}, {"plain words", @plain}] do
      @html html

      test "#{place}: #{name} stays through saves of the field beside it" do
        doc = doc!(content(@place, "a", @html))
        once = save!(doc, content(@place, "b", @html))
        assert once.content == content(@place, "b", @html)
        assert save!(once, content(@place, "c", @html)).content == content(@place, "c", @html)
      end
    end

    # A form posts plain line ends; a one-line box posts none.
    test "#{place}: the line ends a browser changes are no edit" do
      for ends <- ["\n", ""] do
        doc = doc!(content(@place, "a", @table))
        posted = String.replace(@table, "\r\n", ends)

        assert save!(doc, content(@place, "b", posted)).content ==
                 content(@place, "b", @table)
      end
    end

    # The form took blocks for the string at the save before, and drew them.
    test "#{place}: a text the page drew as blocks is not emptied" do
      doc = doc!(content(@place, "a", @plain))
      drawn = PortableText.from_html(@plain)
      posted = content(@place, "b", PortableText.to_html(drawn))
      saved = save!(doc, posted, rich_text_seen: %{path(@place) => drawn})

      assert inspect(saved.content) =~ "5 kr"
    end

    # Both read the document first; B's save is in the store when A's lands.
    test "#{place}: another editor's change of the text stands under a save beside it" do
      for theirs <- [@table <> "<hr>", PortableText.from_html("<p>B's words</p>")] do
        doc = doc!(content(@place, "a", @table))
        store!(doc.doc_id, content(@place, "a", theirs))
        assert save!(doc, content(@place, "b", @table)).content == content(@place, "b", theirs)
      end
    end

    test "#{place}: the text itself edited becomes blocks, as before" do
      doc = doc!(content(@place, "a", @plain))
      now = save!(doc, content(@place, "a", "<p>New words</p>")).content
      assert now == content(@place, "a", PortableText.from_html("<p>New words</p>"))
    end

    test "#{place}: published as it stands" do
      doc = doc!(content(@place, "a", @table))
      saved = save!(doc, content(@place, "b", @table))
      id = String.replace_prefix(saved.doc_id, "drafts.", "")
      {:ok, published} = Content.publish_document(id, "kept", @ds)
      assert published.content == content(@place, "b", @table)
    end

    # What the page draws and posts next.
    test "#{place}: the form holds the string after a save" do
      was = content(@place, "a", @table)
      raw = @place |> content("b", String.replace(@table, "\r\n", "\n")) |> post()

      form = raw |> Forms.coerce_params(@schema) |> Forms.with_seen_blocks(raw, was, @schema)
      assert form == content(@place, "b", @table)
    end

    test "#{place}: an undo of the field beside it writes the string back" do
      doc = doc!(content(@place, "b", @table))
      was = content(@place, "a", @table)
      whole = Map.new(Map.keys(was), &{&1, :whole})
      {:ok, saved, _} = Forms.upsert_draft(doc, "kept", @schema, was, @ds, field_bases: whole)
      assert saved.content == was
    end
  end

  test "rows moved, added and taken out by their keys keep their strings" do
    [a, b] = content(:rows, "a", @table)["rows"]
    new = %{"_key" => "n", "note" => "new"}

    for rows <- [[b, a], [new, a, b], [b], [%{b | "note" => "y"}, new, a]] do
      assert save!(doc!(%{"rows" => [a, b]}), %{"rows" => rows}).content == %{"rows" => rows}
    end
  end

  # Another editor wrote an HTML string while A typed in the row's text.
  test "a string written under an edit of the text is kept, never emptied" do
    was = PortableText.from_html("<p>Hello</p>")

    for place <- [:object, :rows, :deep], seen <- [was, :unknown, nil] do
      doc = doc!(content(place, "a", was))
      store!(doc.doc_id, content(place, "a", @table))
      posted = content(place, "a", "<p>Hello, A</p>")
      saved = save!(doc, posted, rich_text_seen: %{path(place) => seen})
      assert saved.content == content(place, "a", @table)
    end
  end

  test "an object in a dialog keeps the string of a text no one edited" do
    stored = %{"_key" => "k", "_type" => "card", "note" => "a", "story" => @table}
    posted = %{"note" => "b", "story" => String.replace(@table, "\r\n", "\n")}
    assert Forms.object_from_form(@inside, posted, stored) == %{stored | "note" => "b"}
  end
end
