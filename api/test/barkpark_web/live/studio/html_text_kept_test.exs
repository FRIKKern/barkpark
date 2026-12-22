defmodule BarkparkWeb.Studio.HtmlTextKept.Halt do
  @moduledoc false
  # A before_save hook that refuses a document with "FAIL" in it.
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    if inspect(doc, limit: :infinity, printable_limit: :infinity) =~ "FAIL",
      do: {:halt, "forced by the test"},
      else: :ok
  end

  def halt(_), do: :ok
end

defmodule BarkparkWeb.Studio.HtmlTextKeptTest do
  @moduledoc """
  task-17e71e1567aa0ab3: an editor saves a document that holds rich text as an
  HTML string (an old or an imported one), in the desk and in the classic view.
  A text with a table or an image was rewritten without it by a save of any
  other field, and one in a list row was emptied by the second save. The posts
  are the drawn form's own (`BarkparkWeb.EditorDay`); the whole stored document
  is compared.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.HtmlString
  alias BarkparkWeb.PublishReviewTestHelpers

  @moduletag :studio_live

  @table "<table><tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>"
  @image ~s(<p>Before</p>\n<img src="/cat.png" alt="A cat"><p>After</p>)
  @plain "<p>Bl&aring;b&aelig;r\nog</p>\n<ul><li><p>One</p></li><li><p>Two</p></li></ul>"

  @title %{"name" => "title", "type" => "string"}
  @note %{"name" => "note", "type" => "string"}
  @story %{"name" => "story", "title" => "Story", "type" => "richText"}
  @inside %{"type" => "composite", "fields" => [@note, @story]}

  defp list(name, of), do: %{"name" => name, "type" => "arrayOf", "of" => of}

  # The fields, the inputs of the note and the text beside it, and the document.
  defp place(:top),
    do: {[@title, @note, @story], "doc[note]", "doc[story]", &%{"note" => &1, "story" => &2}}

  defp place(:object) do
    {[@title, Map.put(@inside, "name", "object")], "doc[object].note", "doc[object].story",
     &%{"object" => %{"note" => &1, "story" => &2}}}
  end

  defp place(:row) do
    {[@title, list("rows", @inside)], "doc[rows][0].note", "doc[rows][0].story",
     &%{
       "rows" => [
         %{"_key" => "a", "note" => &1, "story" => &2},
         %{"_key" => "b", "note" => "x", "story" => @table}
       ]
     }}
  end

  defp place(:row_in_row) do
    row = %{"type" => "composite", "fields" => [@note, list("in", @inside)]}

    {[@title, list("deep", row)], "doc[deep][0].in[0].note", "doc[deep][0].in[0].story",
     &%{
       "deep" => [
         %{
           "_key" => "a",
           "note" => "x",
           "in" => [%{"_key" => "c", "note" => &1, "story" => &2}]
         }
       ]
     }}
  end

  defp blocks(html) do
    {:ok, blocks} = HtmlString.blocks(html)
    blocks
  end

  # The tags of the text's own inputs, and the locked texts as they are drawn.
  defp inputs(c, name) do
    for el <- c |> page() |> LazyHTML.query("#editor-form [name]"),
        LazyHTML.attribute(el, "name") == [name],
        do: el |> LazyHTML.tag() |> List.first()
  end

  defp locked(c), do: c |> page() |> LazyHTML.query("[data-html-locked]")
  defp page(c), do: c.page |> render() |> LazyHTML.from_document()

  defp store(c, content) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, dataset(), source: :api)
  end

  for view <- [:desk, :classic], place <- [:top, :object, :row, :row_in_row] do
    @view view
    @place place

    for {what, html, seen} <- [{"a table", @table, "td"}, {"an image", @image, "img"}] do
      @html html
      @seen seen

      test "#{view}, #{place}: #{what} is shown, locked, and stays through two saves beside it" do
        {fields, note, story, content} = place(@place)
        c = day(fields, content.("a", @html)) |> open(@view)
        assert inputs(c, story) == []
        refute Enum.empty?(LazyHTML.query(locked(c), @seen))
        assert LazyHTML.text(locked(c)) =~ "It can be changed through the API"
        assert edit(c, note, "b") == content.("b", @html)
        assert edit(c, note, "c") == content.("c", @html)
        assert inputs(c, story) == []
      end
    end

    # The page was drawn before the text was locked, or a script posts.
    test "#{view}, #{place}: words posted for a locked text are not written, and are shown" do
      {fields, note, story, content} = place(@place)
      c = day(fields, content.("a", @table)) |> open(@view)
      assert edit(c, story, "<p>My words</p>") == content.("a", @table)
      page = render(c.page)
      assert page =~ "Not saved: This text is locked and kept as it is."
      assert page =~ "Your words, not saved: My words"
      assert edit(c, note, "b") == content.("b", @table)
    end

    test "#{view}, #{place}: replaced with blocks through the API, it opens again" do
      {fields, note, story, content} = place(@place)
      c = day(fields, content.("a", @table)) |> open(@view)
      new = blocks("<p>New</p>")
      store(c, content.("a", new))
      assert render(c.page) =~ "New"
      assert inputs(c, story) == ["input"]
      assert edit(c, note, "b") == content.("b", new)
    end

    test "#{view}, #{place}: a text blocks can hold becomes blocks once, with all of it" do
      {fields, note, _story, content} = place(@place)
      c = day(fields, content.("a", @plain)) |> open(@view)
      assert edit(c, note, "b") == content.("b", blocks(@plain))
      assert edit(c, note, "c") == content.("c", blocks(@plain))
    end

    test "#{view}, #{place}: a refused save, then one that lands", ctx do
      :ok = Barkpark.PluginEnv.with_plugins([BarkparkWeb.Studio.HtmlTextKept.Halt], ctx)
      {fields, note, _story, content} = place(@place)
      c = day(fields, content.("a", @table)) |> open(@view)
      assert edit(c, note, "FAIL") == content.("a", @table)
      assert edit(c, note, "b") == content.("b", @table)
    end

    test "#{view}, #{place}: published with its table" do
      {fields, note, _story, content} = place(@place)
      c = day(fields, content.("a", @table)) |> open(@view)
      edit(c, note, "b")
      PublishReviewTestHelpers.publish(c.page)
      assert {:ok, published} = Content.get_document(c.id, c.type, dataset())
      assert published.content == content.("b", @table)
    end
  end

  for view <- [:desk, :classic] do
    @view view

    # As reported: the first save left the rows alone, and the second read the
    # stored text as an empty one.
    test "#{view}: any other field saved first, then one in the row: the words stay" do
      {fields, note, _story, content} = place(:row)
      html = "<p>Hello there</p>"

      c =
        day(fields ++ [%{@note | "name" => "other"}], content.("a", html)) |> open(@view)

      assert edit(c, "doc[other]", "o") == Map.put(content.("a", html), "other", "o")
      assert edit(c, note, "b") == Map.put(content.("b", blocks(html)), "other", "o")
    end

    test "#{view}: a letter typed in a text blocks can hold: the editor, and all of the rest" do
      {fields, _note, story, content} = place(:top)
      c = day(fields, content.("a", @plain)) |> open(@view)
      assert inputs(c, story) == ["input"]
      [editor] = c.page |> render() |> LazyHTML.from_document() |> editors()
      now = edit(c, story, String.replace(editor, "Two", "Two!"))
      assert now == content.("a", blocks(String.replace(@plain, "Two", "Two!")))
    end

    # The page goes on posting the string for a while after a save made it blocks.
    test "#{view}: a text made blocks by a save, edited and edited back: both are written" do
      {fields, note, story, content} = place(:top)
      c = day(fields, content.("a", "<p>Hello</p>")) |> open(@view)
      assert edit(c, note, "b") == content.("b", blocks("<p>Hello</p>"))

      for word <- ["World", "Hello"] do
        assert [%{"children" => [%{"text" => ^word}]}] =
                 edit(c, story, "<p>#{word}</p>")["story"]
      end
    end

    test "#{view}: an empty text can still be written in after a save beside it" do
      for empty <- ["<p><br></p>", "<p></p>", []] do
        {fields, note, story, content} = place(:top)
        c = day(fields, content.("a", empty)) |> open(@view)
        assert inputs(c, story) == ["input"]
        assert edit(c, note, "b") == content.("b", [])
        assert inputs(c, story) == ["input"]
        assert edit(c, note, "c") == content.("c", [])
        assert [%{"children" => [%{"text" => "Hi"}]}] = edit(c, story, "<p>Hi</p>")["story"]
      end
    end

    test "#{view}: nothing stored runs on the page, or posts" do
      {fields, note, story, content} = place(:top)

      html =
        ~s|<img src=x onerror="alert(1)"><script>alert(2)</script></div></form>| <>
          ~s|<input name="doc[note]" value="x"><i id="out" phx-click="save">x</i>| <>
          ~s|<table><tr><td>t</td></tr></table>|

      c = day(fields, content.("a", html)) |> open(@view)
      assert inputs(c, story) == []
      assert Enum.empty?(LazyHTML.query(page(c), "[onerror], #out"))
      bad = "script, input, form, [phx-click], [id], [name]"
      assert Enum.empty?(LazyHTML.query(locked(c), bad))
      assert edit(c, note, "b") == content.("b", html)
    end
  end

  defp editors(page),
    do: page |> LazyHTML.query("bp-rich-text-editor") |> LazyHTML.attribute("value")
end
