defmodule BarkparkWeb.Studio.RowTextsBrowserTest do
  @moduledoc """
  task-3ac37cde7539502e, in Chrome: an editor removes, moves, adds or duplicates
  a row, and every row keeps its own texts, in every language, in the desk and in
  the classic view.

  And with no row gone: a word typed in a text is stored in that text, also when
  the document, an object and every row have a field of the same name.

  The texts went wrong one step later, when any field was edited: the page posts
  every text it shows, and it showed the old rows' editors in the new rows'
  places. So each case makes its change, edits another field, and compares the
  whole stored document.

  Run in Chrome because the mistake is in what LiveView's patch leaves on the
  page, which LiveViewTest does not do as a browser does.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 280_000, ownership_timeout: 280_000

  defp languages(name, more \\ %{}),
    do:
      Map.merge(%{"name" => name, "type" => "localizedText", "languages" => ["nob", "eng"]}, more)

  defp fields do
    rich = %{"format" => "rich"}

    inside = [
      %{"name" => "title", "type" => "string"},
      languages("intro", rich),
      languages("plain"),
      %{"name" => "rt", "type" => "richText"},
      %{"name" => "words", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ]

    items = %{
      "name" => "items",
      "type" => "arrayOf",
      "ordered" => true,
      "of" => %{"type" => "composite", "fields" => inside}
    }

    list = fn name, of ->
      %{"name" => name, "type" => "arrayOf", "ordered" => true, "of" => of}
    end

    row = %{"type" => "composite", "fields" => inside ++ [items]}

    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "probe", "type" => "string"},
      languages("intro", rich),
      %{"name" => "box", "type" => "composite", "fields" => inside},
      list.("rows", row),
      list.("bare", row),
      list.("twins", row),
      list.("texts", languages("text", rich))
    ]
  end

  # A row whose every text says which row it is.
  defp row(word, key, items \\ []) do
    row = %{
      "title" => word,
      "intro" => %{"nob" => "<p>Ingress #{word}</p>", "eng" => "<p>Intro #{word}</p>"},
      "plain" => %{"nob" => "Tekst #{word}", "eng" => "Text #{word}"},
      "rt" => [
        %{
          "_type" => "block",
          "_key" => "b#{word}",
          "style" => "normal",
          "markDefs" => [],
          "children" => [
            %{"_type" => "span", "_key" => "s", "text" => "Body #{word}", "marks" => []}
          ]
        }
      ],
      "words" => ["word #{word}"],
      "items" => items
    }

    if key, do: Map.put(row, "_key", key), else: row
  end

  defp text(word, key) do
    text = %{"nob" => "<p>Linje #{word}</p>", "eng" => "<p>Line #{word}</p>"}
    if key, do: Map.put(text, "_key", key), else: text
  end

  defp content do
    items = fn word -> for n <- ~w(A B C), do: row("#{word} #{n}", String.downcase(n)) end

    %{
      "probe" => "probe",
      "intro" => %{"nob" => "<p>Ingress Top</p>", "eng" => "<p>Intro Top</p>"},
      "box" => Map.delete(row("Box", nil), "items"),
      "rows" => [
        row("One", "k1", items.("One")),
        row("Two", "k2", items.("Two")),
        row("Three", "k3", items.("Three"))
      ],
      "bare" => for(word <- ~w(One Two Three), do: row("Bare #{word}", nil)),
      "twins" => for(word <- ~w(One Two Three), do: row("Twin #{word}", "same")),
      "texts" => [text("One", "t1"), text("Two", "t2"), text("Three", "t3")]
    }
  end

  setup do
    # As Barkpark ships; the test config turns it on.
    canonical = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, false)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, canonical) end)

    type = "row_texts_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Row texts",
          "visibility" => "public",
          "fields" => fields()
        },
        @dataset
      )

    raw = "row-texts-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "row texts", @dataset, ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/row_texts_browser.mjs", __DIR__)]
      ])

    cookies = fetch_cookies(recycle_scoped(signed_in)).req_cookies
    send_line(browser, %{origin: "http://localhost:#{port}", cookies: cookies})
    {:ok, browser: browser, type: type}
  end

  # ── the cases ─────────────────────────────────────────────────────────────

  defp press(path, action, index, place \\ nil),
    do: %{do: "press", path: path, action: action, index: index, place: place}

  # {what, the presses, what the document's lists are then}
  defp cases do
    for field <- ~w(rows bare twins texts),
        {what, action, index, change} <- [
          {"the first removed", "remove_row", 0, &List.delete_at(&1, 0)},
          {"the middle one removed", "remove_row", 1, &List.delete_at(&1, 1)},
          {"the last removed", "remove_row", 2, &List.delete_at(&1, 2)},
          {"the first moved down", "move_down", 0, fn [a, b, c] -> [b, a, c] end},
          {"the last moved up", "move_up", 2, fn [a, b, c] -> [a, c, b] end}
        ] do
      {"#{field}: #{what}", [press("doc[#{field}]", action, index)],
       &Map.update!(&1, field, change)}
    end ++
      [
        {
          "rows: two removed at once",
          # The second press is on the row the person sees at the top then: one on a
          # row that is gone does nothing.
          [
            press("doc[rows]", "remove_row", 0),
            %{do: "left", field: "rows", rows: 2},
            press("doc[rows]", "remove_row", 0)
          ],
          &Map.update!(&1, "rows", fn rows -> Enum.drop(rows, 2) end)
        },
        {"bare: moved, then one removed",
         [press("doc[bare]", "move_down", 0), press("doc[bare]", "remove_row", 1)],
         &Map.update!(&1, "bare", fn [_a, b, c] -> [b, c] end)},
        {"a row in a row: the first removed", [press("doc[rows][1].items", "remove_row", 0)],
         &update_in(&1, ["rows", Access.at(1), "items"], fn rows -> tl(rows) end)},
        {"a row in a row: moved, then its own row moved",
         [press("doc[rows][1].items", "move_down", 0), press("doc[rows]", "move_down", 0)],
         fn doc ->
           Map.update!(doc, "rows", fn [a, b, c] ->
             [Map.update!(b, "items", fn [x, y, z] -> [y, x, z] end), a, c]
           end)
         end}
      ]
  end

  for view <- [:desk, :classic] do
    @tag :studio_browser
    test "every row keeps its own texts, #{view}", c do
      view = unquote(view)

      wrong =
        for {{what, presses, change}, n} <- Enum.with_index(cases()), reduce: [] do
          wrong ->
            id = create(c, "#{view}-#{n}")
            open(c, 0, view, id)
            want = change.(strip(stored(c, id)))
            said = Enum.map(presses, &say(c, &1))
            # The row is gone on the page too before the next key, as for a person.
            wait(fn -> strip(stored(c, id)) == want end)
            said = said ++ [edit(c), say(c, %{do: "shown"})]
            wrong ++ compare(c, id, "#{view}: #{what}", Map.put(want, "probe", "probeXX"), said)
        end

      done(c, wrong)
    end

    # No row is removed or moved here. The document, the object, each row and each
    # row in a row have a text called `intro`.
    @tag :studio_browser
    test "a word is stored in the text it was typed in, not in another of that name, #{view}",
         c do
      view = unquote(view)

      wrong =
        for {name, place, find} <- [
              {"doc[rows][1].intro.nob", ["rows", Access.at(1), "intro", "nob"], "Ingress"},
              {"doc[rows][2].intro.eng", ["rows", Access.at(2), "intro", "eng"], "Intro"},
              {"doc[box].intro.nob", ["box", "intro", "nob"], "Ingress"},
              {"doc[box].intro.eng", ["box", "intro", "eng"], "Intro"},
              {"doc[rows][0].items[1].intro.nob",
               ["rows", Access.at(0), "items", Access.at(1), "intro", "nob"], "Ingress"},
              {"doc[intro].nob", ["intro", "nob"], "Ingress"}
            ],
            reduce: [] do
          wrong ->
            id =
              create(
                c,
                "#{view}-same-name-#{length(wrong)}-#{System.unique_integer([:positive])}"
              )

            open(c, 0, view, id)
            was = strip(stored(c, id))
            typed = say(c, %{do: "rich", name: name, find: find, text: "XX"})
            want = update_in(was, place, &String.replace(&1, find, find <> "XX"))
            wait(fn -> strip(stored(c, id)) == want end)
            # The save has come back, and the caret is where it was.
            Process.sleep(300)
            typed = "#{typed} #{say(c, %{do: "keys", text: "YY"})}"
            want = update_in(was, place, &String.replace(&1, find, find <> "XXYY"))
            what = "#{view}: a word in #{name}, no row removed"
            # The whole document: the word is there, and the other texts of that
            # name, the document's own first, are as they were.
            wrong ++ compare(c, id, what, want, [typed])
        end

      done(c, wrong)
    end

    @tag :studio_browser
    test "a word typed after a row is gone lands in the row it was typed in, #{view}", c do
      view = unquote(view)

      wrong =
        for {field, at, lang, find} <- [
              {"rows", 1, "nob", "Ingress"},
              {"rows", 0, "eng", "Intro"},
              {"bare", 1, "nob", "Ingress"},
              {"twins", 0, "nob", "Ingress"}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "#{view}-typed-#{field}-#{at}")
            open(c, 0, view, id)
            want = update_in(strip(stored(c, id)), [field], &tl/1)
            said = say(c, press("doc[#{field}]", "remove_row", 0))
            wait(fn -> strip(stored(c, id)) == want end)
            # The person sees two rows before they type in one.
            said = "#{said} #{say(c, %{do: "left", field: field, rows: 2})}"
            name = "doc[#{field}][#{at}].intro.#{lang}"
            typed = say(c, %{do: "rich", name: name, find: find, text: "XX"})
            place = [field, Access.at(at), "intro", lang]
            want = update_in(want, place, &String.replace(&1, find, find <> "XX"))
            what = "#{view}: a word in #{name} after the first was removed"
            wrong ++ compare(c, id, what, want, [said, typed])
        end

      done(c, wrong)
    end
  end

  @tag :studio_browser
  test "a row added at the top and a row duplicated take no text from another, desk", c do
    id = create(c, "added")
    open(c, 0, :desk, id)
    was = strip(stored(c, id))
    said = [say(c, press("doc[rows]", "insert_row", 0)), edit(c)]
    wait(fn -> stored(c, id)["probe"] == "probeXX" end)
    [added | rows] = strip(stored(c, id))["rows"]

    added =
      added |> Map.delete("_key") |> Map.values() |> Enum.reject(&(&1 in [nil, "", [], %{}]))

    top =
      if rows == was["rows"] and added == [], do: [], else: ["added at the top: #{inspect(said)}"]

    id = create(c, "duplicated")
    open(c, 0, :desk, id)
    said = [say(c, press("doc[rows]", "duplicate_row", 1)), edit(c)]
    wait(fn -> stored(c, id)["probe"] == "probeXX" end)
    rows = Enum.map(stored(c, id)["rows"], &keyless/1)
    [one, two, three] = Enum.map(was["rows"], &keyless/1)
    copy = if rows == [one, two, two, three], do: [], else: ["duplicated: #{inspect(said)}"]
    done(c, top ++ copy)
  end

  # One editor removes the first row while the other types in the last.
  for {a, b} <- [{:desk, :desk}, {:classic, :desk}] do
    @tag :studio_browser
    test "one removes a row while another types in one below, #{a} and #{b}", c do
      wrong =
        for {field, lang, find} <- [
              {"rows", "nob", "Ingress"},
              {"rows", "eng", "Intro"}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "both-#{field}-#{lang}")
            open(c, 0, unquote(a), id)
            open(c, 1, unquote(b), id)
            was = strip(stored(c, id))
            name = "doc[#{field}][2].intro.#{lang}"
            typed = say(c, %{do: "rich", name: name, find: find, text: "XX"})
            gone = say(c, Map.put(press("doc[#{field}]", "remove_row", 0), :page, 1))
            Process.sleep(1_500)
            said = [typed, gone, edit(c), say(c, %{do: "shown"})]
            place = [field, Access.at(1), "intro", lang]

            want =
              was
              |> Map.update!(field, &tl/1)
              |> update_in(place, &String.replace(&1, find, find <> "XX"))
              |> Map.put("probe", "probeXX")

            wrong ++ compare(c, id, "#{name}, #{unquote(a)} and #{unquote(b)}", want, said)
        end

      done(c, wrong)
    end
  end

  # Rows that share a key cannot be told apart once one is gone: the words are not
  # written in another row. They are saved, or the page shows them, but for one
  # case, which is on main too (task-4bc16580397a17d6): the two saves meet, and the
  # one that comes last writes its whole list. It is said in the log when it is met.
  @tag :studio_browser
  test "one removes a row while another types in one below, rows with one key for all", c do
    id = create(c, "both-twins")
    open(c, 0, :desk, id)
    open(c, 1, :desk, id)
    was = strip(stored(c, id))
    typed = say(c, %{do: "rich", name: "doc[twins][2].intro.nob", find: "Ingress", text: "XX"})
    at_once = say(c, %{do: "posted", text: "IngressXX"})
    gone = say(c, Map.put(press("doc[twins]", "remove_row", 0), :page, 1))
    Process.sleep(1_500)
    page = say(c, %{do: "text"})
    then_ = say(c, %{do: "posted", text: "IngressXX"})
    said = "typed: #{typed}\nat once: #{at_once}\nremoved: #{gone}\nthen: #{then_}"

    # The word was typed in that editor, and left the page.
    assert typed =~ "done" and at_once =~ "done shown in an editor", said
    assert then_ =~ ", posted (", said

    edit(c)
    left = was |> Map.update!("twins", &tl/1) |> Map.put("probe", "probeXX")
    place = ["twins", Access.at(1), "intro", "nob"]
    saved = put_in(left, place, "<p>IngressXX Twin Three</p>")
    wait(fn -> strip(stored(c, id)) in [left, saved] end)
    now = strip(stored(c, id))
    assert now in [left, saved], Enum.join(differences(left, now, ""), "\n") <> "\n" <> said

    unless now == saved or page =~ "IngressXX Twin Three",
      do: IO.puts("\n== KNOWN, task-4bc16580397a17d6: a word neither saved nor shown\n#{said}")

    done(c, [])
  end

  # ── the page and the store ────────────────────────────────────────────────

  defp edit(c), do: say(c, %{do: "type", name: "doc[probe]", text: "XX"})

  defp compare(c, id, what, want, said) do
    wait(fn -> strip(stored(c, id)) == want end)

    case differences(want, strip(stored(c, id)), "") do
      [] ->
        []

      lines ->
        IO.puts(
          "\n== #{what}\n  #{Enum.join(lines, "\n  ")}\n  the page: #{Enum.join(said, " ")}"
        )

        [what]
    end
  end

  defp done(c, wrong) do
    quiet()
    send_line(c.browser, %{do: "close"})
    assert wrong == []
  end

  defp strip(doc), do: Map.reject(doc, fn {_k, v} -> v == nil end)

  defp keyless(%{} = map), do: for({k, v} <- map, k != "_key", into: %{}, do: {k, keyless(v)})
  defp keyless(list) when is_list(list), do: Enum.map(list, &keyless/1)
  defp keyless(value), do: value

  defp differences(same, same, _at), do: []

  defp differences(%{} = was, %{} = now, at) do
    for key <- Enum.uniq(Map.keys(was) ++ Map.keys(now)),
        line <- differences(was[key], now[key], "#{at}.#{key}"),
        do: line
  end

  defp differences(was, now, at)
       when is_list(was) and is_list(now) and length(was) == length(now) do
    for {{a, b}, i} <- was |> Enum.zip(now) |> Enum.with_index(),
        line <- differences(a, b, "#{at}[#{i}]"),
        do: line
  end

  defp differences(was, now, at),
    do: ["#{at}: #{inspect(was, limit: 8)} became #{inspect(now, limit: 8)}"]

  defp create(c, name) do
    id = "#{c.type}-#{name}"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "T", "content" => content()}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    id
  end

  # Leaving a page ends the reads of its lists, and one ended in the middle of a
  # query takes the test's database connection with it. So a page is left when no
  # page reads, twice in a row. A page that reads on ends the test red.
  defp quiet do
    still? = fn ->
      Process.sleep(50)
      not Enum.any?(Phoenix.LiveView.Debug.list_liveviews(), &reads?(&1.pid))
    end

    assert wait(fn -> still?.() and still?.() end, 60), "a page went on reading"
  end

  # The page handles what it was sent first; a read is a task it started.
  defp reads?(page) do
    _ = Phoenix.LiveView.Debug.socket(page)

    case Process.info(page, :links) do
      {:links, links} -> Enum.any?(links, &(is_pid(&1) and started_by?(&1, page)))
      nil -> false
    end
  end

  defp started_by?(pid, page) do
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
         {_, ancestors} <- List.keyfind(dictionary, :"$ancestors", 0) do
      page in ancestors
    else
      _ -> false
    end
  end

  defp open(c, page, view, id) do
    quiet()
    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"
    path = scoped_studio("/d/#{@dataset}/studio/#{path}")
    said = say(c, %{do: "open", page: page, path: path})
    assert said =~ "done", said
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    doc.content
  end

  defp wait(done?, n \\ 40)
  defp wait(_done?, 0), do: false
  defp wait(done?, n), do: done?.() or (Process.sleep(100) && wait(done?, n - 1))

  defp send_line(browser, line), do: assert(Port.command(browser, Jason.encode!(line) <> "\n"))

  defp say(c, line) do
    send_line(c.browser, line)
    heard(c.browser, "")
  end

  defp heard(browser, output) do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        if String.ends_with?(output, "\n"), do: String.trim(output), else: heard(browser, output)

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}): #{output}")
    after
      45_000 -> flunk("The browser script went quiet: #{output}")
    end
  end
end
