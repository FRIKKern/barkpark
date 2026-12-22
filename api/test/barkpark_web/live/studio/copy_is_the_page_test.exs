defmodule BarkparkWeb.Studio.CopyIsThePage.HaltOnFail do
  @moduledoc false
  # Refuses any write whose note holds "FAIL": the note typed is not saved.
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    note = get_in(doc, ["content", "note"])
    if is_binary(note) and String.contains?(note, "FAIL"), do: {:halt, "test"}, else: :ok
  end

  def halt(_), do: :ok
end

defmodule BarkparkWeb.Studio.CopyIsThePageTest do
  @moduledoc """
  Duplicate, Copy document and Copy field give the document the page shows
  (task-3c0fcdca06d25299): another editor's save is in it, and a field that is
  empty on the page is empty in the copy.

  Words typed just before the press are saved first: the page's script posts a
  waiting input before the click (`bp-array-focus.js`). Words the store refused
  are not in the copy, and the page says so.

  Duplicate is in the desk and the classic view; the two Copy items are the
  desk's.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.CopyIsThePage.HaltOnFail

  @dataset "production"
  @not_saved "Not saved: Note. What you typed there will be lost."

  @fields [
    %{"name" => "title", "title" => "Title", "type" => "string"},
    %{"name" => "slug", "title" => "Slug", "type" => "slug"},
    %{"name" => "note", "title" => "Note", "type" => "string"},
    %{"name" => "summary", "title" => "Summary", "type" => "string"},
    %{"name" => "day", "title" => "Day", "type" => "date"},
    %{
      "name" => "meta",
      "title" => "Meta",
      "type" => "composite",
      "fields" => [
        %{"name" => "code", "type" => "string"},
        %{"name" => "tone", "type" => "string"}
      ]
    },
    %{
      "name" => "rows",
      "title" => "Rows",
      "type" => "arrayOf",
      "of" => %{"type" => "composite", "fields" => [%{"name" => "label", "type" => "string"}]}
    },
    %{"name" => "body", "title" => "Body", "type" => "richText"}
  ]

  @initial %{"note" => "Write here", "day" => "$today", "meta" => %{"tone" => "calm"}}

  setup do
    n = System.unique_integer([:positive])
    type = "copypage#{n}"
    schema!(type, %{"fields" => @fields, "initial_values" => @initial})

    raw = "copy-page-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "copy-page", @dataset, ~w(read write publish), workspace_id)
    {:ok, type: type, id: "#{type}-1", token: raw}
  end

  defp schema!(type, more) do
    {:ok, _} =
      Content.upsert_schema(
        Map.merge(%{"name" => type, "title" => "Copy", "visibility" => "public"}, more),
        @dataset
      )
  end

  defp full do
    %{
      "slug" => "old-slug",
      "note" => "Old words",
      "summary" => "Old summary",
      "day" => "2020-01-02",
      "meta" => %{"code" => "c1", "tone" => "loud"},
      "rows" => [%{"_key" => "r1", "label" => "One"}, %{"_key" => "r2", "label" => "Two"}],
      "body" => [block("b1", "First"), block("b2", "Second")]
    }
  end

  defp block(key, text) do
    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => key <> "s", "text" => text, "marks" => []}]
    }
  end

  # As an editor's own save stores it: nothing is filled in.
  defp seed!(c, content) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => content},
        @dataset
      )

    c
  end

  defp open(c, view) do
    path = if view == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => c.token})
    {:ok, page, _html} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{path}"))
    page
  end

  # The page's own post, with one input changed.
  defp type(page, name, value) do
    page
    |> form("#editor-form")
    |> render_change(%{"doc" => %{name => value}, "_target" => ["doc", name]})
  end

  defp stored(c) do
    {:ok, doc} = Content.get_document("drafts." <> c.id, c.type, @dataset)
    doc
  end

  # The other editor: a row more, then two texts.
  defp another_editor_saves(c, page) do
    EditorPost.press(page, "array_op", %{
      "action" => "duplicate_row",
      "field" => "rows",
      "path" => "doc[rows]",
      "index" => "0"
    })

    type(page, "summary", "New summary")
    type(page, "note", "New words")

    assert %{"note" => "New words", "summary" => "New summary", "rows" => [_, _, _]} =
             stored(c).content
  end

  # The one copy the press made. The original is the same document as before.
  defp duplicate(c, page) do
    before = stored(c)
    EditorPost.press(page, "duplicate-doc")
    assert_patch(page, 2_000)

    now = stored(c)
    assert {now.rev, now.title, now.content} == {before.rev, before.title, before.content}

    assert [copy] =
             c.type
             |> Content.list_documents(@dataset, perspective: :raw)
             |> Enum.reject(&(&1.doc_id == before.doc_id))

    assert Content.draft?(copy.doc_id)
    copy
  end

  # Every field but the title, which the classic view gives " (copy)".
  defp fields(content), do: Map.delete(content, "title")

  defp keys(content, name), do: Enum.map(content[name], & &1["_key"])

  for {view, title} <- [desk: "T", classic: "T (copy)"] do
    @view view
    @title title

    describe "#{view}, Duplicate" do
      test "after another editor's save the copy is the document the page shows", c do
        seed!(c, full())
        a = open(c, @view)
        another_editor_saves(c, open(c, @view))
        assert render(a) =~ "New words"

        copy = duplicate(c, a)
        assert fields(copy.content) == fields(stored(c).content)
        assert copy.title == @title

        for name <- ["rows", "body"] do
          keys = keys(copy.content, name)
          assert Enum.all?(keys, &is_binary/1)
          assert keys == Enum.uniq(keys)
        end
      end

      test "after the editor's own save on top of another's, both are in the copy", c do
        seed!(c, full())
        a = open(c, @view)
        another_editor_saves(c, open(c, @view))
        assert render(a) =~ "New words"
        type(a, "summary", "My summary")

        copy = duplicate(c, a)
        assert copy.content["summary"] == "My summary"
        assert copy.content["note"] == "New words"
        assert fields(copy.content) == fields(stored(c).content)
      end

      test "a slug and a date with a value are copied, not made anew", c do
        seed!(c, full())
        copy = duplicate(c, open(c, @view))
        assert copy.content["slug"] == "old-slug"
        assert copy.content["day"] == "2020-01-02"
      end

      test "a field that is empty on the page is empty in the copy", c do
        # No day and no tone: the type got its initial values later, or the
        # editor cleared them.
        seed!(c, full() |> Map.delete("day") |> Map.put("meta", %{"code" => "c1"}))
        a = open(c, @view)
        type(a, "note", "")
        assert stored(c).content["note"] in [nil, ""]

        copy = duplicate(c, a)
        assert copy.content["note"] in [nil, ""]
        assert copy.content["day"] in [nil, ""]
        assert copy.content["meta"]["tone"] in [nil, ""]
        assert copy.content["meta"]["code"] == "c1"
      end

      test "words the store refused are not in the copy, and the page names the field", c do
        refuse_fail()
        seed!(c, full())
        a = open(c, @view)
        type(a, "note", "My words FAIL")
        type(open(c, @view), "summary", "New summary")
        assert render(a) =~ "New summary"

        copy = duplicate(c, a)
        assert copy.content["note"] == "Old words"
        assert copy.content["summary"] == "New summary"
        assert render(a) =~ @not_saved
      end
    end
  end

  describe "desk, Copy document and Copy field" do
    test "after another editor's save they take what the page shows", c do
      seed!(c, full())
      a = open(c, :desk)
      another_editor_saves(c, open(c, :desk))
      assert render(a) =~ "New words"

      now = stored(c).content
      copied = copy_document(a)
      for {name, value} <- fields(now), do: assert(copied[name] == value)

      for name <- ["note", "rows"], do: assert(copy_field(a, name) == now[name])
    end

    test "words the store refused stay on the page as not saved, and the stored ones are copied",
         c do
      refuse_fail()
      seed!(c, full())
      a = open(c, :desk)
      type(a, "note", "My words FAIL")

      assert copy_field(a, "note") == "Old words"
      assert copy_document(a)["note"] == "Old words"
      assert render(a) =~ "Not saved: Note"
      assert has_element?(a, ~s(#editor-form input[name="doc[note]"][value="My words FAIL"]))
    end
  end

  # A type with a layout fills its fields from the same initial values, by a
  # way of its own. A new document of the type is still filled.
  describe "a copy of a type with a layout" do
    for {what, content} <- [
          {"without blocks", %{"kind" => "x"}},
          {"with blocks",
           %{
             "kind" => "x",
             "blocks" => [%{"id" => "p1", "type" => "paragraph", "content" => []}]
           }}
        ] do
      test "#{what}: an empty field stays empty", %{type: type} do
        type = type <> "l"

        schema!(type, %{
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "note", "type" => "string"}
          ],
          "layout" => [
            %{"kind" => "field", "name" => "title"},
            %{"kind" => "field", "name" => "note"},
            %{"kind" => "region", "name" => "body"}
          ],
          "initial_values" => %{"note" => "Write here"}
        })

        source = %{title: "T", content: unquote(Macro.escape(content))}
        assert {:ok, copy} = Content.clone_document(source, type, @dataset)
        assert copy.content["note"] in [nil, ""]
        assert copy.content["kind"] == "x"

        assert {:ok, new} =
                 Content.create_document(type, %{"title" => "T", "content" => %{}}, @dataset)

        assert new.content["note"] == "Write here"
      end
    end
  end

  defp copy_document(page) do
    EditorPost.press(page, "desk-doc-copy")
    assert_push_event(page, "desk:doc-copied", %{json: json})
    Jason.decode!(json)["value"]
  end

  defp copy_field(page, name) do
    EditorPost.press(page, "desk-field-copy", %{"field" => name})
    assert_push_event(page, "desk:field-copied", %{field: ^name, json: json})
    Jason.decode!(json)["value"]
  end

  defp refuse_fail do
    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([HaltOnFail])
    on_exit(fn -> Barkpark.PluginEnv.restore(prior) end)
  end
end
