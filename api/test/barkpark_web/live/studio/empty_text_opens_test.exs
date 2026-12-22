defmodule BarkparkWeb.Studio.EmptyTextOpens.Halt do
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

defmodule BarkparkWeb.Studio.EmptyTextOpensTest do
  @moduledoc """
  task-e3b226e2f1f90700: an editor who deletes all the text in a rich text can
  write in it again, before and after a reload, in the desk and in the classic
  view. A top-level one was drawn as a read-only box. The posts are the drawn
  form's own (`BarkparkWeb.EditorDay`); the whole stored document is compared.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.PublishReviewTestHelpers

  @moduletag :studio_live

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  @title %{"name" => "title", "type" => "string"}
  @note %{"name" => "note", "type" => "string"}
  @story %{"name" => "story", "title" => "Story", "type" => "richText"}
  @inside %{"type" => "composite", "fields" => [@note, @story]}

  # The fields, the inputs of the note and the text beside it, and the document.
  defp place(:top),
    do: {[@title, @note, @story], "doc[note]", "doc[story]", &%{"note" => &1, "story" => &2}}

  defp place(:object) do
    {[@title, Map.put(@inside, "name", "object")], "doc[object].note", "doc[object].story",
     &%{"object" => %{"note" => &1, "story" => &2}}}
  end

  defp place(:row) do
    {[@title, %{"name" => "rows", "type" => "arrayOf", "of" => @inside}], "doc[rows][0].note",
     "doc[rows][0].story", &%{"rows" => [%{"_key" => "a", "note" => &1, "story" => &2}]}}
  end

  defp editors(c, name) do
    page = c.page |> render() |> LazyHTML.from_document()

    ids =
      for input <- LazyHTML.query(page, "#editor-form input[type=hidden]"),
          LazyHTML.attribute(input, "name") == [name],
          id <- LazyHTML.attribute(input, "id"),
          do: id

    for editor <- LazyHTML.query(page, "bp-rich-text-editor"),
        [id] <- [LazyHTML.attribute(editor, "data-bridge-target")],
        id in ids,
        do: id
  end

  # Barkpark ships with the setting off; the tests have it on.
  for view <- [:desk, :classic], place <- [:top, :object, :row], writes <- [true, false] do
    @view view
    @place place
    @writes writes

    test "#{view}, #{place}, canonical writes #{writes}: all text deleted, then written in again, also after a reload" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {fields, note, story, content} = place(@place)
      blocks = &PortableText.from_html/1
      c = day(fields, content.("a", blocks.("<p>Hello</p>"))) |> open(@view)

      assert edit(c, story, "<p><br></p>") == content.("a", [])
      assert [_] = editors(c, story)
      assert edit(c, note, "b") == content.("b", [])
      assert [_] = editors(c, story)
      assert edit(c, story, "<p>Again</p>") == content.("b", blocks.("<p>Again</p>"))
      assert edit(c, story, "<p><br></p>") == content.("b", [])

      c = open(c, @view)
      assert [_] = editors(c, story)
      assert edit(c, note, "c") == content.("c", [])
      assert [_] = editors(c, story)
      assert edit(c, story, "<p>Anew</p>") == content.("c", blocks.("<p>Anew</p>"))
    end
  end

  for view <- [:desk, :classic], place <- [:top, :object, :row], writes <- [true, false] do
    @view view
    @place place
    @writes writes

    test "#{view}, #{place}, canonical writes #{writes}: another editor fills it, or a save is refused",
         ctx do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      :ok = Barkpark.PluginEnv.with_plugins([BarkparkWeb.Studio.EmptyTextOpens.Halt], ctx)
      {fields, note, story, content} = place(@place)
      blocks = &PortableText.from_html/1

      c = day(fields, content.("a", [])) |> open(@view)
      assert edit(c, note, "FAIL") == content.("a", [])
      assert edit(c, note, "b") == content.("b", [])

      c = day(fields, content.("a", [])) |> open(@view)
      assert edit(c, story, "<p>FAIL</p>") == content.("a", [])
      assert edit(c, story, "<p>Words</p>") == content.("a", blocks.("<p>Words</p>"))

      c = day(fields, content.("a", [])) |> open(@view)
      attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T"}
      theirs = Map.put(attrs, "content", content.("a", blocks.("<p>Theirs</p>")))
      {:ok, _} = Content.upsert_document(c.type, theirs, dataset(), source: :api)
      render(c.page)
      assert edit(c, note, "b") == content.("b", blocks.("<p>Theirs</p>"))
    end
  end

  # The text is not empty, though it has no words of its own.
  for view <- [:desk, :classic] do
    @view view

    test "#{view}: a required text with only a custom block in it is published" do
      card = %{"name" => "card", "type" => "object", "fields" => [@note]}

      story =
        Map.merge(@story, %{"validation" => %{"required" => true}, "blocks" => %{"of" => [card]}})

      content = %{"note" => "a", "story" => [%{"_type" => "card", "_key" => "c", "note" => "x"}]}
      c = day([@title, @note, story], content) |> open(@view)

      PublishReviewTestHelpers.publish(c.page)
      assert {:ok, published} = Content.get_document(c.id, c.type, dataset())
      assert published.content == content
    end
  end
end
