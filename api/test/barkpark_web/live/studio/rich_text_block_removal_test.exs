defmodule BarkparkWeb.Studio.RichTextBlockRemovalTest do
  @moduledoc """
  task-b053fb1c828b5f2c. A post whose only change is a removed custom block
  or a removed empty paragraph reads as the drawn value once the HTML is
  parsed without the stored blocks, so the save kept the stored value and
  the block came back on reload.

  The other half: a block the page was never known to show stays, whatever
  the post lacks, and the browser's undo of a removal brings the stored block
  back, also after the removal was saved.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.PageSeen

  @moduletag :studio_live

  # Field kind => {its input's name, its path in the content}.
  @places %{
    plain: {"doc[text]", ["text"]},
    declared: {"doc[pt]", ["pt"]},
    legacy_body: {"doc[body]", ["body"]},
    object: {"doc[meta].rt", ["meta", "rt"]},
    object_row: {"doc[meta].rows[0].rt", ["meta", "rows", 0, "rt"]},
    row: {"doc[items][0].rt", ["items", 0, "rt"]}
  }

  setup %{conn: conn} do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")

    rt = %{"name" => "rt", "title" => "rt", "type" => "richText"}

    extra = [
      %{"name" => "note", "title" => "Note", "type" => "string"},
      %{"name" => "text", "title" => "Text", "type" => "richText"},
      %{"name" => "pt", "title" => "Pt", "type" => "richText", "format" => "portableText"},
      %{
        "name" => "items",
        "title" => "Items",
        "type" => "arrayOf",
        "of" => [%{"type" => "composite", "name" => "item", "title" => "Item", "fields" => [rt]}]
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => schema.fields ++ extra
        },
        "production"
      )

    c
  end

  defp pic(key),
    do: %{"_type" => "pic", "_key" => key, "caption" => "Pic #{key}", "crop" => %{"x" => 0.5}}

  defp empty(key), do: put_in(block(key, ""), ["children", Access.at(0), "text"], "")

  defp put_content(c, value) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{
            "note" => "n0",
            "text" => value,
            "pt" => value,
            "body" => value,
            "meta" => %{
              "label" => "l0",
              "rt" => value,
              "rows" => [%{"_type" => "row", "_key" => "r1", "rt" => value}]
            },
            "items" => [%{"_type" => "item", "_key" => "i1", "rt" => value}]
          }
        },
        "production"
      )
  end

  defp at(content, path),
    do: Enum.reduce(path, content, &if(is_integer(&1), do: Enum.at(&2, &1), else: &2[&1]))

  defp value(c, place), do: c |> stored() |> at(elem(@places[place], 1))

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # One change of the field at `place`, as the page posts it.
  defp post(view, how, place, html, fields \\ %{}) do
    {name, _} = @places[place]
    seen = view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()

    params =
      case Regex.run(~r/\Adoc\[(\w+)\]\z/, name) do
        [_, key] -> %{"doc" => %{"title" => "T0", key => html}}
        nil -> %{"doc" => %{"title" => "T0"}, name => html}
      end
      |> Map.put("_bp_seen", seen)
      |> Map.merge(fields)

    form = element(view, "#editor-form")

    case how do
      "autosave" -> render_change(form, Map.put(params, "_target", [name]))
      "save" -> render_submit(form, params)
    end
  end

  defp html(blocks), do: PortableText.to_html(blocks)

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: a removed custom block is stored, every field kind", c do
      value = [block("k1", "one"), pic("p1"), block("k2", "two")]
      left = [block("k1", "one"), block("k2", "two")]

      failed =
        for {place, _} <- @places, put_content(c, value), view = tab(c, @surface) do
          post(view, @how, place, html(left))
          {place, value(c, place) == left}
        end

      assert Enum.filter(failed, fn {_, ok?} -> not ok? end) == [], inspect(failed)
    end

    test "#{surface} #{how}: a removed empty paragraph is stored, every field kind", c do
      value = [block("k1", "one"), empty("e1"), block("k2", "two")]
      left = [block("k1", "one"), block("k2", "two")]

      failed =
        for {place, _} <- @places, put_content(c, value), view = tab(c, @surface) do
          post(view, @how, place, html(left))
          {place, value(c, place) == left}
        end

      assert Enum.filter(failed, fn {_, ok?} -> not ok? end) == [], inspect(failed)
    end
  end

  # ── the opposite: nothing disappears that the person did not take out ────

  # The body the desk and Studio tabs start from.
  defp body, do: [block("k1", "one"), pic("p1"), empty("e1"), block("k2", "two")]

  # B's save, straight to the store, as another editor's or the API's.
  defp b_saves(c, fun) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => doc.doc_id, "title" => doc.title, "content" => fun.(doc.content)},
        "production"
      )
  end

  defp put_at(content, [key], v) when is_integer(key), do: List.replace_at(content, key, v)
  defp put_at(content, [key], v), do: Map.put(content, key, v)

  defp put_at(content, [key | rest], v) when is_integer(key),
    do: List.update_at(content, key, &put_at(&1, rest, v))

  defp put_at(content, [key | rest], v), do: Map.update!(content, key, &put_at(&1, rest, v))

  defp blocks_of(value), do: Enum.map(value, & &1["_key"])

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: a change elsewhere keeps every block, byte for byte", c do
      put_content(c, body())
      before = stored(c)
      view = tab(c, @surface)

      # The whole form is posted, each rich text as it was drawn.
      params = %{"doc" => %{"title" => "T0", "note" => "n1"}}
      seen = view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()
      form = element(view, "#editor-form")

      if @how == "autosave",
        do:
          render_change(
            form,
            Map.merge(params, %{"_target" => ["doc", "note"], "_bp_seen" => seen})
          ),
        else: render_submit(form, Map.put(params, "_bp_seen", seen))

      assert stored(c) == Map.put(before, "note", "n1")
    end

    test "#{surface} #{how}: a word typed keeps the custom block and the empty paragraph", c do
      for {place, _} <- @places do
        put_content(c, body())
        view = tab(c, @surface)
        post(view, @how, place, String.replace(html(body()), "two", "twoA"))

        {first, last} = c |> value(place) |> Enum.split(3)
        assert first == Enum.take(body(), 3), inspect(place)
        assert words(last) == ["twoA"] and blocks_of(last) == ["k2"], inspect(place)
      end
    end

    test "#{surface} #{how}: the browser's spelling of the drawn HTML is no change", c do
      twice = [block("b1", ~s(say "hi")), pic("p1"), empty("e1"), block("b1", ~s(say "hi"))]

      for {place, _} <- @places, place != :legacy_body do
        put_content(c, twice)
        view = tab(c, @surface)
        post(view, @how, place, String.replace(html(twice), "&quot;", ~s(")))
        assert value(c, place) == twice, inspect(place)
      end
    end

    test "#{surface} #{how}: an added empty paragraph stores nothing", c do
      twice = [block("b1", "hi"), pic("p1"), block("b1", "hi")]

      for {place, _} <- @places, place != :legacy_body do
        put_content(c, twice)
        view = tab(c, @surface)
        post(view, @how, place, html(twice) <> "<p><br></p>")
        assert value(c, place) == twice, inspect(place)
      end
    end

    test "#{surface} #{how}: two custom blocks of one _key: an edit beside them keeps both", c do
      same = [pic("p1"), Map.put(pic("p1"), "caption", "Other"), block("k2", "two")]

      for place <- [:plain, :object] do
        put_content(c, same)
        view = tab(c, @surface)
        post(view, @how, place, String.replace(html(same), "two", "twoA"))
        captions = for %{"caption" => t} <- value(c, place), do: t
        assert captions == ["Pic p1", "Other"], inspect(place)
      end
    end

    test "#{surface} #{how}: B adds a custom block, A's older page changes nothing else", c do
      old = [block("k1", "one"), block("k2", ~s(say "two"))]

      for {place, {_, path}} <- @places, place != :legacy_body do
        put_content(c, old)
        view = tab(c, @surface)
        drawn = PageSeen.seen(view)

        b_saves(c, &put_at(&1, path, [hd(old), pic("pB"), List.last(old)]))
        _ = :sys.get_state(view.pid)

        # Typed and taken back on the draw before B's save: only its quoting
        # differs from what that draw was.
        post(view, @how, place, String.replace(html(old), "&quot;", ~s(")), %{
          "_bp_seen" => drawn |> Map.put("v", 2) |> Jason.encode!()
        })

        assert blocks_of(value(c, place)) == ["k1", "pB", "k2"], inspect(place)
      end
    end

    test "#{surface} #{how}: a page that names no draw: the block it lacks is kept", c do
      left = [block("k1", "one"), block("k2", "two")]
      value = [block("k1", "one"), pic("p1"), block("k2", "two")]

      for place <- [:plain, :declared] do
        put_content(c, value)
        view = tab(c, @surface)
        post(view, @how, place, html(left), %{"_bp_seen" => Jason.encode!(%{"v" => 2})})
        assert value(c, place) == value, inspect(place)
      end

      # An object's editor the page's numbers do not name.
      for place <- [:object, :object_row, :row] do
        put_content(c, value)
        view = tab(c, @surface)
        post(view, @how, place, html(left), %{"_bp_rt_seen" => ["doc[meta].rt2|0"]})
        assert value(c, place) == value, inspect(place)
      end
    end

    test "#{surface} #{how}: B changes another block while A takes one out: both stay", c do
      value = [block("k1", "one"), pic("p1"), block("k2", "two"), block("k3", "three")]

      for {place, {_, path}} <- @places, place != :legacy_body do
        put_content(c, value)
        a = tab(c, @surface)
        left = [block("k1", "one"), block("k2", "two"), block("k3", "three")]
        theirs = List.replace_at(value, 3, block("k3", "threeB"))

        inside(a, fn -> b_saves(c, &put_at(&1, path, theirs)) end, fn ->
          post(a, @how, place, html(left))
        end)

        assert words(value(c, place)) == ["one", "two", "threeB"], inspect(place)
        assert blocks_of(value(c, place)) == ["k1", "k2", "k3"], inspect(place)
      end
    end
  end

  # A block with no `_key` or no `_type` has no box the editor could post. The
  # page draws no rich text editor for a field that holds one: a plain field
  # posts nothing, a legacy `body` its "invalid block" lines.
  test "a block the editor cannot draw stays when another field is changed", c do
    for block <- [
          %{"_type" => "pic", "caption" => "No key"},
          %{"_key" => "n1", "caption" => "No type"}
        ],
        surface <- [:desk, :studio],
        how <- ["autosave", "save"] do
      put_content(c, body())
      hidden = [block("k1", "one"), block, pic("p1"), block("k2", "two")]
      b_saves(c, &Map.merge(&1, %{"text" => hidden, "pt" => hidden, "body" => hidden}))
      before = stored(c)
      view = tab(c, surface)
      for key <- ["text", "pt"], do: refute(has_element?(view, ~s([name="doc[#{key}]"])))

      form = element(view, "#editor-form")
      params = %{"doc" => %{"note" => "n1"}}

      if how == "autosave",
        do: render_change(form, Map.put(params, "_target", ["doc", "note"])),
        else: render_submit(form, params)

      assert stored(c) == Map.put(before, "note", "n1"), inspect({block, surface, how})
    end
  end

  # ── the buffer: an editor drawn again shows what is stored ───────────────

  test "after a typed autosave the form still holds the custom block", c do
    for {place, {_, path}} <- @places do
      put_content(c, body())
      view = tab(c, :desk)
      post(view, "autosave", place, String.replace(html(body()), "two", "twoA"))
      held = at(form(view), path)
      drawn = if is_binary(held), do: held, else: html(held)
      assert drawn =~ ~s(data-pt-block="p1"), inspect(place)

      # A change of another field, its editors as that buffer draws them.
      name = elem(@places[place], 0)
      fields = if place in [:plain, :declared, :legacy_body], do: %{}, else: %{name => drawn}
      doc = if fields == %{}, do: %{hd(path) => drawn}, else: %{}

      element(view, "#editor-form")
      |> render_change(
        Map.merge(fields, %{
          "_target" => ["doc", "note"],
          "doc" => Map.merge(%{"title" => "T0", "note" => "n1"}, doc),
          "_bp_seen" => view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()
        })
      )

      assert stored(c)["note"] == "n1"
      assert blocks_of(value(c, place)) == ["k1", "p1", "e1", "k2"], inspect(place)
    end
  end

  # ── undo ─────────────────────────────────────────────────────────────────

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface}: removed, saved by an autosave, undone (#{how}): the same block back", c do
      for {place, _} <- @places do
        put_content(c, body())
        view = tab(c, @surface)

        post(view, "autosave", place, html([block("k1", "one"), empty("e1"), block("k2", "two")]))
        assert blocks_of(value(c, place)) == ["k1", "e1", "k2"], inspect(place)

        post(view, @how, place, html(body()))
        assert value(c, place) == body(), inspect(place)
      end
    end

    test "#{surface}: every block removed one by one, then undone (#{how}): all back", c do
      noted = List.update_at(body(), 3, &Map.put(&1, "remark", "kept"))

      for {place, _} <- @places, place != :legacy_body do
        put_content(c, noted)
        view = tab(c, @surface)

        for n <- 3..1//-1, do: post(view, "autosave", place, html(Enum.take(noted, n)))
        assert value(c, place) == Enum.take(noted, 1), inspect(place)

        post(view, @how, place, html(noted))
        assert value(c, place) == noted, inspect(place)
      end
    end
  end

  test "undo, redo and undo again", c do
    put_content(c, body())
    view = tab(c, :desk)
    left = List.delete_at(body(), 1)

    for html <- [html(left), html(body()), html(left), html(body())] do
      post(view, "autosave", :plain, html)
      assert html(value(c, :plain)) == html
    end

    assert value(c, :plain) == body()
  end

  test "typed after the removal: the undo brings the block back beside the words", c do
    put_content(c, body())
    view = tab(c, :desk)
    left = html(List.delete_at(body(), 1))
    post(view, "autosave", :plain, left)
    post(view, "autosave", :plain, String.replace(left, "one", "oneA"))
    post(view, "autosave", :plain, String.replace(html(body()), "one", "oneA"))

    assert [%{"_key" => "k1"} = k1 | rest] = value(c, :plain)
    assert words([k1]) == ["oneA"] and rest == tl(body())
  end

  test "a block B removed stays removed, though A's page still draws it", c do
    put_content(c, body())
    a = tab(c, :desk)
    left = List.delete_at(body(), 1)
    post(a, "autosave", :plain, html(left))
    post(a, "autosave", :plain, html(body()))
    drawn = PageSeen.seen(a)
    b_saves(c, &Map.put(&1, "text", left))
    _ = :sys.get_state(a.pid)

    post(a, "autosave", :plain, String.replace(html(body()), "two", "twoA"), %{
      "_bp_seen" => drawn |> Map.put("v", 2) |> Jason.encode!()
    })

    assert blocks_of(value(c, :plain)) == ["k1", "e1", "k2"]
    assert List.last(words(value(c, :plain))) == "twoA"
  end

  test "a forged box, and one taken out of another field, add nothing", c do
    put_content(c, body())
    view = tab(c, :desk)
    left = html(List.delete_at(body(), 1))
    post(view, "autosave", :plain, left)
    post(view, "autosave", :declared, left)
    post(view, "autosave", :declared, html([pic("forged")]) <> html(body()))

    assert blocks_of(value(c, :declared)) == ["k1", "p1", "e1", "k2"] or
             blocks_of(value(c, :declared)) == ["p1", "k1", "e1", "k2"]

    put_content(c, body())
    view = tab(c, :desk)
    post(view, "autosave", :plain, left)
    b_saves(c, &Map.put(&1, "pt", List.delete_at(body(), 1)))
    _ = :sys.get_state(view.pid)
    post(view, "autosave", :declared, String.replace(html(body()), "two", "twoA"))
    assert blocks_of(value(c, :declared)) == ["k1", "e1", "k2"]
  end

  # bp-rt-remote.js posts, per rich text in an object or a row, the number of
  # the value its editor shows.
  test "with the page's numbers: removed, undone, and a word typed beside it", c do
    for {place, {name, _}} <- @places,
        place in [:object, :object_row, :row],
        how <- ["autosave", "save"] do
      put_content(c, body())
      view = tab(c, :desk)
      seen = %{"_bp_rt_seen" => ["#{name}|9000000000000000000"]}
      left = List.delete_at(body(), 1)

      post(view, how, place, html(left), seen)
      assert value(c, place) == left, inspect({place, how})

      post(view, how, place, html(body()), seen)
      assert value(c, place) == body(), inspect({place, how})

      post(view, how, place, String.replace(html(body()), "two", "twoA"), seen)
      assert blocks_of(value(c, place)) == ["k1", "p1", "e1", "k2"], inspect({place, how})
    end
  end
end
