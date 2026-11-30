defmodule BarkparkWeb.Studio.KeylessNestedOuterAddTest do
  @moduledoc """
  task-8a1ee1309fe11ad0 (#29409 review, NESTED-OUTER). Keyless sections,
  each with keyless items. B adds two empty sections in front, in two
  saves, and A's socket takes both. A's page still draws its section at
  index 0, so its post of that section's item rich text names
  `sections[0].items[0]`, now an empty section with no items. The post
  was neither written nor held: A's words went nowhere, with no word.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @moduletag :studio_live

  defp rt, do: %{"name" => "rt", "title" => "rt", "type" => "richText"}

  defp member(name, fields),
    do: %{"type" => "composite", "name" => name, "title" => name, "fields" => fields}

  defp array(name, of), do: %{"name" => name, "title" => name, "type" => "arrayOf", "of" => [of]}

  setup %{conn: conn} do
    c = setup_doc(conn)

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      array("sections", member("section", [array("items", member("item", [rt()]))]))
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Nested rows",
          "visibility" => "public",
          "fields" => fields
        },
        "production"
      )

    c
  end

  defp it(text), do: %{"_type" => "item", "rt" => [block("k" <> text, text)]}
  defp sec(items), do: %{"_type" => "section", "items" => items}

  # A section as the Studio's Add stores it: no `items` key; keyless or keyed.
  defp bare(nil), do: %{"_type" => "section"}
  defp bare(key), do: %{"_type" => "section", "_key" => key}

  defp put_sections(c, sections) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => sections}},
        "production"
      )
  end

  defp secs_words(content),
    do:
      Enum.map(content["sections"] || [], fn s -> Enum.map(s["items"] || [], &words(&1["rt"])) end)

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path, on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The inputs the editor form draws, with the place counts (`RowAt`) and
  # owner entries, as the page posts them.
  defp draw(view) do
    html = render(view)

    inputs =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Enum.reject(&(LazyHTML.attribute(&1, "type") in [["checkbox"], ["radio"]]))
      |> Map.new(fn node ->
        [name] = LazyHTML.attribute(node, "name")

        value =
          if LazyHTML.tag(node) == ["textarea"],
            do: LazyHTML.text(node),
            else: List.first(LazyHTML.attribute(node, "value")) || ""

        {name, value}
      end)

    scan = fn re ->
      Enum.map(Regex.scan(re, html), fn [_, v] -> String.replace(v, "&quot;", "\"") end)
    end

    {inputs, scan.(~r/name="_bp_rt_owner\[\]" value="([^"]*)"/),
     scan.(~r/name="_bp_row_at\[\]" value="([^"]*)"/)}
  end

  @item "doc[sections][0].items[0].rt"

  # A's post of a draw, with A's words in its section's item rich text.
  # `extra` is what the browser adds over that draw: the `_key` input of the
  # row the DOM now holds at index 0 (#29429 r2 review).
  defp a_posts(a, d, how), do: a_posts(a, d, how, %{})

  defp a_posts(a, {inputs, owners, at}, how, extra) do
    %{editor_doc: d, dataset: ds} = :sys.get_state(a.pid).socket.assigns

    params =
      inputs
      |> Map.merge(extra)
      |> Map.put(@item, "<p>alpha</p><p>new A</p>")
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_bp_doc" => PostIdentity.value(ds, d.type, d.doc_id),
        "_target" => [@item],
        "_bp_rt_owner" => owners
      })
      |> then(&if(at == [], do: &1, else: Map.put(&1, "_bp_row_at", at)))

    EditorPost.hook(a, how, params)
  end

  defp removes(a, field, path, index) do
    EditorPost.press(a, "array_op", %{
      "action" => "remove_row",
      "field" => field,
      "path" => path,
      "index" => to_string(index)
    })
  end

  defp held(a), do: Map.keys(:sys.get_state(a.pid).socket.assigns[:editor_rt_held] || %{})

  defp lost(a),
    do:
      for(
        {{:lost, name}, _} <- :sys.get_state(a.pid).socket.assigns[:editor_rt_clash] || %{},
        do: name
      )

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: B adds two empty sections in front, in two saves; A's stale item rich text is shown as lost",
         c do
      put_sections(c, [sec([it("alpha")])])
      a = tab(c, @surface)
      d = draw(a)
      put_sections(c, [sec([]), sec([it("alpha")])])
      assert eventually(fn -> length(form(a)["sections"] || []) == 2 end)
      put_sections(c, [sec([]), sec([]), sec([it("alpha")])])
      assert eventually(fn -> length(form(a)["sections"] || []) == 3 end)

      a_posts(a, d, @how)

      # Before: stored as B left it, nothing held, nothing shown.
      assert eventually(fn -> lost(a) == [@item] end),
             "lost with no word: stored #{inspect(secs_words(stored(c)))} held #{inspect(held(a))} lost #{inspect(lost(a))}"

      assert secs_words(stored(c)) == [[], [], [["alpha"]]]
    end

    for {shape, keys} <- [{"keyless", [nil, nil]}, {"keyed", ["s1", "s2"]}] do
      @keys keys
      test "#{surface} #{how}: B adds two #{shape} sections with no items key in front; A's stale item rich text is shown as lost",
           c do
        [k1, k2] = @keys
        put_sections(c, [sec([it("alpha")])])
        a = tab(c, @surface)
        d = draw(a)
        put_sections(c, [bare(k1), sec([it("alpha")])])
        assert eventually(fn -> length(form(a)["sections"] || []) == 2 end)
        put_sections(c, [bare(k2), bare(k1), sec([it("alpha")])])
        assert eventually(fn -> length(form(a)["sections"] || []) == 3 end)

        # The browser posts B's first section's `_key` under index 0, over
        # A's stale section (task-cb4bbbf74bbfa377).
        a_posts(a, d, @how, if(k1, do: %{"doc[sections][0]._key" => k1}, else: %{}))

        # Before: stored as B left it, nothing held, nothing shown.
        assert eventually(fn -> lost(a) == [@item] end),
               "lost with no word: stored #{inspect(secs_words(stored(c)))} held #{inspect(held(a))} lost #{inspect(lost(a))}"

        assert secs_words(stored(c)) == [[], [], [["alpha"]]]
      end
    end

    test "#{surface} #{how} control: nobody else saves; A's item rich text is written", c do
      put_sections(c, [sec([it("alpha")])])
      a = tab(c, @surface)
      a_posts(a, draw(a), @how)

      assert eventually(fn -> secs_words(stored(c)) == [[["alpha", "new A"]]] end),
             "stored #{inspect(secs_words(stored(c)))}"

      assert lost(a) == []
    end

    test "#{surface} #{how} control: A removes its own section; a stale post of its item: not shown",
         c do
      put_sections(c, [sec([it("alpha")])])
      a = tab(c, @surface)
      d = draw(a)
      removes(a, "sections", "doc[sections]", 0)
      assert eventually(fn -> (stored(c)["sections"] || []) == [] end)

      a_posts(a, d, @how)

      assert (stored(c)["sections"] || []) == []
      assert lost(a) == [], "A's own removal is in the lost banner: #{inspect(lost(a))}"
    end

    test "#{surface} #{how} control: A removes its own item; a stale post of it: not shown", c do
      put_sections(c, [sec([it("alpha")])])
      a = tab(c, @surface)
      d = draw(a)
      removes(a, "items", "doc[sections][0].items", 0)
      assert eventually(fn -> secs_words(stored(c)) == [[]] end)

      a_posts(a, d, @how)

      assert secs_words(stored(c)) == [[]]
      assert lost(a) == [], "A's own removal is in the lost banner: #{inspect(lost(a))}"
    end
  end
end
