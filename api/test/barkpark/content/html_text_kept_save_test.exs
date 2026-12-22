defmodule Barkpark.Content.HtmlTextKeptSaveTest do
  @moduledoc """
  task-17e71e1567aa0ab3: a save over a rich text stored as an HTML string, on
  the whole stored document, wherever the text sits. One blocks cannot hold all
  of stays byte for byte; one they can hold becomes blocks once. The posts are
  the form's own, a list as a map of its places.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.{Forms, HtmlString, PortableText}
  alias Barkpark.Content.ShapeMigrations.HtmlRichText
  alias BarkparkWeb.Studio.EditorSchema

  @ds "html-text-kept"

  @table "<table>\n<tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>"
  @image ~s(<p>Before</p><img src="/cat.png" alt="A cat"><p>After</p>)
  @plain "<p>Bl&aring;b&aelig;r &ndash; <b>5 kr</b></p>\n<ul><li><p>One</p></li></ul>"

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

  defp content(:object, note, story),
    do: %{"object" => %{"note" => note, "story" => story, "mine" => 1}}

  defp content(:rows, note, story) do
    %{
      "rows" => [
        %{"_key" => "a", "note" => note, "story" => story},
        %{"_key" => "b", "note" => "x", "story" => story}
      ]
    }
  end

  defp content(:keyless, note, story),
    do: %{"keyless" => [%{"note" => note, "story" => story}, %{"note" => "x", "story" => story}]}

  defp content(:deep, note, story) do
    row = %{"_key" => "c", "note" => note, "story" => story}
    %{"deep" => [%{"_key" => "a", "note" => "x", "in" => [row]}]}
  end

  setup do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "kept", "title" => "K", "visibility" => "public", "fields" => @fields},
        @ds
      )

    :ok
  end

  defp doc!(content) do
    id = "kept-#{System.unique_integer([:positive])}"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "T", "content" => content}
    {:ok, doc} = Content.upsert_document("kept", attrs, @ds)
    doc
  end

  defp save!(doc, content, opts \\ [], schema \\ @schema) do
    {:ok, saved, _} =
      Forms.upsert_draft(doc, "kept", schema, Map.put(post(content), "title", "T"), @ds, opts)

    saved
  end

  defp post(list) when is_list(list),
    do: list |> Enum.with_index() |> Map.new(fn {v, i} -> {to_string(i), post(v)} end)

  defp post(%{"mine" => _} = map), do: map |> Map.delete("mine") |> post()
  defp post(%{} = map), do: Map.new(map, fn {k, v} -> {k, post(v)} end)
  defp post(value), do: value

  defp blocks(html) do
    {:ok, blocks} = HtmlString.blocks(html)
    blocks
  end

  for place <- @places do
    @place place

    for {name, html} <- [{"a table", @table}, {"an image", @image}] do
      @html html

      test "#{place}: #{name} stays when a field beside it is saved, and again" do
        doc = doc!(content(@place, "a", @html))
        once = save!(doc, content(@place, "b", @html))
        assert once.content == content(@place, "b", @html)
        assert save!(once, content(@place, "c", @html)).content == content(@place, "c", @html)
      end
    end

    test "#{place}: a text area's plain line ends are no edit" do
      stored = String.replace(@table, "\n", "\r\n")
      doc = doc!(content(@place, "a", stored))
      assert save!(doc, content(@place, "b", @table)).content == content(@place, "b", stored)
      # And as Studio posts it, where its own schema calls it a long text.
      studio = EditorSchema.html_texts(@schema, doc.content)

      assert save!(doc, content(@place, "b", @table), [], studio).content ==
               content(@place, "b", stored)
    end

    test "#{place}: an edit of its HTML is stored as posted" do
      doc = doc!(content(@place, "a", @image))
      edited = String.replace(@image, "/cat.png", "/dog.png")
      assert save!(doc, content(@place, "a", edited)).content == content(@place, "a", edited)
    end

    test "#{place}: the table taken out: as posted, and blocks at the next save beside it" do
      doc = doc!(content(@place, "a", "<p>One</p>" <> @table))
      once = save!(doc, content(@place, "a", "<p>One</p>"))
      assert once.content == content(@place, "a", "<p>One</p>")

      assert save!(once, content(@place, "b", "<p>One</p>")).content ==
               content(@place, "b", blocks("<p>One</p>"))
    end

    test "#{place}: a text blocks can hold becomes blocks once, whole, and the next save changes nothing" do
      doc = doc!(content(@place, "a", @plain))
      once = save!(doc, content(@place, "b", @plain))
      assert once.content == content(@place, "b", blocks(@plain))

      drawn = content(@place, "c", PortableText.to_html(blocks(@plain)))
      assert save!(once, drawn).content == content(@place, "c", blocks(@plain))
    end

    # Both read the document first; B's save is in the store when A's lands.
    test "#{place}: another editor's change of the text stands under a save beside it" do
      for stored <- [@table, @plain], theirs <- [stored <> "<hr>", blocks("<p>B's words</p>")] do
        doc = doc!(content(@place, "a", stored))

        attrs = %{
          "doc_id" => doc.doc_id,
          "title" => "T",
          "content" => content(@place, "a", theirs)
        }

        {:ok, _} = Content.upsert_document("kept", attrs, @ds)
        assert save!(doc, content(@place, "b", stored)).content == content(@place, "b", theirs)
      end
    end

    test "#{place}: published as it stands" do
      doc = doc!(content(@place, "a", @table))
      saved = save!(doc, content(@place, "b", @table))
      id = String.replace_prefix(saved.doc_id, "drafts.", "")
      {:ok, published} = Content.publish_document(id, "kept", @ds)
      assert published.content == content(@place, "b", @table)
    end
  end

  test "a row copied, added and moved into another list keeps its table" do
    row = %{"_key" => "a", "note" => "n", "story" => @table}
    doc = doc!(%{"rows" => [row]})
    now = %{"rows" => [row, %{row | "_key" => "z"}, %{"_key" => "y", "note" => "new"}]}
    assert save!(doc, now).content == now

    # Its table changed before the first save took the copy.
    copy = %{row | "_key" => "z", "story" => String.replace(@table, "Tea", "Green tea")}

    assert save!(doc!(%{"rows" => [row]}), %{"rows" => [row, copy]}).content["rows"] == [
             row,
             copy
           ]

    bare = Map.delete(row, "_key")
    doc = doc!(%{"keyless" => [bare]})
    now = %{"keyless" => [%{"note" => "new"}, bare]}
    assert save!(doc, now).content == now

    row = %{"_key" => "c", "note" => "n", "story" => @table}
    part = &%{"_key" => &1, "note" => "x", "in" => &2}

    doc =
      doc!(%{"deep" => [part.("a", [row]), part.("b", [%{row | "_key" => "d", "story" => "x"}])]})

    now = %{"deep" => [part.("a", []), part.("b", [row])]}
    assert save!(doc, now).content["deep"] |> List.last() |> Map.get("in") == [row]
  end

  test "a copied row's text is found by the rule for the same text: line ends and all" do
    for stored <- ["\n" <> String.replace(@table, "\n", "\r\n"), "<p>one\r\ntwo</p>"] do
      row = %{"_key" => "a", "note" => "n", "story" => stored}
      # A text area drops a first line end and posts plain ones.
      posted = %{row | "story" => stored |> String.replace("\r\n", "\n") |> String.trim("\n")}
      doc = doc!(%{"rows" => [row]})
      [a, z] = save!(doc, %{"rows" => [posted, %{posted | "_key" => "z"}]}).content["rows"]
      assert z == %{a | "_key" => "z"}
      if HtmlString.lossy?(stored), do: assert(a["story"] == stored)
      refute inspect(a) =~ ~S("one\ntwo")
    end
  end

  # Two saves of a row's text that the page drew as blocks over a stored string.
  test "a row's text is never read as empty: the words stay" do
    doc = doc!(content(:rows, "a", "<p>Hello there</p>"))
    seen = %{["rows", 0, "story"] => blocks("<p>Hello there</p>")}
    saved = save!(doc, content(:rows, "b", "<p>Hello there</p>"), rich_text_seen: seen)
    assert saved.content == content(:rows, "b", blocks("<p>Hello there</p>"))
  end

  test "HTML typed into a text that was blocks' own does not make it a string" do
    for place <- @places do
      doc = doc!(content(place, "a", "<p>Hello</p>"))
      now = save!(doc, content(place, "a", "<p>Hello</p><script>x()</script>")).content
      refute inspect(now) =~ "<script"
      assert inspect(now) =~ "Hello"
    end
  end

  test "an empty rich text stays empty under a save beside it" do
    for place <- [:top, :object, :rows] do
      doc = doc!(content(place, "a", []))
      assert save!(doc, content(place, "b", "")).content == content(place, "b", [])
    end
  end

  # The top level and an object, where Studio's own copy of the schema calls
  # such a text a long text: what two people type in it is joined, or kept
  # apart, by the rule every long text has.
  describe "two people in one table" do
    setup do
      {:ok, places: [{:top, "story"}, {:object, ["object", "story"]}]}
    end

    defp beside(place, key, was, theirs, mine) do
      doc = doc!(content(place, "a", was))
      attrs = %{"doc_id" => doc.doc_id, "title" => "T", "content" => content(place, "a", theirs)}
      {:ok, _} = Content.upsert_document("kept", attrs, @ds)
      schema = EditorSchema.html_texts(@schema, doc.content)
      post = place |> content("a", mine) |> post() |> Map.put("title", "T")
      told = [field_bases: %{key => was}, text_seen: %{key => was}]
      {:ok, saved, _} = Forms.upsert_draft(doc, "kept", schema, post, @ds, told)
      saved.content
    end

    test "in two cells: both changes", c do
      for {place, key} <- c.places do
        theirs = String.replace(@table, "Tea", "Green tea")
        mine = String.replace(@table, "Name", "Goods")
        both = String.replace(theirs, "Name", "Goods")
        assert beside(place, key, @table, theirs, mine) == content(place, "a", both)
      end
    end

    # Held for the one who typed (`TextUnderLock`), as any long text is.
    test "one took the table out while the other typed in it: the store as it was saved", c do
      for {place, key} <- c.places do
        mine = String.replace("<p>One</p>" <> @table, "Tea", "Green tea")
        saved = beside(place, key, "<p>One</p>" <> @table, "<p>One</p>", mine)
        assert saved == content(place, "a", "<p>One</p>")
      end
    end
  end

  test "an undo writes a table back over blocks" do
    doc = doc!(content(:top, "a", blocks("<p>x</p>")))
    saved = save!(doc, %{"story" => @table}, field_bases: %{"story" => :whole})
    assert saved.content == content(:top, "a", @table)
  end

  # The form buffer after a save, from the post as the browser sent it.
  defp buffer(was, posted, now) do
    raw = post(posted)

    raw
    |> Forms.coerce_params(@schema)
    |> Forms.with_seen_blocks(raw, was, @schema)
    |> Forms.with_html_strings(raw, was, now, @schema)
    |> Forms.follow_html_strings(was, now, @schema)
  end

  describe "the form after a save" do
    test "holds what is stored, a string as its HTML, also where another editor wrote" do
      for place <- @places, place != :object, html <- [@table, @plain] do
        was = content(place, "a", html)
        now = doc!(was) |> save!(content(place, "b", html)) |> Map.fetch!(:content)
        assert buffer(was, content(place, "b", html), now) == now

        theirs = content(place, "b", html <> "<hr>")
        assert buffer(was, content(place, "b", html), theirs) == theirs
      end
    end

    test "holds the HTML that was posted while the store has not taken it" do
      was = content(:rows, "a", @table)
      typed = content(:rows, "a", @table <> "<p>x</p>")
      assert buffer(was, typed, was) == typed
    end

    test "an object's text made into blocks beside the changed field is blocks there too" do
      was = Map.merge(content(:object, "a", @plain), content(:top, "a", @plain))
      now = Map.merge(content(:object, "b", blocks(@plain)), content(:top, "a", blocks(@plain)))
      form = Map.merge(content(:object, "b", @plain), content(:top, "a", "<p>not saved</p>"))

      assert Forms.follow_html_strings(form, was, now, @schema) ==
               Map.merge(now, content(:top, "a", "<p>not saved</p>"))
    end
  end

  describe "HtmlRichText" do
    test "reads a string as the save does, by what its field declares" do
      # No annotation: a link has no place in such a text.
      bare = Map.put(@story, "blocks", %{"annotations" => []})
      row = %{"type" => "composite", "fields" => [bare]}
      fields = [bare, %{"name" => "rows", "type" => "arrayOf", "of" => row}]
      schema = %{"name" => "bare", "title" => "B", "visibility" => "public", "fields" => fields}
      {:ok, _} = Content.upsert_schema(schema, @ds)
      link = ~s(<p><a href="/x">a</a></p>)
      content = %{"story" => link, "rows" => [%{"_key" => "a", "story" => link}]}
      attrs = %{"doc_id" => "drafts.bare-1", "title" => "T", "content" => content}
      {:ok, _} = Content.upsert_document("bare", attrs, @ds)

      kept = HtmlRichText.run(apply: true).kept |> Enum.filter(&(&1.type == "bare"))
      assert Enum.sort(Enum.map(kept, & &1.field)) == ["rows[].story", "story"]
      {:ok, now} = Content.get_document("drafts.bare-1", "bare", @ds)
      assert now.content == content
    end

    test "run(apply: true) converts what blocks can hold and leaves the rest, at any depth" do
      kept = for p <- @places, do: {p, doc!(content(p, "a", @table))}
      made = for p <- @places, do: {p, doc!(content(p, "a", @plain))}

      dry = HtmlRichText.run()
      result = HtmlRichText.run(apply: true)
      assert result.applied?
      assert dry.kept == result.kept

      for {place, doc} <- kept do
        {:ok, now} = Content.get_document(doc.doc_id, "kept", @ds)
        assert {now.content, now.rev} == {content(place, "a", @table), doc.rev}
        assert Enum.any?(result.kept, &(&1.doc_id == doc.doc_id and &1.from == @table))
        refute Enum.any?(result.rows, &(&1.doc_id == doc.doc_id))
      end

      for {place, doc} <- made do
        {:ok, now} = Content.get_document(doc.doc_id, "kept", @ds)
        assert now.content == content(place, "a", blocks(@plain))
      end

      # The census still counts a string that was left.
      assert %{type: "kept", field: "rows[].story", documents: 1} in HtmlRichText.census()
      assert HtmlRichText.dry_run() |> Enum.filter(&(&1.type == "kept")) == []
    end
  end
end
