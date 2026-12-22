defmodule BarkparkWeb.Studio.EditorDayMoreProbeTest do
  use BarkparkWeb.ConnCase, async: false
  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest
  import Ecto.Query
  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{ScheduledPublish, ScheduledPublishes}
  alias BarkparkWeb.{EditorPost, PublishReviewTestHelpers}

  defp obs(v, name, x), do: IO.puts("OBS #{v} #{name}: #{if is_binary(x), do: x, else: inspect(x, limit: :infinity, printable_limit: 1500)}")

  defp step(v, name, fun) do
    fun.()
  rescue
    e -> obs(v, name, "CRASH " <> (e |> Exception.message() |> String.slice(0, 400) |> String.replace("\n", " ")))
  catch
    k, e -> obs(v, name, "EXIT " <> String.slice(inspect({k, e}), 0, 400))
  end

  defp obj, do: %{"type" => "composite", "fields" => [%{"name" => "a", "type" => "string"}, %{"name" => "n", "type" => "number"}, %{"name" => "body", "type" => "richText"}]}

  defp fields do
    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "intro", "type" => "text"},
      %{"name" => "num", "type" => "number"},
      %{"name" => "slug", "type" => "slug"},
      %{"name" => "url", "type" => "url"},
      %{"name" => "day", "type" => "date"},
      %{"name" => "at", "type" => "datetime"},
      %{"name" => "s", "type" => "string"},
      %{"name" => "body", "type" => "richText"},
      Map.put(obj(), "name", "obj"),
      %{"name" => "rows", "type" => "arrayOf", "of" => obj()},
      %{"name" => "words", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ]
  end

  defp para(k, t), do: %{"_type" => "block", "_key" => k, "style" => "normal", "markDefs" => [], "children" => [%{"_type" => "span", "_key" => k <> "s", "text" => t, "marks" => []}]}

  defp rows,
    do: [
      %{"_key" => "r1", "_type" => "line", "a" => "one", "n" => 1.5, "extra" => %{"x" => [1, nil]}, "body" => [para("b1", "First")]},
      %{"_key" => "r2", "_type" => "line", "a" => "two", "n" => 2, "body" => [para("b2", "Second"), %{"_type" => "chart", "_key" => "c", "data" => [1, 2]}]},
      %{"_key" => "r3", "_type" => "line", "a" => "three", "note" => "kept"}
    ]

  defp content, do: %{"intro" => "Intro", "s" => "s", "rows" => rows(), "obj" => %{"a" => "x", "extra" => 7, "body" => [para("o", "In object")]}, "words" => ["x", "y", "z"], "body" => [para("a", "Body")]}

  for v <- [:desk, :classic] do
    @v v
    test "#{v}: typed values are stored as typed" do
      v = @v

      for {f, typed} <- [
            {"s", "  spaces around  "}, {"s", "a\u00A0b"}, {"s", "null"}, {"s", "true"}, {"s", "007"}, {"s", "<b>x</b> & \"q\""}, {"s", "👩‍👩‍👧 é"},
            {"title", "  spaced title "}, {"title", ""}, {"title", "Untitled"},
            {"intro", "\nfirst line empty"}, {"intro", "a\n\n\nb  \n"}, {"intro", "   "}, {"intro", "\tTabbed"}, {"intro", String.duplicate("Lorem ipsum æøå ", 20_000)},
            {"num", "1.50"}, {"num", "007"}, {"num", "1,5"}, {"num", "1 000"}, {"num", "12345678901234567890"}, {"num", "0.1234567890123456789"}, {"num", "-0"}, {"num", "1e5"}, {"num", "5."}, {"num", ".5"},
            {"slug", "Min Side/æøå"}, {"url", " https://example.org/a b?x=1&y=2 "}, {"day", "2026-02-28"}, {"at", "2026-03-29T01:30:00Z"}, {"at", "2026-03-29T01:30:15.123Z"}
          ] do
        step(v, "typed #{f}", fn ->
          c = day(fields(), content()) |> open(v)
          was = stored(c)
          now = edit(c, "doc[#{f}]", typed)
          got = if f == "title", do: doc(c).title, else: now[f]
          if got != typed, do: obs(v, "typed #{f} #{inspect(String.slice(typed, 0, 40))}", {got, String.length(typed)})
          d = diff(Map.delete(was, f), Map.delete(now, f))
          if d != [], do: obs(v, "typed #{f} changed others", d)
        end)
      end
    end

    test "#{v}: rows" do
      v = @v

      for {name, action, i, more} <- [
            {"move down", "move_down", 0, %{"key" => "r1"}},
            {"move up", "move_up", 2, %{"key" => "r3"}},
            {"remove", "remove_row", 1, %{"key" => "r2"}},
            {"add", "add_row", 0, %{}},
            {"duplicate", "duplicate_row", 1, %{"key" => "r2"}},
            {"insert after", "insert_row", 0, %{"key" => "r1", "place" => "after"}}
          ] do
        step(v, "row #{name}", fn ->
          c = day(fields(), content()) |> open(v)
          was = stored(c)
          now = row(c, action, "rows", i, more)
          obs(v, "row #{name}", {Enum.map(now["rows"], & &1["_key"]), diff(Map.delete(was, "rows"), Map.delete(now, "rows"))})
          for r <- was["rows"], n = Enum.find(now["rows"], &(&1["_key"] == r["_key"])), d = diff(r, n), d != [], do: obs(v, "row #{name} changed #{r["_key"]}", d)
          if name == "duplicate", do: obs(v, "the copy", Enum.at(now["rows"], 2))
          then_ = edit(c, "doc[intro]", "Typed after")
          obs(v, "row #{name}, then typing", diff(now["rows"], then_["rows"]))
        end)
      end
    end

    test "#{v}: delete and restore, a lapsed sign-in, another document" do
      v = @v

      step(v, "delete and restore", fn ->
        c = day(fields(), content()) |> open(v)
        PublishReviewTestHelpers.publish(c.page)
        edit(c, "doc[intro]", "Draft words")
        was = stored(c)
        EditorPost.press(c.page, "delete-doc")
        EditorPost.press(c.page, "confirm-delete")
        obs(v, "deleted", for(id <- ["drafts." <> c.id, c.id], do: match?({:ok, _}, Content.get_document(id, c.type, dataset()))))
        revs = Content.list_revisions(c.id, c.type, dataset(), limit: 50)
        obs(v, "history after delete", Enum.map(revs, &{&1.action, &1.content["intro"], diff(was, &1.content) == []}))
        {:ok, _} = Content.restore_revision(hd(revs).id, c.type, dataset())
        obs(v, "restored", diff(was, stored(c)))
      end)

      step(v, "lapsed sign-in", fn ->
        c = day(fields(), content()) |> open(v)
        Repo.delete_all(from t in Barkpark.Auth.ApiToken, where: t.label == "day")
        was = stored(c)
        r = try do edit(c, "doc[intro]", "Typed after the sign-in lapsed") rescue e -> Exception.message(e) catch _, e -> inspect(e) |> String.slice(0, 300) end
        obs(v, "lapsed", if(is_map(r), do: diff(was, r), else: {r, diff(was, stored(c))}))
        obs(v, "lapsed page says", try do render(c.page) |> LazyHTML.from_document() |> LazyHTML.query(".save-status, [role=alert]") |> LazyHTML.text() |> String.replace(~r/\s+/, " ") catch _, _ -> "gone" end)
      end)

      step(v, "undo", fn ->
        if v == :desk do
          c = day(fields(), content()) |> open(v)
          was = stored(c)
          edit(c, "doc[intro]", "One")
          Process.sleep(650)
          row(c, "remove_row", "rows", 1, %{"key" => "r2"})
          Process.sleep(650)
          edit(c, "doc[obj].a", "changed")
          Process.sleep(650)
          edit(c, "doc[num]", "5")
          for i <- 1..4 do
            EditorPost.push(c.page, "desk-undo", %{"redo" => false})
            render(c.page)
            obs(v, "undo #{i}", diff(was, stored(c)))
          end
          for i <- 1..4 do
            EditorPost.push(c.page, "desk-undo", %{"redo" => true})
            render(c.page)
            obs(v, "redo #{i}", diff(was, stored(c)))
          end
        end
      end)

      step(v, "schedule then edit", fn ->
        if v == :desk do
          c = day(fields(), content()) |> open(v)
          at = DateTime.utc_now() |> DateTime.add(2 * 86_400) |> Calendar.strftime("%Y-%m-%dT%H:%M")
          EditorPost.press(c.page, "desk-schedule-open")
          c.page |> element(~s([data-desk-dialog="schedule-publish"] form)) |> render_submit(%{"at" => at})
          PublishReviewTestHelpers.confirm(c.page)
          [s] = Repo.all(from s in ScheduledPublish, where: s.doc_id == ^c.id)
          header = fn -> c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query("[data-desk-schedule-pending]") |> LazyHTML.text() |> String.replace(~r/\s+/, " ") end
          obs(v, "header after schedule", header.())
          edit(c, "doc[intro]", "One small fix")
          obs(v, "header after the fix", header.())
          {:ok, done} = ScheduledPublishes.run(s.id)
          obs(v, "at its time", {Map.take(done, [:status, :reason]), match?({:ok, _}, Content.get_document(c.id, c.type, dataset()))})
          render(c.page)
          obs(v, "header after its time", header.())
        end
      end)

      step(v, "two people in one row and rich text", fn ->
        c = day(fields(), content())
        a = open(c, v)
        b = open(c, v)
        late = post(b, "doc[rows][2].a")
        row(a, "remove_row", "rows", 0, %{"key" => "r1"})
        b.page |> form("#editor-form") |> render_change(deep_merge(late, decoded("doc[rows][2].a", "three by B")))
        now = stored(c)
        obs(v, "A removed a row while B typed in the third", Enum.map(now["rows"], &{&1["_key"], &1["a"], &1["note"]}))
        late = post(a, "doc[body]")
        edit(b, "doc[body]", "<p>Body by B</p>")
        a.page |> form("#editor-form") |> render_change(deep_merge(late, decoded("doc[body]", "<p>Body</p><p>New by A</p>")))
        obs(v, "both wrote in the body", for(x <- stored(c)["body"], s <- x["children"], do: s["text"]))
      end)
    end
  end
end
