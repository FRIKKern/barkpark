defmodule BarkparkWeb.Studio.HeldRichTextSaveTest do
  @moduledoc """
  An explicit Save on a held rich text in an object or a row.

  A page that comes back on a new socket posts on a number the socket does
  not know, and A's words are held over the stored text, whoever wrote it:
  most often A's own last autosave. The page shows A's words and the banner
  the stored ones. A Save of that view did nothing, however many times it
  was pressed; only one more key stored A's words. A top-level rich text's
  Save stores them (`UnderLock.top/4`).

  Now the Save stores A's words, read under the lock against the text the
  banner showed. Words another editor saves meanwhile are never written
  over, a refused Save ends nothing, and a hold over a change this socket
  was told of stays until A types on or reloads (`SaveTellsPageTest`, N1).

  Each post is the page's own: its drawn inputs, its owner entries, the
  number bp-rt-remote.js reports and the digest its editor last drew.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import BarkparkWeb.ObjectRichText,
    only: [setup_doc: 1, open: 1, block: 2, eventually: 1, inside: 3, words: 1]

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath

  @moduletag :studio_live

  @event "bp:rt-remote"
  @banner ~s([data-test-id="doc-conflict-banner"])
  @held "Updated by another user"

  # Past every number a socket gives: B typed on what its page shows.
  @newest 9_000_000_000_000_000_000

  # {input name, path, the text at the start}
  @places [
    object: {"doc[meta].rt", ["meta", "rt"], "one two"},
    row: {"doc[meta].rows[0].rt", ["meta", "rows", 0, "rt"], "rowtext"}
  ]

  setup %{conn: conn}, do: setup_doc(conn)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp stored(c, path) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    words(FormPath.get(doc.content, path))
  end

  # The page of `view` as drawn now: its inputs, and its owner entries.
  defp page(view) do
    html = view |> render() |> LazyHTML.from_fragment()

    inputs =
      html
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Map.new(fn node ->
        [name] = LazyHTML.attribute(node, "name")

        case LazyHTML.tag(node) do
          ["textarea"] -> {name, LazyHTML.text(node)}
          _ -> {name, List.first(LazyHTML.attribute(node, "value")) || ""}
        end
      end)

    owners =
      html
      |> LazyHTML.query(~s(#editor-form input[name="_bp_rt_owner[]"]))
      |> Enum.flat_map(&LazyHTML.attribute(&1, "value"))

    %{inputs: inputs, owners: owners}
  end

  # The digest the owner entry of `name` carries: the value it was drawn on.
  defp drew(page, name) do
    Enum.find_value(page.owners, fn entry ->
      case Jason.decode!(entry) do
        [^name, _key, digest | _] -> digest
        _ -> nil
      end
    end)
  end

  # `page` posted through `view` with `text` in the editor `name`.
  defp post(view, how, page, name, text, {seq, digest}, extra \\ %{}) do
    params =
      page.inputs
      |> Map.put(name, text |> List.wrap() |> Enum.map_join(&"<p>#{&1}</p>"))
      |> Map.merge(extra)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{"_bp_rt_owner" => page.owners, "_bp_rt_seen" => ["#{name}|#{seq}"]})
      |> then(&if(digest, do: Map.put(&1, "_bp_rt_drew", ["#{name}|#{digest}"]), else: &1))
      |> then(&if(how == "autosave", do: Map.put(&1, "_target", [name]), else: &1))

    EditorPost.hook(view, how, params)
  end

  # The number of the value `view`'s socket sent the page at mount.
  defp born(view, name) do
    {seq, _value} = assigns(view).editor_rt_born[name]
    seq
  end

  # The view of the hold just made; the page draws it and reports its number.
  defp held_view(view, name) do
    assert_push_event(view, @event, %{values: %{^name => %{held: true} = v}}, 2_000)
    {v.seq, v[:digest]}
  end

  # The words the banner shows as the stored ones.
  defp theirs(view) do
    ~r|class="bp-doc-conflict-theirs" data-version="theirs">([^<]*)<|
    |> Regex.scan(render(view))
    |> Enum.map(&List.last/1)
  end

  defp assert_held(view, words) do
    assert has_element?(view, @banner)
    assert theirs(view) == words
    assert assigns(view).save_status == @held
    refute (assigns(view).flash || %{})["info"] == "Saved"
  end

  defp assert_saved(view) do
    refute has_element?(view, @banner)
    assert assigns(view).save_status == "Saved"
    assert (assigns(view)[:editor_rt_held] || %{}) == %{}
  end

  # A typed "mine", which is stored, and the socket went. `then` runs while
  # A's page is away, and the same page comes back on a new socket. The
  # page, its new socket, and what its editor reports.
  defp back(c, name, path, then \\ fn -> :ok end) do
    a = open(c)
    page = page(a)
    at = {born(a, name), drew(page, name)}

    post(a, "autosave", page, name, "mine", at)
    assert eventually(fn -> stored(c, path) == ["mine"] end)
    then.()

    {page, open(c), at}
  end

  # `back/4`, and A typed on: held over what is stored.
  defp held(c, name, path, then \\ fn -> :ok end) do
    {page, a, at} = back(c, name, path, then)
    post(a, "autosave", page, name, "mine more", at)
    {page, a, held_view(a, name)}
  end

  defp b_types(c, name, path, text) do
    b = open(c)
    post(b, "autosave", page(b), name, text, {@newest, nil})
    assert eventually(fn -> stored(c, path) == [text] end)
  end

  for surface <- [:desk, :studio], {place, {name, path, was}} <- @places do
    @surface surface
    @name name
    @path path
    @was was

    test "#{surface} #{place}: B has not written: one Save stores A's words, a second changes nothing",
         c do
      c = %{c | surface: @surface}
      {page, a, view} = held(c, @name, @path)

      # The stored words are A's own, and the page shows them.
      assert_held(a, ["mine"])
      assert stored(c, @path) == ["mine"]

      for _press <- 1..2 do
        post(a, "save", page, @name, "mine more", view)
        assert stored(c, @path) == ["mine more"]
        assert_saved(a)
      end
    end

    test "#{surface} #{place}: B has not written, Save is the first post: held until the page shows it, then stored",
         c do
      c = %{c | surface: @surface}
      {page, a, at} = back(c, @name, @path)

      # A second press sent before the page has shown the hold is held again.
      for _press <- 1..2 do
        post(a, "save", page, @name, "mine more", at)
        assert stored(c, @path) == ["mine"]
        assert_held(a, ["mine"])
      end

      _first = held_view(a, @name)
      view = held_view(a, @name)

      post(a, "save", page, @name, "mine more", view)
      assert stored(c, @path) == ["mine more"]
      assert_saved(a)
    end

    test "#{surface} #{place}: B wrote while A's page was away: A is shown B's words, then a Save stores A's",
         c do
      c = %{c | surface: @surface}
      {page, a, view} = held(c, @name, @path, fn -> b_types(c, @name, @path, "B1") end)

      assert_held(a, ["B1"])
      assert stored(c, @path) == ["B1"]

      post(a, "save", page, @name, "mine more", view)
      assert stored(c, @path) == ["mine more"]
      assert_saved(a)
    end

    test "#{surface} #{place}: B writes again during the Save: B's words stay and are shown, two Saves or more",
         c do
      c = %{c | surface: @surface}
      {page, a, view} = held(c, @name, @path, fn -> b_types(c, @name, @path, "B1") end)
      assert_held(a, ["B1"])

      b = open(c)
      b_page = page(b)

      inside(
        a,
        fn -> post(b, "autosave", b_page, @name, "B2", {@newest, nil}) end,
        fn -> post(a, "save", page, @name, "mine more", view) end
      )

      assert stored(c, @path) == ["B2"]
      assert_held(a, ["B2"])

      view = held_view(a, @name)
      post(a, "save", page, @name, "mine more", view)
      assert stored(c, @path) == ["B2"]
      assert_held(a, ["B2"])
    end

    test "#{surface} #{place}: B adds a paragraph during the Save: both are stored, and the next Save keeps both",
         c do
      c = %{c | surface: @surface}
      {page, a, view} = held(c, @name, @path)
      b = open(c)
      b_page = page(b)

      inside(
        a,
        fn -> post(b, "autosave", b_page, @name, ["mine", "B para"], {@newest, nil}) end,
        fn -> post(a, "save", page, @name, "mine more", view) end
      )

      assert stored(c, @path) == ["mine more", "B para"]
      assert_saved(a)

      # Pressed again before the page has drawn B's paragraph.
      name = @name
      assert_push_event(a, @event, %{values: %{^name => %{own: true} = own}}, 2_000)
      post(a, "save", page, @name, "mine more", {own.seq - 1, elem(view, 1)})
      assert stored(c, @path) == ["mine more", "B para"]
    end

    test "#{surface} #{place}: a refused Save stores nothing and ends no hold; the next Save stores A's words",
         c do
      c = %{c | surface: @surface}
      {page, a, view} = held(c, @name, @path)

      # Over the title column's 255 characters: the store refuses the Save.
      long = %{"doc[title]" => String.duplicate("x", 300)}
      post(a, "save", page, @name, "mine more", view, long)

      assert stored(c, @path) == ["mine"]
      assert assigns(a).save_status == "Save failed"
      assert has_element?(a, @banner)
      assert theirs(a) == ["mine"]

      post(a, "save", page, @name, "mine more", view)
      assert stored(c, @path) == ["mine more"]
      assert_saved(a)
    end

    test "#{surface} #{place}: a Save that leaves the object out stores nothing there: still held, not Saved",
         c do
      c = %{c | surface: @surface}
      {page, a, view} = held(c, @name, @path)

      # A refused clear in the same object: a Save leaves the object out.
      :sys.replace_state(a.pid, fn state ->
        meta = state.socket.assigns.editor_form["meta"]
        clears = {{c.type, c.id}, %{"meta" => {meta, "why"}}}
        put_in(state.socket.assigns[:editor_refused_clears], clears)
      end)

      post(a, "save", page, @name, "mine more", view)
      assert stored(c, @path) == ["mine"]
      assert_held(a, ["mine"])
    end

    test "#{surface} #{place}: held over B's change A's page was sent: two Saves store nothing and show B's words",
         c do
      c = %{c | surface: @surface}
      {a, b} = {open(c), open(c)}
      page = page(a)
      at = {born(a, @name), drew(page, @name)}

      theirs = String.replace(@was, ~r/.$/, "B")
      post(b, "autosave", page(b), @name, theirs, {@newest, nil})
      name = @name
      assert_push_event(a, @event, %{values: %{^name => %{html: _}}}, 2_000)

      post(a, "autosave", page, @name, @was <> "A", at)
      view = held_view(a, @name)

      for _press <- 1..2 do
        post(a, "save", page, @name, @was <> "A", view)
        assert stored(c, @path) == [theirs]
        assert_held(a, [theirs])
      end

      # The way on the page names: type on.
      post(a, "autosave", page, @name, @was <> "AZ", view)
      assert eventually(fn -> stored(c, @path) == [@was <> "AZ"] end)
    end
  end

  # A row with no `_key` goes by its index: the stored words the hold is
  # over can be another row's, so a Save does not write over them.
  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: a held text in a row with no key: a Save stores nothing and shows the stored words",
         c do
      c = %{c | surface: @surface}
      {name, path, was} = @places[:row]

      store_keyless(c, was)
      a = open(c)
      page = page(a)
      at = {born(a, name), drew(page, name)}
      store_keyless(c, "other")

      a = open(c)
      post(a, "autosave", page, name, "mine more", at)
      view = held_view(a, name)

      post(a, "save", page, name, "mine more", view)
      assert stored(c, path) == ["other"]
      assert_held(a, ["other"])
    end
  end

  defp store_keyless(c, text) do
    meta = %{
      "label" => "l0",
      "rt" => [block("k1", "one two")],
      "rt2" => [block("q1", "second")],
      "rows" => [%{"_type" => "row", "rt" => [block("w1", text)]}]
    }

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{"body" => [block("b1", "body0")], "meta" => meta}
        },
        "production"
      )
  end
end
