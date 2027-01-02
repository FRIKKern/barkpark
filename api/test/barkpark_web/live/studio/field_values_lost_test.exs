defmodule BarkparkWeb.Studio.FieldValuesLostTest do
  @moduledoc """
  What an edit in Studio changes beside what was edited (task-d044767b9fb2b1f4),
  as it is today: each test PASSES when the loss is there and fails when that
  version does not have it.

  Each post is the one the page would send: the drawn form, each value as a
  browser holds it, and the one that was changed. The image picker's losses are
  in the page's script and cannot be shown here.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :studio_browser

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.EditorPost

  @dataset "production"

  defp text(word) do
    span = fn key, words ->
      %{"_type" => "span", "_key" => key, "text" => words, "marks" => []}
    end

    [
      %{
        "_type" => "block",
        "_key" => "k1",
        "style" => "normal",
        "markDefs" => [],
        "children" => [span.("a", "say " <> word)]
      },
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}}
    ]
  end

  defp numbers, do: %{"type" => "select", "options" => [1, 2, 3]}

  defp fields do
    inside = [
      %{"name" => "s", "type" => "string"},
      %{"name" => "line", "type" => "string"},
      %{"name" => "on", "type" => "boolean"},
      %{"name" => "tint", "type" => "color"},
      %{"name" => "no_tint", "type" => "color"},
      %{"name" => "whole", "type" => "integer"},
      Map.put(numbers(), "name", "pick"),
      %{"name" => "rt", "type" => "richText"}
    ]

    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "probe", "type" => "string"},
      %{"name" => "line", "type" => "string"},
      %{"name" => "lines", "type" => "arrayOf", "of" => %{"type" => "string"}},
      %{"name" => "first", "type" => "text"},
      %{"name" => "windows", "type" => "text"},
      %{"name" => "whole", "type" => "integer"},
      %{"name" => "part", "type" => "float"},
      Map.put(numbers(), "name", "pick"),
      %{"name" => "picks", "type" => "arrayOf", "of" => numbers()},
      %{"name" => "box", "type" => "composite", "fields" => inside},
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "ordered" => true,
        "of" => %{"type" => "composite", "fields" => inside}
      }
    ]
  end

  defp content do
    inside = fn word, more ->
      Map.merge(
        %{
          "s" => word,
          "line" => "one\ntwo",
          "on" => nil,
          "tint" => "#FF8800",
          "whole" => 3,
          "pick" => 2,
          "rt" => text(word)
        },
        more
      )
    end

    %{
      "probe" => "probe",
      "line" => "one\ntwo",
      "lines" => ["one\ntwo", "b"],
      "first" => "\nstarts with a line break",
      "windows" => "one\r\ntwo",
      "whole" => 3,
      "part" => 2.5,
      "pick" => 2,
      "picks" => [3, 1],
      "box" => inside.("box", %{}),
      "rows" => [
        inside.("first", %{"_key" => "a"}),
        inside.("second", %{"_key" => "b"}),
        inside.("third", %{"_key" => "c"})
      ]
    }
  end

  setup do
    n = System.unique_integer([:positive])
    type = "values_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => "Values", "visibility" => "public", "fields" => fields()},
        @dataset
      )

    attrs = %{"doc_id" => "drafts.#{type}-1", "title" => "T", "content" => content()}
    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    raw = "values-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "values", @dataset, ~w(read write publish), workspace_id)
    {:ok, type: type, id: "#{type}-1", token: raw}
  end

  for view <- [:desk, :classic] do
    describe "#{view}: another field is edited, and" do
      setup c, do: {:ok, page: open(c, unquote(view))}

      test "a one-line text loses its line break", c do
        assert edit(c, "doc[probe]", "probeXX")["line"] == "onetwo"
      end

      test "a one-line text in a list loses its line break", c do
        assert edit(c, "doc[probe]", "probeXX")["lines"] == ["onetwo", "b"]
      end

      test "a text loses the line break it starts with", c do
        assert edit(c, "doc[probe]", "probeXX")["first"] == "starts with a line break"
      end

      test "a text loses its Windows line breaks", c do
        assert edit(c, "doc[probe]", "probeXX")["windows"] == "one\ntwo"
      end

      test "a switch with no value in a row is turned off", c do
        assert [%{"on" => false} | _] = edit(c, "doc[probe]", "probeXX")["rows"]
      end

      test "a switch with no value in an object is turned off", c do
        assert edit(c, "doc[probe]", "probeXX")["box"]["on"] == false
      end

      test "a one-line text in an object loses its line break", c do
        assert edit(c, "doc[probe]", "probeXX")["box"]["line"] == "onetwo"
      end

      test "a colour in an object is written in lower case", c do
        assert edit(c, "doc[probe]", "probeXX")["box"]["tint"] == "#ff8800"
      end

      # Read in the code, not seen in Chrome yet.
      test "a colour never set in an object becomes black", c do
        assert edit(c, "doc[probe]", "probeXX")["box"]["no_tint"] == "#000000"
      end
    end

    describe "#{view}: the edited field gets another type," do
      setup c, do: {:ok, page: open(c, unquote(view))}

      test "a whole number becomes text", c do
        assert edit(c, "doc[whole]", "4")["whole"] == "4"
      end

      test "a decimal number becomes text", c do
        assert edit(c, "doc[part]", "2.75")["part"] == "2.75"
      end

      test "a whole number in an object becomes text", c do
        assert edit(c, "doc[box].whole", "4")["box"]["whole"] == "4"
      end

      test "a choice among numbers becomes text", c do
        assert edit(c, "doc[pick]", "3")["pick"] == "3"
      end

      test "a choice among numbers in an object becomes text", c do
        assert edit(c, "doc[box].pick", "3")["box"]["pick"] == "3"
      end

      test "one more tick turns every ticked number into text", c do
        assert edit(c, "doc[picks][]", ["", "1", "2", "3"])["picks"] == ["1", "2", "3"]
      end
    end

    describe "#{view}: a word typed in a rich text, then a row removed:" do
      setup c, do: {:ok, page: open(c, unquote(view))}

      test "the rich text in an object loses its custom block", c do
        typed = type_in(c, "doc[box].rt", "say")

        assert [%{"children" => [%{"text" => "sayXX box"}]}, %{"_type" => "pic"}] =
                 typed["box"]["rt"]

        after_press = remove_first_row(c)
        assert length(after_press["rows"]) == 2
        refute pic?(after_press["box"]["rt"])
      end

      test "the rich text in another row loses its custom block", c do
        typed = type_in(c, "doc[rows][1].rt", "say")
        assert pic?(Enum.at(typed["rows"], 1)["rt"])
        assert [%{"s" => "second", "rt" => rt}, %{"rt" => other}] = remove_first_row(c)["rows"]
        refute pic?(rt)
        # The row nobody typed in keeps its own.
        assert pic?(other)
      end
    end
  end

  defp pic?(blocks), do: Enum.any?(blocks, &(&1["_type"] == "pic"))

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
    doc.content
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
    assert now != content(), "nothing was saved"
    now
  end

  # What the editor of a rich text drew, with XX typed after `word`.
  defp type_in(c, name, word) do
    html = c.page |> render() |> LazyHTML.from_document()

    id =
      html
      |> LazyHTML.query("input[name]")
      |> Enum.find(&(attr(&1, "name") == name))
      |> attr("id")

    drawn =
      html
      |> LazyHTML.query("bp-rich-text-editor")
      |> Enum.find(&(attr(&1, "data-bridge-target") == id))
      |> attr("value")

    edit(c, name, String.replace(drawn, word, word <> "XX", global: false))
  end

  defp remove_first_row(c) do
    params = %{"action" => "remove_row", "field" => "rows", "path" => "doc[rows]", "index" => "0"}
    EditorPost.press(c.page, "array_op", params)
    stored(c)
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
