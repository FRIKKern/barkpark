defmodule BarkparkWeb.Studio.EditorDayMoreProbeTest do
  use BarkparkWeb.ConnCase, async: false
  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest
  alias Barkpark.Repo

  defp obs(v, name, x), do: IO.puts("OBS #{v} #{name}: #{if is_binary(x), do: x, else: inspect(x, limit: :infinity, printable_limit: 1500)}")

  defp step(v, name, fun) do
    fun.()
  rescue
    e -> obs(v, name, "CRASH " <> (e |> Exception.message() |> String.slice(0, 400) |> String.replace("\n", " ")))
  catch
    k, e -> obs(v, name, "EXIT " <> String.slice(inspect({k, e}), 0, 400))
  end

  # Every input of the page's form as a browser sends it, taken now and sent later.
  defp whole(c) do
    f = c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")
    at = fn el, n -> el |> LazyHTML.attribute(n) |> List.first() end

    pairs =
      for el <- LazyHTML.query(f, "input[name], textarea[name], select[name]"), LazyHTML.attribute(el, "disabled") == [],
          type = at.(el, "type"), type not in ["checkbox", "radio"] or LazyHTML.attribute(el, "checked") != [] do
        value =
          case LazyHTML.tag(el) do
            ["textarea"] -> LazyHTML.text(el)
            ["select"] -> (el |> LazyHTML.query("option[selected]") |> Enum.at(0) || el |> LazyHTML.query("option") |> Enum.at(0)) |> then(&(&1 && at.(&1, "value")))
            _ -> at.(el, "value")
          end

        {at.(el, "name"), value || ""}
      end

    pairs |> URI.encode_query() |> Plug.Conn.Query.decode() |> Map.merge(BarkparkWeb.EditorPost.marks(c.page))
  end

  defp say(c), do: c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query("[role=alert], [role=status], .save-status, .flash, .doc-conflict, [data-dropped-rows]") |> LazyHTML.text() |> String.replace(~r/\s+/, " ") |> String.slice(0, 500)

  defp obj, do: %{"type" => "composite", "fields" => [%{"name" => "a", "type" => "string"}, %{"name" => "b", "type" => "string"}]}

  @t %{"name" => "title", "type" => "string"}
  @n %{"name" => "note", "type" => "string"}
  @i %{"name" => "intro", "type" => "text"}
  @table "<table><tr><td>Name</td><td>Price</td></tr></table><p>x <img src=\"/cat.png\"></p>"

  defp late(b, name, value), do: b |> whole() |> deep_merge(decoded(name, value)) |> Map.put("_target", name |> String.split(["[", "]"], trim: true))
  defp send_late(b, post), do: (try do render_hook(b.page, "autosave", post) catch _, e -> obs("-", "send", String.slice(inspect(e), 0, 200)) end)
  defp rows_of(c), do: for(id <- ["drafts." <> c.id, c.id], do: (case Barkpark.Content.get_document(id, c.type, dataset()) do {:ok, d} -> d.content; _ -> nil end))

  for v <- [:desk, :classic] do
    @v v
    test "#{v}: round three" do
      v = @v
      sub = %{"type" => "composite", "fields" => [%{"name" => "a", "type" => "string"}, %{"name" => "rt", "type" => "richText"}]}
      f = [@t, @n, Map.put(sub, "name", "obj"), %{"name" => "rows", "type" => "arrayOf", "of" => sub},
           %{"name" => "loc", "type" => "localizedText", "languages" => ["nob", "eng"], "format" => "rich"}]

      step(v, "nested html", fn ->
        c = day(f, %{"obj" => %{"a" => "x", "rt" => @table}, "rows" => [%{"_key" => "r", "a" => "x", "rt" => @table}], "loc" => %{"nob" => @table}}) |> open(v)
        was = stored(c)
        obs(v, "nested HTML, note saved", diff(was, edit(c, "doc[note]", "n")))
        obs(v, "nested HTML, sibling saved", diff(was, edit(c, "doc[obj].a", "y")))
        obs(v, "nested HTML, row sibling saved", diff(was, edit(c, "doc[rows][0].a", "y")))
      end)

      for {what, act} <- [
            {"discards", fn a -> BarkparkWeb.EditorPost.press(a.page, "discard-draft"); BarkparkWeb.EditorPost.press(a.page, "confirm-discard") end},
            {"publishes", fn a -> BarkparkWeb.PublishReviewTestHelpers.publish(a.page) end},
            {"unpublishes", fn a -> BarkparkWeb.EditorPost.press(a.page, "unpublish"); if(v == :desk, do: BarkparkWeb.EditorPost.press(a.page, "confirm-unpublish")) end},
            {"deletes", fn a -> BarkparkWeb.EditorPost.press(a.page, "delete-doc"); BarkparkWeb.EditorPost.press(a.page, "confirm-delete") end}
          ] do
        step(v, "A #{what} while B types", fn ->
          c = day([@t, @n, @i], %{"note" => "P", "intro" => "P"})
          a = open(c, v)
          BarkparkWeb.PublishReviewTestHelpers.publish(a.page)
          edit(a, "doc[intro]", "D")
          b = open(c, v)
          post = late(b, "doc[note]", "typed by B")
          act.(a)
          send_late(b, post)
          obs(v, "A #{what} while B types (draft, published)", {rows_of(c), (try do say(b) catch _, _ -> "page gone" end)})
        end)
      end

      step(v, "one line, two people", fn ->
        c = day([@t, @n, @i], %{"note" => "P", "intro" => "One line"})
        a = open(c, v)
        b = open(c, v)
        post = late(b, "doc[intro]", "One line by B")
        edit(a, "doc[intro]", "A: One line")
        send_late(b, post)
        obs(v, "one line, two people", stored(c)["intro"])
        post = late(b, "doc[title]", "T by B")
        edit(a, "doc[title]", "A T")
        send_late(b, post)
        obs(v, "title, two people", doc(c).title)
      end)

      step(v, "another document opened before the save", fn ->
        c = day([@t, @n], %{"note" => "first"})
        {:ok, _} = Barkpark.Content.upsert_document(c.type, %{"doc_id" => "drafts.other-" <> c.id, "title" => "O", "content" => %{"note" => "second"}}, dataset(), source: :api)
        b = open(c, v)
        post = late(b, "doc[note]", "typed, then away")
        path = if v == :desk, do: "_desk/#{c.type};other-#{c.id}", else: "#{c.type}/other-#{c.id}"
        render_patch(b.page, BarkparkWeb.ConnCase.scoped_studio("/d/#{dataset()}/studio/#{path}"))
        send_late(b, post)
        o = %{c | id: "other-" <> c.id}
        obs(v, "another document opened before the save", {stored(c)["note"], stored(o)["note"], say(b)})
      end)

      step(v, "live edit", fn ->
        c = day([@t, @n, @i], %{"note" => "P", "intro" => "I"}, schema: %{"live_edit" => true}) |> open(v)
        obs(v, "live edit", {edit(c, "doc[note]", "now")["note"], rows_of(c)})
      end)

      step(v, "link end", fn ->
        l = %{"_type" => "link", "_key" => "l1", "href" => "/a", "rel" => "nofollow"}
        body = [%{"_type" => "block", "_key" => "k", "style" => "normal", "markDefs" => [l], "children" => [%{"_type" => "span", "_key" => "s", "text" => "see this", "marks" => ["l1", "highlight"]}]}]
        c = day([@t, %{"name" => "body", "type" => "richText"}], %{"body" => body}) |> open(v)
        drawn = Barkpark.Content.PortableText.to_html(body)
        obs(v, "link with a mark of its own, a letter typed", diff(body, edit(c, "doc[body]", String.replace(drawn, "this", "thisx"))["body"]))
        obs(v, "moved to a list", edit(c, "doc[body]", "<ul><li>" <> (drawn |> String.replace(~r"</?p>", "")) <> "</li></ul>")["body"])
      end)
    end
  end
end
