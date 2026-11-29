defmodule BarkparkWeb.Studio.RowStringRejoinTest do
  @moduledoc """
  task-3c61d26a746ae8ab. A's socket drops while the server stays up; B
  writes a row's string (through the HTTP API, or a Studio page) while A
  types in it. The new socket's form holds B's note, the page's input A's
  words, and the page reported no number for a row string, so A's next
  post was written over B's with no banner (`TextRejoin` read only
  top-level and object strings).

  A keyed row's string is numbered at birth now (`RemoteValues.born/1`) and
  read by the rejoin rule by its row's `_key` (`TextRejoin.rows/3`). The
  number counts only while the store holds the row at the index the page
  posted it at: B may put a row in front.

  Each post is the old page's own: its drawn inputs with A's words, and
  `_bp_seen` as bp-array-focus.js `onBorn` leaves it after the new
  socket's born push.

  Criterion 2 (top-level strings other than title) is pinned by
  `StringFieldRejoinTest`'s `notes` legs.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @moduletag :studio_live
  @note "doc[rows][0].note"

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      # `of` as a list of members, or as the one member (`SchemaDefinition`).
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :map, do: row, else: [row])
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, note), do: %{"_type" => "row", "_key" => key, "note" => note}
  defp keyless(note), do: %{"_type" => "row", "note" => note}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp notes(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Enum.map(doc.content["rows"], &{&1["_key"], &1["note"]})
  end

  # B's write through the HTTP API: createOrReplace of the draft, with the
  # session's token.
  defp api_store(c, rows) do
    raw = c.conn.private[:plug_session]["api_token"]

    body = %{
      "mutations" => [
        %{
          "createOrReplace" => %{
            "_type" => c.type,
            "_id" => "drafts." <> c.id,
            "title" => "T0",
            "rows" => rows
          }
        }
      ]
    }

    conn =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("content-type", "application/json")
      |> post("/w/default/p/default/v1/data/mutate/production", Jason.encode!(body))

    assert conn.status == 200, conn.resp_body
  end

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"
  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The editor form's inputs as the page draws them, by name.
  defp drawn(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
    |> Map.new(fn node ->
      [name] = LazyHTML.attribute(node, "name")
      {name, List.first(LazyHTML.attribute(node, "value")) || LazyHTML.text(node)}
    end)
  end

  defp join_params(a) do
    form = a |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")
    [doc] = LazyHTML.attribute(form, "phx-value-_bp_doc")
    [gen] = LazyHTML.attribute(form, "data-bp-form-gen")
    %{"_mounts" => 1, "_bp_form" => %{"doc" => doc, "gen" => gen}}
  end

  # A new socket as a rejoin's first patch reads it (`RejoinFormGenTest`).
  defp rejoined(c, surface, params) do
    {:ok, view, _} = live(c.conn, list_path(c, surface), on_error: :warn)

    flags =
      %{editor_rejoined?: true, editor_rejoin_form: RejoinForm.from_params(params)}
      |> Map.merge(if surface == :desk, do: %{desk_rejoin?: true}, else: %{})

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # `_bp_seen` as `onBorn` leaves it: an input showing the pushed value, or
  # none drawn at that name, takes the number; one showing other text 0.
  defp seen(view, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs}, 3_000)

    seqs
    |> Map.new(fn {name, seq} ->
      shown = Map.get(inputs, name)
      {name, if(is_nil(shown) or shown == values[name], do: seq, else: 0)}
    end)
    |> Map.put("v", 2)
    |> Jason.encode!()
  end

  defp a_posts(view, inputs, seen, how, words, at \\ @note) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => seen})

    EditorPost.hook(view, how, params)
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp held?(view), do: assigns(view)[:editor_text_paused] == ["rows"]

  # B's write while A is away: through the API, or from a Studio page.
  defp b_writes(c, a, surface, who, rows) do
    case who do
      :api ->
        GenServer.stop(a.pid, :normal)
        api_store(c, rows)

      :studio ->
        b = tab(c, surface)
        GenServer.stop(a.pid, :normal)
        [%{"note" => note} | _] = rows
        EditorPost.hook(b, "autosave", drawn(b) |> Map.put(@note, note) |> target())
        assert eventually(fn -> notes(c) |> hd() |> elem(1) == note end)
    end
  end

  defp target(params), do: Map.put(params, "_target", [@note])

  # A's page at mount: its inputs, and its join params.
  defp a_page(c, surface, rows) do
    store(c, rows)
    a = tab(c, surface)
    {a, drawn(a), join_params(a)}
  end

  for shape <- [:list, :map],
      surface <- [:desk, :studio],
      how <- ["autosave", "save"],
      who <- [:api, :studio] do
    @surface surface
    @how how

    @tag shape: shape
    test "#{shape}-of #{surface} #{how} #{who}: B writes the row's note while A types in it away: B's kept, A held; typing on stays held, a Save writes A's",
         c do
      {a, inputs, join} = a_page(c, @surface, [row("r1", "n1"), row("r2", "n2")])
      b_writes(c, a, @surface, unquote(who), [row("r1", "nB"), row("r2", "n2")])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @note, "n1 A"))
      a_posts(a2, inputs, seen, @how, "n1 A")

      # On main: "n1 A" written over B's, no banner.
      assert notes(c) == [{"r1", "nB"}, {"r2", "n2"}]
      assert held?(a2)
      assert render(a2) =~ "doc-conflict-banner"
      assert hd(assigns(a2).editor_form["rows"])["note"] == "n1 A"

      # Typing on is held: the page still reports the number it kept.
      a_posts(a2, drawn(a2), seen, "autosave", "n1 AA")
      assert notes(c) == [{"r1", "nB"}, {"r2", "n2"}]
      assert held?(a2)

      a_posts(a2, drawn(a2), seen, "save", "n1 AA")
      assert eventually(fn -> notes(c) == [{"r1", "n1 AA"}, {"r2", "n2"}] end)
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: B puts a row in front and writes A's row's note: A's row held by its key",
         c do
      {a, inputs, join} = a_page(c, @surface, [row("r1", "n1")])
      b_writes(c, a, @surface, :api, [row("r0", "n0"), row("r1", "nB")])

      # The born push numbers index 0 for B's new row: A's input there
      # shows A's words in A's row, and the page draws no input at 1.
      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @note, "n1 A"))
      a_posts(a2, inputs, seen, "autosave", "n1 A")

      assert notes(c) == [{"r0", "n0"}, {"r1", "nB"}]
      assert held?(a2)
      assert Enum.map(assigns(a2).editor_form["rows"], & &1["note"]) == ["n0", "n1 A"]

      # The page now draws A's row at 1, whose number it took: still held.
      a_posts(a2, drawn(a2), seen, "autosave", "n1 AA", "doc[rows][1].note")
      assert notes(c) == [{"r0", "n0"}, {"r1", "nB"}]
      assert held?(a2)

      a_posts(a2, drawn(a2), seen, "save", "n1 AA", "doc[rows][1].note")
      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1 AA"}] end)
    end

    # Control: B's new row in front leaves A's row's note as it was. A's
    # words never land in B's row, and B's row is kept.
    test "#{surface}: B only puts a row in front: B's row keeps its note, A's words reach only A's row",
         c do
      {a, inputs, join} = a_page(c, @surface, [row("r1", "n1")])
      b_writes(c, a, @surface, :api, [row("r0", "n0"), row("r1", "n1")])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @note, "n1 A"))
      a_posts(a2, inputs, seen, "autosave", "n1 A")

      # Held: this page holds no digest for the row (`seen/2` models none),
      # and its number at 0 is B's row's, so nothing says A was shown its
      # row's note. A spare banner, never A's words in r0. A page with the
      # row's digest is written (`RowConfirmedDigestTest`,
      # task-cdaec859d77b6f38).
      assert notes(c) == [{"r0", "n0"}, {"r1", "n1"}]
      assert held?(a2)
      assert Enum.map(assigns(a2).editor_form["rows"], & &1["note"]) == ["n0", "n1 A"]

      a_posts(a2, drawn(a2), seen, "save", "n1 A", "doc[rows][1].note")
      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1 A"}] end)
    end

    test "#{surface}: a plain reconnect, the row shows B's note: typing saves, no banner", c do
      {a, _inputs, join} = a_page(c, @surface, [row("r1", "n1"), row("r2", "n2")])
      b_writes(c, a, @surface, :api, [row("r1", "nB"), row("r2", "n2")])

      a2 = rejoined(c, @surface, join)
      shown = drawn(a2)
      seen = seen(a2, shown)
      a_posts(a2, shown, seen, "autosave", "nB X")

      assert eventually(fn -> notes(c) == [{"r1", "nB X"}, {"r2", "n2"}] end)
      refute held?(a2)
      refute render(a2) =~ "doc-conflict-banner"
    end

    test "#{surface}: the page rejoins and posts B's note back: nothing held", c do
      {a, inputs, join} = a_page(c, @surface, [row("r1", "n1"), row("r2", "n2")])
      b_writes(c, a, @surface, :api, [row("r1", "nB"), row("r2", "n2")])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @note, "nB"))
      a_posts(a2, inputs, seen, "autosave", "nB")

      assert notes(c) == [{"r1", "nB"}, {"r2", "n2"}]
      refute held?(a2)
    end

    # Keyless rows are not read: B can swap them and keep their count, and
    # a hold by index would keep A's words in B's row.
    test "#{surface}: B swaps two keyless rows while A types in one: no rejoin hold, as before",
         c do
      {a, inputs, join} = a_page(c, @surface, [keyless("n1"), keyless("n2")])
      b_writes(c, a, @surface, :api, [keyless("n2"), keyless("n1")])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @note, "n1 A"))
      a_posts(a2, inputs, seen, "autosave", "n1 A")

      refute held?(a2)

      refute Enum.any?(
               Map.values(assigns(a2)[:editor_held_paths] || %{}),
               &match?(["rows" | _], &1)
             )
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    # #29476 review: the first row of a `_key` held twice was read for both.
    # A row whose `_key` is not unique is left out, as a keyless row is.
    for typed <- [0, 1] do
      @typed typed
      test "#{surface}: two rows share a _key, A types in row #{typed}: no row takes the other's note",
           c do
        {a, inputs, join} = a_page(c, @surface, [row("r1", "a"), row("r1", "b")])
        b_writes(c, a, @surface, :api, [row("r1", "aB"), row("r1", "bB")])

        a2 = rejoined(c, @surface, join)
        at = "doc[rows][#{@typed}].note"
        words = Enum.at(["a A", "b A"], @typed)
        seen = seen(a2, Map.put(inputs, at, words))
        a_posts(a2, inputs, seen, "autosave", words, at)

        other = Enum.at(notes(c), 1 - @typed)
        refute other == Enum.at([{"r1", "aB"}, {"r1", "bB"}], @typed)
        refute held?(a2)
      end
    end

    # #29476 review P6/P6c/P6d: a live socket, no rejoin. B puts a row in
    # front of A's, or takes one out, while A's post is on its way.
    test "#{surface} live: B puts a row in front while A's post is on its way: A's words in A's row, no hold",
         c do
      {a, inputs, _join} = a_page(c, @surface, [row("r1", "n1")])
      seen = seen(a, inputs)
      api_store(c, [row("r0", "n0"), row("r1", "n1")])
      assert eventually(fn -> render(a) && length(assigns(a).editor_form["rows"]) == 2 end)

      a_posts(a, inputs, seen, "autosave", "n1 A")

      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1 A"}] end)
      refute held?(a)
    end

    test "#{surface} live: B takes out the row in front while A's post is on its way: no hold",
         c do
      {a, inputs, _join} = a_page(c, @surface, [row("r0", "n0"), row("r1", "n1")])
      seen = seen(a, inputs)
      api_store(c, [row("r1", "n1")])
      assert eventually(fn -> render(a) && length(assigns(a).editor_form["rows"]) == 1 end)

      a_posts(a, inputs, seen, "autosave", "n1 A", "doc[rows][1].note")

      assert eventually(fn -> {"r1", "n1 A"} in notes(c) end)
      refute {"r0", "n1 A"} in notes(c)
      refute held?(a)
    end

    test "#{surface} live: B puts a row in front and writes A's row: held, B's note kept", c do
      {a, inputs, _join} = a_page(c, @surface, [row("r1", "n1")])
      seen = seen(a, inputs)
      api_store(c, [row("r0", "n0"), row("r1", "nB")])
      assert eventually(fn -> render(a) && length(assigns(a).editor_form["rows"]) == 2 end)

      a_posts(a, inputs, seen, "autosave", "n1 A")

      assert notes(c) == [{"r0", "n0"}, {"r1", "nB"}]
      assert held?(a)
    end

    # #29476 review P2d: B moves the rows and writes r2. The revision store
    # is asked for A's stale r2 note by r2's `_key`, not its index.
    test "#{surface}: B moves the rows and writes both; A types in r1, then Saves: B's r2 kept",
         c do
      {a, inputs, join} = a_page(c, @surface, [row("r1", "n1"), row("r2", "n2")])
      b_writes(c, a, @surface, :api, [row("r2", "n2B"), row("r1", "nB")])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @note, "n1 A"))
      a_posts(a2, inputs, seen, "autosave", "n1 A")
      assert notes(c) == [{"r2", "n2B"}, {"r1", "nB"}]

      a_posts(a2, drawn(a2), seen, "save", "n1 AA", "doc[rows][1].note")
      assert eventually(fn -> notes(c) == [{"r2", "n2B"}, {"r1", "n1 AA"}] end)
    end
  end
end
