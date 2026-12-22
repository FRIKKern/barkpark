defmodule BarkparkWeb.Studio.EditorDayLossesBrowserTest do
  @moduledoc """
  Four losses, shown in Chrome with the settings a server is delivered with
  (`canonical_shape_writes: false`): what else an image holds when its alt text
  is changed, language texts in rows, what is written with no connection, and
  another document chosen in a reference.

  The whole stored document is compared with what the editor meant after each
  step. A failure prints each place that differs. Every case prints one line,
  `LOSS|group|view|case|safe or what differs`.

  From #37454 (images) and #37444 (rows); the lost connection is a proxy that
  breaks the sockets (`editor_day_losses_browser.mjs`).
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.SanityImageFixtures, only: [upload!: 3, png: 2]
  import BarkparkWeb.EditorDay, only: [as_delivered: 1]

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag :studio_browser
  @moduletag timeout: 420_000, ownership_timeout: 420_000

  setup :as_delivered

  setup do
    n = System.unique_integer([:positive])
    raw = "losses-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "losses", @dataset, ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/editor_day_losses_browser.mjs", __DIR__)]
      ])

    cookies = fetch_cookies(recycle_scoped(signed_in)).req_cookies
    send_line(browser, %{port: port, cookies: cookies})
    refute Application.get_env(:barkpark, :canonical_shape_writes)
    {:ok, browser: browser, n: n, type: "losses_#{n}"}
  end

  defp f(name, type, more \\ %{}), do: Map.merge(%{"name" => name, "type" => type}, more)

  defp list(name, fields),
    do:
      f(name, "arrayOf", %{
        "ordered" => true,
        "of" => %{"type" => "composite", "fields" => fields}
      })

  defp loc(name, format \\ "rich"),
    do: f(name, "localizedText", %{"languages" => ["nob", "eng"], "format" => format})

  defp words(key, text),
    do: [
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => [],
        "children" => [%{"_type" => "span", "_key" => "s", "text" => text, "marks" => []}]
      }
    ]

  # ── 1. an image ───────────────────────────────────────────────────────────

  for view <- [:desk, :classic] do
    test "image: only the alt text changed, #{view}", c do
      view = unquote(view)
      {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
      scope = [workspace_id: ws.id, project_id: proj.id]
      file = upload!(scope, png(640, 400), "old-#{c.n}.png")

      image =
        f("pic", "image", %{
          "options" => %{"hotspot" => true},
          "fields" => [f("alt", "string"), f("caption", "string")]
        })

      ref = Map.put(image, "name", "pic_ref")
      inside = [f("name", "string"), image, ref]

      schema(c, [
        f("title", "string"),
        f("probe", "string"),
        image,
        ref,
        Map.put(image, "name", "fresh"),
        f("box", "composite", %{"fields" => inside}),
        list("rows", inside)
      ])

      two = %{"pic" => studio_image(file), "pic_ref" => sanity_image(file)}
      row = &Map.merge(two, %{"_key" => &1, "name" => "Row " <> &1})

      content =
        Map.merge(two, %{
          "probe" => "probe",
          "box" => Map.put(two, "name", "Box"),
          "rows" => [row.("a"), row.("b")]
        })

      wrong =
        for {name, place} <- [
              {"doc[pic]", ["pic"]},
              {"doc[pic_ref]", ["pic_ref"]},
              {"doc[box].pic", ["box", "pic"]},
              {"doc[box].pic_ref", ["box", "pic_ref"]},
              {"doc[rows][1].pic", ["rows", Access.at(1), "pic"]},
              {"doc[rows][1].pic_ref", ["rows", Access.at(1), "pic_ref"]}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "#{view}-#{length(wrong)}-#{:erlang.phash2(name)}", content)
            open(c, 0, view, id)
            was = stored(c, id)
            said = say(c, %{do: "text", name: name, part: "alt", text: "Another alt"})
            want = put_in(was, place ++ ["alt"], "Another alt")
            wrong ++ compare(c, id, "image", view, "alt text of #{name}", want, [said])
        end

      # What Studio's own picker stores, so that the shape above is the real one.
      id = create(c, "#{view}-fresh", %{"probe" => "probe"})
      open(c, 0, view, id)
      said = say(c, %{do: "pick", name: "doc[fresh]", id: file.id})
      wait(fn -> stored(c, id)["fresh"] end)
      say_it("image", view, "the picker stores", "#{inspect(stored(c, id)["fresh"])} #{said}")
      done(c, wrong)
    end
  end

  defp studio_image(file) do
    file
    |> sanity_image()
    |> Map.delete("asset")
    |> Map.merge(%{
      "url" => "/media/files/#{file.path}",
      "assetId" => file.id,
      "width" => 640,
      "height" => 400
    })
  end

  defp sanity_image(file) do
    ref = "image-#{file.sha1}-640x400-png"

    %{
      "_type" => "image",
      "asset" => %{"_type" => "reference", "_ref" => ref},
      "alt" => "An alt",
      "caption" => "A caption",
      "credit" => "A credit",
      "hotspot" => %{"x" => 0.5, "y" => 0.5, "width" => 0.5, "height" => 0.25},
      "crop" => %{"top" => 0.125, "bottom" => 0.125, "left" => 0.1, "right" => 0.1}
    }
  end

  # ── 2. language texts ─────────────────────────────────────────────────────

  defp language_fields do
    inside = [f("name", "string"), loc("intro"), loc("plain", "plain")]
    items = list("items", inside)

    [
      f("title", "string"),
      f("probe", "string"),
      loc("intro"),
      loc("plain", "plain"),
      f("box", "composite", %{"fields" => inside}),
      list("rows", inside ++ [items]),
      list("bare", inside)
    ]
  end

  defp language_row(word, key) do
    row = %{
      "name" => word,
      "intro" => %{"nob" => "<p>Ingress #{word}</p>", "eng" => "<p>Intro #{word}</p>"},
      "plain" => %{"nob" => "Tekst #{word}", "eng" => "Text #{word}"}
    }

    if key, do: Map.put(row, "_key", key), else: row
  end

  defp language_content do
    items = &for n <- ~w(A B), do: language_row("#{&1} #{n}", String.downcase(n))

    row = fn word, key -> Map.put(language_row(word, key), "items", items.(word)) end

    Map.merge(Map.delete(language_row("Top", nil), "name"), %{
      "probe" => "probe",
      "box" => language_row("Box", nil),
      "rows" => [row.("One", "k1"), row.("Two", "k2"), row.("Three", "k3")],
      "bare" => for(w <- ~w(One Two Three), do: language_row("Bare #{w}", nil))
    })
  end

  for view <- [:desk, :classic] do
    test "language: typed in one text, nothing removed or moved, #{view}", c do
      view = unquote(view)
      schema(c, language_fields())

      wrong =
        for {name, place, find} <- [
              {"doc[rows][1].intro.nob", ["rows", Access.at(1), "intro", "nob"], "Ingress"},
              {"doc[rows][2].intro.eng", ["rows", Access.at(2), "intro", "eng"], "Intro"},
              {"doc[box].intro.nob", ["box", "intro", "nob"], "Ingress"},
              {"doc[rows][0].items[1].intro.nob",
               ["rows", Access.at(0), "items", Access.at(1), "intro", "nob"], "Ingress"},
              {"doc[intro].nob", ["intro", "nob"], "Ingress"},
              {"doc[rows][1].plain.nob", ["rows", Access.at(1), "plain", "nob"], nil},
              {"doc[box].plain.eng", ["box", "plain", "eng"], nil}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "#{view}-same-#{:erlang.phash2(name)}", language_content())
            open(c, 0, view, id)
            was = stored(c, id)

            {typed, want} =
              if find,
                do:
                  {say(c, %{do: "rich", name: name, find: find, text: "XX"}),
                   update_in(was, place, &String.replace(&1, find, find <> "XX"))},
                else:
                  {say(c, %{do: "type", name: name, text: "XX"}),
                   update_in(was, place, &(&1 <> "XX"))}

            label = "typed in #{name}, nothing removed"
            wrong ++ compare(c, id, "language", view, label, want, [typed])
        end

      done(c, wrong)
    end

    test "language: a row removed or moved, then another field edited, #{view}", c do
      view = unquote(view)
      schema(c, language_fields())

      wrong =
        for {what, path, action, index, change} <- [
              {"first row removed", "doc[rows]", "remove_row", 0,
               &Map.update!(&1, "rows", fn r -> tl(r) end)},
              {"middle row removed", "doc[rows]", "remove_row", 1,
               &Map.update!(&1, "rows", fn r -> List.delete_at(r, 1) end)},
              {"first row moved down", "doc[rows]", "move_down", 0,
               &Map.update!(&1, "rows", fn [a, b, c] -> [b, a, c] end)},
              {"first row without a key removed", "doc[bare]", "remove_row", 0,
               &Map.update!(&1, "bare", fn r -> tl(r) end)},
              {"first row without a key moved down", "doc[bare]", "move_down", 0,
               &Map.update!(&1, "bare", fn [a, b, c] -> [b, a, c] end)},
              {"row in a row removed", "doc[rows][1].items", "remove_row", 0,
               &update_in(&1, ["rows", Access.at(1), "items"], fn r -> tl(r) end)}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "#{view}-gone-#{:erlang.phash2(what)}", language_content())
            open(c, 0, view, id)
            want = change.(stored(c, id))
            said = say(c, %{do: "press", path: path, action: action, index: index})
            wait(fn -> stored(c, id) == want end)
            first = compare(c, id, "language", view, what, want, [said])
            more = say(c, %{do: "type", name: "doc[probe]", text: "XX"})
            want = Map.put(want, "probe", "probeXX")
            label = "#{what}, then another field edited"
            wrong ++ first ++ compare(c, id, "language", view, label, want, [said, more])
        end

      done(c, wrong)
    end

    test "language: typed in a row after the first was removed, #{view}", c do
      view = unquote(view)
      schema(c, language_fields())

      wrong =
        for {field, at, lang, find} <- [
              {"rows", 1, "nob", "Ingress"},
              {"rows", 0, "eng", "Intro"},
              {"bare", 1, "nob", "Ingress"}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "#{view}-after-#{field}-#{at}", language_content())
            open(c, 0, view, id)
            want = Map.update!(stored(c, id), field, &tl/1)
            path = "doc[#{field}]"
            said = say(c, %{do: "press", path: path, action: "remove_row", index: 0})
            wait(fn -> stored(c, id) == want end)
            name = "#{path}[#{at}].intro.#{lang}"
            typed = say(c, %{do: "rich", name: name, find: find, text: "XX"})
            place = [field, Access.at(at), "intro", lang]
            want = update_in(want, place, &String.replace(&1, find, find <> "XX"))
            label = "typed in #{name} after the first was removed"
            wrong ++ compare(c, id, "language", view, label, want, [said, typed])
        end

      done(c, wrong)
    end

    test "language: one types while another removes or moves the first row, #{view}", c do
      view = unquote(view)
      schema(c, language_fields())

      wrong =
        for {action, lang, find} <- [
              {"remove_row", "nob", "Ingress"},
              {"remove_row", "nob", "Ingress"},
              {"remove_row", "nob", "Ingress"},
              {"remove_row", "eng", "Intro"},
              {"move_down", "nob", "Ingress"}
            ],
            reduce: [] do
          wrong ->
            id =
              create(
                c,
                "#{view}-both-#{action}-#{System.unique_integer([:positive])}",
                language_content()
              )

            open(c, 0, view, id)
            open(c, 1, view, id)
            was = Map.put(stored(c, id), "probe", "probeXX")
            name = "doc[rows][2].intro.#{lang}"
            typed = say(c, %{do: "rich", name: name, find: find, text: "XX"})

            gone =
              say(c, %{do: "press", page: 1, path: "doc[rows]", action: action, index: 0})

            Process.sleep(1_500)
            more = say(c, %{do: "type", name: "doc[probe]", text: "XX"})
            Process.sleep(1_500)
            seen = say(c, %{do: "see", name: "doc[probe]"})
            last = ["rows", Access.at(2), "intro", lang]
            want = update_in(was, last, &String.replace(&1, find, find <> "XX"))

            want =
              Map.update!(want, "rows", fn [a, b, c] ->
                if action == "remove_row", do: [b, c], else: [b, a, c]
              end)

            label = "one types in #{name}, the other: #{action} on the first"
            wrong ++ compare(c, id, "language", view, label, want, [typed, gone, more, seen])
        end

      done(c, wrong)
    end
  end

  # ── 3. no connection ──────────────────────────────────────────────────────

  defp offline_fields do
    choice = f("kind", "select", %{"options" => ["red", "blue", "green"]})

    inside = [f("name", "string"), f("story", "richText"), loc("plain", "plain"), choice]

    [
      f("title", "string"),
      f("probe", "string"),
      f("short", "string"),
      f("long", "text"),
      f("story", "richText"),
      loc("plain", "plain"),
      choice,
      f("on", "boolean"),
      list("rows", inside)
    ]
  end

  defp offline_content do
    row = %{
      "_key" => "r1",
      "name" => "Row",
      "story" => words("r", "Row story"),
      "plain" => %{"nob" => "Rad", "eng" => "Row"},
      "kind" => "red"
    }

    %{
      "probe" => "probe",
      "short" => "Short",
      "long" => "Long",
      "story" => words("t", "Top story"),
      "plain" => %{"nob" => "Topp", "eng" => "Top"},
      "kind" => "red",
      "on" => false,
      "rows" => [row, %{row | "_key" => "r2", "name" => "Second"}]
    }
  end

  # {what, the input, the act, where it is stored, what is stored then}
  defp offline_cases do
    story = ["children", Access.at(0), "text"]
    type = &%{do: "type", name: &1, text: "XX", leave: &2}
    rich = &%{do: "rich", name: &1, find: &2, text: "XX", leave: &3}
    choose = &%{do: "choose", name: &1, value: "blue", leave: &2}

    [
      {"short text, field left", type.("doc[short]", true), ["short"], "ShortXX"},
      {"short text, caret still there", type.("doc[short]", false), ["short"], "ShortXX"},
      {"long text, field left", type.("doc[long]", true), ["long"], "LongXX"},
      {"rich text, field left", rich.("doc[story]", "Top story", true),
       ["story", Access.at(0)] ++ story, "Top storyXX"},
      {"rich text, caret still there", rich.("doc[story]", "Top story", false),
       ["story", Access.at(0)] ++ story, "Top storyXX"},
      {"text in a row, field left", type.("doc[rows][0].name", true),
       ["rows", Access.at(0), "name"], "RowXX"},
      {"rich text in a row, field left", rich.("doc[rows][0].story", "Row story", true),
       ["rows", Access.at(0), "story", Access.at(0)] ++ story, "Row storyXX"},
      {"language text, field left", type.("doc[plain].nob", true), ["plain", "nob"], "ToppXX"},
      {"choice, field left", choose.("doc[kind]", true), ["kind"], "blue"},
      {"choice, still focused", choose.("doc[kind]", false), ["kind"], "blue"},
      {"choice in a row, field left", choose.("doc[rows][0].kind", true),
       ["rows", Access.at(0), "kind"], "blue"},
      {"choice in a row, still focused", choose.("doc[rows][0].kind", false),
       ["rows", Access.at(0), "kind"], "blue"},
      {"switch, field left", %{do: "tick", name: "doc[on]", leave: true}, ["on"], true},
      {"switch, still focused", %{do: "tick", name: "doc[on]", leave: false}, ["on"], true}
    ]
  end

  # 0 seconds: the connection is never cut, so the acts themselves are shown to work.
  for view <- [:desk, :classic], seconds <- [0, 5, 60] do
    test "connection: written while it is gone for #{seconds} seconds, #{view}", c do
      {view, seconds} = {unquote(view), unquote(seconds)}
      schema(c, offline_fields())
      group = "no connection, #{seconds} s"
      cases = Enum.with_index(offline_cases())

      docs =
        for {{what, act, _, _}, i} <- cases do
          id = create(c, "#{view}-#{seconds}-#{i}", offline_content())
          open(c, i, view, id)
          # What the text sits in is open before the connection goes.
          if act.do in ["type", "rich"] do
            at = %{do: "reveal", page: i, name: act.name, rich: act.do == "rich"}
            assert say(c, at) =~ "done", what
          end

          id
        end

      quiet()
      was = Enum.map(docs, &stored(c, &1))

      if seconds > 0 do
        assert say(c, %{do: "cut"}) =~ "done"
        for {_, i} <- cases, do: assert(say(c, %{do: "lost", page: i}) =~ "done")
      end

      acted =
        for {{_, act, _, _}, i} <- cases do
          said = say(c, Map.put(act, :page, i))
          if said =~ "done", do: said, else: said <> " INPUTS " <> say(c, %{do: "names", page: i})
        end

      Process.sleep(seconds * 1_000)
      say(c, %{do: "back"})
      for {_, i} <- cases, do: assert(say(c, %{do: "connected", page: i}) =~ "done")
      Process.sleep(3_000)

      wrong =
        for {{what, act, place, value}, i} <- cases, reduce: [] do
          wrong ->
            id = Enum.at(docs, i)
            look = %{do: "see", page: i, name: act.name, rich: act.do == "rich"}
            seen = say(c, look)
            want = put_in(Enum.at(was, i), place, value)
            said = [Enum.at(acted, i), seen]
            one = compare(c, id, group, view, "#{what}, when it is back", want, said)

            # The next thing the editor writes, now with a connection.
            more = say(c, %{do: "type", page: i, name: "doc[probe]", text: "XX"})
            want = Map.put(want, "probe", "probeXX")
            label = "#{what}, after the next edit"
            wrong ++ one ++ compare(c, id, group, view, label, want, [more, say(c, look)])
        end

      done(c, wrong)
    end
  end

  # ── 4. another document in a reference ────────────────────────────────────

  for view <- [:desk, :classic] do
    test "reference: another document chosen, #{view}", c do
      view = unquote(view)
      people = "#{c.type}_person"

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => people,
            "title" => "Person",
            "visibility" => "public",
            "fields" => [f("title", "string")]
          },
          @dataset
        )

      for {key, title} <- [{"old", "Olda"}, {"new", "Nyberg"}] do
        id = "#{people}-#{key}"
        attrs = %{"doc_id" => "drafts." <> id, "title" => title, "content" => %{}}
        {:ok, _} = Content.upsert_document(people, attrs, @dataset, source: :api)
        {:ok, _} = Content.publish_document(id, people, @dataset)
      end

      ref = f("who", "reference", %{"to" => [%{"type" => people}]})
      inside = [f("name", "string"), ref]

      schema(c, [
        f("title", "string"),
        f("probe", "string"),
        ref,
        f("box", "composite", %{"fields" => inside}),
        list("rows", inside)
      ])

      old = %{
        "_type" => "reference",
        "_ref" => "#{people}-old",
        "_weak" => true,
        "role" => "Editor"
      }

      row = &%{"_key" => &1, "name" => "Row " <> &1, "who" => old}

      content = %{
        "probe" => "probe",
        "who" => old,
        "box" => %{"name" => "Box", "who" => old},
        "rows" => [row.("a"), row.("b")]
      }

      # What a first choice stores, as the shape to compare with.
      empty = %{
        "probe" => "probe",
        "box" => %{"name" => "Box"},
        "rows" => [%{"_key" => "a", "name" => "Row"}]
      }

      id = create(c, "#{view}-ref-first", empty)
      open(c, 0, view, id)

      for name <- ["doc[who]", "doc[box].who", "doc[rows][0].who"] do
        said = say(c, %{do: "refer", name: name, words: "Nyberg"})
        Process.sleep(1_500)
        now = stored(c, id)
        say_it("reference", view, "a first choice in #{name}", "#{inspect(now)} #{said}")
      end

      wrong =
        for {name, place} <- [
              {"doc[who]", ["who"]},
              {"doc[box].who", ["box", "who"]},
              {"doc[rows][1].who", ["rows", Access.at(1), "who"]}
            ],
            reduce: [] do
          wrong ->
            id = create(c, "#{view}-ref-#{:erlang.phash2(name)}", content)
            open(c, 0, view, id)
            was = stored(c, id)
            said = say(c, %{do: "refer", name: name, words: "Nyberg"})
            want = put_in(was, place ++ ["_ref"], "#{people}-new")
            wrong ++ compare(c, id, "reference", view, "another in #{name}", want, [said])
        end

      done(c, wrong)
    end
  end

  # ── the page and the store ────────────────────────────────────────────────

  defp schema(c, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Losses", "visibility" => "public", "fields" => fields},
        @dataset
      )
  end

  defp create(c, name, content) do
    id = "#{c.type}-#{name}"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "T", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    # A row stored without a key may get one; nothing else may change.
    changed = BarkparkWeb.EditorDay.diff(content, stored(c, id))
    assert Enum.reject(changed, &(&1 =~ "._key: (none)")) == [], "the store changed the fixture"
    id
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    Map.reject(doc.content, fn {k, v} -> v == nil or k == "title" end)
  end

  defp compare(c, id, group, view, label, want, said) do
    # Any save fills in an image's tiny preview and names its hotspot's type.
    differs = fn ->
      want
      |> BarkparkWeb.EditorDay.diff(stored(c, id))
      |> Enum.reject(&(&1 =~ ~r/(\.lqip|\.hotspot\._type): \(none\) ->/))
    end

    wait(fn -> differs.() == [] end)

    case differs.() do
      [] ->
        say_it(group, view, label, "safe")
        []

      lines ->
        say_it(group, view, label, "DIFFERS (meant -> stored) #{Enum.join(lines, "; ")}")
        IO.puts("  the page: " <> Enum.join(said, " // "))
        [label]
    end
  end

  defp say_it(group, view, label, outcome),
    do: IO.puts("\nLOSS|#{group}|#{view}|#{label}|#{String.slice(outcome, 0, 900)}")

  defp done(c, wrong) do
    quiet()
    send_line(c.browser, %{do: "close"})
    assert wrong == []
  end

  # Leaving a page ends the reads of its lists, and one ended in the middle of a
  # query takes the test's database connection with it (#37435, #37444). So a
  # page is left when no page reads, twice in a row.
  defp quiet do
    still? = fn ->
      Process.sleep(50)
      not Enum.any?(Phoenix.LiveView.Debug.list_liveviews(), &reads?(&1.pid))
    end

    assert wait(fn -> still?.() and still?.() end, 60), "a page went on reading"
  end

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

  defp wait(done?, n \\ 40)
  defp wait(_done?, 0), do: false
  defp wait(done?, n), do: (done?.() && true) || (Process.sleep(100) && wait(done?, n - 1))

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
