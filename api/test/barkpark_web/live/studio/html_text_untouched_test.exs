defmodule BarkparkWeb.Studio.HtmlTextUntouched.Halt do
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

defmodule BarkparkWeb.Studio.HtmlTextUntouchedTest do
  @moduledoc """
  task-17e71e1567aa0ab3: an editor saves a document that holds rich text as an
  HTML string (an old or an imported one), in the desk and in the classic view.
  A text no one edited was rewritten without its table by a save of any other
  field, and one in a list row was emptied by the second save. The posts are
  the drawn form's own (`BarkparkWeb.EditorDay`); the whole stored document is
  compared.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.ObjectRichText
  alias BarkparkWeb.PublishReviewTestHelpers

  @moduletag :studio_live

  @table "<table>\n<tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>"
  @plain "<p>Hello &ndash; there</p>"

  @title %{"name" => "title", "type" => "string"}
  @note %{"name" => "note", "type" => "string"}
  @other %{"name" => "other", "type" => "string"}
  @story %{"name" => "story", "title" => "Story", "type" => "richText"}
  @inside %{"type" => "composite", "fields" => [@note, @story]}

  defp list(name, of), do: %{"name" => name, "type" => "arrayOf", "of" => of}

  # The fields, the inputs of the note and the text beside it, and the document.
  defp place(:top) do
    {[@title, @other, @note, @story], "doc[note]", "doc[story]",
     &%{"other" => "o", "note" => &1, "story" => &2}}
  end

  defp place(:object) do
    {[@title, @other, Map.put(@inside, "name", "object")], "doc[object].note",
     "doc[object].story", &%{"other" => "o", "object" => %{"note" => &1, "story" => &2}}}
  end

  defp place(:row) do
    {[@title, @other, list("rows", @inside)], "doc[rows][0].note", "doc[rows][0].story",
     &%{
       "other" => "o",
       "rows" => [
         %{"_key" => "a", "note" => &1, "story" => &2},
         %{"_key" => "b", "note" => "x", "story" => @table}
       ]
     }}
  end

  defp place(:row_in_row) do
    row = %{"type" => "composite", "fields" => [@note, list("in", @inside)]}

    {[@title, @other, list("deep", row)], "doc[deep][0].in[0].note", "doc[deep][0].in[0].story",
     &%{
       "other" => "o",
       "deep" => [
         %{
           "_key" => "a",
           "note" => "x",
           "in" => [%{"_key" => "c", "note" => &1, "story" => &2}]
         }
       ]
     }}
  end

  # Another editor, a script or the API, straight into the store.
  defp store(c, content) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, dataset(), source: :api)
  end

  for view <- [:desk, :classic], place <- [:top, :object, :row, :row_in_row] do
    @view view
    @place place

    for {what, html} <- [{"a table", @table}, {"plain words", @plain}] do
      @html html

      test "#{view}, #{place}: #{what} stays through three saves beside it" do
        {fields, note, _story, content} = place(@place)
        c = day(fields, content.("a", @html)) |> open(@view)
        assert edit(c, "doc[other]", "o2") == %{content.("a", @html) | "other" => "o2"}
        assert edit(c, note, "b") == %{content.("b", @html) | "other" => "o2"}
        assert edit(c, note, "c") == %{content.("c", @html) | "other" => "o2"}
      end
    end

    test "#{view}, #{place}: two editors, each beside the text" do
      {fields, note, _story, content} = place(@place)
      a = day(fields, content.("a", @table)) |> open(@view)
      b = open(a, @view)
      assert edit(b, "doc[other]", "o2") == %{content.("a", @table) | "other" => "o2"}
      assert edit(a, note, "b") == %{content.("b", @table) | "other" => "o2"}
      assert edit(b, "doc[other]", "o3") == %{content.("b", @table) | "other" => "o3"}
    end

    test "#{view}, #{place}: a refused save, then one that lands", ctx do
      :ok = Barkpark.PluginEnv.with_plugins([BarkparkWeb.Studio.HtmlTextUntouched.Halt], ctx)
      {fields, note, _story, content} = place(@place)
      c = day(fields, content.("a", @table)) |> open(@view)
      assert edit(c, note, "FAIL") == content.("a", @table)
      assert edit(c, note, "b") == content.("b", @table)
    end

    test "#{view}, #{place}: published as it stands" do
      {fields, note, _story, content} = place(@place)
      c = day(fields, content.("a", @table)) |> open(@view)
      edit(c, note, "b")
      PublishReviewTestHelpers.publish(c.page)
      assert {:ok, published} = Content.get_document(c.id, c.type, dataset())
      assert published.content == content.("b", @table)
    end

    test "#{view}, #{place}: the text itself edited becomes blocks, as before" do
      {fields, note, story, content} = place(@place)
      c = day(fields, content.("a", @plain)) |> open(@view)
      edit(c, note, "b")

      assert edit(c, story, "<p>New words</p>") ==
               content.("b", PortableText.from_html("<p>New words</p>"))
    end
  end

  for view <- [:desk, :classic] do
    @view view

    test "#{view}: a space or a line break taken out of the text is saved" do
      {fields, _note, story, content} = place(:top)

      for html <- ["<p>Hello\nworld</p>", "<p>Hello world</p>"] do
        c = day(fields, content.("a", html)) |> open(@view)
        blocks = PortableText.from_html("<p>Helloworld</p>")
        assert edit(c, story, "<p>Helloworld</p>") == content.("a", blocks)
      end
    end
  end

  # B's string lands inside A's save. Its blocks are the ones A's page shows, or
  # A's page shows an empty text: A's words are held, not written over it.
  for view <- [:desk, :classic], place <- [:object, :row, :row_in_row] do
    @view view
    @place place

    test "#{view}, #{place}: a table written under a word typed in the text stays, A is held" do
      for {was, theirs} <- [
            {PortableText.from_html("<p>Hello</p>"), "<table><tr><td>Hello</td></tr></table>"},
            {[], ~s(<img src="/x.png" alt="A cat">)}
          ] do
        {fields, _note, story, content} = place(@place)
        c = day(fields, content.("a", was)) |> open(@view)
        b_save = fn -> Task.await(Task.async(fn -> store(c, content.("a", theirs)) end)) end
        now = ObjectRichText.inside(c.page, b_save, fn -> edit(c, story, "<p>Hello, A</p>") end)
        assert now == content.("a", theirs)
        assert has_element?(c.page, ~s([data-test-id="doc-conflict-banner"]))
      end
    end
  end

  # An open page takes what another editor made of the text, and posts it.
  for view <- [:desk, :classic] do
    @view view

    test "#{view}: another string written while the page is open stays" do
      for place <- [:top, :object, :row, :row_in_row] do
        {fields, note, _story, content} = place(place)
        c = day(fields, content.("a", @plain)) |> open(@view)
        store(c, content.("a", @table))
        render(c.page)
        assert edit(c, note, "b") == content.("b", @table)
      end
    end
  end
end
