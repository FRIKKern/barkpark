defmodule BarkparkWeb.Studio.RejoinWordsTest do
  @moduledoc """
  Words written while the connection was down, posted one field at a time when
  it is back (`RejoinWords`, task-39a0fec32d005c71): the field is written or
  held as a post of it is, and nothing else in the post is read.

  Each post is the old page's own: every input as it drew it before the drop,
  with A's words, its numbers and digests. B saved while A was away.
  `rejoin_words_browser_test.exs` has it in Chrome.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [block: 2, eventually: 1, words: 1]
  import BarkparkWeb.RowRejoinPage, except: [store: 2]

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RejoinWords

  @moduletag :studio_live
  @one "doc[rows][0].note"
  @two "doc[rows][1].note"
  @rich "doc[rows][0].rt"

  setup %{conn: conn} do
    c = setup_rows(conn, :list)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "W", "visibility" => "public", "fields" => fields()},
        "production"
      )

    store(c, content())
    c
  end

  defp field(name, type, more \\ %{}),
    do: Map.merge(%{"name" => name, "title" => name, "type" => type}, more)

  defp fields do
    rich = %{"languages" => ["en", "nb"], "format" => "rich"}

    row =
      field("row", "composite", %{
        "fields" => [
          field("note", "string"),
          field("rt", "richText"),
          field("day", "date"),
          field("pair", "localizedText", rich)
        ]
      })

    [
      field("title", "string"),
      field("intro", "text"),
      field("body", "richText"),
      field("blurb", "localizedText", %{"languages" => ["en"], "format" => "rich"}),
      field("day", "date"),
      field("count", "number"),
      field("mail", "email"),
      field("lang", "localizedText", %{"languages" => ["en", "nb"], "format" => "plain"}),
      field("pair", "localizedText", rich),
      field("solo", "localizedText", %{"languages" => ["en"], "format" => "plain"}),
      field("meta", "composite", %{
        "fields" => [
          field("lang", "localizedText", %{"languages" => ["en", "nb"], "format" => "plain"}),
          field("pair", "localizedText", rich),
          field("size", "number")
        ]
      }),
      field("words", "arrayOf", %{"of" => %{"type" => "string"}}),
      field("rows", "arrayOf", %{"of" => [row]})
    ]
  end

  defp content(changes \\ %{}) do
    Map.merge(
      %{
        "intro" => "i0",
        "blurb" => %{"en" => "<p>l0</p>"},
        "count" => 1,
        "mail" => "a@x.example",
        "lang" => %{"en" => "e0", "nb" => "b0"},
        "pair" => %{"en" => "<p>p0</p>", "nb" => "<p>q0</p>"},
        "solo" => %{"en" => "s0"},
        "meta" => %{
          "lang" => %{"en" => "m0", "nb" => "o0"},
          "pair" => %{"en" => "<p>r0</p>", "nb" => "<p>s0</p>"},
          "size" => 1
        },
        "words" => ["w0", "w1"],
        "rows" => [row("r1", "n1", "one"), row("r2", "n2", "two")]
      },
      changes
    )
  end

  defp row(key, note, text),
    do: %{"_type" => "row", "_key" => key, "note" => note, "rt" => [block("b" <> key, text)]}

  defp store(c, content) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Map.put(doc.content, "title", doc.title)
  end

  defp texts(c), do: Enum.map(stored(c)["rows"], &{&1["_key"], &1["note"], words(&1["rt"])})

  # A's page as it keeps itself through the drop: its inputs, the numbers and
  # digests it was sent (bp-array-focus.js, bp-rt-remote.js), its owner entries.
  defp page(c, surface) do
    a = tab(c, surface)
    [_, drawn_seen] = Regex.run(~r/name="_bp_seen"[^>]*value="([^"]*)"/, render(a))
    drawn_seen = drawn_seen |> String.replace("&quot;", ~s(")) |> Jason.decode!()
    assert_push_event(a, "bp:form-born", %{seqs: seqs, oks: oks}, 3_000)
    assert_push_event(a, "bp:rt-remote", %{values: %{@rich => %{seq: seq}}}, 3_000)

    owners =
      for [_, entry] <- Regex.scan(~r/name="_bp_rt_owner\[\]" value="([^"]*)"/, render(a)),
          do: String.replace(entry, "&quot;", ~s("))

    said =
      for entry <- owners, [name, _key, digest | _] = Jason.decode!(entry), do: {name, digest}

    marks = %{
      "_bp_seen" =>
        drawn_seen
        |> Map.merge(seqs)
        |> Map.merge(%{"v" => 2, "ok" => Map.merge(drawn_seen["ok"] || %{}, oks)})
        |> Jason.encode!(),
      "_bp_rt_owner" => owners,
      "_bp_rt_seen" => for({name, _} <- said, do: "#{name}|#{seq}"),
      "_bp_rt_drew" => for({name, digest} <- said, do: "#{name}|#{digest}")
    }

    {a, drawn(a), marks}
  end

  # The line drops, B saves `theirs`, and A's page joins again.
  defp away(c, surface, theirs) do
    {a, inputs, marks} = page(c, surface)
    join = join_params(a)
    GenServer.stop(a.pid, :normal)
    store(c, theirs)
    {rejoined(c, surface, join), inputs, marks}
  end

  # The page's post of the field `name` alone: the whole form rides along.
  defp send_alone(view, inputs, marks, name) do
    target =
      case Regex.run(~r/^doc\[([^\]]+)\]$/, name) do
        [_, key] -> ["doc", key]
        nil -> listed(name)
      end

    params =
      inputs
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(marks)
      |> Map.merge(%{"_target" => target, "_bp_only" => "1"})

    EditorPost.hook(view, "autosave", params)
  end

  # `doc[words][1]` reaches the server split, `doc[rows][1].note` whole.
  defp listed(name) do
    case Regex.run(~r/^doc\[([^\]]+)\]\[(\d+)\]$/, name) do
      [_, key, i] -> ["doc", key, i]
      nil -> [name]
    end
  end

  defp conflict?(view), do: assigns(view)[:doc_conflict] == true

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: what B saved meanwhile in the fields A left alone is kept", c do
      theirs =
        content(%{
          "blurb" => %{"en" => "<p>B's words</p>"},
          "rows" => [row("r1", "n1", "one"), row("r2", "nB", "two B")]
        })

      {a, inputs, marks} = away(c, @surface, theirs)
      # The page still has its old texts, and one of them in every post.
      assert inputs["doc[blurb].en"] =~ "l0"

      inputs =
        Map.merge(inputs, %{"doc[title]" => "T0 A", @one => "n1 A", @rich => "<p>one A</p>"})

      for name <- ["doc[title]", @one, @rich], do: send_alone(a, inputs, marks, name)

      assert stored(c)["title"] == "T0 A"
      assert texts(c) == [{"r1", "n1 A", ["one A"]}, {"r2", "nB", ["two B"]}]
      assert stored(c)["blurb"] == theirs["blurb"]
      assert stored(c)["intro"] == "i0"
      refute conflict?(a)
    end

    # Either may come first: a hold stays through the next field's save, and a
    # save confirms no other field, so the next one is still read as typed on
    # what A saw.
    for {first, second} <- [{@one, @two}, {@two, @one}] do
      @first first
      @second second

      test "#{surface}: #{first}, then #{second}: the one B saved too is held, the other stored",
           c do
        theirs = content(%{"rows" => [row("r1", "nB", "one"), row("r2", "n2", "two")]})
        {a, inputs, marks} = away(c, @surface, theirs)
        inputs = Map.merge(inputs, %{@one => "n1 A", @two => "n2 A"})
        for name <- [@first, @second], do: send_alone(a, inputs, marks, name)

        assert texts(c) == [{"r1", "nB", ["one"]}, {"r2", "n2 A", ["two"]}]
        assert conflict?(a)
        assert held?(a)
        assert Enum.map(assigns(a).editor_form["rows"], & &1["note"]) == ["n1 A", "n2 A"]

        assert_push_event(a, "bp:form-confirmed", %{oks: oks}, 3_000)
        assert Map.keys(oks) == [@two]
      end
    end

    test "#{surface}: a rich text B saved too is held, and A's words are in the form", c do
      theirs = content(%{"rows" => [row("r1", "n1", "one B"), row("r2", "n2", "two")]})
      {a, inputs, marks} = away(c, @surface, theirs)
      inputs = Map.merge(inputs, %{@rich => "<p>one A</p>", @two => "n2 A"})
      for name <- [@rich, @two], do: send_alone(a, inputs, marks, name)

      assert texts(c) == [{"r1", "n1", ["one B"]}, {"r2", "n2 A", ["two"]}]
      assert conflict?(a)
      assert Map.has_key?(assigns(a).editor_rt_held, @rich)
      assert inspect(hd(assigns(a).editor_form["rows"])["rt"]) =~ "one A"
    end

    # The server cannot tell whether B changed these too: they are written, and
    # nothing beside them.
    test "#{surface}: a number, a date, an address, a language and a word of a list, each alone",
         c do
      theirs =
        content(%{
          "intro" => "iB",
          "lang" => %{"en" => "e0", "nb" => "bB"},
          "words" => ["wB", "w1"],
          "rows" => [row("r1", "nB", "one"), row("r2", "n2", "two B")]
        })

      {a, inputs, marks} = away(c, @surface, theirs)

      mine = %{
        "doc[title]" => "T0 A",
        "doc[count]" => "7",
        "doc[day]" => "2026-02-03",
        "doc[mail]" => "b@x.example",
        "doc[lang].en" => "e0 A",
        "doc[words][1]" => "w1 A"
      }

      for {name, _} <- mine, do: assert(is_map_key(inputs, name), name)
      for {name, _} <- mine, do: send_alone(a, Map.merge(inputs, mine), marks, name)

      now = stored(c)
      assert {now["title"], now["count"], now["day"]} == {"T0 A", 7, "2026-02-03"}
      assert now["mail"] == "b@x.example"
      assert now["lang"] == %{"en" => "e0 A", "nb" => "bB"}
      assert now["words"] == ["wB", "w1 A"]
      assert now["intro"] == "iB"
      assert texts(c) == [{"r1", "nB", ["one"]}, {"r2", "n2", ["two B"]}]
    end

    test "#{surface}: a text emptied while away is stored empty, in its own row", c do
      theirs = content(%{"rows" => [row("r2", "n2", "two")]})
      {a, inputs, marks} = away(c, @surface, theirs)
      send_alone(a, Map.put(inputs, @two, ""), marks, @two)
      assert [{"r2", note, ["two"]}] = texts(c)
      assert note in ["", nil]
    end

    # The desk takes an emptied language out of the text, the old Studio stores
    # it as "". Either way the old words are not what is stored.
    for {what, name, path} <- [
          {"one of two languages", "doc[lang].en", ["lang"]},
          {"one of two formatted languages", "doc[pair].en", ["pair"]},
          {"the only language", "doc[solo].en", ["solo"]},
          {"the only formatted language", "doc[blurb].en", ["blurb"]},
          {"a language in an object", "doc[meta].lang.en", ["meta", "lang"]},
          {"a formatted language in an object", "doc[meta].pair.en", ["meta", "pair"]}
        ] do
      @name name
      @path path

      test "#{surface}: #{what} emptied while away is stored empty, and nothing beside it", c do
        theirs =
          content(%{
            "intro" => "iB",
            "lang" => %{"en" => "e0", "nb" => "bB"},
            "pair" => %{"en" => "<p>p0</p>", "nb" => "<p>qB</p>"},
            "meta" => %{
              "lang" => %{"en" => "m0", "nb" => "oB"},
              "pair" => %{"en" => "<p>r0</p>", "nb" => "<p>sB</p>"},
              "size" => 2
            }
          })

        {a, inputs, marks} = away(c, @surface, theirs)
        send_alone(a, Map.put(inputs, @name, ""), marks, @name)

        now = stored(c)
        # The desk takes the whole field off with its last language.
        left = get_in(now, @path) || %{}
        assert left["en"] in ["", nil]
        assert left["nb"] == get_in(theirs, @path ++ ["nb"])
        assert now["meta"]["size"] == 2

        for key <- ~w(intro count blurb lang pair solo meta words) -- @path,
            do: assert(now[key] == theirs[key], key)
      end
    end

    # The page sends it only when nobody else has written there.
    for {what, mine} <- [{"written", "<p>t0 A</p>"}, {"emptied", ""}] do
      @mine mine

      test "#{surface}: a formatted language in a row, #{what} while away: that one alone", c do
        name = "doc[rows][0].pair.en"
        pair = &Map.put(&1, "pair", %{"en" => "<p>t0</p>", "nb" => &2})
        store(c, content(%{"rows" => [pair.(row("r1", "n1", "one"), "<p>u0</p>")]}))

        theirs =
          content(%{
            "intro" => "iB",
            "rows" => [pair.(row("r1", "nB", "one"), "<p>uB</p>"), row("r2", "n2", "two")]
          })

        {a, inputs, marks} = away(c, @surface, theirs)
        assert inputs[name] =~ "t0"
        send_alone(a, Map.put(inputs, name, @mine), marks, name)

        left = hd(stored(c)["rows"])["pair"]
        if @mine == "", do: assert(left["en"] in ["", nil]), else: assert(left["en"] =~ "t0 A")
        assert left["nb"] == "<p>uB</p>"
        assert texts(c) == [{"r1", "nB", ["one"]}, {"r2", "n2", ["two"]}]
        assert stored(c)["intro"] == "iB"
      end
    end

    test "#{surface}: the form names the fields to the page", c do
      a = tab(c, @surface)
      [_, names] = Regex.run(~r/data-bp-words="([^"]*)"/, render(a))

      assert names |> String.replace("&quot;", ~s(")) |> Jason.decode!() ==
               ["doc[body]", "doc[intro]", "doc[rows][].note", "doc[title]"]
    end

    # The page reads from it whether the document was saved while the line was
    # down, also when a field holds the same as before.
    test "#{surface}: the form carries the document's revision, another after each save", c do
      first = drawn_rev(c, @surface)
      store(c, content(%{"count" => 2}))
      second = drawn_rev(c, @surface)
      store(c, content())
      assert length(Enum.uniq([first, second, drawn_rev(c, @surface)])) == 3
    end

    # Somebody else saved while the line was up. When it is back after a drop, and
    # nobody saved meanwhile, the form is to carry the revision it had.
    test "#{surface}: an open page carries the revision of another's save, as a rejoin does", c do
      {a, inputs, marks} = page(c, @surface)
      send_alone(a, Map.put(inputs, "doc[title]", "T0 A"), marks, "doc[title]")
      own = stored_rev(c)
      assert page_rev(a) == own

      store(c, content(%{"count" => 2}))
      assert stored_rev(c) != own
      assert eventually(fn -> page_rev(a) == stored_rev(c) end)

      {join, shown} = {join_params(a), page_rev(a)}
      GenServer.stop(a.pid, :normal)
      assert page_rev(rejoined(c, @surface, join)) == shown
    end

    # With nothing unsaved the Studio reads the document anew at another's save
    # (`Lifecycle.document_changed/2`). With a field that was refused it does not, and
    # the desk never does.
    test "#{surface}: with a refused field, an open page carries the revision of another's save",
         c do
      {a, inputs, marks} = page(c, @surface)
      own = page_rev(a)
      long = String.duplicate("x", 300)
      send_alone(a, Map.put(inputs, "doc[title]", long), marks, "doc[title]")
      assert assigns(a)[:editor_dirty], "the title was to be refused, and held"
      assert {page_rev(a), stored_rev(c)} == {own, own}

      store(c, content(%{"count" => 2}))
      assert stored_rev(c) != own
      assert eventually(fn -> page_rev(a) == stored_rev(c) end)

      {join, shown} = {join_params(a), page_rev(a)}
      GenServer.stop(a.pid, :normal)
      assert page_rev(rejoined(c, @surface, join)) == shown
    end
  end

  defp drawn_rev(c, surface) do
    rev = page_rev(tab(c, surface))
    assert rev == stored_rev(c)
    rev
  end

  defp page_rev(view) do
    [_, rev] = Regex.run(~r/<form[^>]*\sdata-bp-rev="([^"]+)"/, render(view))
    rev
  end

  defp stored_rev(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    doc.rev
  end

  test "the fields the server can tell about, and no other" do
    row =
      field("row", "composite", %{
        "fields" => [
          field("note", "string"),
          field("same", "string"),
          field("rt", "richText"),
          field("in", "composite", %{"fields" => [field("deep", "text")]}),
          field("items", "arrayOf", %{
            "of" => [field("item", "composite", %{"fields" => [field("label", "string")]})]
          })
        ]
      })

    other = field("other", "composite", %{"fields" => [field("same", "number")]})
    list = &field(&1, "arrayOf", %{"of" => [row, other]})

    schema = %{
      fields: [
        field("intro", "text"),
        field("body", "richText"),
        field("canvas", "richText", %{"editor" => "blocks"}),
        field("kind", "string", %{"options" => %{"list" => ["a", "b"]}}),
        field("lang", "localizedText", %{"format" => "plain"}),
        field("tags", "arrayOf", %{"of" => %{"type" => "string"}}),
        # A list in an object at the top is not read by the rejoin (`RowPath`).
        field("meta", "composite", %{"fields" => [field("label", "string"), list.("rows")]}),
        list.("rows")
        | for(type <- ~w(slug url email number date datetime codelist), do: field(type, type))
      ]
    }

    assert RejoinWords.names(schema) == [
             "doc[body]",
             "doc[intro]",
             "doc[meta].label",
             "doc[rows][].in.deep",
             "doc[rows][].items[].label",
             "doc[rows][].note",
             "doc[title]"
           ]

    assert RejoinWords.names(nil) == []
  end
end
