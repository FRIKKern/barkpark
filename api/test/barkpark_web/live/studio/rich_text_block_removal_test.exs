defmodule BarkparkWeb.Studio.RichTextBlockRemovalTest do
  @moduledoc """
  task-b053fb1c828b5f2c. A post whose only change is a removed custom block
  reads as the drawn value once the HTML is parsed without the stored blocks,
  so the save kept the stored value and the block came back on reload.

  The posts are what bp-rich-text-editor sends: its mark names the blocks the
  person took out (`RichTextRemoval.marked/4`). The other half: any other
  block stays, and the browser's undo brings the stored block back, also after
  the removal was saved.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RichTextRemoval

  alias BarkparkWeb.PageSeen

  @moduletag :studio_live

  setup %{conn: conn}, do: {:ok, setup_places(conn)}

  defp empty(key), do: put_in(block(key, ""), ["children", Access.at(0), "text"], "")
  defp body, do: [block("k1", "one"), pic("p1"), empty("e1"), block("k2", "two")]
  defp left, do: List.delete_at(body(), 1)
  defp gone, do: marked(html(left()), [pic("p1")])
  defp undone, do: marked(html(body()), [], [pic("p1")])

  # Every place `fun` gives another value than `want`.
  defp wrong(c, value, surface, fun, want) do
    for {place, _} <- places(), put_content(c, value), view = tab(c, surface) do
      fun.(view, place)
      {place, value(c, place)}
    end
    |> Enum.reject(fn {_, got} -> got == want end)
  end

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: a removed custom block is stored, every field kind", c do
      assert wrong(c, body(), @surface, &post_text(&1, @how, &2, gone()), left()) == []
    end

    test "#{surface} #{how}: undo after the removal was saved, every field kind", c do
      undo = fn view, place ->
        post_text(view, "autosave", place, gone())
        assert keys(value(c, place)) == ["k1", "e1", "k2"], inspect(place)
        post_text(view, @how, place, undone())
      end

      assert wrong(c, body(), @surface, undo, body()) == []
    end
  end

  # ── the opposite: nothing disappears that the person did not take out ────

  for how <- ["autosave", "save"] do
    @how how

    test "#{how}: a removal the post does not prove is not stored", c do
      other = %{pic("p1") | "caption" => "Other"}

      for posted <- [html(left()), marked(html(left()), []), marked(html(left()), [other])] do
        kept = wrong(c, body(), :desk, &post_text(&1, @how, &2, posted), body())
        assert Keyword.keys(kept) -- [:legacy_body] == [], posted
      end
    end

    test "#{how}: a change elsewhere keeps every block, byte for byte", c do
      put_content(c, body())
      before = stored(c)
      view = tab(c, :desk)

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

    test "#{how}: a word typed keeps the custom block and the empty paragraph", c do
      for {place, _} <- places() do
        put_content(c, body())
        view = tab(c, :desk)
        post_text(view, @how, place, marked(String.replace(html(body()), "two", "twoA"), []))
        {first, last} = c |> value(place) |> Enum.split(3)
        assert first == Enum.take(body(), 3), inspect(place)
        assert words(last) == ["twoA"] and keys(last) == ["k2"], inspect(place)
      end
    end

    test "#{how}: the browser's spelling, or an added empty paragraph, is no change", c do
      twice = [block("b1", ~s(say "hi")), pic("p1"), empty("e1"), block("b1", ~s(say "hi"))]

      for posted <- [String.replace(html(twice), "&quot;", ~s(")), html(twice) <> "<p><br></p>"] do
        kept = wrong(c, twice, :desk, &post_text(&1, @how, &2, marked(posted, [])), twice)
        assert Keyword.keys(kept) -- [:legacy_body] == [], posted
      end
    end

    test "#{how}: B changes another block while A takes one out: both stay", c do
      value = [block("k1", "one"), pic("p1"), block("k2", "two"), block("k3", "three")]
      left = List.delete_at(value, 1)

      for {place, {_, path}} <- places(), place != :legacy_body do
        put_content(c, value)
        a = tab(c, :desk)
        theirs = List.replace_at(value, 3, block("k3", "threeB"))

        inside(a, fn -> b_saves(c, &put_at(&1, path, theirs)) end, fn ->
          post_text(a, @how, place, marked(html(left), [pic("p1")]))
        end)

        assert words(value(c, place)) == ["one", "two", "threeB"], inspect(place)
        assert keys(value(c, place)) == ["k1", "k2", "k3"], inspect(place)
      end
    end

    # The page is drawn, B adds pB, and the live connection is made after it.
    test "#{how}: a block the page never drew stays while A takes one out, or types", c do
      old = [block("k1", "one"), pic("p1"), block("k2", "two")]
      theirs = [block("k1", "one"), pic("p1"), pic("pB"), block("k2", "two")]

      for {place, {_, path}} <- places(),
          {posted, want} <- [
            {marked(html(List.delete_at(old, 1)), [pic("p1")]), {["pB"], ["one", "two"]}},
            {marked(String.replace(html(old), "two", "twoA"), []),
             {["p1", "pB"], ["one", "twoA"]}}
          ] do
        put_content(c, old)
        drawn = get(c.conn, page_url(c, :desk))
        b_saves(c, &put_at(&1, path, theirs))
        post_text(connect_page(drawn), @how, place, posted)
        saved = value(c, place)
        pics = for %{"_type" => "pic", "_key" => key} <- saved, do: key
        assert {pics, words(saved)} == want, inspect({place, posted})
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
        how <- ["autosave", "save"] do
      put_content(c, body())
      hidden = [block("k1", "one"), block, pic("p1"), block("k2", "two")]
      b_saves(c, &Map.merge(&1, %{"text" => hidden, "pt" => hidden, "body" => hidden}))
      before = stored(c)
      view = tab(c, :desk)

      for key <- ["text", "pt"], do: refute(has_element?(view, ~s([name="doc[#{key}]"])))

      form = element(view, "#editor-form")
      params = %{"doc" => %{"note" => "n1"}}

      if how == "autosave",
        do: render_change(form, Map.put(params, "_target", ["doc", "note"])),
        else: render_submit(form, params)

      assert stored(c) == Map.put(before, "note", "n1"), inspect({block, how})
    end
  end

  test "after a typed autosave the form still holds the custom block", c do
    for {place, {_, path}} <- places() do
      put_content(c, body())
      view = tab(c, :desk)
      post_text(view, "autosave", place, String.replace(html(body()), "two", "twoA"))
      held = at(form(view), path)
      drawn = if is_binary(held), do: held, else: html(held)
      assert drawn =~ ~s(data-pt-block="p1"), inspect(place)
    end
  end

  # ── undo ─────────────────────────────────────────────────────────────────

  test "typed after the removal: the undo brings the block back beside the words", c do
    for {place, _} <- places() do
      put_content(c, body())
      view = tab(c, :desk)
      post_text(view, "autosave", place, gone())
      post_text(view, "autosave", place, String.replace(gone(), "<p>one<", "<p>oneA<"))
      post_text(view, "autosave", place, String.replace(undone(), "<p>one<", "<p>oneA<"))
      assert [first | rest] = value(c, place)
      assert words([first]) == ["oneA"] and keys([first]) == ["k1"], inspect(place)
      assert rest == tl(body()), inspect(place)
    end
  end

  test "all the text deleted, saved, and undone: the custom block is back unchanged", c do
    for {place, _} <- places(), place != :legacy_body do
      put_content(c, body())
      view = tab(c, :desk)
      post_text(view, "autosave", place, marked("<p><br></p>", [pic("p1")]))
      refute "p1" in keys(value(c, place)), inspect(place)
      post_text(view, "autosave", place, undone())
      assert Enum.at(value(c, place), 1) == pic("p1"), inspect(place)
      assert Enum.reject(words(value(c, place)), &(&1 == "")) == ["one", "two"], inspect(place)
    end
  end

  test "a block B removed stays removed, though A's page still draws it", c do
    put_content(c, body())
    a = tab(c, :desk)
    post_text(a, "autosave", :plain, gone())
    post_text(a, "autosave", :plain, undone())
    drawn = PageSeen.seen(a)
    b_saves(c, &Map.put(&1, "text", left()))
    _ = :sys.get_state(a.pid)

    post_text(a, "autosave", :plain, String.replace(undone(), "two", "twoA"), %{
      "_bp_seen" => drawn |> Map.put("v", 2) |> Jason.encode!()
    })

    assert keys(value(c, :plain)) == ["k1", "e1", "k2"]
    assert List.last(words(value(c, :plain))) == "twoA"
  end

  test "a block B put back stays, though A's page still says it was taken out", c do
    for how <- ["autosave", "save"] do
      put_content(c, body())
      a = tab(c, :desk)
      post_text(a, "autosave", :plain, gone())
      assert value(c, :plain) == left()
      b_saves(c, &Map.put(&1, "text", body()))
      _ = :sys.get_state(a.pid)
      post_text(a, how, :plain, gone())
      assert value(c, :plain) == body(), how
    end
  end

  # bp-rt-remote.js posts, per rich text in an object or a row, the number of
  # the value its editor shows.
  test "with the page's numbers: removed, undone, and a word typed beside it", c do
    for place <- [:object, :object_row, :row], how <- ["autosave", "save"] do
      put_content(c, body())
      view = tab(c, :desk)
      seen = %{"_bp_rt_seen" => ["#{name(place)}|9000000000000000000"]}
      post_text(view, how, place, gone(), seen)
      assert value(c, place) == left(), inspect({place, how})
      post_text(view, how, place, undone(), seen)
      assert value(c, place) == body(), inspect({place, how})
      post_text(view, how, place, String.replace(undone(), "two", "twoA"), seen)
      assert keys(value(c, place)) == ["k1", "p1", "e1", "k2"], inspect({place, how})
    end
  end
end
