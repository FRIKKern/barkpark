defmodule BarkparkWeb.Studio.OldTabKeepsBlocksTest do
  @moduledoc """
  task-80969198796a51dd: a page that was open while the server was updated
  keeps the editor the former version drew. For a top-level rich text that
  drawing did not show custom blocks, inline objects and annotations, over the
  same stored value: the page's digest was the store's, and the first word
  typed after the update was stored without them.

  An old page here is a post with no `_bp_rt_drawing[]` of the field, whose
  text is what the former version drew (`LegacyRichHtml.for_editor/1`).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.LegacyRichHtml
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.PageSeen
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @moduletag :studio_live
  @banner ~s([data-test-id="doc-conflict-banner"])

  setup %{conn: conn} do
    c = setup_doc(conn)
    text = &%{"name" => &1, "title" => &1, "type" => "richText"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [text.("rt")]}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            text.("text"),
            # A legacy field: its value, not its schema, says it holds blocks.
            text.("body"),
            %{"name" => "meta", "type" => "composite", "fields" => [text.("rt")]},
            %{"name" => "items", "type" => "arrayOf", "of" => row}
          ]
        },
        "production"
      )

    {:ok, c}
  end

  defp blocks(first \\ "intro") do
    span = &%{"_type" => "span", "_key" => &1, "text" => &2, "marks" => &3}

    [
      block("k0", first),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}},
      Map.merge(block("k2", ""), %{
        "children" => [
          span.("a", "say ", []),
          %{"_type" => "chip", "_key" => "o1", "label" => "Chip"},
          span.("b", " noted", ["m1"])
        ],
        "markDefs" => [%{"_type" => "note", "_key" => "m1", "text" => "n"}]
      })
    ]
  end

  defp content do
    %{
      "text" => blocks(),
      "body" => blocks(),
      "meta" => %{"rt" => blocks()},
      "items" => [%{"_key" => "i1", "rt" => blocks()}]
    }
  end

  defp store_content(c, content) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )
  end

  defp tab(c, surface) do
    path =
      if surface == :desk,
        do: "#{c.root}/_desk/#{c.type};#{c.id}",
        else: "#{c.root}/#{c.type}/#{c.id}"

    {:ok, view, _} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # On a socket that mounted as a rejoin, as after every update.
  defp rejoined(view) do
    :sys.replace_state(view.pid, fn state ->
      names = MapSet.new(["doc[text]", "doc[body]"])
      update_in(state.socket.assigns, &Map.put(&1, :editor_rt_rejoin, names))
    end)

    view
  end

  # What the former version drew for `blocks`.
  defp old_drawing(blocks), do: blocks |> PortableText.to_html() |> LegacyRichHtml.for_editor()

  defp post(view, how, fields, more \\ %{}) do
    seen = view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()
    doc = Map.merge(%{"title" => "T0"}, fields)
    params = Map.merge(%{"doc" => doc, "_bp_seen" => seen}, more)
    form = element(view, "#editor-form")

    if how == :save,
      do: render_submit(form, params),
      else: render_change(form, Map.put(params, "_target", ["doc", hd(Map.keys(fields))]))
  end

  # The same post from a page the former version drew.
  @old %{"_bp_rt_drawing" => [""]}

  defp form_text(view, name) do
    case form(view)[name] do
      html when is_binary(html) -> html
      blocks -> PortableText.to_html(blocks)
    end
  end

  for surface <- [:desk, :studio], name <- ["text", "body"], how <- [:autosave, :save] do
    @surface surface
    @name name
    @how how

    test "#{surface}: the first word in an old page's `#{name}`, by #{how}: kept, and no block lost",
         c do
      store_content(c, content())
      view = c |> tab(@surface) |> rejoined()
      typed = String.replace(old_drawing(blocks()), "intro", "introXX")
      refute typed =~ "data-pt"

      post(view, @how, %{@name => typed}, @old)
      assert stored(c) == content()
      assert has_element?(view, @banner)
      assert form_text(view, @name) =~ "introXX"

      # More words, and a Save, from the same page: still held.
      typed = String.replace(typed, "introXX", "introXX more")
      post(view, :autosave, %{@name => typed}, @old)
      post(view, :save, %{@name => typed}, @old)
      assert stored(c) == content()
      assert form_text(view, @name) =~ "introXX more"

      # The wrapper may be drawn anew with the held words: a Save still does
      # not end the hold.
      post(view, :save, %{@name => typed})
      assert stored(c) == content()

      # Reload draws the text whole, and the next word is stored.
      render_hook(view, "reload-remote-doc", %{})
      refute has_element?(view, @banner)
      whole = view |> form_text(@name) |> String.replace("intro", "introYY")
      post(view, :autosave, %{@name => whole})
      assert stored(c) == Map.put(content(), @name, blocks("introYY"))
    end
  end

  test "an old page's other fields are stored as before, and its text stays held after", c do
    store_content(c, content())
    view = c |> tab(:desk) |> rejoined()

    # The texts it did not touch are posted as the form drew them.
    post(view, :autosave, %{"title" => "T1"}, @old)
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    assert doc.title == "T1"
    assert doc.content == content()
    refute has_element?(view, @banner)

    typed = String.replace(old_drawing(blocks()), "intro", "introXX")
    post(view, :autosave, %{"text" => typed, "title" => "T1"}, @old)
    assert stored(c) == content()
    assert has_element?(view, @banner)
  end

  test "a text the former version showed whole is stored from an old page, with no banner", c do
    plain = [block("k0", "intro"), block("k1", "more")]
    store_content(c, %{content() | "text" => plain})
    view = c |> tab(:desk) |> rejoined()

    typed = String.replace(old_drawing(plain), "intro", "introXX")
    post(view, :autosave, %{"text" => typed}, @old)
    assert stored(c)["text"] == [block("k0", "introXX"), block("k1", "more")]
    refute has_element?(view, @banner)
  end

  test "a page of today that takes every block out is believed", c do
    store_content(c, content())
    view = tab(c, :desk)
    post(view, :autosave, %{"text" => "<p>introXX</p>"})
    assert [_] = stored(c)["text"]
    assert words(stored(c)["text"]) == ["introXX"]
    refute has_element?(view, @banner)
  end

  test "the drawing is named inside the wrapper that keeps the editor", c do
    store_content(c, content())
    page = c |> tab(:desk) |> render() |> LazyHTML.from_fragment()

    for name <- ["doc[text]", "doc[body]"] do
      mark =
        ~s([phx-update="ignore"] > input[name="_bp_rt_drawing[]"][value="#{TextConfirmed.drawing(name)}"])

      assert page |> LazyHTML.query(mark) |> Enum.count() == 1, name
    end
  end

  # An object's or a row's editor is drawn from the blocks in every version. A
  # former one could draw it from a form that had lost them, and its page says
  # so: the digest of what it drew is not the stored value's.
  for {name, path} <- [
        {"doc[meta].rt", ["meta", "rt"]},
        {"doc[items][0].rt", ["items", 0, "rt"]}
      ],
      surface <- [:desk, :studio] do
    @name name
    @path path
    @surface surface

    test "#{surface}: an old page that drew #{name} without its blocks: held", c do
      store_content(c, content())
      view = tab(c, @surface)
      drew = old_drawing(blocks())
      key = if hd(@path) == "items", do: "i1"

      render_change(element(view, "#editor-form"), %{
        "doc" => %{"title" => "T0"},
        "_target" => [@name],
        @name => String.replace(drew, "intro", "introXX"),
        # A number of the socket before this one, and what the editor drew.
        "_bp_rt_seen" => ["#{@name}|1"],
        "_bp_rt_drew" => ["#{@name}|#{TextConfirmed.digest(drew)}"],
        "_bp_rt_owner" => [Jason.encode!([@name, key, TextConfirmed.digest(drew)])]
      })

      assert stored(c) == content()
      assert has_element?(view, @banner)

      value =
        Enum.reduce(@path, form(view), &if(is_integer(&1), do: Enum.at(&2, &1), else: &2[&1]))

      assert PortableText.to_html(value) =~ "introXX"
    end
  end
end
