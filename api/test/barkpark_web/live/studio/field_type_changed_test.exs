defmodule BarkparkWeb.Studio.FieldTypeChangedTest do
  @moduledoc """
  task-d044767b9fb2b1f4: a field's type is changed in the schema after something
  was written in it. The old value stays as it is stored until an editor changes
  that field, whatever else they edit, and the page says when the new control
  cannot show it.

  The control is drawn empty, or as an off switch, and the form posts that with
  every change. Read as an edit it turned words into `false`, a list or an object
  into an empty one, and took an image away.

  Each post is the drawn form, as in `field_values_kept_test.exs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias Barkpark.Content.Forms

  @dataset "production"
  @note "Something is stored here that this field cannot show."

  @words "yes, on Mondays"
  @ticks %{"type" => "arrayOf", "of" => %{"type" => "select", "options" => ["red", "blue"]}}
  @list %{"type" => "arrayOf", "of" => %{"type" => "string"}}
  @object %{
    "type" => "composite",
    "fields" => [
      %{"name" => "a", "type" => "string"},
      %{"name" => "on", "type" => "boolean"},
      %{"name" => "auto", "type" => "boolean", "default" => true},
      %{
        "name" => "deep",
        "type" => "composite",
        "fields" => [%{"name" => "on", "type" => "boolean"}]
      }
    ]
  }
  @rows %{"type" => "arrayOf", "of" => @object}
  @languages %{"type" => "localizedText", "languages" => ["nob", "eng"]}
  @select %{"type" => "select", "options" => ["red", "blue"]}
  @reference %{"type" => "reference", "to" => [%{"type" => "post"}]}

  # {name, what is stored, the field's type now, whether the control hides it}
  @changes [
    {"words_switch", @words, %{"type" => "boolean"}, true},
    {"words_switch_on", @words, %{"type" => "boolean", "default" => true}, true},
    {"number_switch", 7, %{"type" => "boolean"}, true},
    {"one_switch", 1, %{"type" => "boolean"}, true},
    {"zero_switch", 0, %{"type" => "boolean"}, true},
    {"list_switch", ["a"], %{"type" => "boolean"}, false},
    {"words_number", @words, %{"type" => "number"}, false},
    {"switch_number", true, %{"type" => "number"}, false},
    {"words_whole", "3 or 4", %{"type" => "integer"}, false},
    {"words_select", @words, @select, true},
    {"number_select", 7, @select, true},
    {"switch_select", false, @select, true},
    {"words_radio", @words, Map.put(@select, "layout", "radio"), true},
    {"words_date", @words, %{"type" => "date"}, true},
    {"number_date", 20_260_101, %{"type" => "date"}, true},
    {"switch_date", true, %{"type" => "date"}, true},
    {"words_datetime", @words, %{"type" => "datetime"}, true},
    {"number_datetime", 20_260_101, %{"type" => "datetime"}, false},
    {"switch_datetime", true, %{"type" => "datetime"}, true},
    {"number_color", 7, %{"type" => "color"}, true},
    {"words_ticks", "Mondays", @ticks, true},
    {"number_ticks", 7, @ticks, true},
    {"object_ticks", %{"a" => 1}, @ticks, true},
    {"words_list", @words, @list, true},
    {"object_list", %{"a" => 1}, @list, true},
    {"words_rows", @words, @rows, true},
    {"words_object", "old words", @object, true},
    {"number_object", 7, @object, true},
    {"switch_object", true, @object, true},
    {"list_object", ["a", "b"], @object, true},
    {"words_languages", @words, @languages, true},
    {"number_language", %{"nob" => 7, "eng" => "x"}, @languages, false},
    {"images_image", [%{"url" => "/a.png"}], %{"type" => "image"}, true},
    {"number_image", 7, %{"type" => "image"}, true},
    {"words_reference", @words, @reference, false},
    {"list_reference", [%{"_ref" => "a", "_key" => "k"}], @reference, true},
    {"object_reference", %{"name" => "A"}, @reference, true},
    {"number_reference", 7, @reference, true},
    {"list_slug", ["a", "b"], %{"type" => "slug"}, true},
    {"object_words", %{"a" => 1}, %{"type" => "string"}, false},
    {"list_text", ["a", "b"], %{"type" => "text"}, false},
    {"switch_words", false, %{"type" => "string"}, false}
  ]

  # Barkpark ships with this off; the test config turns it on.
  defp canonical(on) do
    was = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, on)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)
  end

  setup c do
    canonical(Map.get(c, :canonical, false))
  end

  defp day(content, fields) do
    type = "changed_#{System.unique_integer([:positive])}"

    fields =
      [%{"name" => "title", "type" => "string"}, %{"name" => "probe", "type" => "string"}] ++
        fields

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => "Changed", "visibility" => "public", "fields" => fields},
        @dataset
      )

    attrs = %{
      "doc_id" => "drafts.#{type}-1",
      "title" => "T",
      "content" => Map.put(content, "probe", "probe")
    }

    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    raw = "changed-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "changed", @dataset, ~w(read write), workspace_id)
    c = %{type: type, id: "#{type}-1", token: raw}
    Map.put(c, :before, stored(c))
  end

  defp named(field, name), do: Map.put(field, "name", name)
  defp all_values, do: for({name, old, _, _} <- @changes, into: %{}, do: {name, old})
  defp all_fields, do: for({name, _, field, _} <- @changes, do: named(field, name))

  for view <- [:desk, :classic], on <- [true, false] do
    describe "#{view}, canonical shapes #{on}: another field edited keeps" do
      @describetag canonical: on

      for {name, old, field, hidden} <- @changes do
        test String.replace(name, "_", " to a "), _c do
          {name, old} = {unquote(name), unquote(Macro.escape(old))}
          field = named(unquote(Macro.escape(field)), name)
          c = day(%{name => old}, [field])
          c = Map.put(c, :page, open(c, unquote(view)))
          assert c.before[name] === old
          assert render(c.page) =~ @note == unquote(hidden)
          assert Forms.unshown?(field, old) == unquote(hidden)

          for word <- ["once", "twice"] do
            assert edit(c, "doc[probe]", word) === %{c.before | "probe" => word}
          end
        end
      end
    end

    describe "#{view}, canonical shapes #{on}, all of them in one place: another field edited keeps them" do
      @describetag canonical: on

      test "in an object" do
        fields = [named(%{"type" => "composite", "fields" => all_fields()}, "box")]
        c = day(%{"box" => all_values()}, fields)
        c = Map.put(c, :page, open(c, unquote(view)))
        assert edit(c, "doc[probe]", "once") === %{c.before | "probe" => "once"}
      end

      test "in rows, with a key and without" do
        of = %{"type" => "composite", "fields" => all_fields()}
        list = &%{"name" => &1, "type" => "arrayOf", "of" => of}
        keyed = [Map.put(all_values(), "_key", "a"), Map.put(all_values(), "_key", "b")]
        c = day(%{"rows" => keyed, "bare" => [all_values()]}, [list.("rows"), list.("bare")])
        c = Map.put(c, :page, open(c, unquote(view)))
        assert edit(c, "doc[probe]", "once") === %{c.before | "probe" => "once"}
      end
    end

    describe "#{view}, canonical shapes #{on}: the field itself edited takes" do
      @describetag canonical: on

      for {what, old, field, input, posted, new} <- [
            {"a switch turned on", @words, %{"type" => "boolean"}, "doc[old]", "true", true},
            {"a switch that is on by default turned on", @words,
             %{"type" => "boolean", "default" => true}, "doc[old]", "true", true},
            {"a switch turned on over a number", 1, %{"type" => "boolean"}, "doc[old]", "true",
             true},
            {"a choice", @words, @select, "doc[old]", "red", "red"},
            {"a day", @words, %{"type" => "date"}, "doc[old]", "2026-02-03", "2026-02-03"},
            {"a tick", "Mondays", @ticks, "doc[old][]", ["", "red"], ["red"]},
            {"only what was filled in in an object", "old words", @object, "doc[old].a", "new",
             %{"a" => "new"}},
            {"a language", @words, @languages, "doc[old].nob", "ny", %{"nob" => "ny"}},
            {"an image", [%{"url" => "/a.png"}], %{"type" => "image"}, "doc[old]",
             ~s({"url":"/b.png","assetId":""}), %{"url" => "/b.png", "assetId" => ""}}
          ] do
        test what do
          old = unquote(Macro.escape(old))
          c = day(%{"old" => old}, [named(unquote(Macro.escape(field)), "old")])
          c = Map.put(c, :page, open(c, unquote(view)))
          now = edit(c, unquote(input), unquote(Macro.escape(posted)))
          assert now === %{c.before | "old" => unquote(Macro.escape(new))}
          refute render(c.page) =~ @note
        end
      end

      test "a switch in an object turned off that was drawn on for a 1" do
        box = %{"type" => "composite", "fields" => [%{"name" => "on", "type" => "boolean"}]}
        c = day(%{"box" => %{"on" => 1}}, [named(box, "box")])
        c = Map.put(c, :page, open(c, unquote(view)))
        assert edit(c, "doc[probe]", "once")["box"] === %{"on" => 1}
        assert edit(c, "doc[box].on", "false")["box"] === %{"on" => false}
      end
    end
  end

  test "a value that fits, or that another line speaks for, is not said to be hidden" do
    for {field, stored} <- [
          {%{"type" => "boolean"}, "true"},
          {%{"type" => "boolean"}, false},
          {@select, "red"},
          {%{"type" => "select", "options" => [1, 2]}, 2},
          {@object, %{}},
          {@list, []},
          {@reference, %{"_type" => "reference", "_key" => "k"}},
          {@reference, "author-1"},
          {%{"type" => "image"}, %{"url" => "/a.png"}},
          {%{"type" => "date"}, "2026-01-01T10:00:00Z"},
          {%{"type" => "codelist"}, 7},
          {%{"type" => "richText"}, 7},
          {%{"type" => "string"}, nil}
        ],
        do: refute(Forms.unshown?(field, stored), inspect({field, stored}))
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
