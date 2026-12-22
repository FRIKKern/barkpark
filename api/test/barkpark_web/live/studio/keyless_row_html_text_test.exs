defmodule BarkparkWeb.Studio.KeylessRowHtmlTextTest do
  @moduledoc """
  Where canonical writes are off, as Barkpark is delivered, the form holds a
  text typed in a row as the HTML posted. The next post from the same drawing
  of the page, a second word typed at once, then ended the page's process: the
  row has no `_key`, so its text was drawn to be told from the row beside it,
  and only blocks could be drawn.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} do
    was = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, false)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)

    c = setup_doc(conn)
    rt = %{"name" => "rt", "title" => "rt", "type" => "richText"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [rt]}
    rows = %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => [row]}
    title = %{"name" => "title", "title" => "Title", "type" => "string"}

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "R", "visibility" => "public", "fields" => [title, rows]},
        "production"
      )

    c
  end

  defp open_rows(c, surface, texts) do
    rows = for blocks <- texts, do: %{"_type" => "row", "rt" => blocks}

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )

    path = if surface == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    {:ok, view, _html} = live(c.conn, "#{c.root}/#{path}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # What the page says of the rows it drew.
  defp owners(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(input[name="_bp_rt_owner[]"]))
    |> LazyHTML.attribute("value")
  end

  defp type_in(view, owners, texts) do
    posted = for {html, i} <- Enum.with_index(texts), do: {"doc[rows][#{i}].rt", html}

    params =
      Map.merge(Map.new(posted), %{
        "doc" => %{"title" => "T0"},
        "_target" => ["doc[rows][0].rt"],
        "_bp_rt_owner" => owners
      })

    EditorPost.hook(view, "autosave", params)
  end

  defp stored_words(c), do: Enum.map(stored(c)["rows"], &text(&1["rt"]))

  defp text(html) when is_binary(html), do: html
  defp text(blocks), do: CompositeField.drawn_html(blocks)

  for surface <- [:desk, :studio],
      {what, words, html} <- [
        {"empty rows", [], ""},
        {"rows of one text", ["same"], "<p>same</p>"}
      ] do
    @surface surface
    @words words
    @html html

    test "#{surface}: two #{what}, two words typed at once in the first", c do
      blocks = for word <- @words, do: block("b", word)
      view = open_rows(c, @surface, [blocks, blocks])
      owners = owners(view)
      assert length(owners) == 2

      type_in(view, owners, ["<p>one</p>", @html])
      type_in(view, owners, ["<p>one two</p>", @html])

      assert stored_words(c) == ["<p>one two</p>", @html]
    end

    test "#{surface}: two #{what}, a word on its way when the second row is taken out", c do
      blocks = for word <- @words, do: block("b", word)
      view = open_rows(c, @surface, [blocks, blocks])
      owners = owners(view)

      type_in(view, owners, ["<p>one</p>", @html])

      EditorPost.press(view, "array_op", %{
        "action" => "remove_row",
        "field" => "rows",
        "path" => "doc[rows]",
        "index" => "1"
      })

      type_in(view, owners, ["<p>one two</p>", @html])

      # The page is up, and the first row still has the words typed in it.
      assert render(view) =~ "editor-form"
      assert hd(stored_words(c)) =~ "<p>one"
    end
  end

  test "a text held as HTML is drawn as its blocks are, and what is no text as nothing" do
    html = "<p>one <strong>two</strong></p>"
    blocks = Barkpark.Content.PortableText.from_html(html)

    assert CompositeField.drawn_html(html) == CompositeField.drawn_html(blocks)
    assert CompositeField.drawn_digest(html) == CompositeField.drawn_digest(blocks)
    assert CompositeField.drawn_html("") == ""
    assert CompositeField.drawn_html(%{"_type" => "old"}) == ""
  end
end
