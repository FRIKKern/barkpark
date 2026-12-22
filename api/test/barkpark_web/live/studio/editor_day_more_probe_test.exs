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

  for v <- [:desk, :classic] do
    @v v
    test "#{v}: round two" do
      v = @v
      t = %{"name" => "title", "type" => "string"}
      rows = Map.merge(%{"name" => "rows", "type" => "arrayOf"}, %{"of" => obj()})
      r = [%{"_key" => "r1", "a" => "one"}, %{"_key" => "r2", "a" => "two"}, %{"_key" => "r3", "a" => "three", "note" => "kept"}]

      for {name, act, i, key} <- [{"removed the first", "remove_row", 0, "r1"}, {"removed this", "remove_row", 2, "r3"}, {"moved the first down", "move_down", 0, "r1"}] do
        step(v, "late post, other #{name}", fn ->
          c = day([t, rows], %{"rows" => r})
          a = open(c, v)
          b = open(c, v)
          late = b |> whole() |> deep_merge(decoded("doc[rows][2].a", "three by B")) |> Map.put("_target", ["doc[rows][2].a"])
          row(a, act, "rows", i, %{"key" => key})
          render_hook(b.page, "autosave", late)
          obs(v, "late post, other #{name}", {Enum.map(stored(c)["rows"], &{&1["_key"], &1["a"], &1["note"]}), say(b)})
        end)
      end

      ticks = %{"name" => "ticks", "type" => "arrayOf", "of" => %{"type" => "select", "options" => ["red", "blue"]}}
      strs = %{"name" => "ticks", "type" => "arrayOf", "of" => %{"type" => "string"}, "options" => %{"list" => ["red", "blue"]}}
      for {n, f} <- [{"select", ticks}, {"list", strs}], stored_ticks <- [["red", "green"], ["blue", "red"], ["red", 5]] do
        step(v, "tick #{n}", fn ->
          c = day([t, f], %{"ticks" => stored_ticks}) |> open(v)
          names = names(c) |> Enum.filter(&(&1 =~ "ticks"))
          boxes = c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query(~s(#editor-form input[type=checkbox])) |> Enum.map(&LazyHTML.attribute(&1, "value")) |> List.flatten()
          obs(v, "tick #{n} #{inspect(stored_ticks)} draws", {names, boxes})
          drawn = Enum.filter(boxes, &(&1 in Enum.map(stored_ticks, fn x -> to_string(x) end)))
          name = List.last(names)
          now = edit(c, name, [""] ++ Enum.uniq(drawn ++ ["blue"]))
          obs(v, "tick #{n} #{inspect(stored_ticks)} + blue", now["ticks"])
        end)
      end

      loc = %{"name" => "loc", "type" => "localizedText", "languages" => ["nob", "eng"], "format" => "plain"}
      step(v, "language", fn ->
        c = day([t, loc], %{"loc" => %{"nob" => "a", "deu" => "b"}}) |> open(v)
        obs(v, "language taken off the schema, typed in another", edit(c, "doc[loc].nob", "aa")["loc"])
        obs(v, "and cleared", edit(c, "doc[loc].nob", "")["loc"])
      end)

      o = Map.put(obj(), "name", "obj")
      step(v, "object cleared", fn ->
        c = day([t, o], %{"obj" => %{"a" => "x", "extra" => %{"k" => 1}}}) |> open(v)
        obs(v, "object's one field cleared", edit(c, "doc[obj].a", "")["obj"])
        obs(v, "and typed again", edit(c, "doc[obj].a", "y")["obj"])
      end)

      img = %{"name" => "img", "type" => "image"}
      step(v, "image", fn ->
        c = day([t, %{"name" => "note", "type" => "string"}, img], %{"img" => %{"_type" => "image", "asset" => %{"_ref" => "image-a", "_type" => "reference"}, "hotspot" => %{"x" => 0.5}, "crop" => %{"top" => 0.1}, "alt" => "A"}}) |> open(v)
        was = stored(c)["img"]
        obs(v, "image untouched", diff(was, edit(c, "doc[note]", "n")["img"]))
      end)

      step(v, "lapsed", fn ->
        c = day([t, %{"name" => "note", "type" => "string"}], %{"note" => "old"}) |> open(v)
        import Ecto.Query
        Repo.delete_all(from x in Barkpark.Auth.ApiToken, where: x.label == "day")
        r = try do edit(c, "doc[note]", "typed") rescue e -> Exception.message(e) catch _, e -> inspect(e) end
        obs(v, "lapsed", {if(is_map(r), do: r, else: String.slice(r, 0, 300)), stored(c)})
        obs(v, "lapsed says", try do {say(c), render(c.page) =~ ~s(value="typed"), render(c.page) =~ ~r/don.t have access|not saved|Save failed|sign in/i} catch _, e -> String.slice(inspect(e), 0, 200) end)
      end)

      step(v, "big", fn ->
        c = day([t, %{"name" => "note", "type" => "text"}], %{"note" => "old"}) |> open(v)
        big = String.duplicate("0123456789", 600_000)
        now = edit(c, "doc[note]", big)
        obs(v, "6 MB pasted", {byte_size(now["note"]), say(c)})
      end)
    end
  end
end
