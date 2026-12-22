defmodule BarkparkWeb.Studio.RichTextUnshownBlockTest do
  @moduledoc """
  task-b053fb1c828b5f2c. A block the page never drew is not one the person
  took out, whatever the post says beside its HTML.

  The page is drawn by the first request, another editor adds a block, and
  the live connection is made after that: the socket holds the new block,
  the editor on the page does not. The post then lacks the block exactly as
  the post of a page where the person removed it does. The numbers and
  digests the page reports can say it is up to date all the same, so none of
  them may take the block out.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RichTextRemoval

  @moduletag :studio_live

  setup %{conn: conn}, do: {:ok, setup_places(conn)}

  @nested [:object, :object_row, :row]

  defp old, do: [block("k1", "one"), block("k2", "two")]
  defp with_b, do: [block("k1", "one"), pic("pB"), block("k2", "two")]

  # The page drawn before B's save, connected after it, and its owner entries.
  defp late_page(c, surface) do
    put_content(c, old())
    drawn = get(c.conn, page_url(c, surface))

    owners =
      ~r/name="_bp_rt_owner\[\]" value="([^"]*)"/
      |> Regex.scan(html_response(drawn, 200))
      |> Enum.map(fn [_, entry] -> String.replace(entry, "&quot;", ~s(")) end)

    b_saves(c, fn content ->
      Enum.reduce(places(), content, fn {_, {_, path}}, acc -> put_at(acc, path, with_b()) end)
    end)

    {connect_page(drawn), owners}
  end

  # What the page's scripts may report for the text, by what it means.
  defp reports(view, place, owners) do
    name = name(place)
    {seq, _} = Map.fetch!(:sys.get_state(view.pid).socket.assigns.editor_rt_born, name)

    [
      no_number_yet: %{"_bp_rt_seen" => ["#{name}|0"], "_bp_rt_owner" => owners},
      this_number: %{"_bp_rt_seen" => ["#{name}|#{seq}"], "_bp_rt_owner" => owners},
      a_higher_number: %{"_bp_rt_seen" => ["#{name}|#{seq + 1_000_000}"]},
      a_number_from_before_a_restart: %{"_bp_rt_seen" => ["#{name}|#{seq - 1_000_000}"]},
      no_scripts: %{"_bp_rt_owner" => owners},
      nothing: %{}
    ]
  end

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: in an object or a row, B's block stays for any number", c do
      lost =
        for place <- @nested, i <- 0..5 do
          {view, owners} = late_page(c, @surface)
          {report, fields} = view |> reports(place, owners) |> Enum.at(i)
          post_text(view, @how, place, html(old()), fields)
          {place, report, keys(value(c, place))}
        end
        |> Enum.reject(fn {_, _, keys} -> keys == ["k1", "pB", "k2"] end)

      assert lost == []
    end

    test "#{surface} #{how}: at the top level, B's block stays though its digest is posted", c do
      lost =
        for place <- [:plain, :declared] do
          {view, _} = late_page(c, @surface)
          # `PageSeen` takes the digest the connect pushes, as the page does.
          post_text(view, @how, place, html(old()))
          {place, keys(value(c, place))}
        end
        |> Enum.reject(fn {_, keys} -> keys == ["k1", "pB", "k2"] end)

      assert lost == []
    end
  end

  # Two list rows can hold blocks of one `_key` (a duplicated row).
  test "a block taken out of one row does not come back in another row", c do
    value = [block("k1", "one"), pic("p1"), block("k2", "two")]
    left = [block("k1", "one"), block("k2", "two")]
    put_content(c, value)

    b_saves(c, fn content ->
      Map.update!(
        content,
        "items",
        &(&1 ++ [%{"_type" => "item", "_key" => "i2", "rt" => value}])
      )
    end)

    view = tab(c, :desk)
    post_text(view, "autosave", :row, marked(html(left), [pic("p1")]))
    assert keys(value(c, :row)) == ["k1", "k2"]

    # B takes the other row's block out. A's page still draws it, and A types.
    b_saves(c, &put_at(&1, ["items", 1, "rt"], left))
    _ = :sys.get_state(view.pid)
    typed = String.replace(html(value), "two", "twoA")

    send_post(view, "doc[items][1].rt", %{
      "doc[items][1].rt" => marked(typed, [], [], "e2")
    })

    assert keys(at(stored(c), ["items", 1, "rt"])) == ["k1", "k2"]
  end

  test "opening another document drops the blocks kept for undo", c do
    value = [block("k1", "one"), pic("p1"), block("k2", "two")]
    put_content(c, value)
    view = tab(c, :desk)
    post_text(view, "autosave", :plain, marked(html([hd(value), List.last(value)]), [pic("p1")]))
    assert keys(value(c, :plain)) == ["k1", "k2"]
    assert :sys.get_state(view.pid).socket.assigns[:editor_rt_taken_out]

    render_patch(view, "#{c.root}/_desk/#{c.type};#{c.id}-link")
    render_async(view, 5_000)
    refute :sys.get_state(view.pid).socket.assigns[:editor_rt_taken_out]
  end
end
