defmodule BarkparkWeb.Components.Fields.ListRowsKeptTest do
  @moduledoc """
  O2-CORE-IMAGE-LISTS-UNTOUCHED-01: a list of simple values keeps each stored
  row, byte for byte, through a save nobody touched it in, and a changed row
  changes that row only. The page's own inputs are drawn, posted as a browser
  posts them, and read by the save (`Forms.object_from_form/3`, the rule the
  document save uses).

  A list of image addresses became a list of objects, and a file, a colour or a
  place in a list became its JSON as a text, when any other field was saved.
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Barkpark.Content.{CanonicalShapes, Forms}
  alias BarkparkWeb.Studio.Plugins.Adapter

  @url "https://cdn.test/a.jpg"

  # {type of the rows, stored rows, what is posted for a changed row, what is then stored}
  @lists [
    {%{"type" => "image"},
     [
       @url,
       " /a b.png ",
       ~s({"url":"/a.png"}),
       %{"url" => @url, "own" => 1},
       %{"asset" => %{"_ref" => "image-a"}, "_key" => "k"},
       %{},
       "",
       nil,
       7
     ], ~s({"url":"/n.png"}), %{"url" => "/n.png"}},
    {%{"type" => "file"},
     [@url, %{"url" => "/a.pdf"}, %{"asset" => %{"_ref" => "file-a"}, "_key" => "k"}], "n", "n"},
    {%{"type" => "color"}, ["#FF8800", 7, %{"hex" => "#ff0000"}, nil], "#00ff00", "#00ff00"},
    {%{"type" => "geopoint"}, [%{"lat" => 1.5, "lng" => 2}, "1,2"], "3,4", "3,4"},
    {%{"type" => "date"}, ["2026-01-01", "2026-01-01T10:00:00Z", 20_260_101], "2027-02-03",
     "2027-02-03"},
    {%{"type" => "boolean"}, [true, false, 1, 0, nil, "yes"], "true", true},
    {%{"type" => "url"}, [" https://a.no ", 7], "https://n.no", "https://n.no"},
    {%{"type" => "string"}, ["one\ntwo", 7, true, nil, %{"a" => 1}, ["x"]], "n", "n"}
  ]

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  # Barkpark ships with the setting off; the tests have it on.
  for writes <- [false, true], place <- [:document, :object, :row] do
    @writes writes
    @place place

    for {of, rows, posted, new} <- @lists do
      @of of
      @rows rows
      @posted posted
      @new new

      test "canonical writes #{writes}, #{place}: a list of #{of["type"]}" do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        assert saved(@place, @of, @rows, %{}) === @rows

        # An object in a list of texts is shown as it is, with no box to change it in.
        for {row, i} <- Enum.with_index(@rows),
            @of["type"] != "string" or not (is_map(row) or is_list(row)) do
          assert saved(@place, @of, @rows, %{i => @posted}) === List.replace_at(@rows, i, @new)
        end
      end
    end

    # The owner's rulings #42 and #43 rewrite text to an object where the
    # setting is on; an object stays as it is in both.
    test "canonical writes #{writes}, #{place}: slugs and references as objects" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      slugs = [%{"_type" => "slug", "current" => "a", "_key" => "k"}, %{"current" => "b"}]
      assert saved(@place, %{"type" => "slug"}, slugs, %{}) === slugs

      references = [%{"_ref" => "a", "_key" => "k", "_weak" => true}, %{"_ref" => "b"}]

      assert saved(@place, %{"type" => "reference", "refType" => "x"}, references, %{}) ===
               references

      unless @writes do
        assert saved(@place, %{"type" => "slug"}, ["a", " b "], %{}) === ["a", " b "]

        assert saved(@place, %{"type" => "reference", "refType" => "x"}, ["a", "b"], %{}) ===
                 ["a", "b"]
      end
    end

    # A one-line box takes the line break away, and with it the space it was.
    test "canonical writes #{writes}, #{place}: words in an HTML text do not run together" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      html = "<p>Hello\nworld</p>"
      now = inspect(saved(@place, %{"type" => "richText"}, [html, html], %{}))
      if @writes, do: assert(now =~ "Hello"), else: assert(now == inspect([html, html]))
    end
  end

  defp saved(place, of, rows, changed) do
    list = %{"name" => "list", "type" => "arrayOf", "of" => of}
    inside = %{"type" => "composite", "fields" => [list]}

    {field, stored, name, get} =
      case place do
        :document ->
          {list, rows, "doc[list]", & &1}

        :object ->
          {Map.put(inside, "name", "o"), %{"list" => rows}, "doc[o].list", & &1["list"]}

        :row ->
          {%{"name" => "r", "type" => "arrayOf", "of" => inside},
           [%{"_key" => "a", "list" => rows}], "doc[r][0].list", &hd(&1)["list"]}
      end

    [marked] = CanonicalShapes.for_type(%{fields: [field]}, "x").fields
    changed = Map.new(changed, fn {i, value} -> {"#{name}[#{i}]", value} end)
    raw = field |> drawn(stored) |> Map.merge(changed) |> decoded()

    %{"fields" => [marked]}
    |> Forms.object_from_form(raw, %{field["name"] => stored})
    |> Map.fetch!(field["name"])
    |> get.()
  end

  # What a browser posts for the drawn field when nobody touches it.
  defp drawn(field, stored) do
    html =
      %{editor_form: %{field["name"] => stored}, editor_schema: %{fields: [field]}}
      |> Adapter.render(field)
      |> rendered_to_string()

    for el <- html |> LazyHTML.from_fragment() |> LazyHTML.query("input[name]"),
        [name] = LazyHTML.attribute(el, "name"),
        String.starts_with?(name, "doc["),
        into: %{} do
      value = el |> LazyHTML.attribute("value") |> List.first() || ""
      text? = LazyHTML.attribute(el, "type") == ["text"]
      {name, if(text?, do: String.replace(value, ["\r", "\n"], ""), else: value)}
    end
  end

  # `doc[r][0].list[1]` is a path: the page's fold reads the dotted part.
  defp decoded(posts) do
    posts
    |> Enum.map(fn {"doc" <> name, value} -> {"doc" <> bracketed(name), value} end)
    |> URI.encode_query()
    |> Plug.Conn.Query.decode()
    |> Map.get("doc", %{})
  end

  defp bracketed(name), do: String.replace(name, ~r/\.([^\[\].]+)/, "[\\1]")
end
