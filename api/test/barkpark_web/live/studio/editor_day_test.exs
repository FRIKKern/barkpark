defmodule BarkparkWeb.Studio.EditorDayTest do
  @moduledoc """
  An editor's ordinary day in Studio, in the desk and in the classic view.
  After each step the whole stored document is compared with what the editor
  meant. Each test names what the editor did; a red one is content that was
  lost or changed.

  The posts are the drawn form's own (`BarkparkWeb.EditorDay`).
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{ScheduledPublish, ScheduledPublishes}
  alias BarkparkWeb.{EditorPost, PublishReviewTestHelpers}

  setup :as_delivered

  @title %{"name" => "title", "type" => "string"}
  @note %{"name" => "note", "type" => "string"}
  @body %{"name" => "body", "type" => "richText"}

  defp para(key, text, more \\ %{}) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => [],
        "children" => [%{"_type" => "span", "_key" => key <> "s", "text" => text, "marks" => []}]
      },
      more
    )
  end

  defp words(blocks), do: for(b <- blocks, do: Enum.map_join(b["children"], & &1["text"]))

  defp copies(c, known) do
    c.type
    |> Content.list_documents(dataset(), perspective: :raw)
    |> Enum.reject(&(&1.doc_id in known))
  end

  defp ids(c),
    do: c.type |> Content.list_documents(dataset(), perspective: :raw) |> Enum.map(& &1.doc_id)

  defp in_history?(c, field, value) do
    c.id
    |> Content.list_revisions(c.type, dataset(), limit: 50)
    |> Enum.any?(&(&1.content[field] == value))
  end

  for view <- [:desk, :classic] do
    @view view

    describe "#{view}, rich text" do
      # Chrome writes a space typed at the end of a line as a no-break space
      # and makes it a plain one when the next letter is typed. A pause of
      # half a second between the two saves the first.
      test "a pause after a space leaves a plain space" do
        c = day([@title, @body], %{"body" => [para("a", "Hello")]}) |> open(@view)
        edit(c, "doc[body]", "<p>Hello&nbsp;</p>")
        now = edit(c, "doc[body]", "<p>Hello world</p>")
        assert words(now["body"]) == ["Hello world"]
      end

      test "a letter typed in a paragraph with a style of the site's own keeps the style" do
        body = Map.put(@body, "blocks", %{"styles" => ["normal", "lead"]})
        lead = para("a", "Intro words", %{"style" => "lead"})
        c = day([@title, body], %{"body" => [lead, para("b", "Next")]}) |> open(@view)
        now = edit(c, "doc[body]", "<p>Intro words!</p><p>Next</p>")
        assert words(now["body"]) == ["Intro words!", "Next"]
        assert in_history?(c, "body", [lead, para("b", "Next")])
        assert hd(now["body"])["style"] == "lead"
      end

      # A rich text an import or the API stored as HTML is made into blocks
      # when any field is saved (owner ruling #44); what it says must come
      # through. The page posts the stored HTML as it is for a field nobody
      # touched. (A field named `body` keeps its HTML until it is edited.)
      for {name, html, kept} <- [
            {"a table's cells apart",
             "<table><tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>",
             ["Name.+Price.+Tea.+30"]},
            {"an image", ~s(<p>Before</p><img src="/cat.png" alt="A cat"><p>After</p>),
             ["cat.png"]},
            {"letters written as entities", "<p>Bl&aring;b&aelig;r &ndash; 5 kr</p>",
             ["Blåbær – 5 kr"]},
            {"the bullets", "<ul><li><p>One</p></li><li><p>Two</p></li></ul>",
             ["listItem.+listItem"]}
          ] do
        test "another field saved over a rich text stored as HTML keeps #{name}" do
          html = unquote(html)
          story = %{"name" => "story", "type" => "richText"}
          c = day([@title, @note, story], %{"story" => html}) |> open(@view)
          now = edit(c, "doc[note]", "n")
          assert now["note"] == "n"
          assert in_history?(c, "story", html)
          said = if is_list(now["story"]), do: Jason.encode!(now["story"]), else: html
          for k <- unquote(kept), now["story"] != html, do: assert(said =~ Regex.compile!(k, "u"))
        end
      end

      test "a letter typed after a table stored as HTML in the body keeps the table's cells apart" do
        html = "<table><tbody><tr><td>Name</td><td>Price</td></tr></tbody></table><p>End</p>"
        c = day([@title, @body], %{"body" => html}) |> open(@view)
        now = edit(c, "doc[body]", String.replace(html, "End", "End!"))
        said = if is_list(now["body"]), do: Enum.join(words(now["body"]), "\n"), else: now["body"]
        assert said =~ "End!"
        refute said =~ "NamePrice"
      end
    end

    describe "#{view}, rich text stored as HTML in a list row" do
      # The page draws such a text in a plain text box, so nothing here rests
      # on the page's script: the box posts the text it was drawn with.
      test "any other field saved first, then one in the row: the words stay" do
        story = %{"name" => "story", "type" => "richText"}
        of = %{"type" => "composite", "fields" => [@note, story]}
        rows = %{"name" => "rows", "type" => "arrayOf", "of" => of}
        html = "<p>Hello there</p>"
        row = fn key -> %{"_key" => key, "note" => "a", "story" => html} end
        c = day([@title, @note, rows], %{"rows" => [row.("r1"), row.("r2")]}) |> open(@view)
        assert ~s(doc[rows][0].story) in names(c)
        assert edit(c, "doc[note]", "first")["rows"] == [row.("r1"), row.("r2")]
        now = edit(c, "doc[rows][0].note", "b")
        assert [%{"note" => "b", "story" => first}, %{"story" => second}] = now["rows"]
        assert in_history?(c, "rows", [row.("r1"), row.("r2")])
        assert inspect(second) =~ "Hello there"
        assert inspect(first) =~ "Hello there"
      end
    end

    describe "#{view}, duplicate" do
      test "the copy has the words another editor saved, as the page shows them" do
        c = day([@title, @note], %{"note" => "Old words"})
        a = open(c, @view)
        b = open(c, @view)
        edit(b, "doc[note]", "New words")
        assert render(a.page) =~ "New words"
        known = ids(c)
        EditorPost.press(a.page, "duplicate-doc")
        assert [copy] = copies(c, known)
        assert copy.content["note"] == "New words"
      end

      test "a field the editor cleared is empty in the copy too" do
        c =
          day([@title, @note], %{"note" => "Words"},
            schema: %{"initial_values" => %{"note" => "Write here"}}
          )
          |> open(@view)

        assert edit(c, "doc[note]", "")["note"] in [nil, ""]
        known = ids(c)
        EditorPost.press(c.page, "duplicate-doc")
        assert [copy] = copies(c, known)
        assert copy.content["note"] in [nil, ""]
      end
    end

    describe "#{view}, a field whose type was changed after the words were written" do
      for {name, old, field} <- [
            {"text to a switch", "yes, on Mondays", %{"type" => "boolean"}},
            {"a number to a switch", 7, %{"type" => "boolean"}},
            {"text to a list of ticks", "Mondays",
             %{"type" => "arrayOf", "of" => %{"type" => "select", "options" => ["red", "blue"]}}},
            {"text to an object with a switch", "old words",
             %{
               "type" => "composite",
               "fields" => [
                 %{"name" => "a", "type" => "string"},
                 %{"name" => "on", "type" => "boolean"}
               ]
             }},
            {"a list of images to one image", [%{"url" => "/a.png"}], %{"type" => "image"}}
          ] do
        test "#{name}: another field saved keeps the old value" do
          old = unquote(Macro.escape(old))
          field = Map.put(unquote(Macro.escape(field)), "name", "old")
          c = day([@title, @note, field], %{"note" => "a", "old" => old}) |> open(@view)
          now = edit(c, "doc[note]", "b")
          assert now["note"] == "b"
          assert in_history?(c, "old", old)
          assert now["old"] == old
        end
      end
    end
  end

  describe "desk, copy" do
    for {what, event, params, answer} <- [
          {"Copy document", "desk-doc-copy", %{}, "desk:doc-copied"},
          {"Copy field", "desk-field-copy", %{"field" => "note"}, "desk:field-copied"}
        ] do
      test "#{what} takes the words another editor saved, as the page shows them" do
        c = day([@title, @note], %{"note" => "Old words"})
        a = open(c, :desk)
        b = open(c, :desk)
        edit(b, "doc[note]", "New words")
        assert render(a.page) =~ "New words"
        EditorPost.press(a.page, unquote(event), unquote(Macro.escape(params)))
        assert_push_event(a.page, unquote(answer), payload)
        assert inspect(payload, limit: :infinity, printable_limit: :infinity) =~ "New words"
      end
    end
  end

  describe "desk, schedule" do
    defp header(c) do
      c.page
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("[data-desk-schedule-pending]")
      |> LazyHTML.text()
    end

    test "a fix after scheduling: the page does not go on promising a publish that will fail" do
      c = day([@title, @note], %{"note" => "a"}) |> open(:desk)
      at = DateTime.utc_now() |> DateTime.add(2 * 86_400) |> Calendar.strftime("%Y-%m-%dT%H:%M")
      EditorPost.press(c.page, "desk-schedule-open")

      c.page
      |> element(~s([data-desk-dialog="schedule-publish"] form))
      |> render_submit(%{"at" => at})

      # Older versions have no such step.
      if Code.ensure_loaded?(PublishReviewTestHelpers),
        do: apply(PublishReviewTestHelpers, :confirm, [c.page])

      assert header(c) =~ "Publishes"
      [row] = Repo.all(from s in ScheduledPublish, where: s.doc_id == ^c.id)

      edit(c, "doc[note]", "a small fix")
      promised? = header(c) =~ "Publishes"
      {:ok, done} = ScheduledPublishes.run(row.id)
      assert {promised?, done.status} in [{true, "published"}, {false, "failed"}]
      refute header(c) =~ "Publishes"
    end
  end
end
