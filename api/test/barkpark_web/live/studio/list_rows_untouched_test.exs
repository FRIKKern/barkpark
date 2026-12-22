defmodule BarkparkWeb.Studio.ListRowsUntouchedTest do
  @moduledoc """
  O2-CORE-IMAGE-LISTS-UNTOUCHED-01, on the page: an editor saves another field
  beside a list of images, files or slugs, twice, and then changes one row. The
  posts are the drawn form's own (`BarkparkWeb.EditorDay`); the whole stored
  document is compared.

  And a text of the block editor inside an object, which has no editor there:
  the page is drawn, says so, and keeps it.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest

  @moduletag :studio_live

  @url "https://cdn.test/a.jpg"
  @title %{"name" => "title", "type" => "string"}
  @note %{"name" => "note", "type" => "string"}
  @other %{"name" => "other", "type" => "string"}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  # The fields, the note beside `field`, the name of `field`, and the document.
  defp place(:document, field) do
    {[@title, @other, @note, field], "doc[note]", "doc[old]",
     &%{"other" => &1, "note" => &2, "old" => &3}}
  end

  defp place(:object, field) do
    inside = %{"name" => "box", "type" => "composite", "fields" => [@note, field]}

    {[@title, @other, inside], "doc[box].note", "doc[box].old",
     &%{"other" => &1, "box" => %{"note" => &2, "old" => &3}}}
  end

  defp place(:row, field) do
    of = %{"type" => "composite", "fields" => [@note, field]}
    rows = %{"name" => "rows", "type" => "arrayOf", "of" => of}

    {[@title, @other, rows], "doc[rows][0].note", "doc[rows][0].old",
     &%{"other" => &1, "rows" => [%{"_key" => "a", "note" => &2, "old" => &3}]}}
  end

  # Barkpark ships with the setting off; the tests have it on.
  for view <- [:desk, :classic], place <- [:document, :object, :row], writes <- [false, true] do
    @view view
    @place place
    @writes writes

    for {type, rows, posted, new} <- [
          {"image", [@url, %{"url" => @url, "own" => 1}], ~s({"url":"/n.png"}),
           %{"url" => "/n.png"}},
          {"file", [%{"url" => "/a.pdf"}, @url], "/n.pdf", "/n.pdf"},
          {"slug", [%{"_type" => "slug", "current" => "a", "_key" => "k"}, %{"current" => "b"}],
           nil, nil}
        ] do
      @type_of type
      @rows rows
      @posted posted
      @new new

      test "#{view}, #{place}, canonical writes #{writes}: a list of #{type}" do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        list = %{"name" => "old", "type" => "arrayOf", "of" => %{"type" => @type_of}}
        {fields, note, name, content} = place(@place, list)
        c = day(fields, content.("o", "a", @rows)) |> open(@view)

        assert edit(c, "doc[other]", "p") === content.("p", "a", @rows)
        assert edit(c, "doc[other]", "q") === content.("q", "a", @rows)
        assert edit(c, note, "b") === content.("q", "b", @rows)

        if @posted do
          [first, _second] = @rows
          now = edit(c, name <> "[1]", @posted)
          assert now === content.("q", "b", [first, @new])
        end
      end
    end

    test "#{view}, #{place}, canonical writes #{writes}: a text of the block editor" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      text = %{"name" => "old", "type" => "richText", "editor" => "blocks"}
      words = [%{"type" => "text", "value" => "Words"}]
      blocks = [%{"id" => "p1", "type" => "paragraph", "content" => words}]
      {fields, note, name, content} = place(@place, text)

      for stored <- [%{"blocks" => blocks, "html" => "<p>Words</p>"}, blocks] do
        c = day(fields, content.("o", "a", stored)) |> open(@view)
        assert render(c.page) =~ "Words"
        refute name in names(c)
        assert edit(c, note, "b") === content.("o", "b", stored)
        assert edit(c, "doc[other]", "p") === content.("p", "b", stored)
      end
    end
  end
end
