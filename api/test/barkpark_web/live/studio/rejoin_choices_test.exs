defmodule BarkparkWeb.Studio.RejoinChoicesTest do
  @moduledoc """
  A choice made in a list while the connection is down is not saved, and the
  field says so (`RejoinWords`, task-f52ddf06af07cceb). The page sends none of
  it: it shows what is stored, and posts what the person had chosen. Nothing is
  written, and each field says it is not saved, until it is changed or the
  message closed.

  `__desk_rejoin_words_choice.test.mjs` has the page's half.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.RowRejoinPage, only: [setup_rows: 2, tab: 2, drawn: 1, assigns: 1]

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RefusedSave

  @moduletag :studio_live
  @content %{
    "kind" => "a",
    "on" => false,
    "day" => "2026-01-01",
    "at" => "2026-01-01T10:00:00Z",
    "size" => 1,
    "tags" => ["x", "y"],
    "rows" => [%{"_type" => "row", "_key" => "r1", "code" => "p", "note" => "n1"}]
  }

  setup %{conn: conn} do
    c = setup_rows(conn, :list)
    field = &%{"name" => &1, "title" => String.capitalize(&1), "type" => &2}

    row =
      Map.put(field.("row", "composite"), "fields", [
        Map.put(field.("code", "select"), "options", ["p", "q"]),
        field.("note", "string")
      ])

    fields = [
      field.("title", "string"),
      Map.put(field.("kind", "select"), "options", ["a", "b", "c"]),
      field.("on", "boolean"),
      field.("day", "date"),
      field.("at", "datetime"),
      field.("size", "number"),
      Map.put(field.("tags", "arrayOf"), "of", %{"type" => "string"}),
      Map.put(field.("rows", "arrayOf"), "of", [row])
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "C", "visibility" => "public", "fields" => fields},
        "production"
      )

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => @content},
        "production"
      )

    c
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Map.take(doc.content, Map.keys(@content))
  end

  # As the page posts a change of `name`; `drawn/1` reads no drop-down, and a
  # switch as on.
  defp posts(view, name, value, more \\ %{}) do
    target = if name =~ ".", do: [name], else: ~r/\w+/ |> Regex.scan(name) |> List.flatten()

    EditorPost.hook(
      view,
      "autosave",
      view |> whole(name, value) |> Map.put("_target", target) |> Map.merge(more)
    )
  end

  defp whole(view, name, value) do
    view
    |> drawn()
    |> Map.merge(%{"doc[on]" => "false", "doc[kind]" => "a", "doc[rows][0].code" => "p"})
    |> Map.put(name, value)
    |> URI.encode_query()
    |> Plug.Conn.Query.decode()
  end

  # What the page posts when the line is back: with the whole form, at values
  # from before, none of which is to be written.
  defp tells(view, changes) do
    params = %{
      "_target" => ["_bp_seen"],
      "_bp_only" => "1",
      "_bp_told" => Jason.encode!(changes),
      "doc" => %{"title" => "not mine", "kind" => "c", "day" => "2020-01-01"}
    }

    EditorPost.hook(view, "autosave", params)
  end

  defp says(view), do: RefusedSave.status(assigns(view))

  defp banner(view) do
    view
    |> element(~s([data-test-id="told-banner"]))
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: nothing is written; each field says so until it is changed, or all are closed",
         c do
      view = tab(c, @surface)

      tells(view, [
        %{name: "doc[kind]", mine: "Kind b"},
        %{name: "doc[rows][0].code", mine: "Q"},
        %{name: "doc[rows][7].code", mine: "P", gone: true},
        %{name: "doc[tags][]"}
      ])

      assert stored(c) == @content
      assert says(view) == "Not saved: Kind, Rows, Tags"

      chosen = "while the connection was down. The field shows what is stored."
      text = banner(view)
      assert text =~ "Kind: you chose “Kind b” #{chosen} Choose again to change it."
      assert text =~ "Rows: Code: you chose “Q” #{chosen}"
      # Its row is gone, so its field is named as it is stored.
      assert text =~ ~r/Rows: code: you chose “P” while the connection was down. The field is no/i
      assert text =~ "Tags: you changed this #{chosen} Change it again to save it."
      # And at the field.
      assert has_element?(view, ".field-errors", "Not saved: you chose “Kind b”")

      # Another field's save does not write them, nor say "Saved" of them.
      posts(view, "doc[size]", "2")
      assert stored(c) == %{@content | "size" => 2}
      assert says(view) == "Not saved: Kind, Rows, Tags"

      # Chosen again, it is saved, and says so no more.
      posts(view, "doc[kind]", "b")
      assert stored(c)["kind"] == "b"
      assert says(view) == "Not saved: Rows, Tags"

      before = stored(c)
      view |> element(~s([data-test-id="told-banner"] button), "Close") |> render_click()
      refute has_element?(view, ~s([data-test-id="told-banner"]))
      assert says(view) == "Saved"
      assert stored(c) == before
    end

    # A reference in a list is named by its place alone (`doc[refs][1]`), so the
    # list is named once.
    test "#{surface}: a switch, and a value in a list: told at their field", c do
      view = tab(c, @surface)
      long = String.duplicate("word ", 30_000) <> "last"

      tells(view, [
        %{name: "doc[on]", mine: "On"},
        %{name: "doc[tags][1]"},
        %{name: "doc[rows][0].note", mine: long, wrote: true}
      ])

      assert stored(c) == @content
      assert says(view) == "Not saved: On, Rows, Tags"
      text = banner(view)
      # What was written is there to be copied, all of it.
      assert text =~
               "Rows: Note: you wrote “#{long}” while the connection was down, and it is not"

      assert text =~ "On: you chose “On” while the connection was down."
      assert text =~ "Tags: you changed this while the connection was down."
      refute text =~ "Tags: Tags:"
    end

    # Enter in a field cancels its own post: what was written goes with the Save.
    test "#{surface}: a told field written anew, and Save: it is saved; the other is still told",
         c do
      view = tab(c, @surface)
      tells(view, [%{name: "doc[size]", mine: "9"}, %{name: "doc[kind]", mine: "Kind b"}])
      assert says(view) == "Not saved: Kind, Size"

      EditorPost.hook(view, "save", whole(view, "doc[size]", "3"))
      assert stored(c) == %{@content | "size" => 3}
      assert says(view) == "Not saved: Kind"
    end

    # How a server that knows no message, but one field in a post, reads it.
    test "#{surface}: the message's post without its message writes nothing", c do
      view = tab(c, @surface)

      EditorPost.hook(view, "autosave", %{
        "_target" => ["_bp_seen"],
        "_bp_only" => "1",
        "doc" => %{"title" => "not mine", "kind" => "c", "day" => "2020-01-01"}
      })

      assert stored(c) == @content
      {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
      assert doc.title == "T0"
    end

    # A date with a time is sent alone, as the words are (`RejoinWords.only/3`).
    test "#{surface}: a date with a time, sent alone, is stored, and nothing else in the post",
         c do
      view = tab(c, @surface)

      other = %{"_bp_only" => "1", "doc" => %{"day" => "2020-01-01", "kind" => "c"}}
      at = "2026-12-31T17:00:00.000Z"

      posts(view, "doc[at]", at, put_in(other["doc"]["at"], at))
      assert stored(c) == %{@content | "at" => at}
      assert says(view) == "Saved"
    end

    test "#{surface}: what the page says is taken for words, whatever it is", c do
      view = tab(c, @surface)

      for told <- [
            "",
            "{}",
            "7",
            ~s([7, {"name": 1}, {"name": "x"}, {"name": "doc[nothere]"}])
          ] do
        EditorPost.hook(view, "autosave", %{"_target" => ["_bp_seen"], "_bp_told" => told})
        refute has_element?(view, ~s([data-test-id="told-banner"]))
      end

      tells(view, [%{name: "doc[kind]", mine: "<b>x</b>"}, %{name: "doc[at]", mine: ""}])
      html = view |> element(~s([data-test-id="told-banner"])) |> render()
      assert html =~ "&lt;b&gt;x&lt;/b&gt;"
      assert html =~ "you chose “nothing”"
      assert stored(c) == @content
    end
  end
end
