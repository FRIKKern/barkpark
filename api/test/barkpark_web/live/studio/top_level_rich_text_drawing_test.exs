defmodule BarkparkWeb.Studio.TopLevelRichTextDrawing.Halt do
  @moduledoc false
  # A before_save hook that refuses a document with "FAIL" in it.
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    if inspect(doc, limit: :infinity, printable_limit: :infinity) =~ "FAIL",
      do: {:halt, "forced by the test"},
      else: :ok
  end

  def halt(_), do: :ok
end

defmodule BarkparkWeb.Studio.TopLevelRichTextDrawingTest do
  @moduledoc """
  task-80969198796a51dd without a browser: every post is the HTML the page
  drew, spelled as Chrome does, with one change in it, and the whole stored
  value is compared. `top_level_rich_text_browser_test.exs` does it in Chrome.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.PageSeen

  @moduletag :studio_live

  # `text` is a plain rich text, `body` a legacy one that holds blocks.
  @names ["text", "body"]

  setup %{conn: conn} do
    c = setup_doc(conn)

    text = fn name ->
      %{"name" => name, "title" => name, "type" => "richText", "group" => "main"}
    end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "groups" => [
            %{"name" => "main", "title" => "Main"},
            %{"name" => "other", "title" => "Other"}
          ],
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "group" => "main"},
            %{"name" => "note", "title" => "Note", "type" => "string", "group" => "other"},
            text.("text"),
            text.("body"),
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "of" => %{"type" => "string"},
              "group" => "main"
            }
          ]
        },
        "production"
      )

    {:ok, c}
  end

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  defp pic(key, caption \\ "Pic"),
    do: %{"_type" => "pic", "_key" => key, "caption" => caption, "crop" => %{"x" => 0.5}}

  defp value do
    [
      block("k0", "intro"),
      pic("p1"),
      block("k1", "two  spaces"),
      %{
        block("k2", "")
        | "children" => [
            span("a", "say "),
            %{"_type" => "chip", "_key" => "o1", "label" => "Chip", "ref" => %{"id" => 7}},
            span("b", " noted", ["m1"]),
            span("c", " linked", ["m2"]),
            span("d", " marked ", ["big"])
          ],
          "markDefs" => [
            %{"_type" => "note", "_key" => "m1", "text" => "n"},
            %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/", "why" => "w"}
          ]
      }
    ]
  end

  defp store_content(c, content) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )
  end

  defp tab(c, surface \\ :desk) do
    path =
      if surface == :desk,
        do: "#{c.root}/_desk/#{c.type};#{c.id}",
        else: "#{c.root}/#{c.type}/#{c.id}"

    {:ok, view, _} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The form's other tab and back: the editor is drawn again.
  defp drawn_again(view, name) do
    view |> element("#bp-group-tab-other") |> render_click()
    refute has_element?(view, "bp-rich-text-editor")
    view |> element("#bp-group-tab-main") |> render_click()
    drawn(view, name)
  end

  defp drawn(view, name) do
    [html] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(bp-rich-text-editor[data-bridge-target="bp-rt-hidden-#{name}"]))
      |> LazyHTML.attribute("value")

    html
  end

  # bp-rich-text-editor.js writes two spaces, and a space at the edge of a
  # line or beside an object, with a no-break space; an empty paragraph as
  # Chrome leaves it, and a quote in words as itself. In an attribute a quote
  # stays `&quot;`: without that an object's attribute is cut short.
  defp chrome(html) do
    html
    |> String.replace("  ", "&nbsp; ")
    |> String.replace(" <span data-pt-object", "&nbsp;<span data-pt-object")
    |> String.replace(" </", "&nbsp;</")
    |> then(
      &Regex.replace(~r/>[^<]+/, &1, fn words -> String.replace(words, "&quot;", ~s(")) end)
    )
    |> String.replace("<p></p>", "<p><br></p>")
  end

  # The page's post of `html`, one change made in it.
  defp edit(view, name, html, from, to, how \\ "autosave") do
    assert html =~ from, html
    seen = view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()
    typed = html |> chrome() |> String.replace(from, to)
    params = %{"doc" => %{"title" => "T0", name => typed}, "_bp_seen" => seen}
    form = element(view, "#editor-form")

    if how == "autosave",
      do: render_change(form, Map.put(params, "_target", ["doc", name])),
      else: render_submit(form, params)
  end

  defp edited(value, from, to) do
    Enum.map(value, fn
      %{"children" => spans} = block ->
        spans = Enum.map(spans, &Map.replace_lazy(&1, "text", fn t -> swap(t, from, to) end))
        %{block | "children" => spans}

      other ->
        other
    end)
  end

  defp swap(text, from, to), do: String.replace(text, from, to)
  defp html(blocks), do: PortableText.to_html(blocks)

  for surface <- [:desk, :studio], how <- ["autosave", "save"], name <- @names do
    @surface surface
    @how how
    @name name

    test "#{surface} #{how}: edits in `#{name}`, the editor drawn again between them", c do
      store_content(c, %{@name => value()})
      view = tab(c, @surface)
      edit(view, @name, drawn(view, @name), "intro", "introXX", @how)
      once = edited(value(), "intro", "introXX")
      assert stored(c)[@name] == once

      assert drawn_again(view, @name) == html(once)
      edit(view, @name, drawn(view, @name), "say", "sayYY", @how)
      twice = edited(once, "say", "sayYY")
      assert stored(c)[@name] == twice

      assert drawn_again(view, @name) == html(twice)
      edit(view, @name, drawn(view, @name), "two", "twoZZ", @how)
      assert stored(c)[@name] == edited(twice, "two", "twoZZ")
    end
  end

  for name <- @names, start <- [:blocks, :nothing] do
    @name name
    @start start

    test "`#{name}`: another editor adds blocks to #{start}, then this one types", c do
      before = if @start == :blocks, do: value(), else: nil
      store_content(c, if(before, do: %{@name => before}, else: %{"note" => "n"}))
      view = tab(c)
      theirs = [pic("pB", "Theirs") | value()]
      store_content(c, %{@name => theirs})
      _ = :sys.get_state(view.pid)

      assert drawn(view, @name) == html(theirs)
      edit(view, @name, drawn(view, @name), "say", "sayXX")
      mine = edited(theirs, "say", "sayXX")
      assert stored(c)[@name] == mine
      assert drawn_again(view, @name) == html(mine)
    end
  end

  for name <- @names, how <- ["autosave", "save"] do
    @name name
    @how how

    test "`#{name}`: a refused #{how}, the editor drawn again, the fault corrected", c do
      prior = Barkpark.PluginEnv.capture()
      Barkpark.PluginEnv.put!([BarkparkWeb.Studio.TopLevelRichTextDrawing.Halt])
      on_exit(fn -> Barkpark.PluginEnv.restore(prior) end)

      store_content(c, %{@name => value()})
      view = tab(c)
      # The paragraph that ends with a space.
      edit(view, @name, drawn(view, @name), "say", "sayFAIL", @how)
      assert stored(c)[@name] == value()

      again = drawn_again(view, @name)
      assert again == html(edited(value(), "say", "sayFAIL"))
      edit(view, @name, again, "sayFAIL", "sayOK", @how)
      assert stored(c)[@name] == edited(value(), "say", "sayOK")
    end
  end

  # A press in a list writes the whole form, every rich text in it.
  @presses [
    {"add_row", %{}, ["a", "b", ""]},
    {"remove_row", %{"index" => "0"}, ["b"]},
    {"move_down", %{"index" => "0"}, ["b", "a"]},
    {"duplicate_row", %{"index" => "0"}, ["a", "a", "b"]}
  ]

  defp press(view, action, params) do
    params = Map.merge(params, %{"action" => action, "field" => "links", "path" => "doc[links]"})
    EditorPost.press(view, "array_op", params)
  end

  for surface <- [:desk, :studio], {action, params, links} <- @presses do
    @surface surface
    @action action
    @params params
    @links links

    test "#{surface}: #{action} in a list leaves the rich texts as they are", c do
      for name <- @names do
        store_content(c, %{name => value(), "links" => ["a", "b"]})
        view = tab(c, @surface)
        edit(view, name, drawn(view, name), "say", "sayXX")
        mine = edited(value(), "say", "sayXX")
        assert stored(c)[name] == mine

        press(view, @action, @params)
        assert stored(c)["links"] == @links, name
        assert stored(c)[name] == mine, name

        # And after another editor added a block.
        theirs = [pic("pB", "Theirs") | mine]
        store_content(c, %{name => theirs, "links" => ["a", "b"]})
        _ = :sys.get_state(view.pid)
        press(view, @action, @params)
        assert stored(c)["links"] == @links, name
        assert stored(c)[name] == theirs, name
        assert drawn_again(view, name) == html(theirs), name
      end
    end
  end

  # Values an import can hold.
  for {what, blocks} <- [
        {"no _key on a paragraph or its words",
         [
           %{"_type" => "block", "style" => "normal", "children" => []},
           %{
             "_type" => "block",
             "children" => [%{"_type" => "span", "text" => "unkeyed", "marks" => []}]
           }
         ]},
        {"several blocks of one type, drawn with the same words",
         [
           %{"_type" => "pic", "_key" => "s1", "caption" => "Same", "n" => 1},
           %{"_type" => "pic", "_key" => "s2", "caption" => "Same", "n" => 2},
           %{"_type" => "pic", "_key" => "s3", "caption" => "Same", "n" => 3}
         ]},
        {"link types of the site's own",
         [
           %{
             "_type" => "block",
             "_key" => "l1",
             "style" => "normal",
             "markDefs" => [
               %{"_type" => "lenke", "_key" => "a", "url" => "https://a.example", "ny" => true},
               %{"_type" => "docLink", "_key" => "b", "reference" => %{"_ref" => "d1"}},
               %{"_type" => "linkAnnotation", "_key" => "c", "linkType" => "odd", "x" => [1]}
             ],
             "children" => [
               %{"_type" => "span", "_key" => "1", "text" => "one ", "marks" => ["a"]},
               %{"_type" => "span", "_key" => "2", "text" => "two ", "marks" => ["b", "em"]},
               %{"_type" => "span", "_key" => "3", "text" => "three", "marks" => ["c"]}
             ]
           }
         ]}
      ] do
    @blocks blocks

    test "stored as it was: #{what}", c do
      start = [block("k0", "intro") | @blocks]

      for name <- @names do
        store_content(c, %{name => start})
        view = tab(c)
        edit(view, name, drawn(view, name), "intro", "introXX")
        once = [block("k0", "introXX") | @blocks]
        assert stored(c)[name] == once
        edit(view, name, drawn_again(view, name), "introXX", "introYY")
        assert stored(c)[name] == [block("k0", "introYY") | @blocks]
      end
    end
  end

  # One key on two blocks is no valid value; the save gives the later one a
  # key of its own, as before. Neither block's content is lost.
  test "two custom blocks of one _key keep their own content", c do
    start = [block("k0", "intro"), pic("p1", "First"), pic("p1", "Second")]

    for name <- @names do
      store_content(c, %{name => start})
      view = tab(c)
      edit(view, name, drawn(view, name), "intro", "introXX")
      assert [_, first, second] = stored(c)[name]
      assert first == pic("p1", "First")
      assert Map.delete(second, "_key") == Map.delete(pic("p1", "Second"), "_key")
    end
  end
end
