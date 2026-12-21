defmodule BarkparkWeb.Studio.SharedKeyEditorLeftTest do
  @moduledoc """
  task-e20451ac7538b5ce (follow-up of task-11d684cdb7f6fdaa). Rows that
  share a `_key` are told apart in the rich text ids by which copy of the
  key each row is (`CompositeField.row_token/3`).

  Drop-before: A types in the second copy; inside A's 500 ms debounce B
  drops the first. A's row is the first copy now, the page keeps the
  dropped row's editor there, and A's is removed. LiveView drops a
  debounced change whose input has left the page, so A's last words were
  gone with no banner. Which remaining copy is A's cannot be told on the
  server when the copies hold the same text, so nothing is guessed: the
  page reads the form before the patch and, when A's editor left, posts that
  reading (`_bp_left`, bp-rt-leaving.js, `LeftPost`). It is read as a post
  of the page before B's save, and A's words are kept.

  Swap: B swaps the copies while A types in the first. A's editor keeps its
  id, so it stays on the page (at the first copy, now B's other row), and
  A's next post stores A's words there.
  """
  # Studio saves and autosaves reach these row handlers through LiveView (#37195).
  # @impacted-by lib/barkpark/content/forms.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/handlers/fields.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/handlers/keyless_row_draw.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/handlers/row_drew.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/posted_rows.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/kept_rows.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/key_once.ex
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, except: [form: 1, stored: 1]
  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.LeftPost

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [
        %{"name" => "rt", "title" => "rt", "type" => "richText"},
        %{"name" => "note", "title" => "Note", "type" => "string"}
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :list, do: [row], else: row)
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, text, note),
    do: %{"_type" => "row", "_key" => key, "rt" => [block("b" <> text, text)], "note" => note}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    for r <- doc.content["rows"], do: {r["note"], words(r["rt"])}
  end

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp form(view),
    do: view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")

  defp attr(node, a), do: List.first(LazyHTML.attribute(node, a))

  # Each rich text wrapper the page draws, in order: {wrapper id, input name}.
  defp editors(view) do
    for w <- LazyHTML.query(form(view), "[data-pt-subfield]") do
      [hidden] = Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))
      {attr(w, "id"), attr(hidden, "name")}
    end
  end

  # The form as the page holds it, with `html` typed into the input `name`,
  # url-encoded as bp-rt-leaving.js reads it before a patch.
  defp reading(view, name, html) do
    f = form(view)

    pairs =
      for n <- LazyHTML.query(f, "input[name], textarea[name], select[name]"),
          type = attr(n, "type"),
          type not in ["file", "submit", "button", "image", "reset"],
          type not in ["checkbox", "radio"] or attr(n, "checked") != nil do
        value =
          case LazyHTML.tag(n) do
            ["textarea"] ->
              LazyHTML.text(n)

            ["select"] ->
              n
              |> LazyHTML.query("option[selected]")
              |> LazyHTML.attribute("value")
              |> List.first()

            _ ->
              attr(n, "value")
          end

        {attr(n, "name"), if(attr(n, "name") == name, do: html, else: value || "")}
      end

    URI.encode_query(pairs ++ [{"_bp_doc", attr(f, "phx-value-_bp_doc")}, {"_target", name}])
  end

  # The page's push of that reading: the form's `autosave`, from the form,
  # which adds its phx-value-_bp_doc.
  defp pushes_left(view, query),
    do:
      render_hook(view, "autosave", %{
        "_bp_left" => query,
        "_bp_doc" => attr(form(view), "phx-value-_bp_doc")
      })

  # A's words where A sees them: the banner's own text.
  defp banner_mine(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-test-id="doc-conflict-banner"] blockquote[data-version="mine"]))
    |> Enum.map(&LazyHTML.text/1)
  end

  defp kept?(c, view, word),
    do:
      Enum.any?(stored(c), fn {_, ws} -> word in ws end) or
        Enum.any?(banner_mine(view), &(&1 =~ word))

  # The criterion's two (Studio map-of, desk list-of), and the other two.
  for {shape, surface} <- [map: :studio, list: :desk, list: :studio, map: :desk],
      same? <- [false, true] do
    @surface surface
    @texts if(same?, do: {"one", "one"}, else: {"one", "copy"})

    @tag shape: shape
    test "#{shape}-of #{surface}#{if same?, do: " (copies with one text)"}: B drops the copy in front of A's row inside A's debounce: A's words are kept",
         c do
      {t0, t1} = @texts
      store(c, [row("k", t0, "n0"), row("k", t1, "n1")])
      a = tab(c, @surface)
      [_, {mine, name}] = editors(a)

      # A types in the second copy; before B's patch the page reads the form.
      left = reading(a, name, "<p>#{t1}</p><p>new A</p>")

      store(c, [row("k", t1, "n1")])
      assert eventually(fn -> length(editors(a)) == 1 end)

      # A's editor is off the page: its debounced post never leaves.
      refute mine in Enum.map(editors(a), &elem(&1, 0))

      pushes_left(a, left)

      assert kept?(c, a, "new A"),
             "A's words: stored #{inspect(stored(c))}, banner #{inspect(banner_mine(a))}"

      # B's drop stands.
      assert [{"n1", _}] = stored(c)
    end

    @tag shape: shape
    test "#{shape}-of #{surface}#{if same?, do: " (copies with one text)"}: B swaps the copies while A types in the first: A's editor stays and stores A's words",
         c do
      {t0, t1} = @texts
      store(c, [row("k", t0, "n0"), row("k", t1, "n1")])
      a = tab(c, @surface)
      [{mine, _}, _] = editors(a)

      store(c, [row("k", t1, "n1"), row("k", t0, "n0")])
      assert eventually(fn -> Enum.map(stored(c), &elem(&1, 0)) == ["n1", "n0"] end)
      render(a)

      # A's editor keeps its id: it is not drawn anew, and its post leaves.
      assert [{^mine, name} | _] = editors(a)

      BarkparkWeb.EditorPost.hook(a, "autosave", posted(a, name, "<p>#{t0}</p><p>new A</p>"))

      assert kept?(c, a, "new A"),
             "A's words: stored #{inspect(stored(c))}, banner #{inspect(banner_mine(a))}"

      # B's swap stands.
      assert Enum.map(stored(c), &elem(&1, 0)) == ["n1", "n0"]
    end
  end

  # A's debounced post as the page sends it: the form decoded.
  defp posted(view, name, html),
    do: view |> reading(name, html) |> Plug.Conn.Query.decode() |> Map.put("_target", [name])

  describe "LeftPost.params/1" do
    test "decodes the reading as LiveView decodes a form's change; the reading's document wins" do
      query =
        URI.encode_query([
          {"doc[rows][1].rt", "<p>x</p>"},
          {"_bp_doc", "old"},
          {"_target", "doc[rows][1].rt"}
        ])

      left = LeftPost.params(%{"_bp_left" => query, "_bp_doc" => "new"})
      assert left["_bp_doc"] == "old"
      assert left["_target"] == ["doc[rows][1].rt"]

      assert Map.delete(left, "_target") ==
               query |> Plug.Conn.Query.decode() |> Map.delete("_target")
    end

    test "params with no reading are as they are" do
      assert LeftPost.params(%{"a" => "1"}) == %{"a" => "1"}
      assert LeftPost.params(%{"_bp_left" => 1}) == %{"_bp_left" => 1}
    end
  end
end
