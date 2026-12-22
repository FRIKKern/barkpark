defmodule BarkparkWeb.Studio.RowTextsTest do
  @moduledoc """
  task-3ac37cde7539502e: a formatted text in several languages stays with its
  row, and a text posted under another row's place is not written there.

  Each post is the page's own: the inputs the editor form draws after the row
  went. LiveViewTest keeps the children of a `phx-update="ignore"` wrapper with
  the same id, as a browser does, and `PageRename` stands in for
  `bp-rt-rename.js`. `row_texts_browser_test.exs` does it in Chrome.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.{EditorPost, PageRename}
  alias BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows

  @dataset "production"

  defp languages(name),
    do: %{
      "name" => name,
      "type" => "localizedText",
      "languages" => ["nob", "eng"],
      "format" => "rich"
    }

  defp fields do
    inside = [%{"name" => "title", "type" => "string"}, languages("intro")]
    row = %{"type" => "composite", "fields" => inside}
    list = &%{"name" => &1, "type" => "arrayOf", "ordered" => true, "of" => &2}

    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "probe", "type" => "string"},
      list.("rows", %{row | "fields" => inside ++ [list.("items", row)]}),
      list.("bare", row),
      list.("twins", row),
      list.("texts", languages("text"))
    ]
  end

  defp row(word, key, more \\ %{}) do
    row = %{"title" => word, "intro" => text(word)} |> Map.merge(more)
    if key, do: Map.put(row, "_key", key), else: row
  end

  defp text(word), do: %{"nob" => "<p>Ingress #{word}</p>", "eng" => "<p>Intro #{word}</p>"}

  defp content do
    %{
      "probe" => "probe",
      "rows" =>
        for {word, key} <- [{"One", "k1"}, {"Two", "k2"}, {"Three", "k3"}] do
          row(word, key, %{"items" => [row(word <> " A", "a"), row(word <> " B", "b")]})
        end,
      "bare" => for(word <- ~w(One Two Three), do: row(word, nil)),
      "twins" => for(word <- ~w(One Two Three), do: row(word, "same")),
      "texts" =>
        for(
          {word, i} <- [{"One", 1}, {"Two", 2}, {"Three", 3}],
          do: Map.put(text(word), "_key", "t#{i}")
        )
    }
  end

  setup do
    type = "row_texts_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => "Row texts", "visibility" => "public", "fields" => fields()},
        @dataset
      )

    attrs = %{"doc_id" => "drafts.#{type}-1", "title" => "T", "content" => content()}
    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    raw = "row-texts-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "row texts", @dataset, ~w(read write), workspace_id)
    {:ok, type: type, id: "#{type}-1", token: raw}
  end

  defp open(c, view) do
    path = if view == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => c.token})

    {:ok, page, _html} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/#{path}"), on_error: :warn)

    page
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  defp press(page, path, action, index) do
    field = path |> String.split(["[", "]", "."], trim: true) |> List.last()
    params = %{"action" => action, "field" => field, "path" => path, "index" => "#{index}"}
    EditorPost.press(page, "array_op", params)
  end

  # The page's whole form as it stands, with `edits` made in it.
  defp post_page(page, edits, owners \\ nil) do
    params =
      page
      |> PageRename.inputs()
      |> Map.merge(edits)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_target" => ["doc", "probe"],
        "_bp_rt_owner" => owners || PageRename.owners(page)
      })

    EditorPost.hook(page, "autosave", params)
  end

  for view <- [:desk, :classic] do
    describe "#{view}: every row keeps its own texts" do
      for {what, path, action, index, place, change} <- [
            {"the first removed", "doc[rows]", "remove_row", 0, ["rows"], quote(do: &tl/1)},
            {"the middle one removed", "doc[rows]", "remove_row", 1, ["rows"],
             quote(do: &List.delete_at(&1, 1))},
            {"the first moved down", "doc[rows]", "move_down", 0, ["rows"],
             quote(do: fn [a, b, c] -> [b, a, c] end)},
            {"the first removed, no keys", "doc[bare]", "remove_row", 0, ["bare"],
             quote(do: &tl/1)},
            {"the first moved down, no keys", "doc[bare]", "move_down", 0, ["bare"],
             quote(do: fn [a, b, c] -> [b, a, c] end)},
            {"the first removed, one key for all", "doc[twins]", "remove_row", 0, ["twins"],
             quote(do: &tl/1)},
            {"the first text of a list of them removed", "doc[texts]", "remove_row", 0, ["texts"],
             quote(do: &tl/1)},
            {"the first removed in a row", "doc[rows][1].items", "remove_row", 0,
             ["rows", {:at, 1}, "items"], quote(do: &tl/1)}
          ] do
        test what, c do
          page = open(c, unquote(view))
          press(page, unquote(path), unquote(action), unquote(index))

          place =
            Enum.map(unquote(Macro.escape(place)), fn
              {:at, i} -> Access.at(i)
              key -> key
            end)

          want = content() |> update_in(place, unquote(change)) |> Map.put("probe", "again")
          post_page(page, %{"doc[probe]" => "again"})
          assert stored(c) == want
        end
      end
    end
  end

  test "a text posted in another row's place is not written, and the page says so", c do
    page = open(c, :desk)
    owners = PageRename.owners(page)
    name = "doc[rows][0].intro.nob"
    # As a page that kept the first row's editor under the second row.
    press(page, "doc[rows]", "move_down", 0)

    old =
      Enum.filter(owners, &match?([^name | _], Jason.decode!(&1)))

    assert [_] = old
    post_page(page, %{"doc[probe]" => "again", name => "<p>Ingress One, typed</p>"}, old)

    now = stored(c)
    assert now["probe"] == "again"
    assert Enum.map(now["rows"], & &1["intro"]) == Enum.map(~w(Two One Three), &text/1)
    assert render(page) =~ "Ingress One, typed"
  end

  for view <- [:desk, :classic], field <- ~w(rows bare twins) do
    test "a post from before another editor took a row out of #{field} writes no text in another row, #{view}",
         c do
      field = unquote(field)
      page = open(c, unquote(view))
      {inputs, owners} = {PageRename.inputs(page), PageRename.owners(page)}
      theirs = Map.update!(content(), field, &tl/1)
      attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => theirs}
      {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
      render(page)

      post_page(page, Map.put(inputs, "doc[probe]", "again"), owners)
      now = stored(c)
      assert now["probe"] == "again"
      assert Enum.map(now[field], & &1["intro"]) == Enum.map(theirs[field], & &1["intro"])
    end
  end

  for view <- [:desk, :classic] do
    test "another editor's text in a row stays, #{view}", c do
      page = open(c, unquote(view))
      theirs = put_in(content(), ["rows", Access.at(1), "intro", "eng"], "<p>Theirs</p>")
      attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => theirs}
      {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
      render(page)

      for word <- ["one", "two"] do
        post_page(page, %{"doc[probe]" => word})
        assert stored(c) == Map.put(theirs, "probe", word)
      end
    end
  end

  describe "changed/3" do
    test "names each text another hand replaced, a row found by its key" do
      schema = %{fields: fields()}
      old = content()
      assert LanguageRows.changed(schema, old, old) == []

      # A keyed row that moved is itself; one without a key is its place.
      moved = &(&1 |> tl() |> Kernel.++([hd(&1)]))
      new = %{old | "rows" => moved.(old["rows"])}
      assert LanguageRows.changed(schema, old, new) == []
      new = %{old | "bare" => tl(old["bare"])}

      assert LanguageRows.changed(schema, old, new) == [
               "doc[bare][0].intro",
               "doc[bare][1].intro"
             ]

      new = put_in(old, ["rows", Access.at(1), "items", Access.at(0), "intro", "eng"], "<p>x</p>")
      assert LanguageRows.changed(schema, old, new) == ["doc[rows][1].items[0].intro"]
      new = put_in(old, ["texts", Access.at(2), "nob"], "<p>x</p>")
      assert LanguageRows.changed(schema, old, new) == ["doc[texts][2]"]
    end

    # The save's own rule (`Forms.stored_rows/3`).
    test "a list whose keys do not tell its rows apart: by place, while no key has moved" do
      schema = %{fields: fields()}
      changed = &LanguageRows.changed(schema, %{"twins" => &1}, %{"twins" => &2})
      all = &for(i <- 0..(&1 - 1), do: "doc[twins][#{i}].intro")
      [one, two, three] = for word <- ~w(One Two Three), do: row(word, "same")
      other = row("Other", "k")

      assert changed.([one, two], [one, two]) == []
      assert changed.([one, two], [two, one]) == all.(2)
      assert changed.([one, two], [one, three]) == ["doc[twins][1].intro"]
      # Longer, shorter, or a key in another place: no row is a row of before.
      assert changed.([one, two], [one, two, three]) == all.(3)
      assert changed.([one, two, three], [one, two]) == all.(2)
      assert changed.([one, two, other], [one, other, two]) == all.(3)
      # From telling them apart to not, and back.
      assert changed.([one, other], [one, two, other]) == all.(3)
      assert changed.([one, two, other], [one, other]) == all.(2)
    end
  end
end
