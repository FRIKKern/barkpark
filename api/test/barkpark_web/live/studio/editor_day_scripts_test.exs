defmodule BarkparkWeb.Studio.EditorDayScriptsTest do
  @moduledoc """
  A script changes one field of a document over the API. Everything else in the
  stored document must stay as it was: alone, after Studio saved the document,
  and when Studio saves it afterwards.

  One document per kind of content, so that a refusal for one says nothing about
  the others. A refused write that changed nothing is no loss; it is printed.
  Every outcome is printed as `SCRIPT|way|content|outcome`.

  `bp` sends the bodies used here (`internal/cli/run.go` assembleBody,
  `mutate_shapes.go`, `import_cmd.go`). It reads a `--file` or `:=` value as Go
  does, so its numbers pass through a 64-bit float; `go_json/1` does the same.
  No `bp` is run.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest, only: [render: 1]

  alias Barkpark.Content

  setup :as_delivered

  @moduletag timeout: 300_000

  @v1 "/v1/data/mutate/production"
  @base [
    %{"name" => "title", "type" => "string"},
    %{"name" => "note", "type" => "string"},
    %{"name" => "gone", "type" => "string"}
  ]
  @server_keys ~w(_rev _draft _publishedId _createdAt _updatedAt)

  @html ~s(<h2>Prices</h2><table><tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>) <>
          ~s(<p>Before</p><img src="/cat.png" alt="A cat"><ul><li><p>One</p></li></ul><p>Bl&aring;b&aelig;r</p>)

  @blocks [
    %{
      "_type" => "block",
      "_key" => "b1",
      "style" => "lead",
      "markDefs" => [
        %{"_key" => "m1", "_type" => "link", "href" => "https://example.com", "x" => 1}
      ],
      "children" => [
        %{"_type" => "span", "_key" => "s1", "text" => "See ", "marks" => []},
        %{
          "_type" => "price",
          "_key" => "i1",
          "amount" => 30,
          "ref" => %{"_ref" => "p1", "_weak" => true}
        },
        %{"_type" => "span", "_key" => "s2", "text" => " here ", "marks" => ["m1", "strong"]}
      ]
    },
    %{"_type" => "quote", "_key" => "b2", "words" => "Hi\nthere", "by" => %{"name" => "Ada"}},
    %{
      "_type" => "image",
      "_key" => "b3",
      "asset" => %{"_ref" => "image-1"},
      "alt" => "A",
      "caption" => "C"
    }
  ]

  @image %{
    "_type" => "image",
    "asset" => %{"_type" => "reference", "_ref" => "image-abc"},
    "alt" => "A cat",
    "caption" => "The cat\nat home",
    "credit" => "Ada",
    "crop" => %{"top" => 0.1, "bottom" => 0, "left" => 0.25, "right" => 0.0},
    "hotspot" => %{"x" => 0.5, "y" => 0.4, "width" => 1.0, "height" => 0.3}
  }

  defp f(name, type, more \\ %{}), do: Map.merge(%{"name" => name, "type" => type}, more)

  defp list(name, fields),
    do: f(name, "arrayOf", %{"of" => %{"type" => "composite", "fields" => fields}})

  defp rich(name),
    do:
      f(name, "richText", %{
        "blocks" => %{"styles" => ["normal", "lead"], "of" => [%{"name" => "quote"}]}
      })

  defp loc(name),
    do: f(name, "localizedText", %{"languages" => ["nob", "eng"], "format" => "plain"})

  # {what, field, value}: the field is always called `it`.
  defp contents do
    note = f("note", "string")

    [
      {"HTML rich text", f("it", "richText"), @html},
      {"HTML rich text in a row", list("it", [note, f("story", "richText")]),
       [
         %{"_key" => "r1", "note" => "a", "story" => @html},
         %{"_key" => "r2", "note" => "b", "story" => @html}
       ]},
      {"blocks and inline objects", rich("it"), @blocks},
      {"blocks in an object", f("it", "composite", %{"fields" => [note, rich("pt")]}),
       %{"note" => "a", "pt" => @blocks}},
      {"blocks in a row", list("it", [note, rich("pt")]),
       [
         %{"_key" => "r1", "note" => "a", "pt" => @blocks},
         %{"_key" => "r2", "note" => "b", "pt" => @blocks}
       ]},
      {"image with caption, credit, crop", f("it", "image"), @image},
      {"weak reference", f("it", "reference", %{"to" => [%{"type" => "author"}]}),
       %{"_type" => "reference", "_ref" => "author-1", "_weak" => true}},
      {"list of weak references",
       f("it", "arrayOf", %{"of" => %{"type" => "reference", "to" => [%{"type" => "author"}]}}),
       [%{"_key" => "k1", "_type" => "reference", "_ref" => "author-1", "_weak" => true}]},
      {"text, now a switch", f("it", "boolean"), "yes, on Mondays"},
      {"number, now a switch", f("it", "boolean"), 7},
      {"text, now ticks",
       f("it", "arrayOf", %{"of" => %{"type" => "select", "options" => ["red", "blue"]}}),
       "Mondays"},
      {"text, now an object", f("it", "composite", %{"fields" => [note, f("on", "boolean")]}),
       "old words"},
      {"image list, now one image", f("it", "image"), [%{"url" => "/a.png"}]},
      {"language text in a row", list("it", [note, loc("name")]),
       [%{"_key" => "r1", "note" => "a", "name" => %{"nob" => "Hei\ndu", "eng" => "Hi"}}]},
      {"language the type does not name, in a row", list("it", [note, loc("name")]),
       [%{"_key" => "r1", "note" => "a", "name" => %{"nob" => "Hei", "deu" => "Hallo"}}]},
      {"number 1.5", f("it", "number"), 1.5},
      {"number 1.0", f("it", "number"), 1.0},
      {"number with 17 digits", f("it", "number"), 12_345_678_901_234_567},
      {"one-line text with breaks", f("it", "string"), "First\nSecond\r\n  third "},
      {"field the type does not name", nil, %{"_key" => "z", "a" => [nil, "", %{"b" => []}]}}
    ]
  end

  defp seed({_what, field, value}),
    do: day(@base ++ List.wrap(field), %{"note" => "a", "gone" => "g", "it" => value})

  # Published before the type got the field as it is now.
  defp seed_published({_what, field, value}) do
    c = day(@base, %{"note" => "a", "gone" => "g", "it" => value}) |> publish!()
    schema(c.type, @base ++ List.wrap(field))
    c
  end

  # @sanity/client's route. It exists under a workspace and project only.
  defp dated do
    {ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    "/w/#{ws.slug}/p/#{project.slug}/v2025-02-19/data/mutate/production"
  end

  defp auth(c),
    do:
      build_conn()
      |> put_req_header("authorization", "Bearer " <> c.token)
      |> put_req_header("content-type", "application/json")

  defp send_to(c, path, mutations, more \\ %{}, if_match \\ nil) do
    conn = if if_match, do: put_req_header(auth(c), "if-match", if_match), else: auth(c)

    conn =
      post(conn, path, Jason.encode!(Map.merge(%{"mutations" => List.wrap(mutations)}, more)))

    {conn.status, Jason.decode!(conn.resp_body)}
  end

  defp read(c, id) do
    body = auth(c) |> get("/v1/data/doc/production/#{c.type}/#{id}") |> json_response(200)
    body["result"] || body["document"] || body
  end

  defp raw(c, id) do
    case Content.get_document(id, c.type, "production") do
      {:ok, doc} -> doc
      _ -> nil
    end
  end

  defp patching(c, ops, more \\ %{}),
    do: %{"patch" => Map.merge(%{"id" => c.id, "type" => c.type}, Map.merge(ops, more))}

  defp note(more \\ %{}), do: %{"set" => Map.merge(%{"note" => "new"}, more)}

  # Go's encoding/json: a number read into `any` is a float64, and a whole
  # float64 is written without a decimal part.
  defp go_json(n) when is_integer(n), do: trunc(n * 1.0)
  defp go_json(n) when is_float(n), do: if(n == trunc(n), do: trunc(n), else: n)
  defp go_json(%{} = m), do: Map.new(m, fn {k, v} -> {k, go_json(v)} end)
  defp go_json(l) when is_list(l), do: Enum.map(l, &go_json/1)
  defp go_json(other), do: other

  defp whole(c, id), do: c |> read(id) |> Map.put("note", "new")
  defp plain(doc), do: Map.drop(doc, @server_keys)

  # By the server itself: newer versions ask a script for an approval first (428).
  defp publish!(c) do
    {:ok, _} = Content.publish_document(c.id, c.type, dataset())
    c
  end

  # {way, published first?, what the script sends, the row it lands on, the fields it changes}
  defp ways do
    draft = &("drafts." <> &1.id)
    live = & &1.id

    [
      {"patch set", false, &send_to(&1, @v1, patching(&1, note())), draft, %{"note" => "new"}},
      {"patch set + ifRevisionID", false,
       &send_to(&1, @v1, patching(&1, note(), %{"ifRevisionID" => read(&1, draft.(&1))["_rev"]})),
       draft, %{"note" => "new"}},
      {"patch unset", false, &send_to(&1, @v1, patching(&1, %{"unset" => ["gone"]})), draft,
       %{"gone" => :gone}},
      {"patch set, every field sent back", false,
       fn c ->
         all = c |> whole(draft.(c)) |> plain() |> Map.drop(["_id", "_type"])
         send_to(c, @v1, patching(c, %{"set" => all}))
       end, draft, %{"note" => "new"}},
      {"createOrReplace, whole document", false,
       &send_to(&1, @v1, %{"createOrReplace" => whole(&1, draft.(&1))}), draft,
       %{"note" => "new"}},
      {"createOrReplace + ifRevisionID", false,
       fn c ->
         doc = whole(c, draft.(c))
         send_to(c, @v1, %{"createOrReplace" => Map.put(plain(doc), "ifRevisionID", doc["_rev"])})
       end, draft, %{"note" => "new"}},
      {"createOrReplace + If-Match header", false,
       fn c ->
         doc = whole(c, draft.(c))
         send_to(c, @v1, %{"createOrReplace" => plain(doc)}, %{}, doc["_rev"])
       end, draft, %{"note" => "new"}},
      {"createOrReplace + ifRevisionID, fields under content", false,
       fn c ->
         doc = whole(c, draft.(c))
         fields = doc |> plain() |> Map.drop(["_id", "_type", "title"])

         send_to(c, @v1, %{
           "createOrReplace" => %{
             "_id" => c.id,
             "_type" => c.type,
             "title" => doc["title"],
             "content" => fields,
             "ifRevisionID" => doc["_rev"]
           }
         })
       end, draft, %{"note" => "new"}},
      {"replace, whole document", false, &send_to(&1, @v1, %{"replace" => whole(&1, draft.(&1))}),
       draft, %{"note" => "new"}},
      {"replace + ifRevisionID", false,
       fn c ->
         doc = whole(c, draft.(c))
         send_to(c, @v1, %{"replace" => doc |> plain() |> Map.put("ifRevisionID", doc["_rev"])})
       end, draft, %{"note" => "new"}},
      {"createOrReplace with publish: true + ifRevisionID", true,
       fn c ->
         doc = whole(c, c.id)

         send_to(c, @v1, %{
           "createOrReplace" => doc |> plain() |> Map.put("ifRevisionID", doc["_rev"]),
           "publish" => true
         })
       end, live, %{"note" => "new"}},
      {"patch set + If-Match header", false,
       &send_to(&1, @v1, patching(&1, note()), %{}, read(&1, draft.(&1))["_rev"]), draft,
       %{"note" => "new"}},
      {"createIfNotExists on a document that exists", false,
       &send_to(&1, @v1, %{
         "createIfNotExists" => %{"_id" => &1.id, "_type" => &1.type, "note" => "new"}
       }), draft, %{}},
      {"publish", false, &send_to(&1, @v1, %{"publish" => %{"id" => &1.id, "type" => &1.type}}),
       live, %{}},
      {"patch set + publish in one call", false,
       &send_to(&1, @v1, [
         patching(&1, note()),
         %{"publish" => %{"id" => &1.id, "type" => &1.type}}
       ]), live, %{"note" => "new"}},
      {"patch set on a published document", true, &send_to(&1, @v1, patching(&1, note())), draft,
       %{"note" => "new"}},
      {"createOrReplace on a published document", true,
       &send_to(&1, @v1, %{"createOrReplace" => plain(whole(&1, &1.id))}), draft,
       %{"note" => "new"}},
      {"createOrReplace with publish: true", true,
       &send_to(&1, @v1, %{"createOrReplace" => plain(whole(&1, &1.id)), "publish" => true}),
       live, %{"note" => "new"}},
      {"dated route, patch set", true, &send_to(&1, dated(), patching(&1, note())), live,
       %{"note" => "new"}},
      {"dated route, createOrReplace", true,
       &send_to(&1, dated(), %{"createOrReplace" => plain(whole(&1, &1.id))}), live,
       %{"note" => "new"}},
      {"bp doc patch --set note=new", false, &send_to(&1, @v1, go_json(patching(&1, note()))),
       draft, %{"note" => "new"}},
      {"bp doc patch --set gone:=null", false,
       &send_to(&1, @v1, go_json(patching(&1, %{"set" => %{}, "unset" => ["gone"]}))), draft,
       %{"gone" => :gone}},
      {"bp doc create-or-replace --file", false,
       &send_to(&1, @v1, %{"createOrReplace" => go_json(plain(whole(&1, draft.(&1))))}), draft,
       %{"note" => "new"}},
      {"bp import --overwrite (export, one field edited)", true,
       fn c ->
         send_to(
           c,
           @v1,
           [
             %{"createOrReplace" => plain(whole(c, c.id))},
             %{"publish" => %{"id" => c.id, "type" => c.type}}
           ],
           %{"restore" => true}
         )
       end, live, %{"note" => "new"}}
    ]
  end

  defp expected(content, changes) do
    Enum.reduce(changes, content, fn
      {k, :gone}, acc -> Map.delete(acc, k)
      {k, v}, acc -> Map.put(acc, k, v)
    end)
  end

  defp say(way, what, outcome),
    do: IO.puts("SCRIPT|#{way}|#{what}|#{String.slice(outcome, 0, 420)}")

  defp why({200, _}), do: "200"

  defp why({status, body}),
    do: "#{status} " <> String.slice(Jason.encode!(body["error"] || body), 0, 300)

  # Returns what was lost or changed, [] when nothing.
  defp outcome(way, what, answer, before, now, changes) do
    lost =
      cond do
        elem(answer, 0) != 200 and now == before -> :refused
        elem(answer, 0) != 200 -> ["refused, and yet: " <> Enum.join(diff(before, now), "; ")]
        true -> diff(expected(before, changes), now)
      end

    # 1.0 sent back as 1 is the same number.
    lost = if is_list(lost) and expected(before, changes) == now, do: [], else: lost

    case lost do
      :refused -> say(way, what, "REFUSED " <> why(answer)) && []
      [] -> say(way, what, "same") && []
      _ -> say(way, what, "CHANGED " <> Enum.join(lost, "; ")) && [{what, lost}]
    end
  end

  for i <- 0..23 do
    @i i
    test "alone, way #{i}: everything the script was not asked to change stays" do
      {way, published?, script, row, changes} = Enum.at(ways(), @i)

      lost =
        for {what, _, _} = content <- contents() do
          c = if published?, do: seed_published(content), else: seed(content)
          start = doc(c).content
          answer = script.(c)
          now = raw(c, row.(c)) || doc(c)
          for {w, l} <- outcome(way, what, answer, start, now.content, changes), do: {way, w, l}
        end

      assert Enum.concat(lost) == []
    end
  end

  test "every way of writing is tried" do
    assert length(ways()) == 24
    assert length(contents()) == 20
  end

  test "a path into an object or a row changes that leaf only" do
    tries =
      for {what, _, _} = content <- contents(),
          path <-
            %{
              "HTML rich text in a row" => [~s(it[_key=="r1"].note), "it[0].note"],
              "blocks in an object" => ["it.note"],
              "blocks in a row" => [~s(it[_key=="r1"].note)],
              "language text in a row" => [~s(it[_key=="r1"].note)],
              "image with caption, credit, crop" => ["it.alt"]
            }[what] || [] do
        c = seed(content)
        before = stored(c)
        answer = send_to(c, @v1, patching(c, %{"set" => %{path => "new"}}))
        now = stored(c)
        lost = diff(before, now)
        say("patch set " <> path, what, "#{elem(answer, 0)} " <> Enum.join(lost, "; "))
        {what, elem(answer, 0), length(lost)}
      end

    assert Enum.reject(tries, &match?({_, 200, 1}, &1)) == []
  end

  test "a stale ifRevisionID is refused and changes nothing" do
    for {op, i} <- Enum.with_index(["patch", "createOrReplace", "replace"]) do
      c = seed(hd(contents()))
      old = read(c, "drafts." <> c.id)
      {200, _} = send_to(c, @v1, patching(c, %{"set" => %{"note" => "an editor"}}))
      before = raw(c, "drafts." <> c.id)

      mutation =
        if i == 0,
          do: patching(c, note(), %{"ifRevisionID" => old["_rev"]}),
          else: %{
            op => old |> plain() |> Map.merge(%{"note" => "new", "ifRevisionID" => old["_rev"]})
          }

      answer = send_to(c, @v1, mutation)
      say("stale ifRevisionID, #{op}", "-", why(answer))
      assert elem(answer, 0) in [409, 412]
      assert raw(c, "drafts." <> c.id).content == before.content
    end
  end

  test "a script that guards with ifRevisionID can write the document a second time" do
    c = seed({"", f("it", "string"), "words"})
    first = whole(c, "drafts." <> c.id)

    {200, _} =
      send_to(c, @v1, %{
        "createOrReplace" => first |> plain() |> Map.put("ifRevisionID", first["_rev"])
      })

    second = read(c, "drafts." <> c.id)

    say(
      "guarded once, then read",
      "-",
      "_rev=#{second["_rev"]} ifRevisionID=#{inspect(second["ifRevisionID"])}"
    )

    unguarded = send_to(c, @v1, %{"createOrReplace" => plain(second)})
    say("guarded once, then the read document sent back without a guard", "-", why(unguarded))

    header =
      send_to(
        c,
        @v1,
        %{"createOrReplace" => plain(second)},
        %{},
        read(c, "drafts." <> c.id)["_rev"]
      )

    say("guarded once, then sent back with the right If-Match", "-", why(header))
    publish!(c)
    live = build_conn() |> get("/v1/data/doc/production/#{c.type}/#{c.id}") |> Map.get(:resp_body)

    say(
      "guarded once, then published, read by anyone",
      "-",
      "ifRevisionID shown: #{live =~ "ifRevisionID"}"
    )

    edit(open(c, :desk), "doc[note]", "studio")

    say(
      "guarded once, then Studio saves",
      "-",
      "still stored: #{Map.has_key?(stored(c), "ifRevisionID")}"
    )

    # What `bp import` sends for this document's line in an export, to a place without it.
    copy = c |> read(c.id) |> plain() |> Map.put("_id", c.id <> "-restored")
    restored = send_to(c, @v1, %{"createOrReplace" => copy}, %{"restore" => true})
    say("guarded once, then its export line restored where it does not exist", "-", why(restored))
    drop = send_to(c, @v1, patching(c, %{"unset" => ["ifRevisionID"]}))
    free = send_to(c, @v1, %{"createOrReplace" => plain(whole(c, "drafts." <> c.id))})

    say(
      "guarded once, then unset ifRevisionID, then written whole",
      "-",
      why(drop) <> ", " <> why(free)
    )

    assert {elem(unguarded, 0), elem(header, 0)} == {200, 200}
  end

  describe "what the script itself can overwrite" do
    test "createOrReplace of an older read, without and with ifRevisionID" do
      c = seed({"", f("it", "string"), "old words"})
      old = read(c, "drafts." <> c.id)
      page = open(c, :desk)
      assert edit(page, "doc[it]", "the editor's words")["it"] == "the editor's words"
      doc = old |> plain() |> Map.put("note", "new")

      with_rev =
        send_to(c, @v1, %{"createOrReplace" => Map.put(doc, "ifRevisionID", old["_rev"])})

      kept = stored(c)["it"]
      without = send_to(c, @v1, %{"createOrReplace" => doc})

      say(
        "older read, with ifRevisionID",
        "editor's words",
        "#{elem(with_rev, 0)} it=#{inspect(kept)}"
      )

      say(
        "older read, without",
        "editor's words",
        "#{elem(without, 0)} it=#{inspect(stored(c)["it"])}"
      )

      assert kept == "the editor's words"
    end

    test "the published version read and written back over an editor's draft" do
      c = seed({"", f("it", "string"), "old words"}) |> publish!()
      page = open(c, :desk)
      edit(page, "doc[it]", "the editor's draft words")
      doc = c |> whole(c.id)

      for {way, path, mutation} <- [
            {"patch set", @v1, patching(c, note())},
            {"published read + ifRevisionID", @v1,
             %{"createOrReplace" => doc |> plain() |> Map.put("ifRevisionID", doc["_rev"])}},
            {"dated patch", dated(), patching(c, note())},
            {"createOrReplace", @v1, %{"createOrReplace" => plain(doc)}}
          ] do
        answer = send_to(c, path, mutation)
        draft = raw(c, "drafts." <> c.id)
        live = raw(c, c.id)

        say(
          way <> ", editor has a draft",
          "editor's words",
          "#{elem(answer, 0)} draft=#{inspect(draft && draft.content["it"])} live=#{inspect(live.content["it"])}" <>
            " live.note=#{inspect(live.content["note"])}"
        )
      end
    end

    test "publish after a patch also publishes what the editor had not finished" do
      c = seed({"", f("it", "string"), "old words"}) |> publish!()
      edit(open(c, :desk), "doc[it]", "half a sent")

      answer =
        send_to(c, @v1, [patching(c, note()), %{"publish" => %{"id" => c.id, "type" => c.type}}])

      say(
        "patch + publish, editor has a draft",
        "editor's words",
        "#{elem(answer, 0)} live=#{inspect(raw(c, c.id).content["it"])}"
      )
    end

    test "createOrReplace with publish: true or on the dated route, with an editor's draft" do
      for {way, path, more} <- [
            {"publish: true", @v1, %{"publish" => true}},
            {"dated", dated(), %{}}
          ] do
        c = seed({"", f("it", "string"), "old words"}) |> publish!()
        edit(open(c, :desk), "doc[it]", "the editor's draft words")
        answer = send_to(c, path, Map.put(more, "createOrReplace", plain(whole(c, c.id))))
        draft = raw(c, "drafts." <> c.id)

        say(
          "createOrReplace, #{way}, editor has a draft",
          "editor's words",
          "#{elem(answer, 0)} draft=#{inspect(draft && draft.content["it"])} live=#{inspect(raw(c, c.id).content["it"])}"
        )
      end
    end

    test "a new document with HTML in a rich text field, and new HTML in an old one" do
      {what, _, _} = content = hd(contents())
      c = seed(content)

      make =
        &send_to(c, @v1, %{
          &1 => %{"_id" => c.type <> "-new-" <> &1, "_type" => c.type, "it" => @html}
        })

      for op <- ["create", "createOrReplace", "createIfNotExists"],
          do: say(op <> ", a new document", what, why(make.(op)))

      say(
        "patch set, new HTML",
        what,
        why(send_to(c, @v1, patching(c, %{"set" => %{"it" => "<p>Other</p>"}})))
      )

      assert stored(c)["it"] == @html
      row = Enum.at(contents(), 1)
      r = seed(row)
      [r1 | rest] = stored(r)["it"]

      answer =
        send_to(r, @v1, patching(r, %{"set" => %{"it" => [%{r1 | "note" => "new"} | rest]}}))

      say(
        "patch set, the whole list with one row's note changed",
        elem(row, 0),
        "#{why(answer)} | " <>
          Enum.join(diff(%{"it" => [r1 | rest]}, Map.take(stored(r), ["it"])), "; ")
      )

      turned = send_to(r, @v1, patching(r, %{"set" => %{"it" => Enum.reverse(stored(r)["it"])}}))
      say("patch set, the list in another order", elem(row, 0), why(turned))
    end
  end

  for view <- [:desk, :classic] do
    @view view

    # One test per content (0..19): each opens three pages.
    for i <- 0..19 do
      @i i
      test "#{view}, content #{i}: a script after Studio loses nothing more, and Studio after a script loses what Studio loses alone" do
        {what, _, _} = content = Enum.at(contents(), @i)
        # Studio alone, then a script.
        c = seed(content)
        start = stored(c)
        studio = edit(open(c, @view), "doc[note]", "studio")
        alone = diff(Map.put(start, "note", "studio"), studio)

        say(
          "Studio #{@view} alone",
          what,
          if(alone == [], do: "same", else: "CHANGED " <> Enum.join(alone, "; "))
        )

        answer = send_to(c, @v1, patching(c, %{"set" => %{"gone" => "script"}}))

        more =
          outcome("Studio #{@view}, then patch", what, answer, studio, stored(c), %{
            "gone" => "script"
          })

        # A script, then Studio.
        d = seed(content)
        {200, _} = send_to(d, @v1, patching(d, %{"set" => %{"gone" => "script"}}))
        now = edit(open(d, @view), "doc[note]", "studio")
        after_script = diff(Map.merge(start, %{"note" => "studio", "gone" => "script"}), now)
        same? = strip_keys(after_script) == strip_keys(alone)

        say(
          "patch, then Studio #{@view}",
          what,
          if(same?, do: "as Studio alone", else: "OTHER " <> Enum.join(after_script, "; "))
        )

        # A page already open while the script writes the content itself.
        e = seed(content) |> open(@view)
        changed = %{"note" => "script", "gone" => "script"}
        {200, _} = send_to(e, @v1, patching(e, %{"set" => changed}))
        render(e.page)
        open_page = edit(e, "doc[title]", "Typed title")
        kept? = Map.take(open_page, ["note", "gone"]) == changed

        say(
          "patch while Studio #{@view} is open, then typing",
          what,
          if(kept?,
            do: "the script's words kept",
            else: "CHANGED " <> inspect(Map.take(open_page, ["note", "gone"]))
          )
        )

        assert more == []
        assert same?, inspect(after_script)
        assert kept?
      end
    end
  end

  # Studio gives new blocks random keys; they say nothing about loss.
  defp strip_keys(lines),
    do: Enum.map(lines, &Regex.replace(~r/"_key" => "[^"]*"/, &1, ~s("_key" => "k")))
end
