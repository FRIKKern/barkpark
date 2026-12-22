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

  # What the page posts for a stored string no one edits: at the top a hidden
  # input holds it, elsewhere a one-line box.
  defp as_drawn(:top, html), do: String.replace(html, ["\r\n", "\r"], "\n")
  defp as_drawn(_place, html), do: String.replace(html, ["\r", "\n"], "")

  defp edits(:top) do
    [
      {"<p>Hello world</p>", "<p>Helloworld</p>"},
      {"<p>Hello\nworld</p>", "<p>Helloworld</p>"},
      {"<p>Hello\r\nworld</p>", "<p>Helloworld</p>"},
      {"<p>Hello\nworld</p>", "<p>Hello world</p>"},
      {"<pre>one\ntwo</pre>", "<pre>onetwo</pre>"},
      {"\n<p>Hello</p>", "<p>Hello</p>"},
      {"<p>Hello</p>", "\n<p>Hello</p>"}
    ]
  end

  defp edits(_place) do
    [
      {"<p>Hello world</p>", "<p>Helloworld</p>"},
      {"<p>Hello\nworld</p>", "<p>Hello world</p>"},
      {"<pre>one\ntwo</pre>", "<pre>one two</pre>"},
      {"\n<p>Hello</p>", " <p>Hello</p>"}
    ]
  end

  # The form buffer after a post over `was`.
  defp form(was, posted) do
    raw = post(posted)
    raw |> Forms.coerce_params(@schema) |> Forms.with_seen_blocks(raw, was, @schema)
  end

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

    test "#{place}: the line ends a browser changes are no edit" do
      for stored <- [@table, "\r\n<p>One\r\nword</p>", "\n<pre>a\rb</pre>\n"] do
        doc = doc!(content(@place, "a", stored))
        posted = content(@place, "b", as_drawn(@place, stored))
        assert save!(doc, posted).content == content(@place, "b", stored)
      end
    end

    # Each is an edit a person can make in the control the page has there.
    test "#{place}: one space or line break taken out or put in is an edit" do
      for {stored, posted} <- edits(@place) do
        doc = doc!(content(@place, "a", stored))
        now = save!(doc, content(@place, "a", posted)).content
        assert now == content(@place, "a", PortableText.from_html(posted)), inspect(posted)
        form = form(content(@place, "a", stored), content(@place, "a", posted))
        assert form == now
      end
    end

    # Blocks hold no image, so both strings draw the same blocks.
    test "#{place}: an edit blocks do not show is an edit" do
      doc = doc!(content(@place, "a", ~s(<p>Hello</p><img src="/x.png">)))
      now = save!(doc, content(@place, "a", "<p>Hello</p>")).content
      assert now == content(@place, "a", PortableText.from_html("<p>Hello</p>"))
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
      posted = content(@place, "b", as_drawn(@place, @table))
      assert form(content(@place, "a", @table), posted) == content(@place, "b", @table)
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

  # Another editor wrote an HTML string while A typed in the row's text. Its
  # blocks can be the ones A saw, without the table or the image.
  test "a string written under an edit of the text is kept, never emptied" do
    was = PortableText.from_html("<p>Hello</p>")
    same = ["<table><tr><td>Hello</td></tr></table>", ~s(<p>Hello</p><img src="/x.png">)]

    for place <- [:object, :rows, :deep],
        theirs <- [@table, ~s(<img src="/x.png">) | same],
        seen <- [was, :unknown, nil] do
      doc = doc!(content(place, "a", was))
      store!(doc.doc_id, content(place, "a", theirs))
      posted = content(place, "a", "<p>Hello, A</p>")
      saved = save!(doc, posted, rich_text_seen: %{path(place) => seen})
      assert saved.content == content(place, "a", theirs)
    end
  end

  # A text named `body` in an object or a row is blocks like any other
  # (#37435), and its blocks are compared as HTML: a string beside them too.
  test "a nested body: a string no one edited stays, and a block taken out is an edit" do
    body = %{@story | "name" => "body"} |> Map.put("blocks", %{"of" => ["card"]})
    inside = %{"type" => "composite", "fields" => [@note, @story, body]}
    list = %{"name" => "rows", "type" => "arrayOf", "of" => inside}
    schema = %{fields: [Map.put(inside, "name", "object"), list]}
    [hello] = PortableText.from_html("<p>Hello</p>")
    card = %{"_type" => "card", "_key" => "c", "text" => "Kept"}

    put = fn note, story, body ->
      row = %{"_key" => "a", "note" => note, "story" => story, "body" => body}
      %{"object" => Map.delete(row, "_key"), "rows" => [row]}
    end

    save = fn was, posted ->
      {:ok, now, _} = Forms.upsert_draft(doc!(was), "kept", schema, post(posted), @ds, [])
      now.content
    end

    drawn = as_drawn(:rows, @table)
    was = put.("a", @table, @table)
    assert save.(was, put.("b", drawn, drawn)) == put.("b", @table, @table)

    edited = PortableText.from_html("<p>New</p>")
    assert save.(was, put.("a", drawn, "<p>New</p>")) == put.("a", @table, edited)

    was = put.("a", @table, [hello, card])
    html = PortableText.to_html([hello, card])
    assert save.(was, put.("b", drawn, html)) == put.("b", @table, [hello, card])

    taken = PortableText.to_html([hello])
    assert save.(was, put.("a", drawn, taken)) == put.("a", @table, [hello])
  end

  test "a string no one edited is not parsed, by the save or the form" do
    for place <- @places do
      long = String.duplicate(@table, 2_000)
      was = content(place, "a", long)
      drawn = as_drawn(place, long)
      raw = place |> content("b", drawn) |> post()

      {parsed, _} = work(fn -> PortableText.from_html(drawn) end)
      {form, now} = work(fn -> Forms.coerce_params(raw, @schema, was) end)
      assert now == content(place, "b", long)
      {edits, keys} = work(fn -> Forms.edited_keys(%{content: was}, "kept", @schema, raw) end)
      assert length(keys) == 1
      assert form + edits < parsed / 5, inspect({place, form, edits, parsed})
    end
  end

  defp work(fun) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, now} = Process.info(self(), :reductions)
    {now - before, result}
  end

  test "an object in a dialog keeps the string of a text no one edited" do
    stored = %{"_key" => "k", "_type" => "card", "note" => "a", "story" => @table}
    posted = %{"note" => "b", "story" => as_drawn(:object, @table)}
    assert Forms.object_from_form(@inside, posted, stored) == %{stored | "note" => "b"}
  end
end
