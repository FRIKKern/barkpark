defmodule BarkparkWeb.Studio.NestedRichTextDrawing.Halt do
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

defmodule BarkparkWeb.Studio.NestedRichTextDrawingTest do
  @moduledoc """
  task-80969198796a51dd, a rich text in an object, in a list row, and in a row
  of a list in an object: after one typed word is saved, the editor drawn
  again, a second word, a refused save and each button of a list leave its custom blocks,
  inline objects, annotations and links as they were stored.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RefusedSave

  @moduletag :studio_live

  # The input's name, and the path of its value.
  @places [
    {"doc[meta].rt", ["meta", "rt"]},
    {"doc[meta].rows[0].rt", ["meta", "rows", 0, "rt"]},
    {"doc[items][0].rt", ["items", 0, "rt"]}
  ]
  # A stored object in a list of words: the page posts it back as its JSON.
  @kept %{"_key" => "n1", "_type" => "old", "deep" => %{"n" => 1}}

  setup %{conn: conn} do
    c = setup_doc(conn)
    rt = %{"name" => "rt", "title" => "rt", "type" => "richText"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [rt]}
    notes = %{"name" => "notes", "type" => "arrayOf", "of" => %{"type" => "string"}}
    list = %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => row}

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "meta",
        "title" => "Meta",
        "type" => "composite",
        "fields" => [rt, list, notes]
      },
      %{list | "name" => "items"},
      %{"name" => "links", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ]

    other = %{"name" => "note", "title" => "Note", "type" => "string", "group" => "other"}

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
          "fields" => Enum.map(fields, &Map.put(&1, "group", "main")) ++ [other]
        },
        "production"
      )

    {:ok, c}
  end

  defp value(first \\ "intro") do
    span = fn key, text, marks ->
      %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}
    end

    [
      block("k0", first),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}},
      Map.merge(block("k2", ""), %{
        "children" => [
          span.("a", "say ", []),
          %{"_type" => "chip", "_key" => "o1", "label" => "Chip", "ref" => %{"id" => 7}},
          span.("b", " noted", ["m1"]),
          span.("c", " linked", ["m2"]),
          span.("d", " marked", ["big"])
        ],
        "markDefs" => [
          %{"_type" => "note", "_key" => "m1", "text" => "n"},
          %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/", "why" => "w"}
        ]
      })
    ]
  end

  defp content do
    row = &%{"_key" => &1, "rt" => value()}

    %{
      "meta" => %{
        "rt" => value(),
        "rows" => [row.("m1"), row.("m2")],
        "notes" => [@kept, "a"]
      },
      "items" => [row.("i1"), row.("i2")],
      "links" => ["a", "b"]
    }
  end

  defp keys(path), do: Enum.map(path, &if(is_integer(&1), do: Access.at(&1), else: &1))

  defp tab(c, surface, content \\ content()) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )

    path =
      if surface == :desk,
        do: "#{c.root}/_desk/#{c.type};#{c.id}",
        else: "#{c.root}/#{c.type}/#{c.id}"

    {:ok, view, _} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp drawn(view, name) do
    [html] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s([data-pt-subfield="#{name}"] bp-rich-text-editor))
      |> LazyHTML.attribute("value")

    html
  end

  # The form's other tab and back.
  defp drawn_again(view) do
    view |> element("#bp-group-tab-other") |> render_click()
    refute has_element?(view, "bp-rich-text-editor")
    view |> element("#bp-group-tab-main") |> render_click()
  end

  # The post of the text as the page draws it, spelled as Chrome does, with
  # its first word changed.
  defp edit(view, name, from, to) do
    html = drawn(view, name)
    assert html =~ from, html

    typed =
      html
      |> String.replace(" <span data-pt-object", "&nbsp;<span data-pt-object")
      |> String.replace(from, to)

    view
    |> element("#editor-form")
    |> render_change(%{
      "doc" => %{"title" => "T0"},
      "_target" => [name],
      # The page names what its editor shows before it posts (bp-rt-remote.js).
      # Without it a correction is read against the refused words.
      "_bp_rt_seen" => ["#{name}|#{9_000_000_000_000_000_000}"],
      name => typed
    })
  end

  # A mark's key is on its definition and on the words, so it goes too.
  defp without_keys(blocks) do
    for block <- blocks do
      spans = for span <- block["children"] || [], do: Map.drop(span, ["_key", "marks"])
      defs = for def <- block["markDefs"] || [], do: Map.delete(def, "_key")
      block |> Map.delete("_key") |> Map.merge(%{"children" => spans, "markDefs" => defs})
    end
  end

  defp press(view, list, action, params) do
    params = Map.merge(params, %{"action" => action, "path" => list})
    EditorPost.press(view, "array_op", params)
  end

  # Another editor changes a picture while this page's post, drawn before that, is
  # on its way. A press on another list then writes the whole form: the picture
  # was not in it, and went out of the store.
  #
  # The post names the version it was drawn from, or not (a page without
  # bp-rt-remote.js). Without canonical writes the first two lose the picture at
  # the press, as before, so they are not here.
  @new %{"_type" => "pic", "_key" => "new", "caption" => "New"}

  for surface <- [:desk, :studio],
      {name, path} <- @places,
      {what, writes, number?} <- [
        {:in_its_place, true, true},
        {:one_more, true, false},
        {:one_more, true, true},
        {:one_more, false, true},
        {:and_other_words, true, true},
        {:and_other_words, false, true}
      ] do
    @surface surface
    @name name
    @path path
    @what what
    @writes writes
    @number? number?

    test "#{surface}: a new picture in #{name} under a late post, #{what}, writes #{writes}, number #{number?}",
         c do
      was = Application.get_env(:barkpark, :canonical_shape_writes)
      on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)

      name = @name
      view = tab(c, @surface)
      assert_push_event(view, "bp:rt-remote", %{values: %{^name => %{born: true, seq: n}}}, 2_000)
      late = if @number?, do: %{"_bp_rt_seen" => ["#{name}|#{n}"]}, else: %{}

      theirs =
        case @what do
          # The same words, the same looks, another key: the page is not told.
          :in_its_place -> List.update_at(value(), 1, &Map.put(&1, "_key", "p9"))
          :one_more -> value() ++ [@new]
          :and_other_words -> value("other words") ++ [@new]
        end

      content = put_in(content(), keys(@path), theirs)
      attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content}
      {:ok, _} = Content.upsert_document(c.type, attrs, "production")
      assert eventually(fn -> get_in(form(view), keys(@path)) == theirs end)

      view
      |> element("#editor-form")
      |> render_change(
        Map.merge(late, %{"doc" => %{"title" => "T1"}, "_target" => ["doc", "title"]})
      )

      assert get_in(stored(c), keys(@path)) == theirs
      press(view, "doc[links]", "remove_row", %{"index" => "0"})
      assert stored(c)["links"] == ["b"]
      assert get_in(stored(c), keys(@path)) == theirs
    end
  end

  for surface <- [:desk, :studio], {name, path} <- @places do
    @surface surface
    @name name
    @path path

    test "#{surface}: #{name} is drawn again between two edits", c do
      view = tab(c, @surface)
      edit(view, @name, "intro", "introXX")
      once = put_in(content(), keys(@path), value("introXX"))
      assert stored(c) == once

      drawn_again(view)
      assert drawn(view, @name) == PortableText.to_html(value("introXX"))

      edit(view, @name, "introXX", "introYY")
      assert stored(c) == put_in(content(), keys(@path), value("introYY"))
    end

    test "#{surface}: a refused word in #{name}, drawn again, then corrected", c do
      prior = Barkpark.PluginEnv.capture()
      Barkpark.PluginEnv.put!([BarkparkWeb.Studio.NestedRichTextDrawing.Halt])
      on_exit(fn -> Barkpark.PluginEnv.restore(prior) end)

      # Without the stored object among words: a word refused beside it is put back.
      content = put_in(content(), ["meta", "notes"], ["a"])
      view = tab(c, @surface, content)
      edit(view, @name, "intro", "introFAIL")
      assert stored(c) == content
      assert RefusedSave.keys(:sys.get_state(view.pid).socket.assigns) == [hd(@path)]

      drawn_again(view)
      assert drawn(view, @name) == PortableText.to_html(value("introFAIL"))
      assert RefusedSave.keys(:sys.get_state(view.pid).socket.assigns) == [hd(@path)]

      edit(view, @name, "introFAIL", "introOK")
      assert stored(c) == put_in(content, keys(@path), value("introOK"))
      assert RefusedSave.keys(:sys.get_state(view.pid).socket.assigns) == []
    end

    test "#{surface}: the buttons of another list, after a word in #{name}", c do
      for {action, params, links} <- [
            {"add_row", %{}, ["a", "b", ""]},
            {"remove_row", %{"index" => "0"}, ["b"]},
            {"move_down", %{"index" => "0"}, ["b", "a"]},
            {"duplicate_row", %{"index" => "0"}, ["a", "a", "b"]}
          ] do
        view = tab(c, @surface)
        edit(view, @name, "intro", "introXX")
        press(view, "doc[links]", action, params)

        want = content() |> put_in(keys(@path), value("introXX")) |> Map.put("links", links)
        assert stored(c) == want, action
      end
    end
  end

  for surface <- [:desk, :studio],
      {list, path} <- [{"doc[items]", ["items"]}, {"doc[meta].rows", ["meta", "rows"]}] do
    @surface surface
    @list list
    @path path

    test "#{surface}: the buttons of the text's own list, #{list}", c do
      for {action, params} <- [
            {"add_row", %{}},
            {"remove_row", %{"index" => "1"}},
            {"move_down", %{"index" => "0"}},
            {"duplicate_row", %{"index" => "0"}}
          ] do
        view = tab(c, @surface)
        edit(view, "#{@list}[0].rt", "intro", "introXX")
        press(view, @list, action, params)
        [first, second] = get_in(content(), @path)
        typed = %{first | "rt" => value("introXX")}
        rows = get_in(stored(c), @path)

        case action do
          "add_row" ->
            assert [^typed, ^second, _new] = rows

          "remove_row" ->
            assert rows == [typed]

          "move_down" ->
            assert rows == [second, typed]

          "duplicate_row" ->
            # The copy has keys of its own.
            assert [^typed, %{"rt" => copy}, ^second] = rows
            assert without_keys(copy) == without_keys(typed["rt"])
        end
      end
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: a word in a list of words in an object, beside a kept object", c do
      view = tab(c, @surface)

      view
      |> element("#editor-form")
      |> render_change(%{
        "doc" => %{"title" => "T0"},
        "doc[meta].notes[0][_json]" => Jason.encode!(@kept),
        "doc[meta].notes[1]" => "b",
        "_target" => ["doc[meta].notes[1]"]
      })

      assert stored(c) == put_in(content(), ["meta", "notes"], [@kept, "b"])
    end
  end

  test "a word in a list of words in a custom block's dialog, beside a kept object", c do
    kind = "kept_block_#{System.unique_integer([:positive])}"
    notes = %{"name" => "notes", "type" => "arrayOf", "of" => %{"type" => "string"}}

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => kind, "kind" => "object", "title" => "Kept", "fields" => [notes]},
        "production"
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "richText"}
          ]
        },
        "production"
      )

    custom = %{"_type" => kind, "_key" => "k1", "notes" => [@kept, "a"]}

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{"body" => [block("p1", "Hello"), custom]}
        },
        "production"
      )

    {:ok, view, _} = live(c.conn, "#{c.root}/#{c.type}/#{c.id}")
    EditorPost.push(view, "pt-block-open", %{"field" => "body", "key" => "k1"})
    name = "doc[__object].notes[1]"
    form = &form(view, "#bp-object-dialog-form-k1", &1)

    json = %{"doc[__object].notes[0][_json]" => Jason.encode!(@kept)}
    form.(%{}) |> render_change(Map.merge(json, %{name => "b", "_target" => [name]}))
    form.(%{}) |> render_submit(Map.put(json, name, "b"))

    assert stored(c) == %{"body" => [block("p1", "Hello"), %{custom | "notes" => [@kept, "b"]}]}
  end
end
