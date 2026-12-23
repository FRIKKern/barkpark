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
  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.Studio.OldPage
  alias BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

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
      list.("texts", languages("text")),
      Map.merge(row, %{"name" => "box", "fields" => inside ++ [Map.put(row, "name", "deep")]})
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

  # Barkpark ships with this off; the test config turns it on.
  setup c do
    was = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, Map.get(c, :canonical, false))
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)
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
  defp post_page(page, edits, owners \\ nil, drew \\ nil),
    do: EditorPost.hook(page, "autosave", built(page, edits, owners, drew))

  # The same post, to be sent later: it is on its way while somebody else saves.
  defp built(page, edits, owners \\ nil, drew \\ nil) do
    {target, edits} = Map.pop(edits, "_target", ["doc", "probe"])
    form = page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")

    page
    |> PageRename.inputs()
    |> Map.merge(edits)
    |> then(&(untouched(form, Map.keys(edits)) ++ Map.to_list(&1)))
    |> URI.encode_query()
    |> Plug.Conn.Query.decode()
    |> Map.merge(%{
      "_target" => target,
      "_bp_rt_owner" => owners || PageRename.owners(page)
    })
    |> Map.merge(drew || drew(page))
  end

  # The names LiveView sends beside the boxes nobody has been in: each control
  # that is sent, unless all of its name are hidden.
  defp untouched(form, used) do
    controls =
      for el <- LazyHTML.query(form, "input[name], textarea[name], select[name]") do
        type = if LazyHTML.tag(el) == ["input"], do: attr(el, "type") || "text"
        {attr(el, "name"), type == "hidden", sends?(el, type)}
      end

    for {name, all} <- Enum.group_by(controls, &elem(&1, 0)),
        name not in used,
        not Enum.all?(all, &elem(&1, 1)),
        {_, _, true} <- all,
        do: {unused_name(name), ""}
  end

  defp sends?(el, type) do
    LazyHTML.attribute(el, "disabled") == [] and
      type not in ["submit", "button", "image", "reset", "file"] and
      (type not in ["checkbox", "radio"] or LazyHTML.attribute(el, "checked") != []) and
      (LazyHTML.tag(el) != ["select"] or LazyHTML.query(el, "option") |> Enum.any?())
  end

  # LiveView's `prependFormDataKey(key, "_unused_")`.
  defp unused_name(name) do
    list? = String.ends_with?(name, "[]")
    base = if list?, do: String.replace_suffix(name, "[]", ""), else: name
    base = Regex.replace(~r/([^\[\]]+)(\]?)\z/, base, "_unused_\\1\\2")
    if list?, do: base <> "[]", else: base
  end

  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()

  # What the page says of its rows without a key.
  defp drew(page) do
    html = page |> render() |> LazyHTML.from_document()

    for name <- ["_bp_row_drew", "_bp_row_at"], into: %{} do
      inputs = LazyHTML.query(html, ~s(#editor-form input[name="#{name}[]"]))
      {name, Enum.flat_map(inputs, &LazyHTML.attribute(&1, "value"))}
    end
  end

  # Each editor's wrapper id, by its input's name.
  defp editors(page) do
    ~r/<div id="(bp-rt-lang-[^"]+)"[^>]*data-pt-subfield="([^"]+)"/
    |> Regex.scan(render(page))
    |> Map.new(fn [_, id, name] -> {name, id} end)
  end

  defp save(c, content) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
  end

  for view <- [:desk, :classic], canonical <- [true, false] do
    describe "#{view}, canonical shapes #{canonical}: every row keeps its own texts" do
      @describetag canonical: canonical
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
    typed = %{name => "<p>Ingress One, typed</p>", "_target" => [name]}
    post_page(page, Map.put(typed, "doc[probe]", "again"), old)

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
      {inputs, owners, drew} = {PageRename.inputs(page), PageRename.owners(page), drew(page)}
      theirs = Map.update!(content(), field, &tl/1)
      save(c, theirs)
      render(page)

      post_page(page, Map.put(inputs, "doc[probe]", "again"), owners, drew)
      now = stored(c)
      assert now["probe"] == "again"
      assert Enum.map(now[field], & &1["intro"]) == Enum.map(theirs[field], & &1["intro"])
      # Nobody typed in those rows, so there is nothing to show.
      refute render(page) =~ "Ingress One</"
    end
  end

  for view <- [:desk, :classic],
      canonical <- [true, false],
      {what, key} <- [{"no key", nil}, {"a key another row has", "k1"}] do
    # Another editor's, while the page is open.
    @tag canonical: canonical
    test "a row with a key of its own saves after a row with #{what} came, #{view}, canonical shapes #{canonical}",
         c do
      page = open(c, unquote(view))
      # The desk draws the document after the page: before the other's save.
      assert wrappers(page)["doc[rows][1].intro.nob"]
      refute render(page) =~ "Ingress New"
      save(c, with_new(unquote(key)))
      assert render(page) =~ "Ingress New"
      saves_each_time(c, page)
    end

    # One editor alone.
    @tag canonical: canonical
    test "a row with a key of its own saves beside a row with #{what} from the start, #{view}, canonical shapes #{canonical}",
         c do
      save(c, with_new(unquote(key)))
      saves_each_time(c, open(c, unquote(view)))
    end
  end

  defp with_new(key), do: Map.update!(content(), "rows", &(&1 ++ [row("New", key)]))

  # Words in a row, and in a row inside it; every save, not the first alone.
  # The editors keep what was typed in them, so each post carries it.
  defp saves_each_time(c, page) do
    for {name, at} <- [
          {"doc[rows][1].intro.nob", ["rows", Access.at(1), "intro", "nob"]},
          {"doc[rows][1].items[0].intro.eng",
           ["rows", Access.at(1), "items", Access.at(0), "intro", "eng"]}
        ],
        word <- ~w(one two),
        reduce: %{} do
      typed ->
        before = stored(c)
        typed = Map.put(typed, name, "<p>#{word}</p>")
        post_page(page, Map.put(typed, "_target", [name]))
        assert stored(c) == put_in(before, at, "<p>#{word}</p>")
        refute render(page) =~ "Your text was in a row"
        typed
    end
  end

  # A post carries each text as the page drew it. In a list where a row without a key of
  # its own has come since, only the text the post is a change of is written.
  describe "when a row without a key of its own has come" do
    @two "doc[rows][1].intro.nob"
    @three "doc[rows][2].intro.nob"

    defp nob(c), do: for(row <- stored(c)["rows"], do: row["intro"]["nob"])
    defp put_two(content, text), do: put_in(content, ["rows", Access.at(1), "intro", "nob"], text)
    defp typed(name, text), do: %{name => text, "_target" => [name]}

    defp shown?(page, words),
      do: render(page) =~ "Your text was in a row" and render(page) =~ words

    for view <- [:desk, :classic],
        canonical <- [true, false],
        {what, key} <- [{"no key", nil}, {"another row's key", "k1"}] do
      @view view
      @key key
      @on "#{what}, #{view}, canonical shapes #{canonical}"

      @tag canonical: canonical
      test "what somebody else saved in row two stays when a post on its way is about another place, #{@on}",
           c do
        for {edits, three} <- [
              {%{"doc[probe]" => "again"}, "<p>Ingress Three</p>"},
              {typed(@three, "<p>Mine</p>"), "<p>Mine</p>"}
            ],
            theirs <- ["<p>Theirs</p>", nil] do
          save(c, content())
          page = open(c, @view)
          post = built(page, edits)

          # They wrote in it, or took it away with its field.
          new =
            if theirs,
              do: put_two(with_new(@key), theirs),
              else: with_new(@key) |> pop_in(["rows", Access.at(1), "intro"]) |> elem(1)

          save(c, new)
          assert render(page) =~ "Ingress New"
          EditorPost.hook(page, "autosave", post)
          assert ["<p>Ingress One</p>", ^theirs, ^three | _] = nob(c)
        end
      end

      @tag canonical: canonical
      test "words on their way in row two are shown when somebody else has written there, #{@on}",
           c do
        page = open(c, @view)
        post = built(page, typed(@two, "<p>Mine</p>"))
        save(c, put_two(with_new(@key), "<p>Theirs</p>"))
        assert render(page) =~ "Theirs"
        EditorPost.hook(page, "autosave", post)
        assert Enum.at(nob(c), 1) == "<p>Theirs</p>"
        assert shown?(page, "Mine")
      end

      @tag canonical: canonical
      test "a text this page had stored before theirs is not written again, by a change of another row or by Save, #{@on}",
           c do
        for how <- ["autosave", "save"], mine <- ["<p>Mine first</p>", ""] do
          save(c, content())
          page = open(c, @view)
          post_page(page, typed(@two, mine))
          assert (Enum.at(nob(c), 1) || "") == mine
          render(page)

          post =
            if how == "save",
              do: page |> built(%{@two => mine}) |> Map.delete("_target"),
              else: built(page, Map.put(typed(@three, "<p>Mine</p>"), @two, mine))

          save(c, put_two(with_new(@key), "<p>Theirs</p>"))
          assert render(page) =~ "Theirs"
          EditorPost.hook(page, how, post)
          assert Enum.at(nob(c), 1) == "<p>Theirs</p>", inspect({how, mine})
        end
      end

      @tag canonical: canonical
      test "words a Save has that no post was about are shown, #{@on}", c do
        page = open(c, @view)
        # The page is drawn before the row comes.
        assert render(page) =~ "Ingress Two"
        save(c, with_new(@key))
        assert render(page) =~ "Ingress New"
        post_page(page, typed(@two, "<p>One</p>"))
        assert Enum.at(nob(c), 1) == "<p>One</p>"
        post = page |> built(%{@two => "<p>One two</p>"}) |> Map.delete("_target")
        EditorPost.hook(page, "save", post)
        assert Enum.at(nob(c), 1) == "<p>One</p>"
        assert shown?(page, "One two")
      end

      # The page does not know what was saved while it was away.
      @tag canonical: canonical
      test "what somebody else saved in row two while the page was offline stays when it joins again, #{@on}",
           c do
        for edits <- [%{"doc[probe]" => "again"}, typed(@two, "<p>Mine</p>")],
            how <- ["autosave", "save"] do
          save(c, content())
          page = open(c, @view)
          post = built(page, edits)
          save(c, put_two(with_new(@key), "<p>Theirs</p>"))
          page = reconnected(c, @view, page, "languages", false)
          post = if how == "save", do: Map.delete(post, "_target"), else: post
          EditorPost.hook(page, how, post)
          assert Enum.at(nob(c), 1) == "<p>Theirs</p>", inspect({how, edits})
        end
      end

      @tag canonical: canonical
      test "a text on its way follows its row, and is shown when the row is gone, #{@on}", c do
        page = open(c, @view)
        post = built(page, typed(@two, "<p>typed</p>"))
        save(c, Map.update!(content(), "rows", &[row("New", @key) | &1]))
        assert render(page) =~ "Ingress New"
        EditorPost.hook(page, "autosave", post)
        assert ["<p>Ingress New</p>", "<p>Ingress One</p>", "<p>typed</p>" | _] = nob(c)

        save(c, content())
        page = open(c, @view)
        post = built(page, typed(@two, "<p>typed</p>"))
        save(c, Map.update!(content(), "rows", fn [a, _, d] -> [a, row("New", @key), d] end))
        assert render(page) =~ "Ingress New"
        EditorPost.hook(page, "autosave", post)
        assert nob(c) == ["<p>Ingress One</p>", "<p>Ingress New</p>", "<p>Ingress Three</p>"]
        assert render(page) =~ "typed"
      end
    end
  end

  describe "a page that was open while the server was updated" do
    # The names the editors had before they were named by their row.
    defp former(view) do
      texts = fn i -> if view == :desk, do: "texts[#{i}]", else: "f-doc-texts-#{i}" end

      for {name, _id} <- names(content()), into: %{} do
        [place, lang] = Regex.run(~r/^(.*)\.(nob|eng)$/, name, capture: :all_but_first)

        stem =
          case Regex.run(~r/^doc\[texts\]\[(\d+)\]$/, place) do
            [_, i] -> texts.(i)
            nil -> "intro"
          end

        {name, "bp-rt-wrap-#{stem}-#{lang}"}
      end
    end

    defp names(content) do
      rows = fn at, rows -> for {_, i} <- Enum.with_index(rows), do: "#{at}[#{i}]" end

      outer =
        for f <- ~w(rows bare twins), at <- rows.("doc[#{f}]", content[f]), do: at <> ".intro"

      inner =
        for {row, i} <- Enum.with_index(content["rows"]),
            at <- rows.("doc[rows][#{i}].items", row["items"]),
            do: at <> ".intro"

      texts = rows.("doc[texts]", content["texts"])
      boxes = ["doc[box].intro", "doc[box].deep.intro"]
      for at <- outer ++ inner ++ texts ++ boxes, lang <- ~w(nob eng), do: {"#{at}.#{lang}", nil}
    end

    # Each language editor's wrapper id, by its input's name.
    defp wrappers(page) do
      html = page |> render() |> LazyHTML.from_document()

      for w <- LazyHTML.query(html, ~s(#editor-form [phx-hook="BarkparkFieldBridge"])),
          [name] <- [w |> LazyHTML.query("input[data-lang]") |> LazyHTML.attribute("name")],
          into: %{},
          do: {name, w |> LazyHTML.attribute("id") |> hd()}
    end

    # The page's new socket, as a reconnect mounts it, before the document loads.
    # `ids` is what the page says of how its editors were drawn.
    defp reconnected(c, view, page, ids, stopped?) do
      form = page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")
      attr = &(form |> LazyHTML.attribute(&1) |> List.first())
      form = %{"doc" => attr.("phx-value-_bp_doc"), "gen" => attr.("data-bp-form-gen")}
      form = if ids, do: Map.put(form, "ids", ids), else: form
      params = %{"_mounts" => 1, "_bp_form" => form}

      list = if view == :desk, do: "_desk/#{c.type}", else: c.type
      at = &scoped_studio("/d/#{@dataset}/studio/#{&1}")
      conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => c.token})
      conn = get(conn, at.(list))
      # The server was updated since, or it was not (`OldPageTest`).
      on_exit(fn -> Application.delete_env(:barkpark, OldPage) end)
      if stopped?, do: Application.put_env(:barkpark, OldPage, :next)
      {:ok, new, _html} = live(conn, nil, on_error: :warn)
      Application.delete_env(:barkpark, OldPage)

      :sys.replace_state(new.pid, fn state ->
        if stopped?, do: Process.put({OldPage, :old}, :arriving)
        flags = %{desk_rejoin?: true, editor_rejoined?: true}
        flags = Map.put(flags, :editor_rejoin_form, RejoinForm.from_params(params))
        update_in(state.socket.assigns, &Map.merge(&1, flags))
      end)

      render_patch(new, at.(if(view == :desk, do: "#{list};#{c.id}", else: "#{list}/#{c.id}")))
      render_async(new, 5_000)
      assert has_element?(new, "#editor-form")
      new
    end

    for view <- [:desk, :classic], canonical <- [true, false] do
      @tag canonical: canonical
      test "keeps the editors it drew before they were named by their row, so the words in them can be copied, #{view}, canonical shapes #{canonical}",
           c do
        page = open(c, unquote(view))

        for ids <- ["items", "dialogs", "key", nil] do
          old = reconnected(c, unquote(view), page, ids, true)
          assert has_element?(old, "[data-old-page]"), "the page is stopped"
          assert wrappers(old) == former(unquote(view)), inspect(ids)
        end

        assert stored(c) == content()
      end

      # A row of a list of texts was named by its key, by which copy of it, or by its place.
      @tag canonical: canonical
      test "keeps them in a list of texts where a row has no key or shares one, #{view}, canonical shapes #{canonical}",
           c do
        for more <- [%{}, %{"_key" => "t1"}] do
          save(c, Map.update!(content(), "texts", &(&1 ++ [Map.merge(text("New"), more)])))
          page = open(c, unquote(view))
          ids = c |> reconnected(unquote(view), page, "items", true) |> wrappers()

          for i <- 0..3, lang <- ~w(nob eng) do
            stem = if unquote(view) == :desk, do: "texts[#{i}]", else: "f-doc-texts-#{i}"
            assert ids["doc[texts][#{i}].#{lang}"] == "bp-rt-wrap-#{stem}-#{lang}"
          end
        end
      end

      @tag canonical: canonical
      test "keeps the editors named by their row too, #{view}, canonical shapes #{canonical}",
           c do
        page = open(c, unquote(view))
        ids = page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")
        [ids] = LazyHTML.attribute(ids, "data-bp-rt-ids")

        for stopped? <- [true, false] do
          again = reconnected(c, unquote(view), page, ids, stopped?)
          assert wrappers(again) == wrappers(page)
        end
      end
    end

    # Editors from before do not say which row they were drawn in.
    test "that still saves draws them anew, named by their row", c do
      page = open(c, :desk)
      assert wrappers(reconnected(c, :desk, page, "items", false)) == wrappers(page)
    end
  end

  for view <- [:desk, :classic] do
    test "another editor's text in a row stays, #{view}", c do
      page = open(c, unquote(view))
      theirs = put_in(content(), ["rows", Access.at(1), "intro", "eng"], "<p>Theirs</p>")
      save(c, theirs)
      render(page)

      for word <- ["one", "two"] do
        post_page(page, %{"doc[probe]" => word})
        assert stored(c) == Map.put(theirs, "probe", word)
      end
    end

    test "an editor is drawn anew when its own text was replaced, and only then, #{view}", c do
      page = open(c, unquote(view))
      first = editors(page)
      two = "doc[rows][1].intro.nob"

      # The page's own words, and an edit beside them that left before the
      # first came back: nothing is drawn anew.
      post_page(page, %{two => "<p>Mine</p>"})
      assert editors(page) == first
      post_page(page, %{two => "<p>Mine</p>", "doc[rows][1].title" => "Mine"})
      post_page(page, %{"doc[rows][1].intro.eng" => "<p>Mine too</p>"})
      post_page(page, %{two => "<p>Ingress Two</p>"})
      assert editors(page) == first

      # Another editor's text in one language: that one, and no other.
      theirs = put_in(stored(c), ["rows", Access.at(1), "intro", "nob"], "<p>v2</p>")
      save(c, theirs)
      second = editors(page)
      assert for({name, id} <- second, first[name] != id, do: name) == [two]

      # The row above goes, with nothing else: each editor follows its row.
      save(c, Map.update!(theirs, "rows", &tl/1))
      moved = editors(page)
      assert moved["doc[rows][0].intro.nob"] == second[two]
      assert moved["doc[rows][1].intro.eng"] == second["doc[rows][2].intro.eng"]

      # A row that moves up and gets a new text in one save is drawn anew too.
      save(c, theirs)
      assert editors(page)[two] == second[two]

      both =
        theirs
        |> Map.update!("rows", &tl/1)
        |> put_in(["rows", Access.at(0), "intro", "nob"], "<p>v3</p>")

      save(c, both)
      refute editors(page)["doc[rows][0].intro.nob"] in Map.values(second)
      post_page(page, %{"doc[probe]" => "again"})
      assert stored(c) == Map.put(both, "probe", "again")
    end

    test "an object that held nothing gets another editor's text, and one they emptied stays empty, #{view}",
         c do
      page = open(c, unquote(view))
      before = stored(c)
      refute before["box"]
      first = editors(page)

      theirs = Map.put(before, "box", Map.put(row("Box", nil), "deep", row("Deep", nil)))
      save(c, theirs)
      second = editors(page)
      changed = for {name, id} <- second, first[name] != id, do: name

      assert Enum.sort(changed) ==
               for(at <- ["doc[box].deep", "doc[box]"], l <- ~w(eng nob), do: "#{at}.intro.#{l}")

      post_page(page, %{"doc[probe]" => "again"})
      assert stored(c) == Map.put(theirs, "probe", "again")

      save(c, Map.put(before, "probe", "again"))
      render(page)
      post_page(page, %{"doc[probe]" => "last"})
      refute inspect(stored(c)["box"]) =~ "Ingress"
      assert stored(c)["probe"] == "last"
    end

    test "one person alone: words typed in a list without keys, then Add: saved, no banner, #{view}",
         c do
      for field <- ~w(bare twins texts) do
        page = open(c, unquote(view))
        name = if field == "texts", do: "doc[texts][0].nob", else: "doc[#{field}][0].intro.nob"
        {inputs, owners, drew} = {PageRename.inputs(page), PageRename.owners(page), drew(page)}
        press(page, "doc[#{field}]", "add_row", "")
        # The post was on its way when Add was pressed.
        post_page(page, Map.put(inputs, name, "<p>Mine</p>"), owners, drew)
        row = hd(stored(c)[field])
        assert (row["intro"] || row)["nob"] == "<p>Mine</p>"
        refute render(page) =~ "Your text was in a row"
      end
    end
  end

  describe "changed/4" do
    # The name an editor's id is made of: a row by its key, else by its place.
    defp keyed(form, path), do: CompositeField.outer_keyed_path(path, form, %{})

    test "names each language another hand replaced, a row found by its key" do
      schema = %{fields: fields()}
      old = content()
      assert LanguageRows.changed(schema, old, old) == []

      # A keyed row that moved is itself; one without a key is its place.
      new = Map.update!(old, "rows", fn [a, b, c] -> [c, a, b] end)
      assert LanguageRows.changed(schema, old, new) == []
      new = Map.update!(old, "rows", &tl/1)
      assert LanguageRows.changed(schema, old, new) == []
      new = Map.update!(old, "bare", &tl/1)

      assert Enum.sort(LanguageRows.changed(schema, old, new)) ==
               for(i <- 0..1, lang <- ~w(eng nob), do: "doc[bare][#{i}].intro.#{lang}")

      # A row put at the end leaves the editors before it alone.
      new = Map.update!(old, "bare", &(&1 ++ [row("Four", nil)]))
      assert LanguageRows.changed(schema, old, new) == []

      new = put_in(old, ["rows", Access.at(1), "items", Access.at(0), "intro", "eng"], "<p>x</p>")
      at = keyed(new, "doc[rows][1].items[0]")
      assert LanguageRows.changed(schema, old, new) == [at <> ".intro.eng"]
      # An object that goes from nothing to something, and back.
      new = Map.put(old, "box", %{"deep" => %{"intro" => %{"nob" => "<p>x</p>"}}})
      assert LanguageRows.changed(schema, old, new) == ["doc[box].deep.intro.nob"]
      assert LanguageRows.changed(schema, new, old) == ["doc[box].deep.intro.nob"]
      assert LanguageRows.changed(schema, old, Map.put(old, "box", nil)) == []

      new = put_in(old, ["texts", Access.at(2), "nob"], "<p>x</p>")
      assert LanguageRows.changed(schema, old, new) == [keyed(new, "doc[texts][2]") <> ".nob"]
    end
  end
end
