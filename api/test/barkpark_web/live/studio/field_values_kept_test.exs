defmodule BarkparkWeb.Studio.FieldValuesKeptTest do
  @moduledoc """
  task-d044767b9fb2b1f4: an editor who changes one field changes that field
  only, and what they chose keeps its type.

  A browser does not give every value back as it was drawn: a one-line box has
  no line breaks, a text area drops the first one, a switch has no third state,
  a colour picker has no empty one. The form posts every control on each
  change, so an edit of one field rewrote the others. `Content.Forms` reads a
  post of what the browser held as no change.

  Each post is the one the page would send: the drawn form, each value as a
  browser holds it, and the one that was changed. `every_field_browser_test.exs`
  does the same in Chrome.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias Barkpark.Content.SelectOptions

  @dataset "production"

  defp numbers, do: %{"type" => "select", "options" => [1, 2, 3]}

  defp inside do
    [
      %{"name" => "s", "type" => "string"},
      %{"name" => "none", "type" => "string"},
      %{"name" => "line", "type" => "string"},
      %{"name" => "first", "type" => "text"},
      %{"name" => "on", "type" => "boolean"},
      %{"name" => "tint", "type" => "color"},
      %{"name" => "no_tint", "type" => "color"},
      %{"name" => "whole", "type" => "integer"},
      Map.put(numbers(), "name", "pick"),
      %{"name" => "loc", "type" => "localizedText", "languages" => ["nob", "eng"]}
    ]
  end

  defp fields do
    list = fn name, of -> %{"name" => name, "type" => "arrayOf", "of" => of} end

    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "probe", "type" => "string"},
      %{"name" => "line", "type" => "string"},
      list.("lines", %{"type" => "string"}),
      list.("texts", %{"type" => "text"}),
      %{"name" => "first", "type" => "text"},
      %{"name" => "windows", "type" => "text"},
      %{"name" => "whole", "type" => "integer"},
      %{"name" => "whole_text", "type" => "integer"},
      %{"name" => "part", "type" => "float"},
      Map.put(numbers(), "name", "pick"),
      Map.put(numbers(), "name", "pick_text"),
      list.("picks", numbers()),
      list.("picks_mixed", numbers()),
      %{"name" => "loc", "type" => "localizedText", "languages" => ["nob", "eng"]},
      %{"name" => "box", "type" => "composite", "fields" => inside()},
      list.("rows", %{"type" => "composite", "fields" => inside()}),
      list.("bare", %{"type" => "composite", "fields" => inside()})
    ]
  end

  defp content do
    inside = %{
      "s" => "words",
      "none" => nil,
      "line" => "one\ntwo",
      "first" => "\none",
      "on" => nil,
      "tint" => "#FF8800",
      "whole" => 3,
      "pick" => 2,
      "loc" => %{"nob" => "\nen", "eng" => "one\r\ntwo"}
    }

    %{
      "probe" => "probe",
      "line" => "one\ntwo",
      "lines" => ["one\ntwo", "b"],
      "texts" => ["one\ntwo", "b"],
      "first" => "\nstarts with a line break",
      "windows" => "one\r\ntwo",
      "whole" => 3,
      "whole_text" => "3",
      "part" => 2.5,
      "pick" => 2,
      "pick_text" => "2",
      "picks" => [3, 1],
      "picks_mixed" => ["3", 1, 7],
      "loc" => %{"nob" => "\nen", "eng" => "one\r\ntwo", "deu" => "eins\nzwei"},
      "box" => inside,
      "rows" => [Map.put(inside, "_key", "a"), Map.put(inside, "_key", "b")],
      "bare" => [inside, inside]
    }
  end

  # Barkpark ships with this off; the test config turns it on.
  defp canonical(on) do
    was = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, on)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)
  end

  setup c do
    canonical(Map.get(c, :canonical, false))
    type = "kept_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => "Kept", "visibility" => "public", "fields" => fields()},
        @dataset
      )

    attrs = %{
      "doc_id" => "drafts.#{type}-1",
      "title" => "A title\non two lines",
      "content" => content()
    }

    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    raw = "kept-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "kept", @dataset, ~w(read write), workspace_id)
    c = %{type: type, id: "#{type}-1", token: raw}
    before = stored(c)
    # The store takes every value as it is sent.
    assert Map.delete(before, "title") === content()
    {:ok, Map.put(c, :before, before)}
  end

  # {what, the input, what is posted, where it is stored, what is then stored}
  @edits [
    {"a one-line text", "doc[probe]", "probeXX", ["probe"], "probeXX"},
    {"the title", "doc[title]", "Another", ["title"], "Another"},
    {"a whole number", "doc[whole]", "4", ["whole"], 4},
    {"a decimal number", "doc[part]", "2.75", ["part"], 2.75},
    {"a number stored as text", "doc[whole_text]", "4", ["whole_text"], 4},
    {"a number that is none", "doc[whole]", "4 stk", ["whole"], "4 stk"},
    {"a choice among numbers", "doc[pick]", "3", ["pick"], 3},
    {"one more tick", "doc[picks][]", ["", "1", "2", "3"], ["picks"], [1, 2, 3]},
    {"one tick less", "doc[picks][]", ["", "3"], ["picks"], [3]},
    {"a tick beside values of other types", "doc[picks_mixed][]", ["", "1", "2", "3", "7"],
     ["picks_mixed"], [1, 2, "3", 7]},
    {"a row of a list", "doc[lines][1]", "bXX", ["lines", 1], "bXX"},
    {"a language", "doc[loc].nob", "enXX", ["loc", "nob"], "enXX"},
    {"a text in an object", "doc[box].s", "wordsXX", ["box", "s"], "wordsXX"},
    {"a whole number in an object", "doc[box].whole", "4", ["box", "whole"], 4},
    {"a choice in an object", "doc[box].pick", "3", ["box", "pick"], 3},
    {"a switch in an object", "doc[box].on", "true", ["box", "on"], true},
    {"a colour in an object", "doc[box].no_tint", "#000000", ["box", "no_tint"], "#000000"},
    {"a text in a row", "doc[rows][1].s", "wordsXX", ["rows", 1, "s"], "wordsXX"},
    {"a switch in a row", "doc[rows][0].on", "true", ["rows", 0, "on"], true},
    {"a text in a row without a key", "doc[bare][1].s", "wordsXX", ["bare", 1, "s"], "wordsXX"}
  ]

  for view <- [:desk, :classic], on <- [true, false] do
    describe "#{view}, canonical shapes #{on}: nothing else changes with" do
      @describetag canonical: on
      setup c, do: {:ok, page: open(c, unquote(view))}

      for {what, name, posted, path, value} <- @edits do
        test what, c do
          want = put_in(c.before, access(unquote(path)), unquote(Macro.escape(value)))
          assert edit(c, unquote(name), unquote(Macro.escape(posted))) === want
        end
      end

      # A value stored with another type stays so when something beside it is
      # edited, in an object and in a row.
      test "an edit beside a number and a choice stored as text", c do
        odd = %{"whole" => "3", "pick" => "2", "on" => "true"}
        in_box = Map.update!(content(), "box", &Map.merge(&1, odd))

        changed =
          Map.update!(in_box, "rows", fn rows -> Enum.map(rows, &Map.merge(&1, odd)) end)

        attrs = %{
          "doc_id" => "drafts." <> c.id,
          "title" => c.before["title"],
          "content" => changed
        }

        {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
        c = %{c | before: stored(c)}
        assert c.before["box"]["whole"] === "3"
        c = %{c | page: open(c, unquote(view))}

        want = put_in(c.before, ["box", "s"], "wordsXX")
        assert edit(c, "doc[box].s", "wordsXX") === want
        want = put_in(want, ["rows", Access.at(1), "s"], "wordsXX")
        assert edit(c, "doc[rows][1].s", "wordsXX") === want
      end

      # What the browser took away before the person saw the text is gone when
      # they edit that text, and only then.
      test "an edit of a one-line text that holds a line break", c do
        want = %{c.before | "line" => "onetwoXX"}
        assert edit(c, "doc[line]", "onetwoXX") === want
      end

      test "two edits, one after the other", c do
        edit(c, "doc[probe]", "one")
        assert edit(c, "doc[probe]", "two") === %{c.before | "probe" => "two"}
      end
    end
  end

  test "an option's own text comes before the text of a number" do
    assert SelectOptions.declared([1, "2", 2, %{"value" => true}], "1") === 1
    assert SelectOptions.declared([1, "2", 2], "2") === "2"
    assert SelectOptions.declared(%{"list" => [%{"value" => true}, false]}, "false") === false
    assert SelectOptions.declared([%{"value" => true}], "true") === true
    assert SelectOptions.declared([1], "zzz") === "zzz"
    assert SelectOptions.declared(nil, "1") === "1"
  end

  defp access(path) do
    Enum.map(path, fn
      index when is_integer(index) -> Access.at(index)
      key -> key
    end)
  end

  # ── the page ──────────────────────────────────────────────────────────────

  defp open(c, view) do
    path = if view == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => c.token})

    {:ok, page, _html} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/#{path}"), on_error: :warn)

    page
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    Map.put(doc.content, "title", doc.title)
  end

  # The post of one changed input, and what is then stored.
  defp edit(c, name, value) do
    form = c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")

    post =
      form
      |> browser_values()
      |> deep_merge(decoded(name, value))
      |> Map.put("_target", target(name))

    c.page |> form("#editor-form") |> render_change(post)
    now = stored(c)
    assert now != c.before, "nothing was saved"
    now
  end

  # A name that ends in a bracket is split as the socket splits it; one that
  # ends in a dotted part stays whole.
  defp target(name) do
    if String.ends_with?(name, "]"),
      do: name |> String.split(["[", "]["]) |> Enum.map(&String.trim_trailing(&1, "]")),
      else: [name]
  end

  defp decoded(name, values) when is_list(values),
    do: deep(for value <- values, do: {name, value})

  defp decoded(name, value), do: deep([{name, value}])

  defp deep(pairs), do: pairs |> URI.encode_query() |> Plug.Conn.Query.decode()

  # Every value a browser would hold otherwise than the page states it: a line
  # box has no line breaks, a text area drops a first one and has no carriage
  # returns, a date box holds a date or nothing, a colour is lower case.
  defp browser_values(form) do
    lines =
      for el <- LazyHTML.query(form, "input[name]"),
          LazyHTML.attribute(el, "disabled") == [],
          value = attr(el, "value") || "",
          kept = in_box(attr(el, "type") || "text", value),
          kept != value,
          do: {attr(el, "name"), kept}

    areas =
      for el <- LazyHTML.query(form, "textarea[name]"),
          LazyHTML.attribute(el, "disabled") == [],
          do: {attr(el, "name"), area(el)}

    Enum.reduce(lines ++ areas, %{}, fn {name, value}, acc ->
      deep_merge(acc, decoded(name, value))
    end)
  end

  defp area(el), do: el |> LazyHTML.text() |> String.replace("\r\n", "\n")

  defp in_box("datetime-local", v) do
    if Regex.match?(~r/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d{1,3})?)?$/, v),
      do: v,
      else: ""
  end

  defp in_box("date", v), do: if(Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, v), do: v, else: "")

  defp in_box("number", v), do: if(Regex.match?(~r/^-?[\d.]+(e[+-]?\d+)?$/i, v), do: v, else: "")

  defp in_box("color", v),
    do: if(Regex.match?(~r/^#[0-9a-fA-F]{6}$/, v), do: String.downcase(v), else: "#000000")

  defp in_box(type, v) when type in ["text", "search", "url", "tel", "email", "password"],
    do: String.replace(v, ["\r", "\n"], "")

  defp in_box(_type, v), do: v

  defp attr(nil, _name), do: nil
  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()

  defp deep_merge(%{} = a, %{} = b), do: Map.merge(a, b, fn _k, x, y -> deep_merge(x, y) end)
  defp deep_merge(_a, b), do: b
end
