defmodule BarkparkWeb.Studio.KeylessRowTwoAddsFrontTest do
  @moduledoc """
  task-b332cfec4d58193e (#29336 review, DB). B adds two empty keyless rows
  in front, in two saves. A's page still draws its old row 0 (alpha) at
  index 0, now row 2. `KeylessShift` counted a move only when the save
  that gave row j A's draw also gave row i a value, but the second add
  moved alpha from row 1 to row 2 while row 0 got its value in the first:
  A's words were written into B's empty row 0 with no banner. The move is
  followed back through the rows the draw was at, save by save.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias BarkparkWeb.Components.Fields.CompositeField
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
  defp empty_it, do: %{"_type" => "item", "rt" => []}

  defp put_items(c, items) do
    sections = [%{"_type" => "section", "_key" => "s1", "items" => items}]

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => sections}},
        "production"
      )
  end

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp items_words(content),
    do: Enum.map(hd(content["sections"] || [%{}])["items"] || [], &words(&1["rt"]))

  defp page_owners(view) do
    ~r/name="_bp_rt_owner\[\]" value="([^"]*)"/
    |> Regex.scan(render(view))
    |> Enum.map(fn [_, v] -> String.replace(v, "&quot;", "\"") end)
  end

  defp b_saves(c, a, items) do
    put_items(c, items)
    want = Enum.map(items, &words(&1["rt"]))

    assert eventually(fn -> items_words(form(a)) == want end),
           "A's socket did not take B's save: no test"
  end

  # A's post as its page sends it: the keyless items' HTML by the index the
  # page drew them at, with its owner entries. `seqs`: the seen number per
  # input name (`drain/1`), else 0.
  defp autosave(a, htmls, owners, seen, seqs) do
    %{editor_doc: d, dataset: ds} = :sys.get_state(a.pid).socket.assigns

    params =
      htmls
      |> Enum.with_index()
      |> Enum.flat_map(fn {html, i} ->
        [
          {"doc[sections][0].items[#{i}]._type", "item"},
          {"doc[sections][0].items[#{i}].rt", html}
        ]
      end)
      |> Map.new()
      |> Map.merge(%{
        "doc[title]" => "T0",
        "doc[sections][0]._type" => "section",
        "doc[sections][0]._key" => "s1"
      })
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_bp_doc" => PostIdentity.value(ds, d.type, d.doc_id),
        "_target" => ["doc[sections][0].items[0].rt"],
        "_bp_rt_owner" => owners
      })

    params =
      if seen,
        do:
          Map.put(
            params,
            "_bp_rt_seen",
            for(
              i <- 0..(length(htmls) - 1),
              n = "doc[sections][0].items[#{i}].rt",
              do: "#{n}|#{Map.get(seqs, n, 0)}"
            )
          ),
        else: params

    render_hook(a, "autosave", params)
  end

  # Every bp:rt-remote push so far: the last number per input name.
  defp drain(a, acc \\ %{}) do
    {ref, _, _} = a.proxy

    receive do
      {^ref, {:push_event, "bp:rt-remote", %{values: v}}} ->
        drain(
          a,
          Enum.reduce(v, acc, fn {n, %{seq: s}}, m -> Map.update(m, n, s, &max(&1, s)) end)
        )
    after
      200 -> acc
    end
  end

  defp held(a), do: Map.keys(:sys.get_state(a.pid).socket.assigns[:editor_rt_held] || %{})

  # The owner entry a real page holds for index i after it drew there: in
  # the ignored wrapper, so it stays until a remount.
  defp own(owners, i), do: Enum.find(owners, &String.contains?(&1, "items[#{i}].rt"))

  # The entry a page re-rendered draws at index i for `value`.
  defp entry(i, value, like) do
    [_n, k, _d | rest] = Jason.decode!(like)

    Jason.encode!([
      "doc[sections][0].items[#{i}].rt",
      k,
      CompositeField.drawn_digest(value) | rest
    ])
  end

  # B's empty rows, kept (an empty rich text reads as nil or []).
  defp empties?(words, n), do: Enum.take(words, n) |> Enum.all?(&(&1 in [nil, []]))

  for surface <- [:desk, :studio], seen <- [false, true] do
    @surface surface
    @seen seen
    @tag_name "#{surface}#{if seen, do: " seen", else: ""}"
    @rows ["doc[sections][0].items[1].rt", "doc[sections][0].items[2].rt"]

    test "#{@tag_name} DB: B adds two empty rows in front, in two saves; A (stale alpha) types in row 0: held",
         c do
      put_items(c, [it("alpha")])
      a = tab(c, @surface)
      o = page_owners(a)
      b_saves(c, a, [empty_it(), it("alpha")])
      b_saves(c, a, [empty_it(), empty_it(), it("alpha")])
      q = drain(a)
      owners = [own(o, 0), entry(1, [], own(o, 0)), entry(2, it("alpha")["rt"], own(o, 0))]

      html =
        autosave(
          a,
          ["<p>alpha</p><p>new A</p>", "", "<p>alpha</p>"],
          owners,
          @seen,
          Map.take(q, @rows)
        )

      # Before: [["new A"], [], ["alpha"]], no banner.
      words = items_words(stored(c))

      assert length(words) == 3 and empties?(words, 2) and List.last(words) == ["alpha"],
             "A's words were written into B's row: #{inspect(words)}"

      assert held(a) != []
      assert html =~ "doc-conflict-banner"
    end

    test "#{@tag_name} DB3: B adds three empty rows in front, in three saves; A (stale alpha) types in row 0: held",
         c do
      put_items(c, [it("alpha")])
      a = tab(c, @surface)
      o = page_owners(a)
      b_saves(c, a, [empty_it(), it("alpha")])
      b_saves(c, a, [empty_it(), empty_it(), it("alpha")])
      b_saves(c, a, [empty_it(), empty_it(), empty_it(), it("alpha")])
      q = drain(a)

      owners =
        [own(o, 0), entry(1, [], own(o, 0)), entry(2, [], own(o, 0))] ++
          [entry(3, it("alpha")["rt"], own(o, 0))]

      autosave(
        a,
        ["<p>alpha</p><p>new A</p>", "", "", "<p>alpha</p>"],
        owners,
        @seen,
        Map.take(q, @rows ++ ["doc[sections][0].items[3].rt"])
      )

      words = items_words(stored(c))

      assert length(words) == 4 and empties?(words, 3) and List.last(words) == ["alpha"],
             "A's words were written into B's row: #{inspect(words)}"

      assert held(a) != []
    end

    test "#{@tag_name} DBT: B adds two empty rows in front, then types zed B in row 0; A (stale alpha) types in row 0: held",
         c do
      put_items(c, [it("alpha")])
      a = tab(c, @surface)
      o = page_owners(a)
      b_saves(c, a, [empty_it(), it("alpha")])
      b_saves(c, a, [empty_it(), empty_it(), it("alpha")])
      b_saves(c, a, [it("zed B"), empty_it(), it("alpha")])
      q = drain(a)
      owners = [own(o, 0), entry(1, [], own(o, 0)), entry(2, it("alpha")["rt"], own(o, 0))]

      autosave(
        a,
        ["<p>alpha</p><p>new A</p>", "", "<p>alpha</p>"],
        owners,
        @seen,
        Map.take(q, @rows)
      )

      words = items_words(stored(c))

      assert hd(words) == ["zed B"] and List.last(words) == ["alpha"],
             "A's words were merged into B's row: #{inspect(words)}"

      assert held(a) != []
    end

    # Controls: no move, written as on main.
    test "#{@tag_name} control DB2: B adds two empty rows at the end; A types in row 0: written",
         c do
      put_items(c, [it("alpha")])
      a = tab(c, @surface)
      o = page_owners(a)
      b_saves(c, a, [it("alpha"), empty_it()])
      b_saves(c, a, [it("alpha"), empty_it(), empty_it()])
      q = drain(a)
      owners = o ++ [entry(1, [], own(o, 0)), entry(2, [], own(o, 0))]

      autosave(a, ["<p>alpha A</p>", "", ""], owners, @seen, q)

      words = items_words(stored(c))
      assert hd(words) == ["alpha A"] and length(words) == 3
      assert held(a) == []
    end

    test "#{@tag_name} control: B adds two empty rows in front; A types in row 2 on its fresh alpha draw: written",
         c do
      put_items(c, [it("alpha")])
      a = tab(c, @surface)
      o = page_owners(a)
      b_saves(c, a, [empty_it(), it("alpha")])
      b_saves(c, a, [empty_it(), empty_it(), it("alpha")])
      q = drain(a)
      owners = [own(o, 0), entry(1, [], own(o, 0)), entry(2, it("alpha")["rt"], own(o, 0))]

      autosave(a, ["<p>alpha</p>", "", "<p>alpha A</p>"], owners, @seen, Map.take(q, @rows))

      words = items_words(stored(c))
      assert List.last(words) == ["alpha A"] and empties?(words, 2)
      assert held(a) == []
    end

    # A's idle row 0 took B's pushes (its seen is the last number): A types
    # on B's empty row, not on its old draw (#29336 review, PU1).
    if seen do
      test "#{@tag_name} control: B adds two empty rows in front; A's row 0 took them; A types a1 there: written",
           c do
        put_items(c, [it("alpha")])
        a = tab(c, @surface)
        o = page_owners(a)
        b_saves(c, a, [empty_it(), it("alpha")])
        b_saves(c, a, [empty_it(), empty_it(), it("alpha")])
        q = drain(a)
        owners = [own(o, 0), entry(1, [], own(o, 0)), entry(2, it("alpha")["rt"], own(o, 0))]

        autosave(a, ["<p>a1</p>", "", "<p>alpha</p>"], owners, @seen, q)

        words = items_words(stored(c))
        assert hd(words) == ["a1"] and List.last(words) == ["alpha"], inspect(words)
        assert held(a) == []
      end
    end
  end
end
