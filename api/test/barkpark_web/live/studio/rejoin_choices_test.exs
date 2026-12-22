defmodule BarkparkWeb.Studio.RejoinChoicesTest do
  @moduledoc """
  A switch, a choice, a date and whatever else is picked while the connection is
  down (`RejoinWords`, task-f52ddf06af07cceb). The page sends none of it: it
  shows what is stored, and posts what the person had chosen. Nothing is written,
  and each field says it is not saved, until it is changed or the message closed.

  `rejoin_words_browser_test.exs` has it in Chrome.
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
    "size" => 1,
    "tags" => ["x", "y"],
    "rows" => [%{"_type" => "row", "_key" => "r1", "on" => false, "note" => "n1"}]
  }

  setup %{conn: conn} do
    c = setup_rows(conn, :list)
    field = &%{"name" => &1, "title" => String.capitalize(&1), "type" => &2}

    row =
      Map.put(field.("row", "composite"), "fields", [
        field.("on", "boolean"),
        field.("note", "string")
      ])

    fields = [
      field.("title", "string"),
      Map.put(field.("kind", "select"), "options", ["a", "b", "c"]),
      field.("on", "boolean"),
      field.("day", "date"),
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

  defp posts(view, name, value) do
    params =
      view
      |> drawn()
      # `drawn/1` reads a switch as on.
      |> Map.merge(%{"doc[on]" => "false", "doc[rows][0].on" => "false"})
      |> Map.put(name, value)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()

    target = if name =~ ".", do: [name], else: ~r/\w+/ |> Regex.scan(name) |> List.flatten()
    EditorPost.hook(view, "autosave", Map.put(params, "_target", target))
  end

  # What the page posts when the line is back: with the whole form, at values
  # from before, none of which is to be written.
  defp tells(view, changes) do
    params = %{
      "_target" => ["_bp_seen"],
      "_bp_told" => Jason.encode!(changes),
      "doc" => %{"title" => "not mine", "kind" => "c", "day" => "2020-01-01"}
    }

    EditorPost.hook(view, "autosave", params)
  end

  defp says(view), do: RefusedSave.status(assigns(view))

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: nothing is written; each field says so until it is changed, or all are closed",
         c do
      view = tab(c, @surface)

      tells(view, [
        %{name: "doc[kind]", mine: "Kind b", stored: "Kind a"},
        %{name: "doc[rows][0].on", mine: "On", stored: "Off"},
        %{name: "doc[rows][7].note", mine: "a word"},
        %{name: "doc[day]"}
      ])

      assert stored(c) == @content
      assert says(view) == "Not saved: Day, Kind, Rows"

      html =
        view |> element(~s([data-test-id="told-banner"])) |> render() |> LazyHTML.from_fragment()

      text = html |> LazyHTML.text() |> String.replace(~r/\s+/, " ")
      assert text =~ "Kind: while the connection was down you chose “Kind b”. “Kind a” is stored."
      assert text =~ "Rows: On: while the connection was down you chose “On”. “Off” is stored."
      assert text =~ "Rows: note: while the connection was down you changed this to “a word”."
      assert text =~ "Day: you changed this while the connection was down."
      # And at the field.
      assert has_element?(
               view,
               ".field-errors",
               "Not saved: while the connection was down you chose “Kind b”"
             )

      # Another field's save does not write them, nor say "Saved" of them.
      posts(view, "doc[size]", "2")
      assert stored(c) == %{@content | "size" => 2}
      assert says(view) == "Not saved: Day, Kind, Rows"

      # Changed again, a field is saved.
      posts(view, "doc[day]", "2026-02-02")
      assert stored(c)["day"] == "2026-02-02"
      assert says(view) == "Not saved: Kind, Rows"

      before = stored(c)
      view |> element(~s([data-test-id="told-banner"] button), "Close") |> render_click()
      refute has_element?(view, ~s([data-test-id="told-banner"]))
      assert says(view) == "Saved"
      assert stored(c) == before
    end

    test "#{surface}: what the page says is taken for words, whatever it is", c do
      view = tab(c, @surface)

      for told <- ["", "{}", "7", ~s([7, {"name": 1}, {"name": "x"}, {"name": "doc[nothere]"}])] do
        EditorPost.hook(view, "autosave", %{"_target" => ["_bp_seen"], "_bp_told" => told})
        refute has_element?(view, ~s([data-test-id="told-banner"]))
      end

      tells(view, [%{name: "doc[kind]", mine: "<b>x</b>", stored: ""}])
      html = view |> element(~s([data-test-id="told-banner"])) |> render()
      assert html =~ "&lt;b&gt;x&lt;/b&gt;"
      assert html =~ "“nothing” is stored"
      assert stored(c) == @content
    end
  end
end
